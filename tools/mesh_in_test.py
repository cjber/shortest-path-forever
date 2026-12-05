import json
import unittest
from fractions import Fraction
from itertools import pairwise
from pathlib import Path

from tools.baker import mesh_in, surface_gen
from tools.baker.mesh_in import (
    DAMAGING,
    GROUND,
    LETHAL,
    OPEN,
    STEEP,
    WALL,
    fall_class,
    fall_fraction,
)

T = mesh_in.TILE


def grid(n, z):
    """An n by n grid of vertices 10 steps apart with height z(i, j), as counter-clockwise triangles."""
    verts = [(10 * i, 10 * j, z(i, j)) for i in range(n) for j in range(n)]
    tris = []
    for i in range(n - 1):
        for j in range(n - 1):
            a, b, c, d = i * n + j, (i + 1) * n + j, (i + 1) * n + j + 1, i * n + j + 1
            tris += [(a, b, c), (a, c, d)]
    return verts, tris


def boundary(verts, tris):
    """The open edges as sorted point pairs."""
    edges = {(t[e], t[(e + 1) % 3]) for t in tris for e in range(3)}
    return sorted((verts[a], verts[b]) for a, b in edges if (b, a) not in edges)


def open_groups(verts, tris):
    """The open edges of each triangle that has any, as sorted point pairs: what joins and gates are keyed by."""
    edges = {(t[e], t[(e + 1) % 3]) for t in tris for e in range(3)}
    groups = []
    for t in tris:
        group = sorted((verts[t[e]], verts[t[(e + 1) % 3]]) for e in range(3) if (t[(e + 1) % 3], t[e]) not in edges)
        if group:
            groups.append(group)
    return sorted(groups)


def height(verts, tris, x, y):
    """The height of the first triangle over (x, y), exactly."""
    for tri in tris:
        a, b, c = (verts[v] for v in tri)
        if mesh_in.contains((x, y), a, b, c):
            return mesh_in.plane_z((a, b, c), x, y)
    raise AssertionError((x, y))


class MeshHelpers(unittest.TestCase):
    def test_a_fall_end_is_the_nearest_lattice_point_inside_its_triangle(self):
        # a sliver: (5.4, 1.6) rounds to (5, 2), outside it, so the stored end is the nearest lattice point inside
        corners = [(0, 0), (20, 2), (0, 1)]
        got = mesh_in.lattice_point(*corners, (5.4, 1.6))
        inside = [(i, j) for i in range(21) for j in range(3) if mesh_in.contains((i, j), *corners)]
        self.assertEqual(got, min(inside, key=lambda q: ((q[0] - 5.4) ** 2 + (q[1] - 1.6) ** 2, q)))
        self.assertEqual(got, (5, 1))

    def test_a_fall_end_is_stored_at_its_triangles_point_nearest_in_space(self):
        # a face rising 10 yd over 10 steps: an end 10 yd up at its low corner is nearest the face's high edge in
        # space, not the low corner it stands over in the plan
        corners = [(0, 0, 0), (10, 0, 0), (0, 10, 20)]
        self.assertEqual(mesh_in.end_point(corners, 0, 0, 0, 10.0), (0, 10))
        self.assertEqual(mesh_in.end_point(corners, 0, 0, 0, 0.0), (0, 0))

    def test_fall_classes_follow_the_client_damage_curve(self):
        self.assertEqual([fall_class(h) for h in (2.0, 14.56, 14.57, 40.0, 69.0, 69.04, 100.0)], [0, 0, 1, 1, 1, 2, 2])
        self.assertEqual(fall_class(14.57), DAMAGING)
        self.assertEqual(fall_class(69.04), LETHAL)
        self.assertAlmostEqual(fall_fraction(50.0), 0.018 * 50 - 0.2426)

    def test_plane_height_weights_each_corner_by_its_own_side(self):
        # z rises along x only, so the height at (8, 1) is 8 steps (4 yd), wherever the point sits in y
        corners = [(0, 0, 0), (10, 0, 10), (0, 10, 0)]
        self.assertEqual(mesh_in.plane_z(corners, 8, 1), 8)
        mesh = mesh_in.TileMesh(
            (mesh_in.ORIGIN, mesh_in.ORIGIN), (0, 0), 0, corners, [(0, 1, 2)], *([[]] * 4), [], [], [], {}
        )
        self.assertEqual(mesh.height_at(0, 8, 1), 4.0)

    def test_a_gate_floor_counts_the_surfaces_under_it_not_their_edges(self):
        # four short border edges of one surface at z 10 under one long edge at z 20, on side 0 (x = XY_BIAS)
        x = mesh_in.XY_BIAS
        low = [(x, y, 10) for y in (100, 103, 106, 109, 112)]
        verts = [*low, (40, 106, 10), (x, 100, 20), (x, 112, 20), (40, 106, 20)]
        tris = [(i + 1, i, 5) for i in range(4)] + [(7, 6, 8)]
        adj, _twice = mesh_in.adjacency(tris)
        for piece, upper in (([0, 0, 0, 0, 1], 1), ([0, 0, 0, 0, 0], 1), ([0, 1, 0, 2, 3], 3)):
            gates = mesh_in.build_gates(verts, tris, adj, [GROUND] * 5, piece)
            self.assertEqual(max(g.floor for g in gates if g.side == 0), upper)
            self.assertEqual(min(g.floor for g in gates if g.side == 0), 0)

    def test_stacked_border_edges_never_share_a_gate(self):
        # one surface passing over itself three times on side 0, each pass a border edge one step long (shorter than
        # SEAM_OVERLAP) at z 10, 20 and 30: a gate holding two of them lets a walk cross the seam onto another floor
        # (Stranglethorn's y = -1066.67 seam: a 97 yd floor joined to floors at 105 and 109 yd)
        x = mesh_in.XY_BIAS
        verts = [v for z in (10, 20, 30) for v in ((x, 100, z), (x, 101, z), (40, 100, z))]
        tris = [(3 * k + 1, 3 * k, 3 * k + 2) for k in range(3)]
        adj, _twice = mesh_in.adjacency(tris)
        gates = mesh_in.build_gates(verts, tris, adj, [GROUND] * 3, [0, 0, 0])
        self.assertEqual(sorted(len(g.edges) for g in gates if g.side == 0), [1, 1, 1])

    def test_a_slivers_inner_rim_is_no_gate_edge(self):
        # a sliver along side 0 (x = XY_BIAS): its edge on the line faces out, and its rim one step in, also within
        # BORDER_TOLERANCE of the line over the same stretch, faces in. As a gate edge the rim made a second row with
        # the outer edge's (side, floor, lo, hi, z0, z1), which the decoder binds by, so one row bound no edge
        x = mesh_in.XY_BIAS
        verts = [(x, 104, 10), (x, 100, 10), (x + 1, 100, 10)]
        tris = [(0, 1, 2)]
        adj, _twice = mesh_in.adjacency(tris)
        gates = mesh_in.build_gates(verts, tris, adj, [GROUND], [0])
        self.assertEqual([(g.side, g.lo, g.hi, g.edges) for g in gates], [(0, 100, 104, [(0, 0)])])

    def test_gate_peers_follow_the_edges_heights_along_a_seam(self):
        # Three real seams of the Stranglethorn crop (54_32 | 53_32, 54_32 | 54_33, 53_33 | 54_33): runs whose
        # straight z0..z1 line strays yards from their edges where those meet the far side's within a step. Every
        # whole step a stored stretch covers is a step the two gates' edges meet at (STEP_UP), every run of such steps
        # SEAM_OVERLAP long lies in one stretch, and each stretch is stored from both sides.
        fixture = json.loads((Path(__file__).parent / "mesh_in_seams.json").read_text())
        meshes = {}
        for name, tile in fixture.items():
            rc = tuple(map(int, name.split("_")))
            gates = [
                mesh_in.Gate(side, spans[0][0], spans[-1][1], spans[0][2], spans[-1][3], 0, 0, GROUND, [], spans)
                for side, spans in tile["gates"]
            ]
            meshes[rc] = mesh_in.TileMesh(rc, None, tile["z_base"], *[None] * 7, gates, [], {})
        mesh_in.match_gates(meshes)

        def heights(spans, s):
            # the gate's height steps at border step s: each edge over it, and the run's own bridge over a gap
            gaps = [(hi, lo, z1, z0) for (_, hi, _, z1), (lo, _, z0, _) in pairwise(spans) if lo > hi]
            return [z0 + Fraction(s - lo, hi - lo) * (z1 - z0) for lo, hi, z0, z1 in spans + gaps if lo <= s <= hi]

        stored = 0
        for rc, mesh in meshes.items():
            for i, gate in enumerate(mesh.gates):
                other = meshes.get(mesh_in.neighbour(rc, gate.side))
                if other is None:
                    continue
                base = Fraction(mesh.z_base - other.z_base, mesh_in.Z_BASE_STEPS)
                for j, peer in enumerate(other.gates):
                    if peer.side != gate.side ^ 1:
                        continue
                    meet = {
                        s
                        for s in range(max(gate.lo, peer.lo), min(gate.hi, peer.hi) + 1)
                        if any(
                            abs((a - b) / mesh_in.Z_STEPS + base) <= mesh_in.STEP_UP
                            for a in heights(gate.spans, s)
                            for b in heights(peer.spans, s)
                        )
                    }
                    found = [(lo, hi) for k, lo, hi in gate.peers if k == j]
                    for lo, hi in found:
                        stored += 1
                        self.assertTrue(set(range(lo, hi + 1)) <= meet, (rc, i, j, lo, hi))
                        self.assertIn((i, lo, hi), other.gates[j].peers)
                    for s in sorted(meet):
                        if s - 1 not in meet:
                            end = s
                            while end + 1 in meet:
                                end += 1
                            if end - s >= mesh_in.SEAM_OVERLAP:
                                self.assertTrue(any(lo <= s and end <= hi for lo, hi in found), (rc, i, j, s, end))
        self.assertGreater(stored, 0)

    def test_a_directed_edge_two_triangles_hold_links_nothing(self):
        # A and C both hold 0 -> 1 (folded ground) and B holds 1 -> 0: no holder links, by adjacency or by a join;
        # D across A's next edge still links
        verts = [(0, 0, 0), (40, 0, 0), (20, 20, 0), (20, -20, 0), (20, 10, 0), (40, 20, 0)]
        tris = [(0, 1, 2), (1, 0, 3), (0, 1, 4), (1, 5, 2)]
        adj, walls = mesh_in.adjacency(tris)
        self.assertEqual(adj, [[WALL, 3, OPEN], [WALL, OPEN, OPEN], [WALL, OPEN, OPEN], [OPEN, OPEN, 0]])
        self.assertEqual(walls, 3)
        self.assertEqual(surface_gen.find_joins(verts, tris, adj), [])
        self.assertEqual(len(set(mesh_in.pieces_of(tris, adj, []))), 3)

    def test_simplify_removes_coplanar_vertices_only_with_no_bound(self):
        verts, tris = grid(3, lambda i, j: 4 if (i, j) == (1, 1) else 0)
        for bound, removed in ((0, 0), (Fraction(7, 2), 0), (4, 1)):
            out = mesh_in.simplify(
                verts, tris, [GROUND] * 8, [0] * 8, [bound] * 8, set(range(9)), lambda pts, p: GROUND
            )
            self.assertEqual((out[4]["removed"], len(out[1])), (removed, 8 - 2 * removed))
        flat = mesh_in.simplify(
            *grid(3, lambda i, j: 2 * i),
            [GROUND] * 8,
            [0] * 8,
            [0] * 8,
            set(range(9)),
            lambda pts, p: GROUND,
        )
        stats = {"removed": 1, "outline_removed": 0, "paired": 0, "max_error": 0}
        self.assertEqual((flat[4], len(flat[0])), (stats, 8))

    def test_simplify_cuts_an_outline_corner_only_within_its_tolerance(self):
        # a bottom outline a -> v -> b under two strips: v goes when it is within OUTLINE_IN (4.5 steps) below the
        # chord a -> b, and stays when further, when it is frozen, or when it is above the chord by more than
        # OUTLINE_OUT (half a step), since the chord would add that much ground
        a, b, c, d, e = (0, 10, 0), (20, 10, 0), (0, 20, 0), (10, 21, 0), (20, 20, 0)
        tris = [(1, 2, 4), (1, 4, 0), (0, 4, 3), (2, 5, 4)]
        for v, frozen, removed in (
            ((10, 9, 0), set(), 1),
            ((10, 6, 0), set(), 1),
            ((10, 5, 0), set(), 0),
            ((10, 9, 0), {1}, 0),
            ((10, 11, 0), set(), 0),
        ):
            verts = [a, v, b, c, d, e]
            out = mesh_in.simplify(verts, tris, [GROUND] * 4, [0] * 4, [0] * 4, frozen, lambda pts, p: GROUND)
            self.assertEqual((out[4]["removed"], out[4]["outline_removed"]), (removed, removed))
            if removed:
                self.assertIn((a, b), boundary(out[0], out[1]))

    def test_simplify_cuts_an_outline_corner_whatever_the_fill_would_classify_as(self):
        # an outline refill takes its chain's class: classify asks about the whole fill, which may span another
        # class's ground beside a one-class chain
        verts = [(0, 10, 0), (10, 9, 0), (20, 10, 0), (0, 20, 0), (10, 21, 0), (20, 20, 0)]
        tris = [(1, 2, 4), (1, 4, 0), (0, 4, 3), (2, 5, 4)]
        out = mesh_in.simplify(verts, tris, [GROUND] * 4, [0] * 4, [0] * 4, set(), lambda pts, p: STEEP)
        self.assertEqual((out[4]["outline_removed"], set(out[2])), (1, {GROUND}))

    def test_simplify_cuts_an_outline_pinch_on_each_side(self):
        # two sheets touching at v: the upper sheet's bottom outline a -> v -> b bends half a step down to v, the
        # lower sheet's top outline runs straight through it; each side's chain is planned on its own and v goes
        a, v, b, c, d, e = (0, 10, 0), (10, 9, 0), (20, 10, 0), (0, 20, 0), (10, 21, 0), (20, 20, 0)
        verts = [a, v, b, c, d, e, (0, 9, 0), (20, 9, 0), (0, 0, 0), (10, -1, 0), (20, 0, 0)]
        tris = [(1, 2, 4), (1, 4, 0), (0, 4, 3), (2, 5, 4), (6, 9, 1), (9, 7, 1), (6, 8, 9), (9, 10, 7)]
        n = len(tris)
        frozen = set(range(len(verts))) - {1}
        out = mesh_in.simplify(verts, tris, [GROUND] * n, [0] * n, [0] * n, frozen, lambda pts, p: GROUND)
        self.assertNotIn(v, out[0])
        edges = boundary(out[0], out[1])
        self.assertIn((a, b), edges)
        self.assertIn(((20, 9, 0), (0, 9, 0)), edges)

    def test_simplify_removes_join_vertices_with_their_twins(self):
        # a step: strip A at height 0 below y = 10, strip B at height 2 above it, every vertex frozen, and the rows
        # off the seam on another bound, so only seam vertices may go; given the seam's vertices as twins, its middle
        # goes on both sides together and the seam stays one stretch
        verts = [(x, y, 0) for y in (0, 5, 10) for x in (0, 10, 20)]
        verts += [(x, y, 2) for y in (10, 15, 20) for x in (0, 10, 20)]
        tris, bound = [], []
        for base, seam_row in ((0, 1), (9, 0)):
            for r in range(2):
                for c in range(2):
                    bl = base + 3 * r + c
                    tris += [(bl, bl + 1, bl + 4), (bl, bl + 4, bl + 3)]
                    bound += [0 if r == seam_row else 1] * 2
        twins = [(6, 9), (7, 10), (8, 11)]
        n = len(tris)
        outs = [
            mesh_in.simplify(verts, tris, [GROUND] * n, [0] * n, bound, set(range(18)), lambda pts, p: GROUND, given)
            for given in ((), twins)
        ]
        self.assertEqual([(out[4]["removed"], out[4]["paired"]) for out in outs], [(0, 0), (2, 1)])
        edges = boundary(outs[1][0], outs[1][1])
        self.assertIn(((20, 10, 0), (0, 10, 0)), edges)
        self.assertIn(((0, 10, 2), (20, 10, 2)), edges)

    def test_simplify_never_draws_a_diagonal_another_surface_already_has(self):
        # a ramp from the flat grid's vertices (10, 10) and (30, 30) up over its centre: a refill diagonal between
        # those two would pair with the ramp's edge and link the surfaces
        verts, tris = grid(5, lambda i, j: 0)
        verts, tris = [*verts, (15, 25, 20)], [*tris, (6, 18, 25)]
        n = len(tris)
        out = mesh_in.simplify(
            verts, tris, [GROUND] * n, [0] * n, [0] * n, set(range(len(verts))), lambda pts, p: GROUND
        )
        self.assertEqual(out[4]["removed"], 7)
        self.assertEqual(boundary(out[0], out[1]), boundary(verts, tris))

    def test_simplify_never_puts_two_open_edges_in_one_triangle(self):
        # a square fanned from its centre: every fill is two ears, each holding two open edges that were in two
        # triangles, and a join between them would be lost, since joins pair edges of two triangles
        verts = [(0, 0, 0), (20, 0, 0), (20, 20, 0), (0, 20, 0), (10, 10, 0)]
        tris = [(0, 1, 4), (1, 2, 4), (2, 3, 4), (3, 0, 4)]
        out = mesh_in.simplify(verts, tris, [GROUND] * 4, [0] * 4, [0] * 4, set(range(5)), lambda pts, p: GROUND)
        self.assertEqual(out[4]["removed"], 0)
        self.assertEqual(open_groups(out[0], out[1]), open_groups(verts, tris))

    def test_simplify_keeps_a_vertex_whose_fill_would_change_class(self):
        verts, tris = grid(3, lambda i, j: 0)
        out = mesh_in.simplify(verts, tris, [GROUND] * 8, [0] * 8, [0] * 8, set(range(9)), lambda pts, p: STEEP)
        self.assertEqual(out[4]["removed"], 0)

    def test_simplify_stays_within_its_bound_of_the_input_surface(self):
        verts, tris = grid(7, lambda i, j: (i * i + 3 * j + i * j) % 5)
        n = len(tris)
        out_verts, out_tris, _cls, _poly, stats = mesh_in.simplify(
            verts, tris, [GROUND] * n, [0] * n, [2] * n, set(range(len(verts))), lambda pts, p: GROUND
        )
        self.assertGreater(stats["removed"], 0)
        self.assertLessEqual(stats["max_error"], 2)
        self.assertEqual(open_groups(out_verts, out_tris), open_groups(verts, tris))
        worst = 0
        for x in range(61):
            for y in range(60):
                before = height(verts, tris, Fraction(x, 1), Fraction(y, 1) + Fraction(1, 3))
                after = height(out_verts, out_tris, Fraction(x, 1), Fraction(y, 1) + Fraction(1, 3))
                worst = max(worst, abs(before - after))
        self.assertGreater(worst, 0)
        self.assertLessEqual(worst, stats["max_error"])


if __name__ == "__main__":
    unittest.main()
