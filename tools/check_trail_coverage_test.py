"""The trail coverage check fails when its allowance is tightened, and its street table lists the right ground."""

import hashlib
import os
import subprocess
import unittest
from collections import defaultdict
from pathlib import Path

if __package__:
    from .baker.walk_reach import WalkReach
    from .gen_trail_streets import SIDE, CityMesh, Surface, buckets, encode, require_continent
else:
    from baker.walk_reach import WalkReach
    from gen_trail_streets import SIDE, CityMesh, Surface, buckets, encode, require_continent

ROOT = Path(__file__).resolve().parent.parent


def check(*args, **env):
    return subprocess.run(
        ["luajit", "tools/check_trail_coverage.lua", *args],
        cwd=ROOT,
        env={**os.environ, **env},
        capture_output=True,
        text=True,
        check=False,
    )


class CheckTrailCoverageTest(unittest.TestCase):
    def test_the_street_table_is_of_the_pinned_trails(self):
        table = (ROOT / "tools/trail_streets.tsv").read_text()
        self.assertIn(hashlib.sha256((ROOT / "tools/RoadTrails.lua").read_bytes()).hexdigest(), table)

    def test_a_zero_allowance_fails(self):
        result = check("Ironforge", SPF_TRAIL_ALLOW_STRICT="1")
        self.assertEqual(result.returncode, 1)
        self.assertRegex(result.stderr, r"Ironforge: \d+ failing samples \(allowance 0\)")

    def test_cells_either_side_of_a_cluster_edge_are_a_pair(self):
        # Cell 66 is the last of cluster column 0 and cell 67 the first of column 1 (67 cells a side); 69 has no
        # neighbour. Each pair is listed once.
        lua = """
        local Trail = assert(loadfile("tools/trail_records.lua"))()
        local GY = 134
        local cells = { [66 * GY + 10] = "a", [67 * GY + 10] = "b", [67 * GY + 9] = "c", [69 * GY + 10] = "d" }
        for _, p in ipairs(Trail.adjacentPairs(cells, 134, GY)) do io.write(p[1], p[2], " ") end
        """
        result = subprocess.run(["luajit", "-e", lua], cwd=ROOT, capture_output=True, text=True, check=True)
        self.assertEqual(sorted(result.stdout.split()), ["ab", "ac", "cb"])


class StreetTest(unittest.TestCase):
    """A street at z 95 over the first Nav cells each side of the origin, with other ground under it."""

    def setUp(self):
        self.mesh = CityMesh.__new__(CityMesh)
        self.mesh.streets, self.mesh.bins = {0}, defaultdict(list)
        square = [(-8, -8), (8, -8), (8, 8), (-8, 8)]
        for node, z in enumerate((95, 59.5)):
            shape = {"plane": (0, 0, z, 0.5, 0), "zs": (z - 4, z + 4)}
            for key in buckets(-8, 8, -8, 8):
                self.mesh.bins[key].append(Surface(node, square, shape, False, False))

    def test_only_streets_count_at_any_height(self):
        self.assertEqual(self.mesh.floors(4, 4), {(0, 0): [(False, 95 + (4 - SIDE / 2) / 2, 95 + (4 + SIDE / 2) / 2)]})
        self.mesh.streets = set()
        self.assertEqual(self.mesh.floors(4, 4), {})

    def test_a_street_outside_the_polestar_cell_does_not_count(self):
        self.assertTrue(self.mesh.floors(8 + SIDE / 2 - 0.1, 4))
        self.assertFalse(self.mesh.floors(8 + SIDE / 2 + 0.1, 4))

    def test_a_street_is_listed_under_the_nav_cell_it_lies_in(self):
        found = self.mesh.floors(1, 4)
        self.assertEqual(set(found), {(-1, 0), (0, 0)})
        self.assertEqual(encode((0, 0), found), "1=94.46:95.00;4=95.00:96.54")
        self.assertEqual(encode((0, 0), {}), "-")

    def test_overlapping_streets_are_one_range_and_stacked_ones_are_two(self):
        self.mesh.streets = {0, 1}
        self.assertEqual(len(self.mesh.floors(4, 4)[0, 0]), 2)
        for surfaces in self.mesh.bins.values():
            surfaces[1].shape["plane"], surfaces[1].shape["zs"] = (0, 0, 95.5, 0.5, 0), (91, 99)
        self.assertEqual(len(self.mesh.floors(4, 4)[0, 0]), 1)

    def test_a_street_has_a_walk_from_the_city_and_a_walk_back(self):
        # 0 is the city, 1 joins it both ways, 2 is entered only, 3 left only, and 4 is sealed.
        walk = WalkReach()
        walk.parent.extend([-1] * 5)
        walk.steep.extend([0] * 5)
        for u, v in ((0, 1), (1, 0), (0, 2), (3, 0)):
            walk.add_drop(u, 0, v, 0)
        square = [(0, 0), (4, 0), (4, 4), (0, 4)]
        self.mesh.walk = walk
        self.mesh.surfaces = [Surface(n, square, {"plane": (0, 0, 0, 0, 0)}, False, False) for n in range(5)]
        self.mesh.bins = {(0, 0): self.mesh.surfaces[:1]}
        self.mesh.reach([(1, 1, 0)], (0, 0, 10))
        self.assertEqual(self.mesh.streets, {0, 1})
        with self.assertRaisesRegex(ValueError, "anchored"):
            self.mesh.reach([(1, 1, 0)], (90, 0, 10))

    def test_water_is_a_street_marked_apart_from_ground(self):
        for surfaces in self.mesh.bins.values():
            surfaces[1].water = True
        self.mesh.streets = {0, 1}
        self.assertEqual(encode((0, 0), self.mesh.floors(4, 4)), "4=95.96:98.04,w60.46:62.54")

    def test_transport_is_a_way_in_and_out(self):
        # 0 is the city; a lift joins it to 1, and a hop leads on to 2 with no way back.
        walk = WalkReach()
        walk.parent.extend([-1] * 3)
        walk.steep.extend([0] * 3)
        self.mesh.walk, self.mesh.surfaces, self.mesh.bins = walk, [], defaultdict(list)
        for node, (x, z) in enumerate(((0, 0), (0, 60), (100, 60))):
            square = [(x, 0), (x + 4, 0), (x + 4, 4), (x, 4)]
            self.mesh.surfaces.append(Surface(node, square, {"plane": (0, 0, z, 0, 0)}, False, False))
            for key in buckets(x, x + 4, 0, 4):
                self.mesh.bins[key].append(self.mesh.surfaces[-1])
        # The car stops beside the landings, up to a step below them.
        self.mesh.add_transport([[(-5, 1, -1), (-5, 1, 59)]], [((1, 1, 60), 7, (101, 1, 60))])
        self.mesh.reach([(1, 1, 0)], (0, 0, 10))
        self.assertEqual(self.mesh.streets, {0, 1})
        self.assertEqual(self.mesh.stand((-5, 1, 30)), [])

    def test_a_complete_crop_can_hide_the_way_into_a_city(self):
        for bounds in ({"rows": [47, 50], "cols": None}, {"rows": None, "cols": [29, 33]}):
            with self.assertRaisesRegex(ValueError, "uncropped"):
                require_continent(bounds)


if __name__ == "__main__":
    unittest.main()
