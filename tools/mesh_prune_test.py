"""Tests for tools/baker/mesh_prune.py on synthetic raw triangle sets (no client data).

python3 -m unittest tools.mesh_prune_test
"""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "baker"))
import mesh_in  # noqa: E402
import mesh_prune  # noqa: E402

from tools.mesh_portals_test import GAP, WMO, portals  # noqa: E402
from tools.surface_falls_test import GROUND, falls, on_triangle  # noqa: E402
from tools.surface_gen_test import box, grid  # noqa: E402

TOP = [(222.0, 230.0, 8.0, 0.0, 0.0)]  # a shipped point on the block's top
FOOT = [(205.0, 205.0, 0.0, 0.0, 0.0)]  # a shipped point on the ground off the block


def lowest(mesh):
    """The lowest corner (yd) of the mesh's triangles."""
    return min(mesh.world(v)[2] for tri in mesh.tris for v in tri)


def tops(mesh):
    """The triangles of the mesh with a corner over 1 yd up."""
    return sum(max(mesh.world(v)[2] for v in tri) > 1.0 for tri in mesh.tris)


class PruneTests(unittest.TestCase):
    def test_ground_below_a_cliff_is_reached_by_the_cliffs_falls_alone(self):
        # the ground touches no tile border, so only the block's falls reach it from the point on top
        mesh, _other, _radius, _stats = falls(GROUND + box(212.0, 212.0, 232.0, 248.0, 8.0))
        pruned = mesh_prune.prune(mesh, TOP, [])[0]
        self.assertTrue(pruned.falls)
        self.assertEqual(len(pruned.falls), len(mesh.falls))
        self.assertLess(lowest(pruned), 1.0)
        for fall in pruned.falls:
            self.assertTrue(on_triangle(pruned, fall.start_tri, fall.ledge))
            self.assertTrue(on_triangle(pruned, fall.end_tri, fall.landing))
        mesh.falls = []
        alone = mesh_prune.prune(mesh, TOP, [])[0]
        self.assertGreater(lowest(alone), 7.0)

    def test_a_top_no_walk_climbs_onto_is_kept_while_its_falls_leave_it(self):
        # X's raised starts: nothing reaches the block's top from the point on the ground, but the top falls onto it
        mesh, _other, _radius, _stats = falls(GROUND + box(212.0, 212.0, 232.0, 248.0, 8.0))
        pruned = mesh_prune.prune(mesh, FOOT, [])[0]
        self.assertTrue(tops(mesh))
        self.assertEqual(tops(pruned), tops(mesh))
        self.assertEqual(pruned.stats["leaving"], tops(mesh))
        self.assertEqual(len(pruned.falls), len(mesh.falls))
        mesh.falls = []
        self.assertEqual(tops(mesh_prune.prune(mesh, FOOT, [])[0]), 0)

    def test_a_neighbours_fall_seeds_its_landing(self):
        # nothing seeds the ground but a fall from the next tile landing on it
        mesh, _other, _radius, _stats = falls(GROUND)
        landing = mesh.tris[0][0]
        pruned = mesh_prune.prune(mesh, [], [(0, mesh.verts[landing][:2])])[0]
        self.assertEqual(len(pruned.tris), len(mesh.tris))
        self.assertEqual(len(mesh_prune.prune(mesh, [], [])[0].tris), 0)

    def test_ground_reached_only_by_a_portal_is_kept_and_its_portals_renumbered(self):
        # ground one lattice step below a floor and an island no walk reaches, numbered before them: with the steps
        # gone the portals alone carry the walk from the floor onto the ground, and the island's triangles are cut
        floor = grid(220.0 + GAP, 212.0, 240.0, 248.0, z=1.5, source=WMO)
        island = grid(200.0, 190.0, 240.0, 206.0, z=5.0)
        mesh, _radius, _stats = portals(grid(200.0, 212.0, 220.0, 248.0) + floor + island)
        mesh.falls = []
        seed = [(230.0, 230.0, 1.5, 0.0, 0.0)]
        pruned = mesh_prune.prune(mesh, seed, [])[0]
        self.assertLess(lowest(pruned), 1.0)
        self.assertLess(len(pruned.tris), len(mesh.tris))
        self.assertEqual(pruned.stats["portals"], len(mesh.portals))
        self.assertNotEqual(pruned.portals, mesh.portals)

        def world(m, g):
            return [m.world(m.tris[t][k % 3]) for t, e in (g.ledge, g.landing) for k in (e, e + 1)], g.both

        self.assertEqual([world(pruned, g) for g in pruned.portals], [world(mesh, g) for g in mesh.portals])
        joined = {k for j in pruned.joins for k in (j.a, j.b)}
        for g in pruned.portals:  # the encoder stores portals only between open edges of the pruned mesh
            for t, e in (g.ledge, g.landing):
                self.assertTrue(pruned.adj[t][e] < 0 and (t, e) not in joined)
        mesh.portals = []
        self.assertGreater(lowest(mesh_prune.prune(mesh, seed, [])[0]), 1.0)

    def test_two_triangles_on_one_place_keep_the_ground_and_link_it(self):
        # map 0 56_27: shallow water and the ground under it welded onto one vertex set, every edge of both a folded
        # wall, a sealed island with a gate of its own on each shared border
        mesh, _other, _radius, _stats = falls(GROUND)
        mesh.falls = []
        n = len(mesh.tris)
        mesh.tris.append(tuple(mesh.tris[0][k % 3] for k in (1, 2, 3)))  # the same place, another first corner
        mesh.cls.append(mesh_in.WATER)
        mesh.poly.append(mesh.poly[0])
        mesh.adj, walls = mesh_in.adjacency(mesh.tris)
        self.assertGreater(walls, 0)
        pruned, keep, twin = mesh_prune.prune(mesh, FOOT, [])
        self.assertEqual(twin, {n: 0})
        self.assertEqual(len(pruned.tris), n)
        self.assertEqual(pruned.stats["walls"], 0)
        self.assertEqual(set(pruned.cls), {mesh_in.GROUND})


if __name__ == "__main__":
    unittest.main()
