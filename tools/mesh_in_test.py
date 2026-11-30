import os
import struct
import tempfile
import unittest
from collections import defaultdict
from fractions import Fraction
from pathlib import Path
from unittest.mock import patch

from tools.baker import mesh_in
from tools.baker.mesh_in import (
    DAMAGING,
    FALL,
    GROUND,
    JUMP,
    LETHAL,
    OPEN,
    SAFE,
    STEEP,
    WALL,
    WATER,
    fall_class,
    fall_fraction,
    match_gates,
    read_detail,
    read_mesh,
)

gen_nav = mesh_in.gen_nav  # the module mesh_in reads tiles through, which patching and configure() must reach
T = mesh_in.TILE
ROOT = Path(os.environ.get("NAV_MM", ""))
CROP = (54, 33)


def quad(x0, y0, x1, y1, z, area=11, flags=1, extra=()):
    """A polygon given in the world's (X, Y, Z); extra are detail vertices, which the two triangles then ignore."""
    return {"pts": [(x0, y0, z), (x1, y0, z), (x1, y1, z), (x0, y1, z)], "area": area, "flags": flags, "extra": extra}


def tile_bytes(polys, connections=(), z_base=0.0):
    """A packed Detour tile at row 31, column 31 (origin 0, 0): every polygon's detail is a fan around its first corner
    plus any extra vertices, or the polygon's own tris, indexed into its corners then its extras."""
    verts, vindex, detail_meshes, detail_verts, detail_tris, raw_polys = [], {}, [], [], [], []

    def detour(p):  # (north, west, up) to Detour's (west, up, north)
        return (p[1], p[2], p[0])

    for poly in polys:
        ids = []
        for p in poly["pts"]:
            if p not in vindex:
                vindex[p] = len(verts)
                verts.append(detour(p))
            ids.append(vindex[p])
        n = len(ids)
        first_vertex, first_tri = len(detail_verts), len(detail_tris) // 4
        detail_verts.extend(detour(p) for p in poly["extra"])
        ring = n + len(poly["extra"])
        tris = poly.get("tris") or [(0, i, i + 1) for i in range(1, ring - 1)]
        for tri in tris:
            detail_tris.extend((*tri, 0))
        detail_meshes.append((first_vertex, first_tri, len(poly["extra"]), len(tris)))
        raw_polys.append((ids, poly["flags"], poly["area"]))
    count = len(polys)
    out = struct.pack(
        "<4s14i10f",
        b"VAND",
        7,
        0,
        0,
        0,
        0,
        count,
        len(verts),
        0,
        count,
        len(detail_verts),
        len(detail_tris) // 4,
        0,
        len(connections),
        count,
        1.5,
        0.5333,
        2.0,
        0.0,
        z_base,
        0.0,
        T,
        z_base + 100,
        T,
        3.75,
    )
    out += b"".join(struct.pack("<3f", *v) for v in verts)
    for ids, flags, area in raw_polys:
        pad = ids + [0] * (6 - len(ids))
        out += struct.pack("<I6H6HHBB", 0, *pad, *([0] * 6), flags, len(ids), area)
    out += b"".join(struct.pack("<IIBB", *m) + b"\0\0" for m in detail_meshes)
    out += b"".join(struct.pack("<3f", *v) for v in detail_verts)
    out += bytes(detail_tris)
    for start, end, flags in connections:
        a, b = detour(start), detour(end)
        out += struct.pack("<7fH4B", *a, *b, 0.53, 0, flags, 0, 0, 0) + b"\0\0"
    return struct.pack("<4IB3x", 0x4D4D4150, 7, 16, len(out), 1) + out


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


class SyntheticTile(unittest.TestCase):
    def mesh(self, polys, connections=()):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "0000_31_31.mmtile"
            path.write_bytes(tile_bytes(polys, connections))
            with patch.object(gen_nav, "TILES", {(31, 31): str(path)}):
                return read_mesh((31, 31))

    def test_welds_neighbouring_polygons_into_one_counter_clockwise_mesh(self):
        mesh = self.mesh([quad(3, 3, 6, 6, 5.0), quad(6, 3, 9, 6, 5.0)])
        self.assertEqual((len(mesh.verts), len(mesh.tris)), (6, 4))
        for tri in mesh.tris:
            a, b, c = (mesh.verts[v] for v in tri)
            self.assertGreater(mesh_in.cross(a, b, c), 0)
        self.assertEqual(len(set(mesh.piece)), 1)
        self.assertEqual(mesh.joins, [])
        self.assertEqual(mesh.stats["xy_error"], 0.0)
        x, y, z = mesh.world(mesh.tris[0][0])
        self.assertEqual((x, y, z), (3.0, 3.0, 5.0))

    def test_a_split_edge_across_polygons_is_joined(self):
        # the second polygon has an extra corner on its shared edge, so the edges overlap without sharing vertices
        split = quad(6, 3, 9, 6, 5.0, extra=[(6, 4.5, 5.0)])
        split["pts"] = [(6, 6, 5.0), (6, 3, 5.0), (9, 3, 5.0), (9, 6, 5.0)]
        split["tris"] = [(0, 4, 3), (4, 1, 2), (4, 2, 3)]
        mesh = self.mesh([quad(3, 3, 6, 6, 5.0), split])
        self.assertTrue(mesh.joins)
        self.assertEqual(len(set(mesh.piece)), 1)

    def test_classes_and_unwalkable_ground(self):
        mesh = self.mesh(
            [
                quad(3, 3, 6, 6, 5.0),
                quad(12, 3, 15, 6, 5.0, area=10),
                quad(18, 3, 21, 6, 5.0, area=9),
                quad(24, 3, 27, 6, 5.0, flags=0x40),  # ground under liquid is a bed nobody stands on
            ]
        )
        self.assertEqual(sorted(set(mesh.cls)), [GROUND, STEEP, WATER])
        self.assertEqual(len(mesh.tris), 6)
        self.assertEqual(len(set(mesh.piece)), 3)

    def test_border_gates_rank_stacked_floors_and_the_height_pair_follows(self):
        low, high = quad(0, 3, 3, 6, 5.0), quad(0, 3, 3, 6, 9.0)
        mesh = self.mesh([low, high])
        gates = [g for g in mesh.gates if g.side == 0]
        self.assertEqual(sorted(g.floor for g in gates), [0, 1])
        self.assertEqual([g.z0 for g in sorted(gates, key=lambda g: g.floor)], [10, 18])
        self.assertTrue(all(g.hi - g.lo == 45 for g in gates))
        self.assertEqual(sorted(set(mesh.layer)), [0, 1])
        under = mesh.tris.index(next(t for t in mesh.tris if mesh.verts[t[0]][2] == 10))
        self.assertEqual(mesh.above[under], 18)

    def test_connections_become_classed_costed_falls(self):
        floor = quad(3, 3, 6, 6, 5.0)
        landing = quad(3, 3, 6, 6, -15.0)
        mesh = self.mesh(
            [floor, landing],
            [((4.0, 4.0, 5.0), (4.0, 4.4, -15.0), 0), ((5.0, 4.0, 5.0), (5.0, 4.0, 4.5), 1)],
        )
        fall, jump = sorted(mesh.falls, key=lambda f: f.height, reverse=True)
        self.assertEqual((fall.kind, fall.cls, fall.height), (FALL, DAMAGING, 20.0))
        self.assertEqual((jump.kind, jump.cls), (JUMP, SAFE))
        self.assertGreaterEqual(fall.start_tri, 0)
        self.assertAlmostEqual(fall.cost, gen_nav.drop_cost(0.4, 20.0), places=3)
        self.assertEqual(fall.ledge, tuple(round(c) for c in mesh.local(4.0, 4.0)))
        mesh_in.resolve_landings({mesh.rc: mesh})
        self.assertEqual((fall.end_tile, fall.landing), (mesh.rc, tuple(round(c) for c in mesh.local(4.0, 4.4))))

    def test_a_fall_end_is_the_nearest_lattice_point_inside_its_triangle(self):
        # a sliver: (5.4, 1.6) rounds to (5, 2), outside it, so the stored end is the nearest lattice point inside
        verts = [(0, 0, 0), (20, 2, 0), (0, 1, 0)]
        mesh = mesh_in.TileMesh((31, 31), (0, 0), 0, verts, [(0, 1, 2)], *([[]] * 6), [], [], [], {})
        got = mesh_in.lattice_point(mesh, 0, (5.4, 1.6))
        inside = [(i, j) for i in range(21) for j in range(3) if mesh_in.contains((i, j), *(v[:2] for v in verts))]
        self.assertEqual(got, min(inside, key=lambda q: ((q[0] - 5.4) ** 2 + (q[1] - 1.6) ** 2, q)))
        self.assertEqual(got, (5, 1))

    def test_a_fall_end_attaches_to_the_nearest_triangle_in_space(self):
        # A is nearer in the plane (0.1 yd) but 1.5 yd below the end; B is 0.3 yd away at its height
        verts = [(60, 100, -3), (99, 80, -3), (99, 120, -3), (105, 80, 0), (140, 100, 0), (105, 120, 0)]
        mesh = mesh_in.TileMesh((31, 31), (0, 0), 0, verts, [(0, 1, 2), (3, 4, 5)], *([[]] * 6), [], [], [], {})
        t, d, at = mesh_in.snap(mesh, mesh_in.Index(verts, mesh.tris), 100.5, 100.0, 0.0, 0.5)
        self.assertEqual((t, d, at), (1, Fraction(9, 2) ** 2, (105, 100)))

    def test_a_fall_end_on_a_shared_edge_attaches_to_the_smaller_triangle(self):
        # triangle 1 alone reaches the first index cell searched, so the search meets it first
        verts = [(200, 100, 0), (300, 150, 0), (200, 200, 0), (100, 150, 0)]
        mesh = mesh_in.TileMesh((31, 31), (0, 0), 0, verts, [(0, 1, 2), (0, 2, 3)], *([[]] * 6), [], [], [], {})
        t, d, _at = mesh_in.snap(mesh, mesh_in.Index(verts, mesh.tris), 200.0, 150.0, 0.0, 0.5)
        self.assertEqual((t, d), (0, 0))

    def test_fall_classes_follow_the_client_damage_curve(self):
        self.assertEqual([fall_class(h) for h in (2.0, 14.56, 14.57, 40.0, 69.0, 69.04, 100.0)], [0, 0, 1, 1, 1, 2, 2])
        self.assertEqual(fall_class(14.57), DAMAGING)
        self.assertEqual(fall_class(69.04), LETHAL)
        self.assertAlmostEqual(fall_fraction(50.0), 0.018 * 50 - 0.2426)

    def test_plane_height_weights_each_corner_by_its_own_side(self):
        # z rises along x only, so the height at (8, 1) is 8 steps (4 yd), wherever the point sits in y
        corners = [(0, 0, 0), (10, 0, 10), (0, 10, 0)]
        self.assertEqual(mesh_in.plane_z(corners, 8, 1), 8)
        mesh = mesh_in.TileMesh((31, 31), (0, 0), 0, corners, [(0, 1, 2)], *([[]] * 6), [], [], [], {})
        self.assertEqual(mesh.height_at(0, 8, 1), 4.0)

    def test_overlap_is_the_same_whichever_edge_comes_first(self):
        # tile 54_34: a short edge's lattice direction drifts off its long partner's far end
        short, long = ((4504, 7465, 247), (4503, 7503, 248)), ((4480, 8016, 250), (4514, 7241, 250))
        ends = mesh_in.overlap(*long, *short)
        self.assertIsNotNone(ends)
        self.assertEqual(mesh_in.overlap(*short, *long), ends)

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

    def test_a_directed_edge_two_triangles_hold_links_nothing(self):
        # A and C both hold 0 -> 1 (folded ground) and B holds 1 -> 0: no holder links, by adjacency or by a join;
        # D across A's next edge still links
        verts = [(0, 0, 0), (40, 0, 0), (20, 20, 0), (20, -20, 0), (20, 10, 0), (40, 20, 0)]
        tris = [(0, 1, 2), (1, 0, 3), (0, 1, 4), (1, 5, 2)]
        adj, walls = mesh_in.adjacency(tris)
        self.assertEqual(adj, [[WALL, 3, OPEN], [WALL, OPEN, OPEN], [WALL, OPEN, OPEN], [OPEN, OPEN, 0]])
        self.assertEqual(walls, 3)
        self.assertEqual(mesh_in.find_joins(verts, tris, adj), [])
        self.assertEqual(len(set(mesh_in.pieces_of(tris, adj, []))), 3)

    def test_simplify_removes_coplanar_vertices_only_with_no_bound(self):
        verts, tris = grid(3, lambda i, j: 4 if (i, j) == (1, 1) else 0)
        for bound, removed in ((0, 0), (Fraction(7, 2), 0), (4, 1)):
            out = mesh_in.simplify(verts, tris, [GROUND] * 8, [0] * 8, [bound] * 8, lambda pts, p: GROUND)
            self.assertEqual((out[4]["removed"], len(out[1])), (removed, 8 - 2 * removed))
        flat = mesh_in.simplify(*grid(3, lambda i, j: 2 * i), [GROUND] * 8, [0] * 8, [0] * 8, lambda pts, p: GROUND)
        self.assertEqual((flat[4], len(flat[0])), ({"removed": 1, "max_error": 0}, 8))

    def test_simplify_never_draws_a_diagonal_another_surface_already_has(self):
        # a ramp from the flat grid's vertices (10, 10) and (30, 30) up over its centre: a refill diagonal between
        # those two would pair with the ramp's edge and link the surfaces
        verts, tris = grid(5, lambda i, j: 0)
        verts, tris = [*verts, (15, 25, 20)], [*tris, (6, 18, 25)]
        n = len(tris)
        out = mesh_in.simplify(verts, tris, [GROUND] * n, [0] * n, [0] * n, lambda pts, p: GROUND)
        self.assertEqual(out[4]["removed"], 7)
        self.assertEqual(boundary(out[0], out[1]), boundary(verts, tris))

    def test_simplify_never_puts_two_open_edges_in_one_triangle(self):
        # a square fanned from its centre: every fill is two ears, each holding two open edges that were in two
        # triangles, and a join between them would be lost, since joins pair edges of two triangles
        verts = [(0, 0, 0), (20, 0, 0), (20, 20, 0), (0, 20, 0), (10, 10, 0)]
        tris = [(0, 1, 4), (1, 2, 4), (2, 3, 4), (3, 0, 4)]
        out = mesh_in.simplify(verts, tris, [GROUND] * 4, [0] * 4, [0] * 4, lambda pts, p: GROUND)
        self.assertEqual(out[4]["removed"], 0)
        self.assertEqual(open_groups(out[0], out[1]), open_groups(verts, tris))

    def test_simplify_keeps_a_vertex_whose_fill_would_change_class(self):
        verts, tris = grid(3, lambda i, j: 0)
        out = mesh_in.simplify(verts, tris, [GROUND] * 8, [0] * 8, [0] * 8, lambda pts, p: STEEP)
        self.assertEqual(out[4]["removed"], 0)

    def test_simplify_stays_within_its_bound_of_the_input_surface(self):
        verts, tris = grid(7, lambda i, j: (i * i + 3 * j + i * j) % 5)
        n = len(tris)
        out_verts, out_tris, _cls, _poly, stats = mesh_in.simplify(
            verts, tris, [GROUND] * n, [0] * n, [2] * n, lambda pts, p: GROUND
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

    def test_a_section_layout_mismatch_is_refused(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "0000_31_31.mmtile"
            path.write_bytes(tile_bytes([quad(3, 3, 6, 6, 5.0)]) + b"\0\0\0\0")
            with self.assertRaisesRegex(ValueError, "layout"):
                read_detail(path)


@unittest.skipUnless((ROOT / "0000_54_33.mmtile").exists(), "needs the raw crop tiles (NAV_MM)")
class CropTiles(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        gen_nav.configure(0)
        cls.meshes = {rc: read_mesh(rc) for rc in [CROP, (54, 32), (54, 34), (53, 33), (55, 33)]}
        match_gates(cls.meshes)
        mesh_in.resolve_landings(cls.meshes)

    def test_the_lattice_holds_every_vertex(self):
        for mesh in self.meshes.values():
            self.assertLessEqual(mesh.stats["xy_error"], 0.5 / mesh_in.XY_STEPS)  # rounding to the lattice
            self.assertLessEqual(mesh.stats["z_error"], 0.25)
            for tri in mesh.tris:
                a, b, c = (mesh.verts[v] for v in tri)
                self.assertGreater(mesh_in.cross(a, b, c), 0)
                for v in (a, b, c):
                    self.assertTrue(0 <= v[0] < 8200 and 0 <= v[1] < 8200)

    def test_the_target_tile_keeps_every_detail_triangle(self):
        mesh = self.meshes[CROP]
        self.assertEqual((mesh.stats["tris"], mesh.stats["verts"]), (19578, 12875))
        self.assertEqual(len(mesh.falls), 205)
        self.assertEqual({f.cls for f in mesh.falls}, {SAFE})

    def test_adjacency_is_mutual_and_never_crosses_folded_ground(self):
        mesh = self.meshes[CROP]
        held = defaultdict(int)
        for tri in mesh.tris:
            for e in range(3):
                held[tri[e], tri[(e + 1) % 3]] += 1
        for t, row in enumerate(mesh.adj):
            for e, u in enumerate(row):
                a, b = mesh.tris[t][e], mesh.tris[t][(e + 1) % 3]
                folded = held[a, b] > 1 or held[b, a] > 1
                self.assertEqual(u == WALL, folded)
                if u >= 0:
                    k = [(mesh.tris[u][k], mesh.tris[u][(k + 1) % 3]) for k in range(3)].index((b, a))
                    self.assertEqual(mesh.adj[u][k], t)
        # 8747 -> 8745 is held by three triangles and its reverse by one; eight more directed edges by two each
        self.assertEqual(mesh.stats["walls"], 20)
        walls = {(t, e) for t, row in enumerate(mesh.adj) for e, u in enumerate(row) if u == WALL}
        self.assertFalse([j for j in mesh.joins if j.a in walls or j.b in walls])

    def test_polygons_the_navmesh_links_share_a_piece(self):
        mesh = self.meshes[CROP]
        _polys, links, _border, _drops = gen_nav.read_tile(CROP)
        piece_of = {}
        for t, p in enumerate(mesh.poly):
            piece_of.setdefault(p, mesh.piece[t])
        split = sum(1 for a, b, _s, _e in links if a in piece_of and b in piece_of and piece_of[a] != piece_of[b])
        self.assertLessEqual(split, len(links) // 1000)

    def test_gates_meet_their_neighbours(self):
        mesh = self.meshes[CROP]
        self.assertTrue(mesh.gates)
        peered = sum(1 for g in mesh.gates if g.peers)
        self.assertGreaterEqual(peered / len(mesh.gates), 0.9)
        for g in mesh.gates:
            for index, lo, hi in g.peers:
                other = self.meshes[mesh_in.neighbour(CROP, g.side)]
                self.assertEqual(other.gates[index].side, g.side ^ 1)
                self.assertGreaterEqual(hi - lo, mesh_in.SEAM_OVERLAP)

    def test_falls_attach_the_way_detour_attaches_off_mesh_connections(self):
        mesh = self.meshes[CROP]
        self.assertEqual(len(mesh.falls), 205)
        # starts with no triangle within the connection's radius and one climb are the ones Detour leaves unlinked
        self.assertEqual(sum(1 for f in mesh.falls if f.start_tri < 0), 28)
        self.assertEqual(sum(1 for f in mesh.falls if f.end_tile is None), 34)
        self.assertTrue(all((f.ledge is None) == (f.start_tri < 0) for f in mesh.falls))
        self.assertTrue(all((f.landing is None) == (f.end_tile is None) for f in mesh.falls))
        self.assertIn((54, 32), {f.end_tile for f in mesh.falls})  # a landing in the next tile
        self.assertTrue(all(f.kind == FALL for f in mesh.falls))


if __name__ == "__main__":
    unittest.main()
