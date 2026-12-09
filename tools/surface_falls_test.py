"""Tests for tools/baker/surface_falls.cpp and surface_falls.py on synthetic raw triangle sets (no client data).

python3 -m unittest tools.surface_falls_test
"""

import math
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "baker"))
import mesh_in  # noqa: E402
import surface_build  # noqa: E402
import surface_falls  # noqa: E402
import surface_gen  # noqa: E402

from tools.baker import raw_extract  # noqa: E402
from tools.surface_gen_test import EAST, RC, box, grid, quad, write_rawtri  # noqa: E402

GROUND = grid(200.0, 200.0, 260.0, 260.0)


def falls(tris, east=None, east_contact_walls=()):
    """The tile's surface with its falls attached, its +Y neighbour's surface (when east gives that tile's raw
    triangles), the stage's radius and its statistics."""
    with tempfile.TemporaryDirectory() as work:
        raw, surf = Path(work) / "raw", Path(work) / "surf"
        tiles = {RC: tris} if east is None else {RC: tris, EAST: east}
        for rc, raw_tris in tiles.items():
            write_rawtri(surface_gen.tile_path(raw, 0, rc), raw_tris)
        paths = {rc: surf / "0" / f"{rc[0]:02d}_{rc[1]:02d}.surf" for rc in tiles}
        for rc, path in paths.items():
            path.parent.mkdir(parents=True, exist_ok=True)
            surface_build.build(raw, 0, rc, path)
        if east_contact_walls:
            write_rawtri(surface_gen.tile_path(raw, 0, EAST), east + list(east_contact_walls))
        out = Path(work) / "tile.falls"
        argv = [surface_build.binary(surface_falls.SOURCE), surf, raw, "0", str(RC[0]), str(RC[1]), out]
        printed = subprocess.run(argv, check=True, capture_output=True, text=True).stdout
        mesh = surface_build.read_surface(paths[RC], RC)
        surface_falls.attach(mesh, out)
        other = None if east is None else surface_build.read_surface(paths[EAST], EAST)
        radius = surface_falls.read(out)[0]
    return mesh, other, radius, {key: int(n) for key, n in (line.split() for line in printed.splitlines())}


def on_triangle(mesh, t, point):
    """Is the stored lattice point (steps) inside or on triangle t of mesh."""
    return mesh_in.contains(point, *(mesh.verts[v][:2] for v in mesh.tris[t]))


def inside(box, x, y):
    """Is (x, y) strictly inside the plan box (x0, y0, x1, y1)."""
    return box[0] < x < box[2] and box[1] < y < box[3]


class SurfaceFallTests(unittest.TestCase):
    def assert_stored_step(self, step, radius):
        """Check the step displacement at the lattice points that S3 encodes."""
        delta = tuple(b - a for a, b in zip(RC, step.end_tile, strict=True))
        dx, dy = (b - a - d * mesh_in.TILE_STEPS for a, b, d in zip(step.ledge, step.landing, delta, strict=True))
        self.assertLessEqual(math.hypot(dx, dy) / mesh_in.XY_STEPS, radius)
        self.assertLessEqual(abs(step.height), mesh_in.STEP_UP)

    def test_a_cliff_drops_off_each_side_onto_the_ground_its_walls_cut_back(self):
        # a block 8 yd high standing on wider ground: the build cuts the ground back from each wall by the body's
        # reach, and the top's open edge on each side falls onto that ground, past the edge
        mesh, _other, radius, stats = falls(GROUND + box(212.0, 212.0, 232.0, 248.0, 8.0))
        self.assertEqual(stats["falls"], len(mesh.falls))
        sides = set()
        for fall in mesh.falls:
            (sx, sy, sz), (ex, ey, ez) = fall.start, fall.end
            self.assertAlmostEqual(sz, 8.0, delta=0.25)
            self.assertAlmostEqual(ez, 0.0, delta=0.25)
            self.assertLessEqual(math.dist((sx, sy), (ex, ey)), radius)
            self.assertTrue(ex < 212.0 or ex > 232.0 or ey < 212.0 or ey > 248.0)  # off the block, not inside it
            self.assertGreaterEqual(fall.start_tri, 0)
            self.assertEqual((fall.end_tile, fall.kind, fall.cls), (RC, mesh_in.FALL, mesh_in.SAFE))
            self.assertAlmostEqual(mesh.height_at(fall.end_tri, *mesh.local(ex, ey)), 0.0, delta=0.25)
            self.assertTrue(on_triangle(mesh, fall.start_tri, fall.ledge))
            self.assertTrue(on_triangle(mesh, fall.end_tri, fall.landing))
            sides.add((round(ex - sx, 1), round(ey - sy, 1)))
        self.assertEqual(sides, {(0.4, 0.0), (-0.4, 0.0), (0.0, 0.4), (0.0, -0.4)})

        # Rounding the same top inward must still allow outward falls on every side.
        shifted, _other, _radius, _stats = falls(GROUND + box(212.03, 212.03, 232.03, 248.03, 8.0))
        self.assertEqual(len([move for move in shifted.falls if move.start[2] == 8.0]), 4)

    def test_a_floor_at_a_walls_foot_does_not_fall_through_the_wall(self):
        # a floor 5 yd over the ground that runs into a wall: past its edge at the wall's foot the ground lies within
        # reach below, but the body stands in the wall, so only the floor's open sides fall
        floor = grid(212.0, 212.0, 228.0, 248.0, z=5.0, source=raw_extract.SOURCE_WMO)
        wall = box(228.0, 212.0, 232.0, 248.0, 15.0, bottom=5.0)
        mesh, _other, _radius, stats = falls(GROUND + floor + wall)
        self.assertGreater(stats["walled"], 0)
        floor_falls = [fall for fall in mesh.falls if abs(fall.start[2] - 5.0) <= 0.25]
        self.assertTrue(floor_falls)
        for fall in floor_falls:  # none leaves the floor's edge at the wall, eastward
            self.assertLessEqual(fall.end[0], fall.start[0])

    def walled_edge(self, lintel_end):
        """One long floor edge, z 5: past its south half a ledge half a yard down, past its north half ground a yard
        and a half down, and over the edge's south part from y 212 to lintel_end a lintel just over a step above the
        floor (clear of the floor by more than the body's reach, so the floor stays one edge), where the body cannot
        leave the floor. The floor's one step, as (start, end)."""
        floor = quad(
            (212.0, 212.0, 5.0),
            (228.0, 212.0, 5.0),
            (228.0, 248.0, 5.0),
            (212.0, 248.0, 5.0),
            source=raw_extract.SOURCE_WMO,
        )
        south = box(228.2, 212.0, 240.0, 228.0, 4.5)
        north = box(228.2, 228.0, 240.0, 248.0, 3.5)
        lintel = box(228.45, 212.0, 240.0, lintel_end, 9.0, bottom=7.01)
        mesh, _other, radius, stats = falls(GROUND + floor + south + north + lintel)
        self.assertGreater(stats["walled"], 0)
        steps = [fall for fall in mesh.falls if fall.kind == mesh_in.STEP and abs(fall.start[2] - 5.0) <= 0.25]
        self.assertEqual(len(steps), 1)
        self.assertAlmostEqual(steps[0].start[0], 228.0, delta=0.1)
        self.assert_stored_step(steps[0], radius)
        return steps[0].start, steps[0].end

    def test_a_walled_contact_leaves_the_next_one_along_the_edge(self):
        # the lintel runs on past the ledge by more than the body's reach, so no point of the edge clear of it meets
        # the ledge: the walled ledge is the highest contact, and the edge still steps down onto the open ground
        _start, (_ex, ey, ez) = self.walled_edge(228.6)
        self.assertGreater(ey, 228.0)
        self.assertAlmostEqual(ez, 3.5, delta=0.25)

    def test_a_walled_contact_is_reached_from_the_edge_clear_of_the_wall(self):
        # the lintel ends with the ledge: the ledge's nearest point to the edge's midpoint lies under the lintel, but
        # from the edge just north of the lintel the body still meets the ledge's corner within reach, so the edge
        # steps onto the highest contact from there
        _start, (_ex, ey, ez) = self.walled_edge(228.0)
        self.assertLessEqual(ey, 228.0)
        self.assertAlmostEqual(ez, 4.5, delta=0.25)

    def test_a_step_skips_ground_the_walk_reaches_about_the_edges_end(self):
        # an L of floor, z 5: the edge along y 228 from x 212 to 228 faces a floor a yard down across a gap within
        # reach, and at its east end the L's other arm runs on past the edge's line. That arm is the same floor the
        # walk reaches turning about the corner, so every edge along y 228 steps down onto the lower floor
        upper = grid(212.0, 228.0, 228.0, 248.0, z=5.0, source=raw_extract.SOURCE_WMO)
        upper += grid(228.0, 212.0, 240.0, 248.0, z=5.0, source=raw_extract.SOURCE_WMO)
        lower = quad(
            (212.0, 212.0, 4.0),
            (227.6, 212.0, 4.0),
            (227.6, 227.7, 4.0),
            (212.0, 227.7, 4.0),
            source=raw_extract.SOURCE_WMO,
        )
        mesh, _other, _radius, _stats = falls(GROUND + upper + lower)
        along = []
        for t, tri in enumerate(mesh.tris):
            for e in range(3):
                a, b = (mesh.world(v) for v in (tri[e], tri[(e + 1) % 3]))
                level = abs(a[2] - 5.0) < 0.25
                if mesh.adj[t][e] < 0 and level and abs(a[1] - 228.0) < 0.1 and abs(b[1] - 228.0) < 0.1:
                    along.append((t, e))
        self.assertTrue(along)
        steps = {(f.start_tri, f.edge): f for f in mesh.falls if f.kind == mesh_in.STEP}
        for t, e in along:
            self.assertIn((t, e), steps)
            self.assertAlmostEqual(steps[t, e].end[2], 4.0, delta=0.25)

    def test_a_drop_within_a_step_is_walked(self):
        mesh, _other, _radius, stats = falls(GROUND + box(212.0, 212.0, 232.0, 248.0, 1.5))
        self.assertEqual((mesh.falls, stats["falls"]), ([], 0))

    def test_a_slope_below_an_exact_two_yard_raw_rim_is_a_fall(self):
        # The two-yard contour is under the slab's head clearance. The closest
        # carved low support sits 2.03128 yd below the slab even though their
        # encoded endpoints differ by exactly two yards.
        top = quad((212.0, 212.0, 8.5), (230.0, 212.0, 8.5), (230.0, 241.2, 8.5), (212.0, 241.2, 8.5))
        low = quad((230.0, 212.0, 6.5), (250.0, 212.0, -2.5), (250.0, 241.2, -3.96), (230.0, 241.2, 6.5))
        mesh, _other, _radius, _stats = falls(top + low)
        self.assertEqual({(f.kind, round(f.height, 9)) for f in mesh.falls}, {(mesh_in.FALL, 2.0)})

    def test_alternate_fall_does_not_snap_uphill_from_a_level_steep_edge(self):
        # The cooked ramp's bottom is on Y220. The surface snap can propose a point one lattice row uphill
        # when proving a raw contact to the sliver of floor immediately below it.
        ramp = quad(
            (227.8, 220.033, 4),
            (230.2, 220.033, 4),
            (230.233, 223.733, 9.585),
            (227.833, 223.733, 9.585),
        )
        floor = quad(
            (227.7, 218.723, 1.8),
            (230.3, 218.723, 1.8),
            (230.3, 219.723, 1.8),
            (227.7, 219.723, 1.8),
        )
        mesh, _other, _radius, _stats = falls(ramp + floor)
        departures = [f for f in mesh.falls if f.kind == mesh_in.FALL and f.end[1] < 220]
        self.assertTrue(departures)
        self.assertTrue(all(move.start[1] <= 220 for move in departures))

    def test_raw_step_on_a_slope_takes_priority_over_a_proved_fall(self):
        top = quad((212, 218, 5.12), (215, 218, 5.12), (215, 220, 5.12), (212, 220, 5.12))
        slope = quad(
            (212.099, 220.251, 2.989),
            (214.980, 220.251, 3.172),
            (214.980, 223.251, 3.152),
            (212.099, 223.251, 2.787),
        )
        mesh, _other, radius, _stats = falls(top + slope)
        uphill = [f for f in mesh.falls if f.kind == mesh_in.STEP and f.start[1] >= 220.39 and f.height < 0]
        self.assertEqual(len(uphill), 1)
        reverse = [f for f in mesh.falls if (f.start_tri, f.end_tri) == (uphill[0].end_tri, uphill[0].start_tri)]
        self.assertEqual([move.kind for move in reverse], [mesh_in.STEP])
        self.assert_stored_step(reverse[0], radius)

    def test_step_and_fall_to_the_same_ground_vertex_store_only_the_step(self):
        def deck(x0, x1, y0, y1, z):
            return quad((x0, y0, z), (x1, y0, z), (x1, y1, z), (x0, y1, z))

        # The middle deck has two raw elevations either side of the step threshold.
        # Both landings snap to the same vertex in its shared-edge ground fan.
        top = deck(212, 218, 216, 220, 5.12)
        middle = deck(212, 215, 220.333, 224, 3.05) + deck(215, 218, 220.333, 224, 3.20)
        # The disk hits the middle deck before it can land on the lower deck from the north rim.
        lower = deck(205, 230, 220.5, 232, 0)
        mesh, _other, _radius, _stats = falls(top + middle + lower)
        north = [move for move in mesh.falls if move.start[:2] == (215, 220)]
        self.assertEqual([(move.kind, move.end[2]) for move in north], [(mesh_in.STEP, 3)])
        self.assertTrue(
            any(move.kind == mesh_in.FALL and move.start[2] == 5 and move.end[2] == 0 for move in mesh.falls)
        )

    def test_intervening_deck_blocks_ordinary_and_step_converted_falls(self):
        def deck(x0, x1, y0, y1, z):
            return quad((x0, y0, z), (x1, y0, z), (x1, y1, z), (x0, y1, z))

        top = deck(212, 218, 216, 220, 5.12)
        low = deck(205, 230, 220.5, 232, 0)
        near = deck(208, 222, 220.333, 224, 3.05)
        # The ramp intersects the disk during the drop even though its far end
        # is higher than the departure.
        ramp = quad((208, 220.333, 3.4), (220, 220.333, 3.2), (220, 226, 5.6), (208, 226, 5.8))
        scenarios = (
            ("open", low, [], mesh_in.FALL),
            ("flat deck", low, deck(208, 222, 220.333, 224, 3.4), mesh_in.STEP),
            ("ramp", low, ramp, mesh_in.STEP),
            ("clear on the right", low, deck(210, 214, 220.333, 224, 3.4), mesh_in.FALL),
            ("open converted", near, [], mesh_in.FALL),
            ("converted under deck", near, deck(208, 222, 220.18, 220.27, 4.2), mesh_in.STEP),
        )
        for name, landing, obstruction, kind in scenarios:
            with self.subTest(scenario=name):
                mesh, _other, _radius, _stats = falls(top + landing + obstruction)
                north = [move for move in mesh.falls if move.start[:2] == (215, 220)]
                self.assertEqual([move.kind for move in north], [kind])

    def test_a_wall_crossing_the_middle_of_a_drop_blocks_it(self):
        top = quad((212, 216, 5.12), (218, 216, 5.12), (218, 220, 5.12), (212, 220, 5.12))
        lower = quad((205, 220.5, 0), (230, 220.5, 0), (230, 232, 0), (205, 232, 0))

        def wall(lo, hi, z0=2.6, z1=3.8):
            return quad(
                (lo, 220.25, z0),
                (hi, 220.25, z0),
                (hi, 220.25, z1),
                (lo, 220.25, z1),
                source=raw_extract.SOURCE_WMO,
            )

        for name, obstacle, expected in (
            ("open", [], [mesh_in.FALL]),
            ("mid-flight wall", wall(210, 220), []),
            ("clear to the side", wall(210, 212), [mesh_in.FALL]),
            ("wall above flight", wall(210, 220, 5.5, 6.1), [mesh_in.FALL]),
        ):
            with self.subTest(scenario=name):
                mesh, _other, _radius, _stats = falls(top + lower + obstacle)
                north = [move for move in mesh.falls if move.start[:2] == (215, 220)]
                self.assertEqual([move.kind for move in north], expected)

    def test_alternate_contacts_can_store_falls_beyond_the_step_height(self):
        top = quad((212, 212, 5.12), (218, 212, 5.12), (218, 224, 5.12), (212, 224, 5.12))
        slope = quad((218.35, 212, 2.67), (224, 212, 2.67), (224, 224, 3.31), (218.35, 224, 3.31))
        mesh, _other, _radius, _stats = falls(top + slope)
        (drop,) = [f for f in mesh.falls if f.kind == mesh_in.FALL]
        self.assertAlmostEqual(drop.start[1], 219.86666666666667)
        self.assertGreater(drop.height, mesh_in.STEP_UP)
        self.assertLess(drop.height, 2.01)

    def test_flat_gapped_platforms_step_or_fall_at_the_raw_threshold(self):
        for width in (0.35, 0.4):
            x = 218 + width
            far = quad((x, 212, 3), (224, 212, 3), (224, 224, 3), (x, 224, 3))
            for rise in (1.77, 2.0, 2.23):
                with self.subTest(width=width, rise=rise):
                    z = 3 + rise
                    near = quad((212, 212, z), (218, 212, z), (218, 224, z), (212, 224, z))
                    mesh, _other, radius, _stats = falls(near + far)
                    if rise <= mesh_in.STEP_UP:
                        self.assertEqual(
                            {(f.kind, f.height) for f in mesh.falls}, {(mesh_in.STEP, 2.0), (mesh_in.STEP, -2.0)}
                        )
                        for step in mesh.falls:
                            self.assert_stored_step(step, radius)
                    else:
                        self.assertTrue(mesh.falls)
                        self.assertEqual({f.kind for f in mesh.falls}, {mesh_in.FALL})
                        self.assertTrue(all(f.height > 0 for f in mesh.falls))

    def test_overheight_cooked_contact_does_not_hide_the_lower_part_of_a_slope(self):
        floor = quad((212, 212, 3), (218, 212, 3), (218, 215, 3), (212, 215, 3))
        for low, expected in ((4.84, 3), (5.03, 0)):
            with self.subTest(low=low):
                ramp = quad((218.35, 212, low), (224, 212, low), (224, 215, 5.15), (218.35, 215, 5.15))
                mesh, _other, radius, _stats = falls(floor + ramp)
                climbs = [f for f in mesh.falls if f.kind == mesh_in.STEP and f.start[2] < f.end[2]]
                self.assertEqual(len(climbs), expected)
                for f in climbs:
                    self.assert_stored_step(f, radius)
                    self.assertLessEqual(low + (5.15 - low) * (f.end[1] - 212) / 3, 5)

    def test_coincident_and_partial_edges_preserve_only_legal_joins(self):
        for offset in (0, 3):
            for rise in (1.77, 2.0, 2.23):
                with self.subTest(offset=offset, rise=rise):
                    low = quad((212, 212, 3), (218, 212, 3), (218, 224, 3), (212, 224, 3))
                    z = 3 + rise
                    high = quad(
                        (218, 212 + offset, z),
                        (224, 212 + offset, z),
                        (224, 224 + offset, z),
                        (218, 224 + offset, z),
                    )
                    mesh, _other, _radius, _stats = falls(low + high)
                    if rise <= mesh_in.STEP_UP:
                        self.assertTrue(mesh.joins)
                    else:
                        self.assertFalse(mesh.joins)
                        self.assertEqual({f.kind for f in mesh.falls}, {mesh_in.FALL})

    def test_a_gap_narrower_than_the_body_is_not_fallen_through(self):
        # a floor 5 yd over the ground with one square hole: a hole 0.6 yd across leaves no point a body of radius
        # 0.389 yd can stand over clear of its rim, so its edges fall nowhere; a hole 1.2 yd across keeps its falls.
        # The floor's outer sides fall either way.
        for side, narrow in ((0.6, True), (1.2, False)):
            hole = (220.0, 220.0, 220.0 + side, 220.0 + side)
            floor = grid(220.0 - 4 * side, 220.0 - 4 * side, 220.0 + 5 * side, 220.0 + 5 * side, z=5.0, step=side)
            floor = [tri for tri in floor if not inside(hole, *(sum(c[k] for c in tri[0]) / 3 for k in (0, 1)))]
            mesh, _other, _radius, stats = falls(GROUND + floor)
            rim = (hole[0] - 0.01, hole[1] - 0.01, hole[2] + 0.01, hole[3] + 0.01)
            through = [f for f in mesh.falls if f.kind == mesh_in.FALL and inside(rim, *f.start[:2])]
            outer = [f for f in mesh.falls if f.kind == mesh_in.FALL and f not in through]
            self.assertTrue(outer)
            self.assertEqual((through == [], stats["narrow_gap"] > 0), (narrow, narrow))

    def test_a_drop_that_hurts_is_counted_not_baked(self):
        mesh, _other, _radius, stats = falls(GROUND + box(212.0, 212.0, 232.0, 248.0, mesh_in.FALL_SAFE + 1))
        self.assertEqual((mesh.falls, stats["falls"]), ([], 0))
        self.assertGreater(stats["beyond_safe"], 0)

    def test_a_steep_faces_uphill_edge_does_not_fall(self):
        # a 55 degree face rising eastward to a sheer drop: walking off its top edge would mean climbing the face
        # (Mesh.Descends), so that edge has no fall, while the cliff beside it, on flat ground, does
        rise = 6.0 * math.tan(math.radians(55.0))
        face = quad((212.0, 220.0, 0.0), (218.0, 220.0, rise), (218.0, 240.0, rise), (212.0, 240.0, 0.0))
        drop = quad((218.0, 220.0, rise), (218.0, 220.0, 0.0), (218.0, 240.0, 0.0), (218.0, 240.0, rise))
        mesh, _other, _radius, stats = falls(GROUND + face + drop)
        self.assertGreater(stats["uphill"], 0)
        self.assertEqual([f for f in mesh.falls if f.start[0] > 217.0 and f.end[0] > f.start[0]], [])

    def test_a_steep_ledge_is_left_only_below_its_midpoint(self):
        # a 55 degree ramp rising northward with a floor beside its upper half, a yard above the ramp's side edge at its
        # midpoint: reaching the floor means walking up the steep edge, so the edge
        # has no step onto it (Mesh.Descends)
        rise = 4.0 * math.tan(math.radians(55.0))
        ramp = quad((212.0, 220.0, 0.0), (218.0, 220.0, 0.0), (218.0, 224.0, rise), (212.0, 224.0, rise))
        floor = grid(204.0, 223.0, 212.0, 232.0, z=rise / 2 + 1.0, source=raw_extract.SOURCE_WMO)
        mesh, _other, _radius, _stats = falls(GROUND + ramp + floor)
        onto = [f for f in mesh.falls if mesh.cls[f.start_tri] == mesh_in.STEEP and f.end[2] > f.start[2]]
        self.assertEqual(onto, [])

    def test_a_steep_ledge_is_stored_where_the_body_leaves_it(self):
        # a 55 degree ramp rising northward with a floor half a yard up beside only the low part of its east edge (that
        # edge's piece runs 1.5 to 5.5 yd up, its midpoint 3.5): the body slides down the ramp and leaves that edge
        # below the floor's north end, 2.1 yd up, so the fall's ledge is stored there. A ledge stored at the midpoint
        # would ask the route to stand higher on the ramp than any point the fall leaves from, and a route that
        # reaches the ramp only lower would lose the fall
        rise = 4.0 * math.tan(math.radians(55.0))
        ramp = quad((212.0, 220.0, 0.0), (218.0, 220.0, 0.0), (218.0, 224.0, rise), (212.0, 224.0, rise))
        floor = quad(
            (218.2, 212.0, 0.5), (226.0, 212.0, 0.5), (226.0, 221.5, 0.5), (218.2, 221.5, 0.5), raw_extract.SOURCE_WMO
        )
        mesh, _other, _radius, _stats = falls(GROUND + ramp + floor)
        onto = [f for f in mesh.falls if mesh.cls[f.start_tri] == mesh_in.STEEP and abs(f.end[2] - 0.5) <= 0.25]
        self.assertEqual(len(onto), 1)
        fall = onto[0]
        corners = [mesh.verts[v] for v in mesh.tris[fall.start_tri]]
        self.assertTrue(on_triangle(mesh, fall.start_tri, fall.ledge))
        ledge = float(surface_falls.stored_height(corners, mesh.z_base, fall.ledge))
        self.assertLessEqual(ledge, 1.5 * math.tan(math.radians(55.0)) + 0.1)
        self.assertAlmostEqual(fall.height, ledge - 0.5, delta=0.25)

    def test_a_steep_ledge_is_stored_below_its_midpoint_when_the_landing_runs_alongside(self):
        # a 55 degree ramp rising northward with a floor half a yard up alongside its east edge: the floor is as near
        # the edge's midpoint as any point below it, so the contact nearest the midpoint is level with it, but a body
        # on the ramp slides down the edge and meets the floor lower too. The ledge is stored at the lowest point of
        # the edge that still meets the floor, below the midpoint, so a route that reaches the ramp below the
        # midpoint still takes the fall
        rise = 4.0 * math.tan(math.radians(55.0))
        ramp = quad((212.0, 220.0, 0.0), (218.0, 220.0, 0.0), (218.0, 224.0, rise), (212.0, 224.0, rise))
        floor = quad(
            (218.2, 212.0, 0.5), (226.0, 212.0, 0.5), (226.0, 230.0, 0.5), (218.2, 230.0, 0.5), raw_extract.SOURCE_WMO
        )
        mesh, _other, radius, _stats = falls(GROUND + ramp + floor)
        onto = [f for f in mesh.falls if mesh.cls[f.start_tri] == mesh_in.STEEP and abs(f.end[2] - 0.5) <= 0.25]
        self.assertTrue(onto)
        for fall in onto:
            corners = [mesh.verts[v] for v in mesh.tris[fall.start_tri]]
            a, b = corners[fall.edge], corners[(fall.edge + 1) % 3]
            mid = surface_falls.stored_height(corners, mesh.z_base, ((a[0] + b[0]) / 2, (a[1] + b[1]) / 2))
            ledge = surface_falls.stored_height(corners, mesh.z_base, fall.ledge)
            self.assertLess(float(ledge), float(mid) - 0.25)
            plan = math.hypot(fall.landing[0] - fall.ledge[0], fall.landing[1] - fall.ledge[1]) / mesh_in.XY_STEPS
            self.assertLessEqual(plan, radius + 0.1)

    def test_a_steep_ledge_step_is_judged_from_where_the_body_leaves_it(self):
        # a 55 degree ramp rising northward with a floor 3.9 yd up beside only the low end of one of its side edge's
        # pieces (1.5 to 2.5 yd, stored at its midpoint, 2.0): the body reaches the floor leaving the edge at its low
        # end, a 2.4 yd riser, though the stored ledge is within a step of the floor
        rise = 4.0 * math.tan(math.radians(55.0))
        ramp = quad((212.0, 220.0, 0.0), (218.0, 220.0, 0.0), (218.0, 224.0, rise), (212.0, 224.0, rise))
        floor = quad(
            (218.2, 212.0, 3.9), (226.0, 212.0, 3.9), (226.0, 220.7, 3.9), (218.2, 220.7, 3.9), raw_extract.SOURCE_WMO
        )
        mesh, _other, _radius, _stats = falls(GROUND + ramp + floor)
        steps = [f for f in mesh.falls if mesh.cls[f.start_tri] == mesh_in.STEEP and f.kind == mesh_in.STEP]
        self.assertEqual([f for f in steps if f.end[2] > 3.0], [])

    def test_snapped_step_does_not_move_its_departure_up_a_steep_ledge(self):
        # The narrow landing at x=230.790 only encodes within reach uphill of the chosen contact.
        # Move it one plan step closer for a control whose downhill departure does encode.
        ramp = quad((227.8, 220, 0), (230.2, 220, 0), (230.615, 223.7, 5.585), (228.215, 223.7, 5.585))
        for x, expected in ((230.790, 0), (230.723, 1)):
            with self.subTest(x=x):
                landing = quad(
                    (x, 220.656, 3.264),
                    (x + 0.7, 220.656, 3.264),
                    (x + 0.7, 221.165, 3.264),
                    (x, 221.165, 3.264),
                    raw_extract.SOURCE_WMO,
                )
                mesh, _other, radius, _stats = falls(ramp + landing)
                steps = [f for f in mesh.falls if f.kind == mesh_in.STEP and mesh.cls[f.start_tri] == mesh_in.STEEP]
                self.assertEqual(len(steps), expected)
                for step in steps:
                    self.assert_stored_step(step, radius)
                    self.assertAlmostEqual(step.height, -2.0)

    def test_a_fall_lands_in_the_neighbouring_tile_by_its_own_numbering(self):
        # a block whose +Y side stands just short of the tile border: its fall that way lands on the next tile's
        # ground, attached to that tile's triangle in that tile's numbering
        edge = mesh_in.tile_origin(EAST)[1]
        tris = grid(200.0, edge - 40.0, 260.0, edge) + box(212.0, edge - 20.0, 232.0, edge - 0.2, 8.0)
        mesh, other, _radius, stats = falls(tris, grid(200.0, edge, 260.0, edge + 40.0))
        across = [f for f in mesh.falls if f.end_tile == EAST]
        self.assertEqual((stats["falls_cross_tile"], {f.kind for f in across}), (len(across), {mesh_in.FALL}))
        self.assertTrue(across)
        for fall in across:
            self.assertGreater(fall.end[1], edge)
            self.assertAlmostEqual(other.height_at(fall.end_tri, *other.local(*fall.end[:2])), 0.0, delta=0.25)
            self.assertTrue(on_triangle(other, fall.end_tri, fall.landing))

    def test_a_step_across_an_unjoined_edge_links_both_ways(self):
        # ground and a floor 1.5 yd above it, one lattice step apart: the build joins no edge across the gap, so the
        # stage links each side's edge to the other by a step, down from the floor and up onto it
        floor = grid(220.0 + 1 / mesh_in.XY_STEPS, 212.0, 240.0, 248.0, z=1.5, source=raw_extract.SOURCE_WMO)
        mesh, _other, radius, stats = falls(grid(200.0, 212.0, 220.0, 248.0) + floor)
        self.assertEqual((stats["falls"], stats["steps"]), (0, len(mesh.falls)))
        heights = set()
        for step in mesh.falls:
            (sx, sy, _sz), (ex, ey, _ez) = step.start, step.end
            self.assertEqual((step.kind, step.cls, step.end_tile), (mesh_in.STEP, mesh_in.SAFE, RC))
            self.assertAlmostEqual(step.cost, math.dist((sx, sy), (ex, ey)))
            self.assertLessEqual(step.cost, radius)
            self.assertTrue(on_triangle(mesh, step.start_tri, step.ledge))
            self.assertTrue(on_triangle(mesh, step.end_tri, step.landing))
            heights.add(round(step.height, 1))
        self.assertEqual(heights, {1.5, -1.5})

    def test_a_raw_wall_between_same_height_floors_blocks_steps_both_ways(self):
        # The body probe at step height misses this thin wall. Neither flat step can cross the wall's face.
        near = quad((212, 212, 5), (218, 212, 5), (218, 224, 5), (212, 224, 5), source=raw_extract.SOURCE_WMO)
        far = quad((218.4, 212, 5), (224, 212, 5), (224, 224, 5), (218.4, 224, 5), source=raw_extract.SOURCE_WMO)
        wall = quad(
            (218.2, 210, 5), (218.2, 226, 5), (218.2, 226, 6.5), (218.2, 210, 6.5), source=raw_extract.SOURCE_WMO
        )
        unobstructed, _other, radius, _stats = falls(near + far)
        blocked, _other, _radius, stats = falls(near + far + wall)
        self.assertEqual(
            {(step.start[0], step.end[0]) for step in unobstructed.falls}, {(218.0, 218.4), (218.4, 218.0)}
        )
        for step in unobstructed.falls:
            self.assertEqual(step.kind, mesh_in.STEP)
            self.assert_stored_step(step, radius)
        self.assertEqual(blocked.falls, [])
        self.assertGreater(stats.get("blocked_encoded_step", 0), 0)

    def test_a_rounding_lip_cannot_hide_a_wall_above_the_higher_floor(self):
        # Over the step, the body has the clearance interval of the higher floor.
        # Using the lower, interpolated feet for its ceiling empties the clearance band near that landing.
        for height in (5.0, 5.20):
            with self.subTest(height=height):
                near = quad((212, 212, height), (218, 212, height), (218, 224, height), (212, 224, height))
                # This distant floor holds the lattice base at Z3 when both comparison
                # platforms are raised. The platforms stay within the true 2 yd step.
                anchor = quad((245, 212, 3), (250, 212, 3), (250, 224, 3), (245, 224, 3))
                low = height - 2.0
                far = quad((218.4, 212, low), (224, 212, low), (224, 224, low), (218.4, 224, low))
                wall = quad(
                    (218.37, 210, 5.05),
                    (218.37, 226, 5.05),
                    (218.37, 226, 6.90),
                    (218.37, 210, 6.90),
                    source=raw_extract.SOURCE_WMO,
                )
                clear, _other, _radius, _stats = falls(near + far + anchor)
                blocked, _other, _radius, _stats = falls(near + far + anchor + wall)
                self.assertEqual({step.height for step in clear.falls if step.kind == mesh_in.STEP}, {2.0, -2.0})
                self.assertFalse(any(step.kind == mesh_in.STEP for step in blocked.falls))

    def test_a_cross_tile_step_checks_walls_past_the_surface_build_margin(self):
        edge = mesh_in.TILE * 2
        # Only one vertex touches the tile border so this departure uses a step and not a seam.
        near = [(((212, edge - 0.2, 5), (224, edge - 6, 5), (224, edge, 5)), raw_extract.SOURCE_WMO, 0)]
        far = quad((212, edge + 0.5, 5), (224, edge + 0.5, 5), (224, edge + 6, 5), (212, edge + 6, 5))
        wall = quad(
            (210, edge + 0.45, 5),
            (226, edge + 0.45, 5),
            (226, edge + 0.45, 6.5),
            (210, edge + 0.45, 6.5),
            source=raw_extract.SOURCE_WMO,
        )
        clear, _other, radius, _stats = falls(near, far)
        blocked, _other, _radius, _stats = falls(near, far + wall)
        steps = [f for f in clear.falls if f.kind == mesh_in.STEP and f.end_tile == EAST]
        self.assertTrue(steps)
        for step in steps:
            self.assert_stored_step(step, radius)
        self.assertFalse(any(f.kind == mesh_in.STEP and f.end_tile == EAST for f in blocked.falls))

    def test_a_cross_tile_contact_loads_neighbor_walls_along_its_body_halo(self):
        edge = mesh_in.TILE * 2
        near = [(((212, edge - 0.2, 5), (224, edge - 6, 5), (224, edge, 5)), raw_extract.SOURCE_WMO, 0)]
        far = quad((212, edge + 0.3, 5), (224, edge + 0.3, 7.03), (224, edge + 6, 7.03), (212, edge + 6, 5))
        wall = quad(
            (210, edge + 0.65, 5),
            (226, edge + 0.65, 5),
            (226, edge + 0.65, 10),
            (210, edge + 0.65, 10),
            source=raw_extract.SOURCE_WMO,
        )
        # Hold the cooked contact fixed to exercise the raw collision pass independently of surface carving.
        clear, _other, radius, _stats = falls(near, far)
        blocked, _other, _radius, _stats = falls(near, far, east_contact_walls=wall)
        self.assertLess(radius, 0.65)
        self.assertEqual(sum(f.kind == mesh_in.STEP and f.end_tile == EAST for f in clear.falls), 2)
        self.assertEqual(sum(f.kind == mesh_in.STEP and f.end_tile == EAST for f in blocked.falls), 1)

    def test_a_step_up_a_stair_is_not_walled_by_the_next_tread(self):
        # ground, a tread a yard up one lattice step east of it, and the next tread's riser, 1 to 2.5 yd up, starting
        # just within the body's radius of the point past the ground's edge: the riser stands in the body over the
        # ground but under a step over the first tread, where a step up lifts the body, so the ground steps up onto
        # the tread as the tread steps down onto it
        x0 = 220.0 + surface_gen.RADIUS + 0.5 / mesh_in.XY_STEPS
        tread = grid(220.0 + 1 / mesh_in.XY_STEPS, 212.0, 240.0, 248.0, z=1.0, source=raw_extract.SOURCE_WMO)
        stair = tread + box(x0, 212.0, 240.0, 248.0, 2.5, bottom=1.0)
        mesh, _other, _radius, _stats = falls(grid(200.0, 212.0, 220.0, 248.0) + stair)
        heights = {round(step.height, 1) for step in mesh.falls if step.kind == mesh_in.STEP and step.start[2] < 1.5}
        self.assertEqual(heights, {1.0, -1.0})

    def test_an_edge_steps_onto_each_floor_in_reach(self):
        # ground whose east edge looks onto two slabs a yard up, a yard apart along the edge: each is a floor the body
        # can step onto from that edge, so the edge keeps a step onto each, not only onto the better one. With a 55
        # degree slope rising off both slabs' far ends they share edges through steep ground, which the walk does not
        # climb, so they stay two floors
        x0 = 220.0 + 1 / mesh_in.XY_STEPS
        north = grid(x0, 212.0, 240.0, 229.5, z=1.0, source=raw_extract.SOURCE_WMO)
        south = grid(x0, 230.5, 240.0, 248.0, z=1.0, source=raw_extract.SOURCE_WMO)
        top = 1.0 + 4.0 * math.tan(math.radians(55.0))
        slope = quad((240.0, 212.0, 1.0), (244.0, 212.0, top), (244.0, 248.0, top), (240.0, 248.0, 1.0))
        for extra in ([], slope):
            with self.subTest(slope=bool(extra)):
                mesh, _other, _radius, _stats = falls(grid(200.0, 212.0, 220.0, 248.0) + north + south + extra)
                sides = {}
                for f in mesh.falls:
                    if f.kind == mesh_in.STEP and f.start[2] < 0.5:
                        sides.setdefault((f.start_tri, f.edge), set()).add(f.end[1] > 230.0)
                self.assertIn({False, True}, sides.values())

    def test_an_edge_steps_onto_each_slope_in_reach(self):
        # ground whose east edge looks down onto two 55 degree slopes half a yard below it, a yard apart along the edge:
        # the body slides off each onto different ground, so the edge keeps a step onto each, not only onto the better
        x0 = 220.0 + 1 / mesh_in.XY_STEPS
        drop = 2.0 * math.tan(math.radians(55.0))

        def slope(y0, y1):
            return quad((x0, y0, 0.5), (x0 + 2.0, y0, 0.5 - drop), (x0 + 2.0, y1, 0.5 - drop), (x0, y1, 0.5))

        mesh, _other, _radius, _stats = falls(
            grid(200.0, 212.0, 220.0, 248.0, z=1.0) + slope(212.0, 229.5) + slope(230.5, 248.0)
        )
        sides = {}
        for f in mesh.falls:
            if mesh.cls[f.start_tri] != mesh_in.STEEP and mesh.cls[f.end_tri] == mesh_in.STEEP:
                sides.setdefault((f.start_tri, f.edge), set()).add(f.end[1] > 230.0)
        self.assertIn({False, True}, sides.values())


if __name__ == "__main__":
    unittest.main()
