"""Tests for tools/baker/mesh_gen.py on small synthetic meshes (no client data)."""

import sys
import unittest
import zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parent / "baker"))
import mesh_gen as m  # noqa: E402
import pack_mesh  # noqa: E402


def grid(n=6, step=800, height=lambda x, y: 0, border_gap=None):
    """An n x n vertex grid of two triangles per cell, lattice units, tile (0, 0) at its origin."""
    verts = [(x * step, y * step, height(x, y)) for y in range(n) for x in range(n)]
    tris = []
    for y in range(n - 1):
        for x in range(n - 1):
            a, b, c, d = y * n + x, y * n + x + 1, (y + 1) * n + x, (y + 1) * n + x + 1
            tris += [(a, b, d), (a, d, c)]
    return m.Tile((0, 0), verts, tris, [m.CLASS_GROUND] * len(tris), [], [], 0)


class MeshTests(unittest.TestCase):
    def test_flat_interior_collapses_and_boundary_stays(self):
        tile = grid()
        out = m.decimate(tile, 0.0)
        self.assertLess(len(out.polys), len(tile.polys))
        boundary = {v for v in tile.verts if v[0] in (0, 4000) or v[1] in (0, 4000)}
        self.assertTrue(boundary <= set(out.verts))
        self.assertEqual(m.height_error(out, tile)[0], 0.0)

    def test_bump_survives_a_tight_bound_and_flattens_under_a_loose_one(self):
        tile = grid(height=lambda x, y: 8 if (x, y) == (2, 2) else 0)  # 4 yd at QZ 0.5
        self.assertIn((1600, 1600, 8), m.decimate(tile, 0.1).verts)
        loose = m.decimate(tile, 5.0)
        self.assertNotIn((1600, 1600, 8), loose.verts)
        self.assertLessEqual(m.height_error(loose, tile, 2000)[0], 5.0 + 1e-6)

    def test_classes_are_never_mixed_by_a_collapse(self):
        tile = grid()
        tile.cls = [m.CLASS_STEEP if i % 2 else m.CLASS_GROUND for i in range(len(tile.polys))]
        out = m.decimate(tile, 1.0)
        self.assertEqual(len(out.polys), len(tile.polys))

    def test_merge_gives_convex_planar_polygons(self):
        merged = m.merge_coplanar(grid(), 0.0)
        self.assertLess(len(merged.polys), 50)
        self.assertTrue(all(3 <= len(r) <= m.MAX_POLY for r in merged.polys))
        self.assertEqual(m.height_error(merged, grid(), 2000)[0], 0.0)

    def test_coding_round_trips(self):
        tile = m.merge_coplanar(m.decimate(grid(height=lambda x, y: x + y), 0.0), 0.0)
        order, listed, body = m.coded_mesh(tile)
        verts, rings, cls, _ = m.decode_mesh(body)
        self.assertEqual(verts, [tile.verts[v] for v in listed])
        first = {v: i for i, v in enumerate(listed)}
        canon = lambda r: min(tuple(r[i:] + r[:i]) for i in range(len(r)))  # noqa: E731
        self.assertEqual(
            [canon(list(r)) for r in rings], [canon([first[v] for v in tile.polys[p]]) for p in order]
        )
        self.assertEqual(cls, [tile.cls[p] for p in order])

    def test_gates_group_border_edges_by_width_and_floor(self):
        tile = grid()
        gates = m.build_gates(tile)
        sides = {g[0] for g in gates}
        self.assertEqual(sides, {0, 1, 2, 3})
        self.assertTrue(all((g[2] - g[1]) * m.QXY <= m.GATE_WIDTH + 1e-6 for g in gates))
        self.assertEqual(len({g[4] for g in gates}), 1)

    def test_gate_costs_stay_near_the_straight_distance_on_open_ground(self):
        tile = grid()
        gates = m.build_gates(tile)
        rows = m.gate_rows(tile)
        i = next(k for k, g in enumerate(gates) if g[0] == 0)
        j = next(k for k, g in enumerate(gates) if g[0] == 1)
        a, b = m.gate_point(tile, gates[i])[0], m.gate_point(tile, gates[j])[0]
        straight = ((a[0] - b[0]) ** 2 + (a[1] - b[1]) ** 2) ** 0.5
        self.assertGreaterEqual(rows[(i, j)], straight - 0.5)
        self.assertLessEqual(rows[(i, j)], straight * 1.1)

    def test_tile_blob_inflates(self):
        tile = grid()
        m.build_gates(tile)
        blob = m.encode_tile(tile, {})
        self.assertEqual(blob[:4], m.MAGIC)
        self.assertTrue(zlib.decompress(blob[12:]))

    def test_pack_chunks_whole_tiles(self):
        files = pack_mesh.pack({(0, 52, 31): b"abc", (0, 52, 32): b"def"})
        self.assertIn("Mesh0.lua", files)
        self.assertIn("Mesh0_1.lua", files)
        self.assertIn("[5231]", files["Mesh0_1.lua"])


if __name__ == "__main__":
    unittest.main()
