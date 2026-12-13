import struct
import tempfile
import unittest
from pathlib import Path

from tools.baker.tiles import SUBTILE_WIDTH, border_links, load_tile, subtile_links


class BakeTileTest(unittest.TestCase):
    def test_adt_border_stays_on_the_same_reachable_surface(self):
        # The Orgrimmar WMO above the terrain at (1372.8, -4266.67) continues across this tile border.
        for axis in ("x", "y"):
            with self.subTest(axis=axis):
                edges = [(0, 1372.0, 1373.6, 35.76, 35.76), (1, 1372.0, 1373.6, 32.51, 32.51)]
                tiles = [(29, 39), (30, 39) if axis == "x" else (29, 40)]
                self.assertEqual(list(border_links({(axis, -4266.67): edges}, tiles.__getitem__)), [])

    def test_adt_border_clips_a_sloped_crossing_to_the_shared_step_interval(self):
        edges = [(0, 0, 20, 5, 5), (1, 10, 20, 0, 10)]
        self.assertEqual(list(border_links({("x", 100): edges}, lambda i: (i, 0))), [(0, 1, ((100, 13), (100, 17)))])

    def test_adt_border_interpolates_on_the_overlapping_part_of_a_long_edge(self):
        edges = [(0, 0, 20, 0, 20), (1, 10, 15, 9, 14)]
        self.assertEqual(list(border_links({("y", 100): edges}, lambda i: (0, i))), [(0, 1, ((10, 100), (15, 100)))])

    def test_border_width_applies_to_the_native_overlap_before_height_clipping(self):
        tiles = [(29, 39), (29, 40)]
        border = {("y", 0): [(0, 0, 1, 2, 2), (1, 0, 1, 0.04, -0.96)]}
        ((_, _, (start, end)),) = border_links(border, tiles.__getitem__)
        self.assertEqual(start, (0, 0))
        self.assertAlmostEqual(end[0], 0.04)
        narrow = {("y", 0): [(0, 0, 0.01, 2, 2), (1, 0, 1, 2, 2)]}
        self.assertEqual(list(border_links(narrow, tiles.__getitem__)), [])
        self.assertEqual(len(list(border_links(narrow, tiles.__getitem__, min_width=0))), 1)

    def test_corner_roundoff_cannot_connect_tiles_on_the_same_side_or_across_a_corner(self):
        border = {("y", 0): [(0, 0, 1, 0, 0), (1, 0.999, 2, 0, 0)]}
        for other in ((29, 39), (30, 39), (30, 40), (29, 41)):
            tiles = [(29, 39), other]
            with self.subTest(other=other):
                self.assertEqual(list(border_links(border, tiles.__getitem__, min_width=0)), [])

    def test_overlapping_subtile_edges_form_a_portal(self):
        x = 2069.333251953125  # The Tirisfal ramp's subtile seam in the raw 71037 tile.
        shared = (x, 273.333251953125, 81.12545776367188)
        a = (12548, (x, 267.1999206542969, 81.62545776367188), shared)
        b = (12778, shared, (x, 266.9332580566406, 81.62545776367188))
        start, end = a[1][:2], shared[:2]
        self.assertEqual(
            list(subtile_links([a, b])),
            [(12778, 12548, end, start), (12548, 12778, start, end)],
        )

    def test_subtile_edges_need_overlap_opposite_sides_and_walkable_height(self):
        for x, a, b in (
            (SUBTILE_WIDTH, (0, 10, 2, 10), (4, 10, 2, 10)),  # Touching without overlap.
            (SUBTILE_WIDTH, (0, 10, 3, 10), (0, 10, 4, 10)),  # Same side.
            (SUBTILE_WIDTH, (0, 10, 3, 10), (4, 14, 0, 10)),  # Too high at the far end.
            (SUBTILE_WIDTH, (0, 10, 3, 10), (4, 11, 0, 11)),  # Stacked floors.
            (SUBTILE_WIDTH, (0, 10, 0.001, 10), (4, 10, 0, 10)),  # Numerical sliver.
            (SUBTILE_WIDTH + 0.1, (0, 10, 3, 10), (4, 10, 0, 10)),  # Off the seam.
        ):
            with self.subTest(x=x, a=a, b=b):
                raw = [(i, (x, y0, z0), (x, y1, z1)) for i, (y0, z0, y1, z1) in enumerate((a, b))]
                self.assertEqual(list(subtile_links(raw)), [])

    def test_reads_detour_polygon_and_rejects_incomplete_tiles(self):
        header = struct.pack("<4s14i10f", b"VAND", 7, 0, 0, 0, 0, 1, 3, *([0] * 7), *([0.0] * 10))
        vertices = struct.pack("<9f", 10, 20, 30, 11, 20, 30, 10, 20, 31)
        polygon = struct.pack("<I6H6HHBB", 0, 0, 1, 2, 0, 0, 0, *([0] * 6), 1, 3, 11)
        payload = header + vertices + polygon
        tile = struct.pack("<4IB3x", 0x4D4D4150, 7, 16, len(payload), 1) + payload
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "0000_30_31.mmtile"
            path.write_bytes(tile)
            verts, polys, drops = load_tile(path)
            self.assertEqual(verts[:3], (10, 20, 30))
            self.assertEqual(polys, [([0, 1, 2], [0, 0, 0], 1, 11, 0)])
            self.assertEqual(drops, [])
            path.write_bytes(tile[:-1])
            with self.assertRaisesRegex(ValueError, "incomplete"):
                load_tile(path)
            path.write_bytes(tile[:8] + struct.pack("<I", 17) + tile[12:])
            with self.assertRaisesRegex(ValueError, "Unsupported"):
                load_tile(path)

    def test_reads_the_one_way_drops_at_the_end_of_the_tile(self):
        # a tile with one off-mesh connection: (west, up, north) endpoints, radius, polygon and link flags
        header = struct.pack("<4s14i10f", b"VAND", 7, 0, 0, 0, 0, 1, 3, 0, 0, 0, 0, 0, 1, 1, *([0.0] * 10))
        vertices = struct.pack("<9f", 10, 20, 30, 11, 20, 30, 10, 20, 31)
        polygon = struct.pack("<I6H6HHBB", 0, 0, 1, 2, 0, 0, 0, *([0] * 6), 1, 3, 11)
        connection = struct.pack("<7fH4B", 10, 20, 30, 11, 8, 30, 0.53, 1, 0, 0, 0, 0) + b"\0\0"  # 36 bytes, padded
        payload = header + vertices + polygon + connection
        tile = struct.pack("<4IB3x", 0x4D4D4150, 7, 16, len(payload), 1) + payload
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "0000_30_31.mmtile"
            path.write_bytes(tile)
            *_, drops = load_tile(path)
            self.assertEqual(len(drops), 1)
            pos, radius, poly, flags = drops[0]
            self.assertEqual(pos, (10.0, 20.0, 30.0, 11.0, 8.0, 30.0))
            self.assertAlmostEqual(radius, 0.53, places=5)
            self.assertEqual((poly, flags), (1, 0))
