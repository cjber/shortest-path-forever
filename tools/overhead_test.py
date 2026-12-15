"""Check height and source at walkable cells under terrain and model collision."""

import os
import unittest
from pathlib import Path
from struct import pack
from tempfile import TemporaryDirectory

from tools.baker.overhead import ClusterSurfaces, crosses_standing_column


def flat_terrain(height):
    header = pack("<4s10I", b"MAPS", 10, 71037, 0, 0, 44, 16, 0, 0, 0, 0)
    return header + pack("<4sIff", b"MHGT", 1, height, height)


def model(*heights):
    vertices = [coord for z in heights for pt in [(0, 0, z), (10, 0, z), (0, 10, z)] for coord in pt]
    triangles = list(range(len(vertices) // 3))
    bih = pack("<6fII", *([0] * 8))
    return (
        b"VMAP_4.EWMOD"
        + pack("<3I", 8, 0, 0)
        + b"GMOD"
        + pack("<I6f2I", 1, *([0] * 8))
        + b"VERT"
        + pack("<II", 4 + len(vertices) * 4, len(vertices) // 3)
        + pack(f"<{len(vertices)}f", *vertices)
        + b"TRIM"
        + pack("<II", 4 + len(triangles) * 4, len(triangles) // 3)
        + pack(f"<{len(triangles)}I", *triangles)
        + b"MBIH"
        + bih
        + b"LIQU\0\0\0\0GBIH"
        + bih
    )


class OverheadTest(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        self.maps = root / "maps"
        self.maps.mkdir()
        self.vmaps = root / "vmaps"
        (self.vmaps / "0000").mkdir(parents=True)
        (self.maps / "0000_32_32.map").write_bytes(flat_terrain(0))

    def build(self, *heights):
        name = b"house"
        (self.vmaps / "house.vmo").write_bytes(model(*heights))
        offset = 32 * (1600.0 / 3.0)
        spawn = pack("<2BI7fI", 0, 0, 1, offset, offset, 0, 0, 0, 0, 1, len(name))
        (self.vmaps / "0000/0000_32_32.vmtile").write_bytes(b"VMAP_4.E" + pack("<I", 1) + spawn + name)
        return ClusterSurfaces(self.maps, 0, 32, 32, 128)

    def test_terrain_sample_at_the_owned_low_edge_does_not_wrap(self):
        sampler = self.build(0)
        sampler.terrain.height = lambda u, v: int(u * 128) % 128 + int(v * 128) % 128
        self.assertEqual(sampler.terrain_at(sampler.x0, sampler.y0), 254)

    def test_terrain_separates_outdoor_flank_but_preserves_cave_and_hole(self):
        sampler = self.build(0)
        a, b = (-1.0, -1.0), (-9.0, -1.0)
        sampler.terrain.height = lambda u, v: u * 1600 / 3
        self.assertTrue(sampler.buries_floor(a, b, 3, 3))
        self.assertFalse(sampler.buries_floor(a, b, -2, -2))  # both ends beneath intact terrain
        self.assertFalse(sampler.buries_floor(b, a, 3, 3))  # emerging on the lower side
        sampler.terrain.holes = b"\1"
        self.assertTrue(sampler.buries_floor(a, b, 5, 5))
        sampler.terrain.height = lambda u, v: None if 4 < u * 1600 / 3 < 8.4 else u * 1600 / 3
        self.assertFalse(sampler.buries_floor(a, b, 5, 5))

    def test_a_mesh_stands_on_the_floor_inside_its_clearance_but_not_on_a_higher_one(self):
        sampler = self.build(5, 8)
        point = (-1, -1)
        self.assertEqual(sampler.standing_level(*point, 3.9), 5)
        self.assertEqual(sampler.standing_level(*point, 3.4), 3.4)  # the floor is another storey
        self.assertEqual(sampler.standing_level(*point, 5.25), 5.25)
        self.assertEqual(sampler.standing_level(*point, -0.5), 0)  # bare terrain

    def test_walkable_slope_does_not_block_its_own_clearance(self):
        sampler = self.build(0)
        sampler.terrain.height = lambda u, v: u * 1600 / 3 * 0.25
        a, b = (-1, -1), (-5, -1)
        self.assertFalse(sampler.buries_floor(a, b, 0.25, 1.25))
        ramp = ((0, -3, 0), (-8, -3, 2), (-4, 3, 1))
        self.assertFalse(crosses_standing_column(ramp, a, b, 0.25, 1.25))
        rail = ((-3, -2, 0.75), (-3, 0, 0.75), (-3, -1, 2.75))
        self.assertTrue(crosses_standing_column(rail, a, b, 0.25, 1.25))

    def test_a_riser_no_taller_than_a_step_is_climbed_but_a_taller_face_is_a_wall(self):
        # Undercity's canal curb: a floor rises 1.9 yards to a ledge in one riser the native mesh climbs (#1634).
        sampler = self.build(0)
        a, b = (-1, -1), (-5, -1)

        def riser(top):
            (ax, ay, az), (bx, by, bz), (cx, cy, cz) = (-3, -3, 0), (-3, 1, 0), (-3, -1, top)
            face = (ax, ay, az, bx - ax, by - ay, bz - az, cx - ax, cy - ay, cz - az, 0)
            sampler.bins = {sampler.cell(-3, -1): [face]}

        riser(1.9)
        self.assertFalse(sampler.blocks_anchor(a, b, 0, 1.9))
        riser(2.1)
        self.assertTrue(sampler.blocks_anchor(a, b, 0, 2.1))
        riser(2.5)  # higher than the upper floor plus a voxel: a wall, not the step's riser
        self.assertTrue(sampler.blocks_anchor(a, b, 0, 1.9))
        riser(1.9)  # a step-high face between two level floors is a wall
        self.assertTrue(sampler.blocks_anchor(a, b, 0, 0))

    def test_a_ridge_can_block_the_sweep_between_two_clear_ends(self):
        sampler = self.build(0)
        side = 1600 / 3 / 128
        sampler.terrain.height = lambda u, v: 6 - abs(u * 128 - 1) * 6
        self.assertTrue(sampler.buries_floor((-side / 4, -1), (-side * 1.75, -1), 3, 3))
        sampler.terrain.holes = b"\1"
        sampler.terrain.height = lambda u, v: None if u * 128 < 1 else 6 - (u * 128 - 1) * 6
        self.assertFalse(sampler.buries_floor((-side / 4, -1), (-side * 1.75, -1), 3, 3))

    def test_building_interior(self):
        sampler = self.build(0, 7)
        self.assertEqual(list(sampler.above(-2, -2, 0)), [(7, "structure")])
        self.assertEqual(list(sampler.above(-20, -20, 0)), [])

    def test_ground_matches_source(self):
        sampler = self.build(0, 7)
        self.assertEqual(list(sampler.above(-2, -2, -0.1)), [(7, "structure")])
        self.assertEqual(list(sampler.above(-20, -20, -0.1)), [])
        self.assertEqual(list(sampler.above(-20, -20, -1, water=True)), [(0, "terrain")])

    def test_overlapping_floor_faces_do_not_hide_the_ceiling(self):
        sampler = self.build(0, 0.001, 7)
        self.assertEqual(list(sampler.above(-2, -2, 0)), [(7, "structure")])

    def test_stacked_floors(self):
        sampler = self.build(0, 7, 14)
        self.assertEqual(list(sampler.above(-2, -2, 0)), [(7, "structure")])
        self.assertEqual(list(sampler.above(-2, -2, 7)), [(14, "structure")])
        self.assertEqual(list(sampler.above(-2, -2, 14)), [])

    @unittest.skipUnless(os.environ.get("NAV_MAPS"), "set NAV_MAPS to the extracted 71037 maps")
    def test_trade_district_building(self):
        sampler = ClusterSurfaces(os.environ["NAV_MAPS"], 0, 48, 30, 128)
        for floor, ceiling in [(76, 95.26), (96, 101.56)]:
            with self.subTest(floor=floor):
                ((height, kind),) = sampler.above(-8894, 611, floor)
                self.assertEqual(kind, "structure")
                self.assertAlmostEqual(height, ceiling, delta=0.01)

    @unittest.skipUnless(os.environ.get("NAV_MAPS"), "set NAV_MAPS to the extracted 71037 maps")
    def test_cave_witnesses(self):
        for row, col, x, y, z, upper in [
            (49, 33, -9086.57, -545.27, 62, 139.1),
            (53, 29, -11331.34, 1564.18, 28, 126.0),
        ]:
            with self.subTest(x=x, y=y):
                sampler = ClusterSurfaces(os.environ["NAV_MAPS"], 0, row, col, 128)
                records = {kind: height for height, kind in sampler.above(x, y, z)}
                height = records["terrain"]
                self.assertIn("structure", records)
                self.assertLess(records["structure"], height)
                self.assertAlmostEqual(height, upper, delta=0.15)


if __name__ == "__main__":
    unittest.main()
