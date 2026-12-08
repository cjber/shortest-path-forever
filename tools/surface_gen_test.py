"""Tests for tools/baker/surface_gen.py on synthetic raw triangle sets (no client data)."""

import math
import sys
import tempfile
import unittest
from collections import defaultdict
from fractions import Fraction
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "baker"))
import mesh_in  # noqa: E402
import surface_gen as s  # noqa: E402
from mesh_in import GROUND, ORIGIN, STEEP, TILE, WATER  # noqa: E402

from tools.baker import raw_extract  # noqa: E402

RC = (ORIGIN - 1, ORIGIN - 1)  # tile origin (TILE, TILE): it holds the fixtures between 200 and 260 yd
EAST = (ORIGIN - 1, ORIGIN - 2)  # its +Y neighbour


def write_rawtri(path, tris):
    """tris: (corners, source, liquid) with corners three (x, y, z)."""
    path.parent.mkdir(parents=True, exist_ok=True)
    coords = [v for corners, _s, _l in tris for p in corners for v in p]
    raw_extract.write_rawtri(path, coords, [t[1] for t in tris], [t[2] for t in tris])


def quad(a, b, c, d, source=s.TERRAIN, liquid=0):
    """Two triangles a-b-c and a-c-d, in the order given."""
    return [((a, b, c), source, liquid), ((a, c, d), source, liquid)]


def grid(x0, y0, x1, y1, z=0.0, step=4.0, source=s.TERRAIN, liquid=0):
    """A flat counter-clockwise grid of two triangles per cell."""
    out = []
    nx, ny = round((x1 - x0) / step), round((y1 - y0) / step)
    for i in range(nx):
        for j in range(ny):
            ax, ay, bx, by = x0 + i * step, y0 + j * step, x0 + (i + 1) * step, y0 + (j + 1) * step
            out += quad((ax, ay, z), (bx, ay, z), (bx, by, z), (ax, by, z), source, liquid)
    return out


def box(x0, y0, x1, y1, top, bottom=0.0):
    """The four sides and the top of a solid block."""
    corners = [(x0, y0), (x1, y0), (x1, y1), (x0, y1)]
    out = quad(*((x, y, top) for x, y in corners))
    for (ax, ay), (bx, by) in zip(corners, corners[1:] + corners[:1], strict=True):
        out += quad((ax, ay, bottom), (bx, by, bottom), (bx, by, top), (ax, ay, top))
    return out


def build(tiles, rc=RC):
    with tempfile.TemporaryDirectory() as raw:
        for tile_rc, tris in tiles.items():
            write_rawtri(s.tile_path(raw, 0, tile_rc), tris)
        return s.build_tile(raw, 0, rc)


def centroid(mesh, t):
    pts = [mesh.world(v) for v in mesh.tris[t]]
    return tuple(sum(p[k] for p in pts) / 3 for k in range(3))


def area(mesh, ts):
    total = 0.0
    for t in ts:
        a, b, c = (mesh.world(v) for v in mesh.tris[t])
        total += ((b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])) / 2
    return total


def inside(p, x0, y0, x1, y1):
    return x0 < p[0] < x1 and y0 < p[1] < y1


GROUND_SQUARE = (200.0, 200.0, 260.0, 260.0)


def overlapping_open_edges(verts, tris, adj):
    """Pairs of open edges that run along one lattice line for a positive length without the same two ends in plan:
    snap rounding draws every edge along a line through the same lattice points, so a welded mesh has none."""
    edges = defaultdict(list)
    for t, tri in enumerate(tris):
        for e in range(3):
            if adj[t][e] == mesh_in.OPEN:
                a, b = verts[tri[e]][:2], verts[tri[(e + 1) % 3]][:2]
                dx, dy = b[0] - a[0], b[1] - a[1]
                g = math.gcd(dx, dy)
                dx, dy = (dx // g, dy // g) if (dx, dy) > (0, 0) else (-dx // g, -dy // g)
                edges[dx, dy, dy * a[0] - dx * a[1]].append((a, b, (t, e)))  # one key per lattice line
    found = []
    for line in edges.values():
        m = 0 if line[0][0][0] != line[0][1][0] else 1
        for n, (a, b, k) in enumerate(line):
            for c, d, j in line[n + 1 :]:
                lo, hi = max(min(a[m], b[m]), min(c[m], d[m])), min(max(a[m], b[m]), max(c[m], d[m]))
                if lo < hi and {a, b} != {c, d}:
                    found.append((k, j))
    return found


class ConstantTests(unittest.TestCase):
    def test_client_limits(self):
        self.assertAlmostEqual(math.degrees(math.acos(s.COS_WALK)), 50.0, places=4)
        self.assertAlmostEqual(math.degrees(math.acos(s.COS_STEEP)), 61.6, places=2)
        self.assertLessEqual(s.REACH - s.RADIUS, 0.5 / 15)


class ClipTests(unittest.TestCase):
    def test_a_crossing_that_rounds_onto_a_corner_repeats_no_vertex(self):
        poly = [(1e6, 0.0), (0.0, 0.0), (0.0, 1.0)]
        f = lambda p: p[0] - 1e6 + 1e-11  # noqa: E731
        t = f(poly[0]) / (f(poly[0]) - f(poly[1]))
        self.assertEqual(poly[0][0] + t * (poly[1][0] - poly[0][0]), poly[0][0])  # the crossing rounds onto the corner
        out = s.clip(poly, f)
        self.assertFalse([p for i, p in enumerate(out) if p == out[i - 1]])

    def test_shallow_water_drops_the_ground_under_it_where_a_clip_rounds_onto_a_corner(self):
        # map 0 tile 56_27: water 0.05 to 0.14 yd over the ground face. Its bed less the shield of
        # a neighbouring face repeated a vertex, subtract took the whole face as outside that edge of no length, and
        # the ground stayed under the water, the two stored as one triangle twice (two gates with one key).
        ground = (
            (-13095.8330078125, 2666.666748046875, -33.60848617553711),
            (-13100.0, 2666.666748046875, -33.514671325683594),
            (-13097.9169921875, 2664.583251953125, -33.52323532104492),
        )
        shields = [
            (
                (-13100.0, 2662.5, -33.5105094909668),
                (-13095.8330078125, 2662.5, -33.498451232910156),
                (-13097.9169921875, 2664.583251953125, -33.52323532104492),
            ),
            (
                (-13095.8330078125, 2662.5, -33.498451232910156),
                (-13095.8330078125, 2666.666748046875, -33.60848617553711),
                (-13097.9169921875, 2664.583251953125, -33.52323532104492),
            ),
        ]
        water = (
            (-13095.8330078125, 2666.666748046875, -33.47214126586914),
            (-13100.0, 2666.666748046875, -33.46358871459961),
            (-13100.0, 2662.5, -33.4614372253418),
        )
        faces = s.Faces()
        for tri in [ground, *shields]:
            faces.add(tri, s.TERRAIN, 0)
        faces.add(water, s.LIQUID, s.LIQUID_WATER)
        self.assertEqual(s.floor_pieces(faces, 0, GROUND)[0], [])


class SurfaceTests(unittest.TestCase):
    def test_low_box_drops_the_ground_under_it_and_joins_its_top(self):
        mesh = build({RC: grid(*GROUND_SQUARE) + box(228, 228, 232, 232, 1.5)})
        ground = [t for t in range(len(mesh.tris)) if abs(centroid(mesh, t)[2]) < 0.1]
        top = [t for t in range(len(mesh.tris)) if abs(centroid(mesh, t)[2] - 1.5) < 0.1]
        self.assertFalse([t for t in ground if inside(centroid(mesh, t), 228, 228, 232, 232)])
        self.assertAlmostEqual(area(mesh, top), 16.0, places=6)
        self.assertAlmostEqual(area(mesh, ground), 3600.0 - 16.0, places=6)
        self.assertEqual({mesh.piece[t] for t in ground + top}, {mesh.piece[ground[0]]})
        self.assertTrue(mesh.joins)

    def test_a_ledge_over_the_step_up_joins_no_floor_its_height_rounds_within(self):
        # two floors meet along x = 232 with no riser between them. A 2.2 yd ledge rounds to 2.0 yd as stored, within
        # the step up, but its source step is over it: the ledge is its own piece, and its stored heights keep the
        # seam apart for every reader. A 1.9 yd ledge joins.
        x0, y0, x1, y1 = GROUND_SQUARE
        for rise, joined in ((2.2, False), (1.9, True)):
            mesh = build({RC: grid(x0, y0, 232.0, y1) + grid(232.0, y0, x1, y1, z=rise)})
            self.assertEqual(len(set(mesh.piece)), 1 if joined else 2, rise)
            adj, _walls = mesh_in.adjacency(mesh.tris)
            self.assertEqual(bool(s.find_joins(mesh.verts, mesh.tris, adj)), joined, rise)

    def test_a_rounded_apart_vertex_classes_its_triangles_again(self):
        # a steep face's triangle stored level is ground; once a rounding apart tilts it, it is steep again, and one
        # it levels is ground. Triangles with no moved vertex keep their class
        verts = [(0, 0, 4), (15, 0, 4), (0, 15, 4), (15, 15, 5)]
        tris, poly = [(0, 1, 2), (1, 3, 2)], [7, 7]
        cls = [s.stored_class(s.STEEP, verts, t) for t in tris]
        self.assertEqual(cls, [GROUND, s.STEEP])
        verts[0] = (0, 0, 3)
        s.class_again(verts, tris, cls, poly, {7: s.STEEP}, {0})
        self.assertEqual(cls, [s.STEEP, s.STEEP])
        verts[3] = (15, 15, 4)
        verts[0] = (0, 0, 4)
        s.class_again(verts, tris, cls, poly, {7: s.STEEP}, {0, 3})
        self.assertEqual(cls, [GROUND, GROUND])

    def test_a_vertex_rounded_apart_below_the_corners_lowers_the_height_base(self):
        # a floor sloping down to a 2.1 yd ledge, its low edge at x = 232.04 between lattice points: the seam's end
        # lies past the face's corners, where the plane is below the lowest corner, so rounding apart takes that
        # vertex under the corners' height base. The base moves down to it and every stored height stays from 0 up
        c, y0, y1, top = 232.04, 210.01, 249.99, 0.3 * (232.04 - 210.0)
        low = [((210.0, y0, top), (c, y0, 0.0), (c, y1, 0.0)), ((210.0, y0, top), (c, y1, 0.0), (210.0, y1, top))]
        ledge = quad((c, y0, 2.1), (254.0, y0, 2.1), (254.0, y1, 2.1), (c, y1, 2.1))
        mesh = build({RC: [(t, s.TERRAIN, 0) for t in low] + ledge})
        self.assertTrue(mesh.stats["rounded_apart"])
        self.assertEqual(min(z for _x, _y, z in mesh.verts), 0)
        self.assertLess(mesh.z_base, 0)

    def test_a_seam_is_two_open_edges_on_one_lattice_line(self):
        a, b = (100, 100, 0), (130, 110, 0)
        self.assertEqual(s.seam(a, b, (127, 109, 3), (106, 102, 1)), ((106, 102), (127, 109)))
        self.assertEqual(s.seam((127, 109, 3), (106, 102, 1), a, b), ((127, 109), (106, 102)))
        self.assertEqual(s.seam(a, b, (160, 120, 0), (115, 105, 0)), ((115, 105), (130, 110)))
        self.assertIsNone(s.seam(a, b, (127, 110, 0), (106, 102, 0)))  # a step off the line
        self.assertIsNone(s.seam(a, b, (106, 102, 0), (127, 109, 0)))  # the same way
        self.assertIsNone(s.seam(a, b, (160, 120, 0), (130, 110, 0)))  # end to end
        self.assertIsNone(s.seam(a, b, (127, 109, 5), (106, 102, 0)))  # more than the step up at one end

    def test_a_shore_meets_its_water_on_shared_lattice_points(self):
        # tilted ground under a flat lake: the ground's waterline (the lake's bed cut) and the lake's (the cut under
        # the ground) are the same line computed in two faces, so weld must draw both through the same points
        def z(x, y):
            return 0.11 * (x - 200) + 0.047 * (y - 200) - 3.0

        ground = []
        for x0 in range(200, 260, 4):
            for y0 in range(200, 260, 4):
                corners = [(x0, y0), (x0 + 4, y0), (x0 + 4, y0 + 4), (x0, y0 + 4)]
                ground += quad(*((x, y, z(x, y)) for x, y in corners))
        lake = grid(*GROUND_SQUARE, 0.5, step=12.0, source=s.LIQUID, liquid=s.LIQUID_WATER)
        mesh = build({RC: ground + lake})
        wet = {t for t in range(len(mesh.tris)) if mesh.cls[t] == WATER}
        self.assertTrue(wet and len(wet) < len(mesh.tris))
        self.assertTrue(any(u >= 0 and u not in wet for t in wet for u in mesh.adj[t]))
        self.assertEqual(len(set(mesh.piece)), 1)
        self.assertEqual(overlapping_open_edges(mesh.verts, mesh.tris, mesh.adj), [])

    def test_tall_wall_drops_a_strip_and_cuts_the_ground(self):
        mesh = build({RC: grid(*GROUND_SQUARE) + box(230, 200, 230.5, 260, 2.5)})
        ground = [t for t in range(len(mesh.tris)) if abs(centroid(mesh, t)[2]) < 0.1]
        near = [t for t in ground if 230 - s.RADIUS < centroid(mesh, t)[0] < 230.5 + s.RADIUS]
        self.assertFalse(near)
        west = {mesh.piece[t] for t in ground if centroid(mesh, t)[0] < 230}
        east = {mesh.piece[t] for t in ground if centroid(mesh, t)[0] > 230.5}
        self.assertTrue(west and east)
        self.assertFalse(west & east)

    def test_low_ceiling_drops_the_ground_under_it(self):
        slab = quad((228, 228, 1.8), (228, 232, 1.8), (232, 232, 1.8), (232, 228, 1.8))  # faces down
        mesh = build({RC: grid(*GROUND_SQUARE) + slab})
        self.assertTrue(all(abs(centroid(mesh, t)[2]) < 0.1 for t in range(len(mesh.tris))))
        self.assertAlmostEqual(area(mesh, range(len(mesh.tris))), 3600.0 - 16.0, places=6)

    def test_ramps_by_slope(self):
        def ramp(degrees):
            rise = 4 * math.tan(math.radians(degrees))
            return quad((230, 228, 0), (234, 228, rise), (234, 232, rise), (230, 232, 0))

        gentle = build({RC: grid(*GROUND_SQUARE) + ramp(45)})
        slope = [t for t in range(len(gentle.tris)) if 0.1 < centroid(gentle, t)[2]]
        self.assertTrue(slope)
        self.assertEqual({gentle.cls[t] for t in slope}, {GROUND})
        self.assertAlmostEqual(area(gentle, slope), 16.0, places=6)
        self.assertEqual(len(set(gentle.piece)), len({gentle.piece[t] for t in slope} | {gentle.piece[0]}))
        foot = next(t for t in range(len(gentle.tris)) if abs(centroid(gentle, t)[2]) < 0.1)
        self.assertEqual({gentle.piece[t] for t in slope}, {gentle.piece[foot]})

        steep = build({RC: ramp(55)})
        self.assertTrue(steep.tris)
        self.assertEqual(set(steep.cls), {STEEP})
        self.assertFalse(build({RC: ramp(70)}).tris)

    def test_a_steep_sliver_stored_level_is_ground(self):
        # 0.15 yd of a 55 degree face rises 0.21 yd: its corners round to one height, and a level triangle has no
        # downhill to leave a steep triangle by, so it is stored as the ground its stored corners make
        rise = 0.15 * math.tan(math.radians(55))
        mesh = build({RC: quad((230, 228, 0), (230.15, 228, rise), (230.15, 232, rise), (230, 232, 0))})
        self.assertTrue(mesh.tris)
        self.assertEqual({len({mesh.verts[v][2] for v in tri}) for tri in mesh.tris}, {1})
        self.assertEqual(set(mesh.cls), {GROUND})

    def test_liquid_keeps_its_surface_and_drops_its_bed(self):
        water = grid(220, 220, 240, 240, 1.0, source=s.LIQUID, liquid=s.LIQUID_WATER)
        magma = grid(244, 244, 252, 252, 0.5, source=s.LIQUID, liquid=s.LIQUID_MAGMA)
        mesh = build({RC: grid(*GROUND_SQUARE) + water + magma})
        wet = [t for t in range(len(mesh.tris)) if mesh.cls[t] == WATER]
        self.assertAlmostEqual(area(mesh, wet), 400.0, places=6)
        dry = [t for t in range(len(mesh.tris)) if mesh.cls[t] == GROUND]
        self.assertFalse([t for t in dry if inside(centroid(mesh, t), 220, 220, 240, 240)])
        self.assertFalse([t for t in range(len(mesh.tris)) if inside(centroid(mesh, t), 244, 244, 252, 252)])
        self.assertAlmostEqual(area(mesh, dry), 3600.0 - 400.0 - 64.0, places=6)

    def test_terrain_between_keeps_the_floor_under_a_liquid(self):
        roof = quad((220, 220, 5), (220, 240, 5), (240, 240, 5), (240, 220, 5))  # a cave's ceiling, facing down
        lake = grid(200, 200, 260, 260, 10.0, source=s.LIQUID, liquid=s.LIQUID_WATER)
        mesh = build({RC: grid(*GROUND_SQUARE) + roof + lake})
        dry = [t for t in range(len(mesh.tris)) if mesh.cls[t] == GROUND]
        self.assertAlmostEqual(area(mesh, dry), 400.0, places=6)
        self.assertTrue(all(inside(centroid(mesh, t), 220, 220, 240, 240) for t in dry))

    def test_a_submerged_doodad_leaves_the_bed_wet(self):
        wreck = quad((220, 220, 5), (240, 220, 5), (240, 240, 5), (220, 240, 5), source=raw_extract.SOURCE_DOODAD)
        lake = grid(200, 200, 260, 260, 10.0, source=s.LIQUID, liquid=s.LIQUID_WATER)
        mesh = build({RC: grid(*GROUND_SQUARE) + wreck + lake})
        self.assertEqual([t for t in range(len(mesh.tris)) if mesh.cls[t] == GROUND and centroid(mesh, t)[2] < 1], [])

    def test_bridge_stacks_over_the_ground(self):
        deck = quad((228, 200, 5), (232, 200, 5), (232, 260, 5), (228, 260, 5))
        mesh = build({RC: grid(*GROUND_SQUARE) + deck})
        upper = [t for t in range(len(mesh.tris)) if centroid(mesh, t)[2] > 4]
        lower = [t for t in range(len(mesh.tris)) if t not in upper]
        self.assertAlmostEqual(area(mesh, upper), 240.0, places=6)
        self.assertAlmostEqual(area(mesh, lower), 3600.0, places=6)

    def test_neighbour_tile_blocks_across_the_border(self):
        edge = TILE
        mesh = build({RC: grid(200, edge - 20, 220, edge), EAST: box(200, edge + 0.2, 220, edge + 0.4, 3.0)})
        reach = max(centroid(mesh, t)[1] for t in range(len(mesh.tris)))
        self.assertLess(reach, edge + 0.2 - s.RADIUS)
        self.assertAlmostEqual(
            area(mesh, range(len(mesh.tris))),
            20 * (20 - s.RADIUS + 0.2),
            delta=20 * (s.REACH - s.RADIUS + mesh_in.OUTLINE_IN / 16 / mesh_in.XY_STEPS) + 20 / 15,
        )

    def test_cut_ground_is_conforming(self):
        # a tall block off the lattice cuts several terrain triangles and their shared edges; every cut and shared
        # edge must have the same vertices on both sides, so the ground needs no join and opens only at its rims;
        # the ground walled in under the block's top (3 yd of headroom) is its own piece
        mesh = build({RC: grid(*GROUND_SQUARE) + box(229.31, 227.43, 234.77, 232.9, 3.0)})
        ground = {t for t in range(len(mesh.tris)) if abs(centroid(mesh, t)[2]) < 0.1}
        self.assertEqual([j for j in mesh.joins if j.a[0] in ground or j.b[0] in ground], [])
        self.assertEqual(len({mesh.piece[t] for t in ground}), 2)
        for t in ground:
            for e in range(3):
                if mesh.adj[t][e] == mesh_in.OPEN:
                    a, b = (mesh.world(v) for v in (mesh.tris[t][e], mesh.tris[t][(e + 1) % 3]))
                    rim = all(x in (200.0, 260.0) for x in (a[0], b[0])) or all(
                        y in (200.0, 260.0) for y in (a[1], b[1])
                    )
                    hole = all(229.31 - s.REACH - 0.1 < p[0] < 234.77 + s.REACH + 0.1 for p in (a, b)) and all(
                        227.43 - s.REACH - 0.1 < p[1] < 232.9 + s.REACH + 0.1 for p in (a, b)
                    )
                    self.assertTrue(rim or hole, (a, b))

    def test_a_corner_of_a_face_touching_a_shared_edge_only_at_its_end_splits_both_sides(self):
        # faces i and j share raw edge a-b; face m shares edge a-g with i and only vertex a with j, and a cut puts its
        # corner in a lattice cell edge a-b also crosses, so both sides of a-b must pass through that cell
        def at(sx, sy):
            return ((sx - mesh_in.XY_BIAS) / mesh_in.XY_STEPS, (sy - mesh_in.XY_BIAS) / mesh_in.XY_STEPS)

        a, b, g, h, k, cut = (
            at(100.45, 100.45),
            at(60.45, 140.45),
            at(100.45, 140.45),
            at(140.45, 120),
            at(60.45, 100.45),
            at(100.45, 101.2),
        )
        faces = s.Faces()
        for tri in ((a, g, b), (a, b, k), (a, h, g)):
            faces.add(tuple((x, y, 0.0) for x, y in tri), s.TERRAIN, 0)
        flat = (0.0, 0.0, 0.0)
        kept = [(0, GROUND, [[a, g, b]], flat), (1, GROUND, [[a, b, k]], flat), (2, GROUND, [[cut, h, g]], flat)]
        lattice = s.Lattice(RC, 0)
        tris, _cls, _poly = s.weld(kept, lattice, defaultdict(int))
        adj, _walls = mesh_in.adjacency(tris)
        line = [lattice.vertex(lattice.cell(*a), 0.0), lattice.vertex(lattice.cell(*b), 0.0)]
        (ax, ay, _), (bx, by, _) = (lattice.verts[v] for v in line)
        for t, tri in enumerate(tris):
            for e in range(3):
                if adj[t][e] == mesh_in.OPEN:
                    p, q = lattice.verts[tri[e]], lattice.verts[tri[(e + 1) % 3]]
                    on_ab = all((bx - ax) * (v[1] - ay) - (by - ay) * (v[0] - ax) == 0 for v in (p, q))
                    self.assertFalse(on_ab and p != q, (p, q))

    def test_an_edge_on_the_side_between_two_lattice_cells_folds_neither_face(self):
        # raw edge s-n lies on x = 6.5 yd, lattice step 113.5, the side between cells 113 and 114 (terrain's chunk
        # lines do); a corner either side of it in one row must not draw the edge through both cells
        w, sv, n, e = (2.0, 6.0), (6.5, 2.0), (6.5, 10.0), (11.0, 6.0)
        c1, c2 = (6.48, 6.0), (6.52, 6.0)
        faces = s.Faces()
        for tri in ((w, sv, n), (sv, e, n)):
            faces.add(tuple((x, y, 0.0) for x, y in tri), s.TERRAIN, 0)
        flat = (0.0, 0.0, 0.0)
        kept = [
            (0, GROUND, [[w, sv, c1], [sv, n, c1], [n, w, c1]], flat),
            (1, GROUND, [[sv, e, c2], [e, n, c2], [n, sv, c2]], flat),
        ]
        tris, _cls, _poly = s.weld(kept, s.Lattice(RC, 0), defaultdict(int))
        self.assertEqual(mesh_in.adjacency(tris)[1], 0)

    def riser_mesh(self, rise):
        wmo = raw_extract.SOURCE_WMO
        lower = quad((200, 200, 0), (220, 200, 0), (220, 220, 0), (200, 220, 0), source=wmo)
        riser = quad((220, 200, 0), (220.4, 200, rise), (220.4, 220, rise), (220, 220, 0), source=wmo)
        upper = quad((220.4, 200, rise), (240, 200, rise), (240, 220, rise), (220.4, 220, rise), source=wmo)
        return build({RC: lower + riser + upper})

    def test_a_leaning_riser_is_no_floor_within_the_step_or_over_it(self):
        # a face steeper than the steep limit is wall by the same slope test as any face, whatever floors it joins
        for rise in (1.9, 2.1):
            mesh = self.riser_mesh(rise)
            self.assertEqual(len(set(mesh.piece)), 2)
            self.assertFalse([t for t in range(len(mesh.tris)) if 220 < centroid(mesh, t)[0] < 220.4])

    def test_terrain_does_not_remove_a_wmo_pool_under_it(self):
        pool = quad((220, 220, 3), (240, 220, 3), (240, 240, 3), (220, 240, 3), raw_extract.SOURCE_WMO_LIQUID, 1)
        mesh = build({RC: grid(*GROUND_SQUARE, z=50.0) + pool})
        wet = [t for t in range(len(mesh.tris)) if mesh.cls[t] == WATER]
        self.assertAlmostEqual(area(mesh, wet), 400.0, places=6)

    def test_an_interior_floor_ignores_map_liquid_over_it(self):
        inside = raw_extract.SOURCE_WMO | raw_extract.SOURCE_INTERIOR
        hall = quad((220, 220, 0), (240, 220, 0), (240, 240, 0), (220, 240, 0), source=inside)
        lake = grid(200, 200, 260, 260, 10.0, source=s.LIQUID, liquid=s.LIQUID_WATER)
        mesh = build({RC: hall + lake})
        dry = [t for t in range(len(mesh.tris)) if mesh.cls[t] == GROUND]
        self.assertAlmostEqual(area(mesh, dry), 400.0, places=6)

    def test_a_floor_emitted_twice_overlapping_keeps_one_copy(self):
        big = ((200.0, 200.0, 5.0), (260.0, 200.0, 5.0), (230.0, 250.0, 5.0))
        small = ((200.0, 200.0, 5.0), (260.0, 200.0, 5.0), (230.0, 230.0, 5.0))
        mesh = build({RC: [(small, raw_extract.SOURCE_WMO, 0), (big, raw_extract.SOURCE_WMO, 0)]})
        self.assertEqual(mesh_in.adjacency(mesh.tris)[1], 0)
        # one copy's 1500 yd2, give or take what rounding a split point onto the lattice moves (half a step) along the
        # outline; both copies would be 2400
        outline = sum(math.dist(big[i][:2], big[i - 1][:2]) for i in range(3))
        self.assertAlmostEqual(area(mesh, range(len(mesh.tris))), 1500.0, delta=outline * 0.5 / mesh_in.XY_STEPS)

    def test_coplanar_floor_merges_without_losing_area(self):
        mesh = build({RC: grid(*GROUND_SQUARE)})
        self.assertAlmostEqual(area(mesh, range(len(mesh.tris))), 3600.0, places=6)
        self.assertEqual(len(set(mesh.piece)), 1)
        # the straight outline's vertices go, leaving the square's corners and one hub inside it: two triangles over
        # the square would each hold two open edges, which the refill refuses
        self.assertEqual(len(mesh.verts), 5)
        self.assertEqual(len(mesh.tris), 4)

    def test_a_fan_spans_two_sources(self):
        # coplanar terrain beside a coplanar floor of a building, sharing the line x = 232: no reader asks a floor's
        # source, so the seam goes and the square simplifies as one source's would (nav-format 2.1)
        x0, y0, x1, y1 = GROUND_SQUARE
        mesh = build({RC: grid(x0, y0, 232.0, y1) + grid(232.0, y0, x1, y1, source=raw_extract.SOURCE_WMO)})
        self.assertAlmostEqual(area(mesh, range(len(mesh.tris))), 3600.0, places=6)
        self.assertEqual((len(mesh.verts), len(mesh.tris)), (5, 4))

    def test_floors_of_every_source_simplify_alike(self):
        # a tilted floor whose stored corners round off one plane simplifies by its class's bound whatever its source,
        # on ground and on steep ground (nav-format 2.1)
        def count(g, source):
            def z(x, y):
                return g * (x - 210) + 0.75 * g * (y - 210)

            tris = []
            for x in range(210, 250, 4):
                for y in range(210, 250, 4):
                    tris += quad(
                        *((px, py, z(px, py)) for px, py in ((x, y), (x + 4, y), (x + 4, y + 4), (x, y + 4))), source
                    )
            mesh = build({RC: tris})
            return len(mesh.tris), set(mesh.cls)

        for g, cls in ((0.13, GROUND), (1.13, STEEP)):
            terrain = count(g, s.TERRAIN)
            self.assertEqual(terrain[1], {cls})
            for source in (raw_extract.SOURCE_DOODAD, raw_extract.SOURCE_WMO):
                self.assertEqual(count(g, source), terrain)

    def test_simplify_bound_is_what_its_readers_leave_after_rounding(self):
        # nav-format 2.1: rounding moves a stored height by up to h + |g| r and simplification by the bound, E in all.
        # Two floors HEIGHT apart keep their order while the two errors stay under HEIGHT, so ground's bound is the last
        # 1/256 yd under HEIGHT / 2. Steep ground may rise across a walk by no more than rounding makes it (8.1), so
        # steep keeps the coplanar merge only, as liquid does
        h, r = 0.25, math.sqrt(2) / 30
        self.assertEqual(set(s.SIMPLIFY_BOUND), {GROUND})
        ground = float(s.SIMPLIFY_BOUND[GROUND]) / mesh_in.Z_STEPS + h + math.tan(math.acos(s.COS_WALK)) * r
        self.assertLess(ground, s.HEIGHT / 2)
        self.assertGreaterEqual(ground + 1 / mesh_in.Z_BASE_STEPS, s.HEIGHT / 2)
        steep = h + s.TAN_STEEP * r
        for a, b in ((ground, ground), (ground, steep), (steep, steep)):
            self.assertLess(a + b, s.HEIGHT)

    def test_outline_refill_keeps_clearance_from_a_raw_body_obstruction(self):
        rc = (225, 134)
        # Five raw faces from #1347: two floor triangles and three faces of the obstacle.
        a = (-13012.5, -829.1666870117188, 70.40533447265625)
        b = (-13016.6669921875, -829.1666870117188, 70.91609191894531)
        c = (-13014.5830078125, -831.25, 70.42556762695312)
        d = (-13016.6669921875, -833.3333129882812, 71.0226821899414)
        p = (-13015.6376953125, -830.8004150390625, 72.8238525390625)
        q = (-13015.1689453125, -830.765625, 70.65119171142578)
        r = (-13017.9462890625, -830.60498046875, 70.78409576416016)
        u = (-13017.8330078125, -830.8004150390625, 72.93892669677734)
        v = (-13015.4560546875, -830.3671875, 73.2125244140625)
        floor = (b, d, c)
        triangles = [((a, b, c), s.TERRAIN, 0), (floor, s.TERRAIN, 0)]
        triangles += [(t, raw_extract.SOURCE_DOODAD, 0) for t in ((p, q, r), (r, u, p), (v, p, u))]
        center = (-13015.644666666667, -830.4126666666671)
        blocker = tuple(0.94 * left + 0.06 * right for left, right in zip(p, q, strict=True))
        gx, gy, base = s.plane(floor)
        floor_z = gx * center[0] + gy * center[1] + base
        self.assertLess(s.STEP, blocker[2] - floor_z)
        self.assertLess(blocker[2] - floor_z, s.HEIGHT)
        self.assertLess(math.dist(center, blocker[:2]), s.RADIUS)

        mesh = build({rc: triangles}, rc)
        self.assertGreater(len(mesh.tris), 0)
        for t in mesh.tris:
            pts = [mesh.world(i) for i in t]
            self.assertFalse(
                min(p[2] for p in pts) <= floor_z + 0.25
                and max(p[2] for p in pts) >= floor_z - 0.25
                and all(s.left_of(p, q)(center) >= -1e-9 for p, q in zip(pts, pts[1:] + pts[:1], strict=True)),
                f"refill enters the obstructed body footprint: {pts}",
            )

    def test_an_outline_moves_by_no_more_than_its_tolerance(self):
        # a flat ground face whose bottom bends out by one step (1/15 yd) at B and whose slanted top edge crosses the
        # hot cells of three corners of a deck a yard below, within the step: one on it, one just outside, one just
        # inside. Outline vertices go while the
        # chord stays within mesh_in.OUTLINE_IN inside the welded outline. Every corner stays within the cell's
        # half-diagonal r plus OUTLINE_IN of the outline.
        q = Fraction(1, 15)
        face = [(200, 200), (230, 200 - q), (260, 200), (260, 230), (200, 226)]
        a, b, c, d, e, f, g, h = ((x, y, 0.0) for x, y in (*face, (200, 210), (230, 210), (260, 210)))
        tris = [
            (t, s.TERRAIN, 0) for t in ((a, b, g), (a, g, f), (b, c, h), (b, h, g), (f, g, e), (g, h, d), (g, d, e))
        ]
        for x, y in ((230, 228), (215 + 8 * q, 227 + q), (245 + 7 * q, 229)):
            tris.append((((x, y, -1.0), (x + 1, y + 2, -1.0), (x - 1, y + 2, -1.0)), s.TERRAIN, 0))
        mesh = build({RC: [(tuple((float(x), float(y), z) for x, y, z in t), src, liq) for t, src, liq in tris]})
        self.assertEqual(mesh.stats["outline_simplified_away"], 5)
        edges = {(tri[k], tri[(k + 1) % 3]) for tri in mesh.tris for k in range(3)}
        outline = [(mesh.verts[u][:2], mesh.verts[w][:2]) for u, w in edges if (w, u) not in edges]

        def gap2(p, u, w):  # squared distance, in steps, from p to segment u-w
            dx, dy = w[0] - u[0], w[1] - u[1]
            t = min(max(Fraction((p[0] - u[0]) * dx + (p[1] - u[1]) * dy, dx * dx + dy * dy), 0), 1)
            return (p[0] - u[0] - t * dx) ** 2 + (p[1] - u[1] - t * dy) ** 2

        reach = math.sqrt(0.5) + mesh_in.OUTLINE_IN / 16  # steps: the cell's half-diagonal plus the tolerance
        ox, oy = (Fraction(v) for v in mesh_in.tile_origin(RC))
        for x, y in face:
            p = (
                (Fraction(x) - ox) * mesh_in.XY_STEPS + mesh_in.XY_BIAS,
                (Fraction(y) - oy) * mesh_in.XY_STEPS + mesh_in.XY_BIAS,
            )
            self.assertLessEqual(math.sqrt(min(gap2(p, u, w) for u, w in outline)), reach)

    def test_an_edge_runs_straight_past_corners_out_of_its_step(self):
        # a flat ground square whose top edge crosses the cells of three corners of a deck 10 yd above, out of the
        # step: no seam can form there, so the edge keeps no vertex in those cells
        q = Fraction(1, 15)
        a, b, c, d = ((x, y, 0.0) for x, y in ((200, 200), (260, 200), (260, 230), (200, 226)))
        tris = [((a, b, c), s.TERRAIN, 0), ((a, c, d), s.TERRAIN, 0)]
        decks = ((230, 228), (215 + 8 * q, 227 + q), (245 + 7 * q, 229))
        for x, y in decks:
            tris.append((((x, y, 10.0), (x + 1, y + 2, 10.0), (x - 1, y + 2, 10.0)), s.TERRAIN, 0))
        mesh = build({RC: [(tuple((float(x), float(y), z) for x, y, z in t), src, liq) for t, src, liq in tris]})
        ground = {mesh.verts[k] for tri in mesh.tris for k in tri if mesh.verts[k][2] == 0}
        self.assertEqual(len(ground), 4)  # the square's corners only

    def test_a_deck_just_over_the_body_height_stays_over_a_pit(self):
        # a pit 4.5 yd deep under a deck that follows it just over the least height the builder keeps ground under (the
        # collision height at the tilted body's edge), open over the pit's bottom: the pit's bottom vertex is further
        # off its refill than the bound, so it stays, and the ground stays under every deck triangle's corners and
        # centre. A bound past the pit's depth would flatten the pit to its rim, over the deck.
        cx, cy, w, d, hole = 232.0, 232.0, 4.0, 4.5, 1.0
        lift = s.HEIGHT + d / w * s.REACH + 1 / mesh_in.Z_BASE_STEPS

        def pit(x, y):
            return -d * (1 - max(abs(x - cx), abs(y - cy)) / w)

        def square(r):
            return [(cx - r, cy - r), (cx + r, cy - r), (cx + r, cy + r), (cx - r, cy + r)]

        def inner(t):
            return all(cx - w <= p[0] <= cx + w and cy - w <= p[1] <= cy + w for p in t[0])

        tris = [t for t in grid(*GROUND_SQUARE) if not inner(t)]
        outer, opening = square(w), square(hole)
        for k in range(4):
            a, b = outer[k], outer[(k + 1) % 4]
            tris.append((((*a, 0.0), (*b, 0.0), (cx, cy, -d)), s.TERRAIN, 0))
            p, q = opening[k], opening[(k + 1) % 4]
            tris += quad(*((x, y, pit(x, y) + lift) for x, y in (a, b, q, p)), raw_extract.SOURCE_WMO)
        mesh = build({RC: tris})
        deck = [
            t
            for t in range(len(mesh.tris))
            if centroid(mesh, t)[2] > pit(*centroid(mesh, t)[:2]) + 1 and inside(centroid(mesh, t), 228, 228, 236, 236)
        ]
        self.assertEqual(len(deck), 8)  # the frame between the two squares, by its eight corners alone
        for t in deck:
            pts = [mesh.verts[v] for v in mesh.tris[t]]
            for x, y, z in [*pts, tuple(sum(p[k] for p in pts) / 3 for k in range(3))]:
                ground = [
                    mesh_in.plane_z(corners, x, y)
                    for u in range(len(mesh.tris))
                    if u not in deck and mesh_in.contains((x, y), *(corners := [mesh.verts[v] for v in mesh.tris[u]]))
                ]
                self.assertTrue(ground)
                self.assertLess(max(ground), z)

    def test_simplification_keeps_a_step_edge_and_its_join(self):
        # a block whose top rounds to one step (2.0 yd) over tilted ground: the open edges the join over the step
        # pairs, their stored heights and the join are the ones the coplanar merge alone leaves (nav-format 2.1). Off
        # the join the stored heights round off the tilted plane, so the bound lets outline vertices go there that the
        # coplanar merge keeps.
        def z(x, y):
            return 0.11 * (x - 200) + 0.07 * (y - 200)

        tris = []
        for x in range(200, 260, 4):
            for y in range(200, 260, 4):
                tris += quad(*((px, py, z(px, py)) for px, py in ((x, y), (x + 4, y), (x + 4, y + 4), (x, y + 4))))
        top = z(230, 230) + 1.99
        tris += box(228, 228, 232, 232, top, bottom=z(228, 228) - 1)

        def open_edges(mesh):
            held = {end for j in mesh.joins for end in (j.a, j.b)}
            return {(mesh.verts[mesh.tris[t][e]], mesh.verts[mesh.tris[t][(e + 1) % 3]]) for t, e in held}

        mesh = build({RC: tris})
        saved = dict(s.SIMPLIFY_BOUND)
        s.SIMPLIFY_BOUND.clear()
        try:
            with tempfile.TemporaryDirectory() as raw:  # surface_gen's own build: the compiled one has its own bound
                write_rawtri(s.tile_path(raw, 0, RC), tris)
                coplanar = s.build_tile(raw, 0, RC)
        finally:
            s.SIMPLIFY_BOUND.update(saved)
        self.assertLess(len(mesh.tris), len(coplanar.tris))
        self.assertTrue(mesh.joins)
        self.assertEqual(open_edges(mesh), open_edges(coplanar))
        self.assertEqual(sorted(sorted(j.ends) for j in mesh.joins), sorted(sorted(j.ends) for j in coplanar.joins))


if __name__ == "__main__":
    unittest.main()
