"""Tests for tools/baker/mesh_portals.cpp and mesh_portals.py on synthetic raw triangle sets (no client data).

Every portal the stage writes is checked against the rule by an oracle of its own: exact facing, height and width
tests on the stored lattice, the way back's class, and walls by plan distance to a post that spans the body's height.

python3 -m unittest tools.mesh_portals_test
"""

import math
import subprocess
import sys
import tempfile
import unittest
import zlib
from fractions import Fraction
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "baker"))
import mesh_in  # noqa: E402
import mesh_layout  # noqa: E402
import mesh_portals  # noqa: E402
import surface_build  # noqa: E402
import surface_falls  # noqa: E402
import surface_gen  # noqa: E402

from tools import mesh_gen_test  # noqa: E402
from tools.baker import raw_extract  # noqa: E402
from tools.surface_gen_test import RC, box, grid, quad, write_rawtri  # noqa: E402

XY, ZS = mesh_in.XY_STEPS, mesh_in.Z_STEPS
GAP = 1 / XY  # one lattice step: the build joins no edge across it
WMO = raw_extract.SOURCE_WMO


def portals(tris, edit=None):
    """The tile's surface with its steps and portals attached, the steps' radius and the portal stage's statistics;
    edit, given, rewrites the falls file's lines before the portal stage reads them."""
    with tempfile.TemporaryDirectory() as work:
        raw, surf = Path(work) / "raw", Path(work) / "surf"
        write_rawtri(surface_gen.tile_path(raw, 0, RC), tris)
        path = surf / "0" / f"{RC[0]:02d}_{RC[1]:02d}.surf"
        path.parent.mkdir(parents=True)
        surface_build.build(raw, 0, RC, path)
        falls, out = Path(work) / "tile.falls", Path(work) / "tile.portals"
        tile = ["0", str(RC[0]), str(RC[1])]
        subprocess.run(
            [surface_build.binary(surface_falls.SOURCE), surf, raw, *tile, falls], check=True, capture_output=True
        )
        if edit:
            falls.write_text("".join(edit(falls.read_text().splitlines(keepends=True))))
        argv = [surface_build.binary(mesh_portals.SOURCE), surf, raw, falls, *tile, out]
        printed = subprocess.run(argv, check=True, capture_output=True, text=True).stdout
        mesh = surface_build.read_surface(path, RC)
        surface_falls.attach(mesh, falls)
        mesh_portals.attach(mesh, out)
        radius = surface_falls.read(falls)[0]
    return mesh, radius, {key: int(n) for key, n in (line.split() for line in printed.splitlines())}


def ends(mesh, t, e):
    return mesh.verts[mesh.tris[t][e]], mesh.verts[mesh.tris[t][(e + 1) % 3]]


def side(a, b, p):
    """Twice the signed area of a, b, p in plan: negative when p lies right of a -> b, outward of a counter-clockwise
    triangle's edge."""
    return (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0])


def dist2(p, a, b):
    """Squared plan distance from p to the segment a b, exactly."""
    dx, dy = b[0] - a[0], b[1] - a[1]
    s = Fraction((p[0] - a[0]) * dx + (p[1] - a[1]) * dy, dx * dx + dy * dy)
    s = min(max(s, Fraction(0)), Fraction(1))
    x, y = a[0] + s * dx - p[0], a[1] + s * dy - p[1]
    return x * x + y * y


def uphill_only(mesh, t, e):
    """Is the only way off steep triangle t over edge e uphill: its outward normal points exactly against the
    plane's fall."""
    a, b, c = (mesh.verts[v] for v in mesh.tris[t])
    nx = (b[1] - a[1]) * (c[2] - a[2]) - (b[2] - a[2]) * (c[1] - a[1])
    ny = (b[2] - a[2]) * (c[0] - a[0]) - (b[0] - a[0]) * (c[2] - a[2])
    u, v = ends(mesh, t, e)
    ox, oy = v[1] - u[1], -(v[0] - u[0])
    return ox * ny - oy * nx == 0 and ox * nx + oy * ny < 0


def segment_gap(p, q, a, b):
    """Plan distance between segments p q and a b."""
    if side(p, q, a) * side(p, q, b) < 0 and side(a, b, p) * side(a, b, q) < 0:
        return 0.0

    def to(x, s0, s1):
        dx, dy = s1[0] - s0[0], s1[1] - s0[1]
        s = min(max(((x[0] - s0[0]) * dx + (x[1] - s0[1]) * dy) / (dx * dx + dy * dy), 0.0), 1.0)
        return math.hypot(s0[0] + s * dx - x[0], s0[1] + s * dy - x[1])

    return min(to(p, a, b), to(q, a, b), to(a, p, q), to(b, p, q))


class PortalTests(unittest.TestCase):
    def check(self, mesh, radius, post=None):
        """Every portal against the rule, and every step no portal admits kept as a record; post: a column (x0, y0,
        x1, y1) yd spanning the body's height."""
        records = mesh_layout.fall_records(mesh, lambda _rc, t: t)
        kept = mesh_layout.kept_records(mesh, mesh_layout.layout(mesh), records)
        want = [i for i, f in enumerate(mesh.falls) if not self.crosses(mesh, f)]
        self.assertEqual(sorted(mesh.falls.index(r.fall) for r in kept), want)
        r2 = Fraction(radius * XY) ** 2
        adj, _ = mesh_in.adjacency(mesh.tris)
        joined = {k for j in mesh.joins for k in (j.a, j.b)}
        for g in mesh.portals:
            (t, e), (u, f) = g.ledge, g.landing
            for w, k in (g.ledge, g.landing):  # both edges open, as the stored format numbers them (open_edges)
                self.assertLess(adj[w][k], 0, g)
                self.assertNotIn((w, k), joined, g)
                self.assertIsNone(mesh_in.on_line(mesh.verts, mesh.tris[w], k), g)
            a, b = ends(mesh, t, e)
            p, q = ends(mesh, u, f)
            self.assertTrue(all(side(a, b, x) <= 0 for x in (p, q)), g)  # the landing lies outward of the ledge
            self.assertTrue(all(side(p, q, x) <= 0 for x in (a, b)), g)
            self.assertFalse(side(a, b, p) == 0 and side(a, b, q) == 0, g)
            for x in (a, b):
                for y in (p, q):
                    self.assertLessEqual(abs(x[2] - y[2]), surface_gen.STEP * ZS, g)
            self.assertTrue(all(dist2(x, p, q) <= r2 for x in (a, b)), g)
            if g.both:
                self.assertTrue(all(dist2(x, a, b) <= r2 for x in (p, q)), g)
                self.assertTrue(
                    mesh.cls[u] == mesh_in.GROUND or (mesh.cls[u] == mesh_in.STEEP and not uphill_only(mesh, u, f)), g
                )
            if post is not None:
                corners = [x[:2] for x in (a, b, q, p)]
                (x0, y0), (x1, y1) = mesh.local(*post[:2]), mesh.local(*post[2:])
                sides = [((x0, y0), (x1, y0)), ((x1, y0), (x1, y1)), ((x1, y1), (x0, y1)), ((x0, y1), (x0, y0))]
                rim = list(zip(corners, corners[1:] + corners[:1], strict=True))
                gap = min(segment_gap(*s, *k) for s in sides for k in rim)
                self.assertGreaterEqual(gap, surface_gen.RADIUS * XY, g)  # the body's circle clears the post

    def test_a_step_across_a_gap_is_a_portal_both_ways_and_drops_its_records(self):
        # ground and a floor 1.5 yd above it one lattice step apart: each step row's edges face, so it is a portal,
        # two-way on ground, and every step's straight walk crosses its portal, so no step record is stored
        floor = grid(220.0 + GAP, 212.0, 240.0, 248.0, z=1.5, source=WMO)
        mesh, radius, stats = portals(grid(200.0, 212.0, 220.0, 248.0) + floor)
        self.check(mesh, radius)
        self.assertEqual(stats["portals"], len(mesh.portals))
        self.assertTrue(mesh.portals)
        self.assertTrue(all(g.both for g in mesh.portals))
        # a step walked from either edge is one row: each unordered pair of edges once
        pairs = [frozenset((g.ledge, g.landing)) for g in mesh.portals]
        self.assertEqual(len(set(pairs)), len(pairs))
        tris = {frozenset((g.ledge[0], g.landing[0])) for g in mesh.portals}
        self.assertEqual({frozenset((f.start_tri, f.end_tri)) for f in mesh.falls}, tris)
        self.assertEqual(mesh_portals.admitted(mesh), set(range(len(mesh.falls))))

    def test_a_ledge_with_two_steps_is_one_portal(self):
        # an edge steps onto each floor in reach (surface_falls), and the stored format holds one portal a ledge
        # (mesh_sections.encode_portals): of two steps from one ledge the first to pass is the portal
        def twice(lines):
            first = next(i for i, line in enumerate(lines) if line.startswith("step "))
            return lines[: first + 1] + lines[first:]

        floor = grid(220.0 + GAP, 212.0, 240.0, 248.0, z=1.5, source=WMO)
        mesh, _radius, stats = portals(grid(200.0, 212.0, 220.0, 248.0) + floor, twice)
        self.assertEqual(stats["ledge_taken"], 1)
        ledges = [g.ledge for g in mesh.portals]
        self.assertEqual(len(set(ledges)), len(ledges))

    def crosses(self, mesh, f):
        """Does the step's walk from its ledge to its landing cross a portal's ledge edge, then its landing edge (either
        way round for a portal walkable both ways): the portal leaves the step's ledge triangle into its landing
        triangle, or into a ground triangle of the same piece holding the landing (on these surfaces, the landing's
        star), the segment meets each closed edge (orientation tests) and reaches the first edge no later along the
        segment. A fall, or a step into another tile, crosses none: a fall can land across a two-way portal's gap from
        the step up it makes."""
        if f.kind != mesh_in.STEP or f.end_tile != mesh.rc:
            return False
        p, q = f.ledge, f.landing
        ways = [(g.ledge, g.landing) for g in mesh.portals]
        ways += [(g.landing, g.ledge) for g in mesh.portals if g.both]
        for near, far in ways:
            w = far[0]
            if near[0] != f.start_tri:
                continue
            if w != f.end_tri and not (
                mesh.cls[w] == mesh_in.GROUND
                and mesh.piece[w] == mesh.piece[f.end_tri]
                and mesh_in.contains(f.landing, *(mesh.verts[v] for v in mesh.tris[w]))
            ):
                continue
            hits = []
            for t, e in (near, far):
                a, b = ends(mesh, t, e)
                if (
                    side(p, q, a) * side(p, q, b) > 0
                    or side(a, b, p) * side(a, b, q) > 0
                    or side(a, b, p) == side(a, b, q)
                ):
                    break
                hits.append(Fraction(side(a, b, p), side(a, b, p) - side(a, b, q)))
            else:
                if hits[0] <= hits[1]:
                    return True
        return False

    def test_a_step_landing_on_a_corner_takes_the_portal_of_a_ground_triangle_around_it(self):
        # a short ledge facing the middle corner of a floor's edge: the step lands on the wedge between the two
        # triangles along the edge, which touches the edge only at that corner and has no open edge facing the ledge,
        # so its portal is one of theirs and still admits the step. The strip's long sides and the floor's edge step
        # across too, each from its end within reach of the other surface (a body leaves from any point of its edge).
        x = 220.0 + GAP
        v, a, b, c, d = (x, 230.0, 1.5), (x, 212.0, 1.5), (240.0, 212.0, 1.0), (240.0, 248.0, 0.8), (x, 248.0, 1.5)
        floor = [((v, b, c), WMO, 0), ((a, b, v), WMO, 0), ((v, c, d), WMO, 0)]
        ground = quad((200.0, 229.7, 1.5), (220.0, 229.7, 1.5), (220.0, 230.3, 1.5), (200.0, 230.3, 1.5))
        mesh, radius, stats = portals(ground + floor)
        self.check(mesh, radius)
        (step,) = [f for f in mesh.falls if f.start[:2] == (220.0, 230.0)]  # the strip's end, facing v
        self.assertEqual(stats["star"], 1)
        self.assertNotEqual(mesh.portals[0].landing[0], step.end_tri)
        self.assertIn(mesh.falls.index(step), mesh_portals.admitted(mesh))

    def test_a_ramp_too_high_at_one_end_is_refused(self):
        # a floor rising from 1 yd to 3 yd along the gap: the step rows near its low end find landing edges whose far
        # ends rise more than a step over the ground, and are refused
        floor = quad((220.0 + GAP, 212.0, 1.0), (240.0, 212.0, 1.0), (240.0, 248.0, 3.0), (220.0 + GAP, 248.0, 3.0))
        floor = [(c, WMO, liquid) for c, _s, liquid in floor]
        mesh, radius, stats = portals(grid(200.0, 212.0, 220.0, 248.0) + floor)
        self.check(mesh, radius)
        self.assertGreater(stats["height"], 0)

    def test_an_exact_point_step_does_not_admit_an_overheight_raw_portal(self):
        source = quad((212, 212, 3), (218, 212, 3), (218, 224, 3), (212, 224, 3))
        ramp = quad((218.2, 212, 4.99), (224, 212, 4.99), (224, 224, 5.23), (218.2, 224, 5.23))
        mesh, _radius, stats = portals(source + ramp)
        # Both encoded rim ends are 5, but the raw ramp rises above 5 by Y212.5.
        self.assertGreater(stats["raw_height"], 0)
        self.assertEqual(mesh.portals, [])
        mesh.gates = []
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            encoded = mesh_gen_test.mesh_gen.encode_all({RC: mesh}, 0, root / "bake")[RC]
            mesh_gen_test.decode({(0, *RC): zlib.compress(encoded.raw)}, root, {(0, *RC): zlib.compress(encoded.far)})
            probe = root / "probe.lua"
            probe.write_text("""package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local ns = env.load()
env.unpack(arg[1])
local start = {x=218, y=212+2/15,z=3}
for _, y in ipairs({212+5/15,212.6}) do
    local walk = assert(ns.Mesh.Walk(0, start, {x=218.2, y=y, z=5}, {}))
    local steps = 0
    for _, p in ipairs(walk.points) do
        if p.link and not p.fall then
            assert(p.y < 212.5, "step lands above the raw threshold")
            steps = steps + 1
        end
    end
    assert(steps == 1, "walk must use the certified point step")
end
""")
            subprocess.run(["luajit", "-joff", probe, root / "lua"], check=True)

    def test_a_gap_wider_than_the_reach_at_one_end_is_refused(self):
        # a floor whose edge leans away from the ground's: near its narrow end the steps reach, but the edge's far end
        # lies beyond the steps' radius of the ground's edge
        floor = quad((220.0 + GAP, 212.0, 1.0), (240.0, 212.0, 1.0), (240.0, 248.0, 1.0), (220.6, 248.0, 1.0))
        floor = [(c, WMO, liquid) for c, _s, liquid in floor]
        mesh, radius, stats = portals(grid(200.0, 212.0, 220.0, 248.0) + floor)
        self.check(mesh, radius)
        self.assertGreater(stats["width"], 0)

    def test_a_post_in_the_gap_walls_the_crossings_beside_it(self):
        # a thin post standing in the gap, as tall as the floor's height and the body: crossings within the body's
        # radius of it are refused
        post = (220.0, 229.0, 220.0 + GAP, 231.0)
        floor = grid(220.0 + GAP, 212.0, 240.0, 248.0, z=1.5, source=WMO)
        mesh, radius, stats = portals(grid(200.0, 212.0, 220.0, 248.0) + floor + box(*post, 8.0))
        self.check(mesh, radius, post)
        self.assertGreater(stats["walled"], 0)

    def test_a_step_onto_steep_ground_climbed_from_its_top_edge_is_one_way(self):
        # a floor 1 yd over the top edge of a face falling away from it at 55 degrees: stepping down onto the face is
        # a portal, but leaving the face by its top edge climbs it, so the portal is not two-way
        drop = 4.0 * math.tan(math.radians(55.0))
        face = quad((216.0, 212.0, -drop), (220.0, 212.0, 0.0), (220.0, 248.0, 0.0), (216.0, 248.0, -drop))
        floor = grid(220.0 + GAP, 212.0, 240.0, 248.0, z=1.0, source=WMO)
        mesh, radius, _stats = portals(face + floor)
        self.check(mesh, radius)
        down = [g for g in mesh.portals if mesh.cls[g.landing[0]] == mesh_in.STEEP]
        self.assertTrue(down)
        self.assertFalse(any(g.both for g in down))


if __name__ == "__main__":
    unittest.main()
