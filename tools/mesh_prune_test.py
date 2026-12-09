"""Tests for tools/baker/mesh_prune.py on synthetic raw triangle sets (no client data).

python3 -m unittest tools.mesh_prune_test
"""

import math
import sys
import unittest
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent / "baker"))
import mesh_in  # noqa: E402
import mesh_prune  # noqa: E402

from tools.mesh_portals_test import GAP, WMO, portals  # noqa: E402
from tools.surface_falls_test import GROUND, falls, on_triangle  # noqa: E402
from tools.surface_gen_test import EAST, box, grid, quad  # noqa: E402

TOP = [(222.0, 230.0, 8.0, 0.0, 0.0)]  # a shipped point on the block's top
FOOT = [(205.0, 205.0, 0.0, 0.0, 0.0)]  # a shipped point on the ground off the block
EDGE = mesh_in.tile_origin(EAST)[1]  # the tile's +Y border


def lowest(mesh):
    """The lowest corner (yd) of the mesh's triangles."""
    return min(mesh.world(v)[2] for tri in mesh.tris for v in tri)


def tops(mesh):
    """The triangles of the mesh with a corner over 1 yd up."""
    return sum(max(mesh.world(v)[2] for v in tri) > 1.0 for tri in mesh.tris)


def flood(mesh, points, around=None):
    """The tile's reached heights from points and its neighbours' {tile: (exits, heights)}."""
    return mesh_prune.reach(mesh, mesh_prune.Surface(mesh), points, around or {})


def seen_from(mesh, height):
    """{tile: (exits, heights)} of one tile, as its neighbours read it."""
    return {mesh.rc: (mesh_prune.exits(mesh, mesh_prune.Surface(mesh)), height)}


def pruned_by(mesh, points):
    """The tile pruned to its own flood from points, no landing in another tile kept."""
    return mesh_prune.prune(mesh, flood(mesh, points), lambda tile, t: False)


def two_tiles(tris, east):
    """The tile with its falls and its +Y neighbour, which bakes none of its own here."""
    mesh, other, _radius, _stats = falls(tris, east)
    other.falls, other.portals = [], []
    return mesh, other


class PruneTests(unittest.TestCase):
    def test_ground_below_a_cliff_is_reached_by_the_cliffs_falls_alone(self):
        # the ground touches no tile border, so only the block's falls reach it from the point on top
        mesh, _other, _radius, _stats = falls(GROUND + box(212.0, 212.0, 232.0, 248.0, 8.0))
        pruned = pruned_by(mesh, TOP)[0]
        self.assertTrue(pruned.falls)
        self.assertEqual(len(pruned.falls), len(mesh.falls))
        self.assertLess(lowest(pruned), 1.0)
        for fall in pruned.falls:
            self.assertTrue(on_triangle(pruned, fall.start_tri, fall.ledge))
            self.assertTrue(on_triangle(pruned, fall.end_tri, fall.landing))
        mesh.falls = []
        alone = pruned_by(mesh, TOP)[0]
        self.assertGreater(lowest(alone), 7.0)

    def test_a_top_no_walk_climbs_onto_is_dropped(self):
        # nothing reaches the block's top from the point on the ground, though the top falls onto it: the runtime
        # starts a route on the top from the nearest kept floor
        mesh, _other, _radius, _stats = falls(GROUND + box(212.0, 212.0, 232.0, 248.0, 8.0))
        self.assertTrue(tops(mesh))
        pruned = pruned_by(mesh, FOOT)[0]
        self.assertEqual(tops(pruned), 0)
        self.assertEqual(pruned.falls, [])

    def test_ground_with_no_point_and_no_way_in_is_dropped(self):
        # the tile border no longer seeds: ground no point is on and no neighbour enters goes
        mesh, _other, _radius, _stats = falls(GROUND)
        self.assertEqual(len(pruned_by(mesh, [])[0].tris), 0)
        self.assertEqual(len(pruned_by(mesh, FOOT)[0].tris), len(mesh.tris))

    def test_a_neighbours_fall_enters_its_landing_once_its_ledge_is_reached(self):
        # a block on no ground stands just short of the +Y border: its top falls onto the next tile's ground, which
        # nothing else enters, so that ground is reached once the top is, and the falls are kept onto it
        mesh, other = two_tiles(box(212.0, EDGE - 20.0, 232.0, EDGE - 0.2, 8.0), grid(200.0, EDGE, 260.0, EDGE + 40.0))
        across = [f for f in mesh.falls if f.end_tile == EAST]
        self.assertTrue(across)
        top = [(222.0, EDGE - 10.0, 8.0, 0.0, 0.0)]
        height = flood(mesh, top)
        mine = mesh_prune.exits(other, mesh_prune.Surface(other))
        self.assertEqual(
            {u for u, _h in mesh_prune.entries(other, mine, seen_from(mesh, height))}, {f.end_tri for f in across}
        )
        reached = flood(other, [], seen_from(mesh, height))
        self.assertTrue(np.all(reached > -np.inf))
        self.assertTrue(np.all(flood(other, [], seen_from(mesh, flood(mesh, []))) == -np.inf))
        kept = mesh_prune.prune(mesh, height, lambda tile, t: tile == EAST and reached[t] > -np.inf)[0]
        self.assertEqual(sum(f.end_tile == EAST for f in kept.falls), len(across))
        self.assertEqual(sum(f.end_tile == EAST for f in pruned_by(mesh, top)[0].falls), 0)

    def test_ground_across_a_border_is_entered_within_a_step(self):
        # ground on both sides of the +Y border: entered across it level or a step up, not 3 yd up
        for z, entered in ((0.0, True), (1.5, True), (3.0, False)):
            mesh, other = two_tiles(grid(200.0, EDGE - 40.0, 260.0, EDGE), grid(200.0, EDGE, 260.0, EDGE + 40, z=z))
            reached = flood(other, [], seen_from(mesh, flood(mesh, [(205.0, EDGE - 20.0, 0.0, 0.0, 0.0)])))
            self.assertEqual(bool(np.all(reached > -np.inf)), entered, z)
            self.assertEqual(bool(np.any(reached > -np.inf)), entered, z)

    def test_ground_reached_only_by_a_portal_is_kept_and_its_portals_renumbered(self):
        # ground one lattice step below a floor and an island no walk reaches, numbered before them: with the steps
        # gone the portals alone carry the walk from the floor onto the ground, and the island's triangles are cut
        floor = grid(220.0 + GAP, 212.0, 240.0, 248.0, z=1.5, source=WMO)
        island = grid(200.0, 190.0, 240.0, 206.0, z=5.0)
        mesh, _radius, _stats = portals(grid(200.0, 212.0, 220.0, 248.0) + floor + island)
        mesh.falls = []
        seed = [(230.0, 230.0, 1.5, 0.0, 0.0)]
        pruned = pruned_by(mesh, seed)[0]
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
        self.assertGreater(lowest(pruned_by(mesh, seed)[0]), 1.0)

    def test_a_floor_within_a_step_of_reached_ground_but_unlinked_is_a_near_miss(self):
        # ground and a floor beside it one lattice step apart: with its steps and portals gone the floor is dropped,
        # which near_misses reports while the floor lies within a step of the ground, and not 5 yd up
        for z, missed in ((1.5, True), (5.0, False)):
            floor = grid(220.0 + GAP, 200.0, 260.0, 260.0, z=z, source=WMO)
            mesh, _radius, _stats = portals(grid(200.0, 200.0, 220.0, 260.0) + floor)
            mesh.falls, mesh.portals = [], []
            S = mesh_prune.Surface(mesh)
            height = flood(mesh, FOOT)
            self.assertTrue(np.any(height == -np.inf))
            near = mesh_prune.near_misses(S, height)
            self.assertEqual(bool(near), missed, z)
            if missed:
                self.assertTrue(math.isclose(near[0][0], 40.0 * 60.0, rel_tol=0.05), near)
                self.assertEqual(mesh_prune.near_misses(S, height, least=near[0][0] + 1.0), [])

    def test_a_floor_buried_within_a_step_of_reached_ground_is_no_near_miss(self):
        # the near-miss mesh above with its floor moved in plan to lie wholly over the reached ground, 1.5 yd up: no
        # body fits between the two, so no move is missing, though every corner is within a step of reached floor
        floor = grid(240.0 + GAP, 200.0, 260.0, 260.0, z=1.5, source=WMO)
        mesh, _radius, _stats = portals(grid(200.0, 200.0, 240.0, 260.0) + floor)
        mesh.falls, mesh.portals = [], []
        height = flood(mesh, FOOT)
        self.assertTrue(np.any(height == -np.inf))
        self.assertEqual(len(mesh_prune.near_misses(mesh_prune.Surface(mesh), height)), 1)
        mesh.verts = [(x - 30 * mesh_in.XY_STEPS, y, z) if z > 0 else (x, y, z) for x, y, z in mesh.verts]
        self.assertEqual(mesh_prune.near_misses(mesh_prune.Surface(mesh), height), [])

    def test_a_floor_a_wall_bars_from_the_edge_is_no_near_miss(self):
        # a floor 5 yd up with a ledge half a yard down past its east edge, and over the whole edge a lintel just over
        # a step above the floor: the body cannot leave the edge toward the ledge anywhere, so the ledge is dropped
        # with no link missing, though it lies within the radius and a step of the reached floor
        floor = quad((212.0, 212.0, 5.0), (228.0, 212.0, 5.0), (228.0, 248.0, 5.0), (212.0, 248.0, 5.0), source=WMO)
        ledge = box(228.2, 212.0, 250.0, 248.0, 4.5)
        lintel = box(228.45, 212.0, 250.0, 248.0, 9.0, bottom=7.01)
        mesh, _other, _radius, stats = falls(GROUND + floor + ledge + lintel)
        self.assertGreater(stats["walled"], 0)
        self.assertTrue(mesh.walled)
        height = flood(mesh, [(220.0, 230.0, 5.0, 0.0, 0.0)])
        S = mesh_prune.Surface(mesh)
        self.assertEqual(mesh_prune.near_misses(S, height), [])
        mesh.walled = {}
        self.assertEqual(len(mesh_prune.near_misses(S, height)), 1)

    def test_raw_riser_rounded_down_to_a_step_is_no_near_miss(self):
        low = quad((200, 202, 3), (230, 202, 3), (230, 224, 3), (200, 224, 3))
        high = quad((230.35, 202, 5.23), (260, 202, 5.23), (260, 224, 5.23), (230.35, 224, 5.23))
        mesh, _other, _radius, _stats = falls(low + high)
        self.assertTrue(mesh.risers)
        self.assertEqual({f.kind for f in mesh.falls}, {mesh_in.FALL})
        height = flood(mesh, [(210, 211, 3, 0, 0)])
        self.assertTrue(np.any(height == -np.inf))
        surface = mesh_prune.Surface(mesh)
        self.assertEqual(mesh_prune.near_misses(surface, height), [])
        mesh.risers.clear()
        self.assertEqual(len(mesh_prune.near_misses(surface, height)), 1)

    def test_raw_riser_proved_where_the_body_meets_a_sloped_floor_is_no_near_miss(self):
        # map 0 140_118: the high floor is 2.23 yd up at the edge and slopes down away from it to within a step of the
        # low one, so only the part of it within reach of the edge proves that no step climbs it
        low = quad((200, 202, 3), (230, 202, 3), (230, 224, 3), (200, 224, 3))
        high = quad((230.35, 202, 5.23), (260, 202, 4.6), (260, 224, 4.6), (230.35, 224, 5.23))
        mesh, _other, _radius, _stats = falls(low + high)
        self.assertTrue(mesh.risers)
        self.assertEqual({f.kind for f in mesh.falls}, {mesh_in.FALL})
        height = flood(mesh, [(210, 211, 3, 0, 0)])
        self.assertTrue(np.any(height == -np.inf))
        surface = mesh_prune.Surface(mesh)
        self.assertEqual(mesh_prune.near_misses(surface, height), [])
        mesh.risers.clear()
        self.assertEqual(len(mesh_prune.near_misses(surface, height)), 1)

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
        pruned, keep, twin = pruned_by(mesh, FOOT)
        self.assertEqual(twin, {n: 0})
        self.assertEqual(len(pruned.tris), n)
        self.assertEqual(pruned.stats["walls"], 0)
        self.assertEqual(set(pruned.cls), {mesh_in.GROUND})


if __name__ == "__main__":
    unittest.main()
