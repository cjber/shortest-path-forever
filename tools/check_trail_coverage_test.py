"""The trail coverage check must pass on the shipped maps and fail when its allowance is tightened."""

import hashlib
import math
import os
import subprocess
import unittest
from pathlib import Path
from types import SimpleNamespace

if __package__:
    from .baker.walk_reach import WalkReach
    from .gen_trail_provenance import CityMesh, Collision, Surface, inside_window, nav, require_continent
else:
    from baker.walk_reach import WalkReach
    from gen_trail_provenance import CityMesh, Collision, Surface, inside_window, nav, require_continent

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
    def test_every_dropped_record_is_a_pinned_trail_record(self):
        table = (ROOT / "tools/trail_provenance.tsv").read_text()
        self.assertIn(hashlib.sha256((ROOT / "tools/RoadTrails.lua").read_bytes()).hexdigest(), table)
        script = """
local trails = assert(loadfile("tools/RoadTrails.lua"))()
for row in io.lines("tools/trail_provenance.tsv") do
    if row:sub(1, 1) ~= "#" then
        local map, cluster, key = row:match("^(%d)\\t(%d+)\\t(%S+)")
        local chunk, found = trails[tonumber(map)][tonumber(cluster) + 1], false
        for i = 1, #chunk, 6 do
            found = found or chunk:sub(i, i + 5) == key
        end
        assert(found, row)
    end
end
"""
        subprocess.run(["luajit", "-e", script], cwd=ROOT, check=True)

    def test_shipped_nav_is_within_the_allowance(self):
        self.assertEqual(check("Darnassus").returncode, 0)

    def test_a_zero_allowance_fails(self):
        result = check("Darnassus", SPF_TRAIL_ALLOW_STRICT="1")
        self.assertEqual(result.returncode, 1)
        self.assertRegex(result.stderr, r"Darnassus: \d+ failing samples \(allowance 0\)")


class ProvenanceTest(unittest.TestCase):
    """A sealed floor at z 59.5 under a two-way street at z 95.25, at one XY."""

    def setUp(self):
        self.mesh = CityMesh.__new__(CityMesh)
        self.mesh.possible, self.mesh.possible_back = [-math.inf, math.inf], [math.inf, -math.inf]
        self.mesh.out, self.mesh.back = [-math.inf, math.inf], [math.inf, -math.inf]
        low, street = (Surface(800 + n, n, [], {}, True) for n in (0, 1))
        self.mesh.at = lambda x, y: [(low, 59.5), (street, 95.25)]
        self.mesh.collision = SimpleNamespace(floors=lambda x, y: [59.4, 94.4])

    def result(self):
        return self.mesh.classify(self.mesh.hits(59.5, [(0, 0)]), {(0, 0)})

    def test_a_sealed_height_under_a_street_is_dropped(self):
        self.assertEqual(self.result(), ("dropped", "800,59.50"))

    def test_a_way_in_or_a_way_out_is_counted(self):
        self.mesh.possible[0] = 59.5
        self.assertIn("open", self.result()[1])
        self.mesh.possible[0], self.mesh.possible_back[0] = -math.inf, 59.5
        self.assertIn("open", self.result()[1])

    def test_a_sealed_height_with_no_two_way_street_is_counted(self):
        self.mesh.back[1] = math.inf
        self.assertIn("no street", self.result()[1])

    def test_a_record_needs_a_surface_over_every_centre_it_came_from(self):
        at = self.mesh.at
        self.mesh.at = lambda x, y: at(x, y) if x == 0 else []
        self.assertTrue(self.mesh.hits(59.5, [(0, 0)]))
        self.assertFalse(self.mesh.hits(59.5, [(0, 0), (4, 0)]))
        self.assertFalse(self.mesh.hits(75, [(0, 0)]))

    def test_a_drop_disc_leaving_the_window_is_not_inside_it(self):
        self.assertFalse(inside_window((-0.25, -15, 75), 0.5, {(32, 32)}))
        self.assertTrue(inside_window((-1, -15, 75), 0.5, {(32, 32)}))

    def test_a_complete_crop_can_hide_an_entrance(self):
        for bounds in ({"rows": [47, 50], "cols": None}, {"rows": None, "cols": [29, 33]}):
            with self.assertRaisesRegex(ValueError, "uncropped"):
                require_continent(bounds)


class JoinWalksTest(unittest.TestCase):
    """Sealed ground 0, a steep face 1 that players reach only up to z 2, and a ledge 2 that nothing reaches."""

    def opens(self, walks, face=1):
        mesh = CityMesh.__new__(CityMesh)
        mesh.walk = WalkReach()
        mesh.walk.parent.extend([-1] * 3)
        mesh.walk.steep.extend([0, 1, 0])
        points = [(0, 0, 0), (1, 0, face), (2, 0, 5)]
        mesh.surfaces = [Surface(n, n, [p], {}, True) for n, p in enumerate(points)]
        mesh.outline = lambda s: s.pts
        mesh.near = lambda x, y, radius: [(s, s.pts[0]) for s in mesh.surfaces]
        pairs = [(points[a], points[b]) for a, b in walks]
        mesh.collision = SimpleNamespace(walks=lambda a, b: (a, b) in pairs)
        mesh.entrances, mesh.exits = [(1, 2)], []
        mesh.limits()
        self.assertTrue(mesh.enclosed(0))
        mesh.join_walks([0], 1)
        return not mesh.enclosed(0)

    def test_a_walk_from_a_height_players_reach_opens_it(self):
        self.assertTrue(self.opens([(1, 0)]))
        self.assertFalse(self.opens([(1, 0)], face=3))

    def test_a_walk_out_to_ground_with_no_way_back_does_not(self):
        self.assertFalse(self.opens([(0, 1)]))

    def test_a_way_in_over_other_sealed_ground_opens_it(self):
        self.assertTrue(self.opens([(1, 2), (2, 0)]))
        self.assertFalse(self.opens([(1, 2)]))


class CollisionTest(unittest.TestCase):
    def walks(self, floor, wall=lambda p, q, z, h: False):
        collision = Collision(None, 0)
        collision.floors, collision.wall = lambda x, y: floor(x), wall
        return collision.walks((0, 0, floor(0)[0]), (6, 0, floor(6)[0]))

    def test_a_walk_takes_player_steps_and_stops_at_higher_ones(self):
        self.assertTrue(self.walks(lambda x: [0 if x < 3 else 2]))
        self.assertFalse(self.walks(lambda x: [0 if x < 3 else 2.1]))

    def test_a_cliff_face_is_neither_a_slope_nor_a_step(self):
        for rise, walks in ((1.1, True), (1.3, False), (-1.8, True), (-1.9, False)):
            self.assertIs(self.walks(lambda x, rise=rise: [rise * x]), walks, rise)

    def test_a_steep_face_is_not_climbed_by_crossing_it_at_an_angle(self):
        collision = Collision(None, 0)
        collision.wall = lambda p, q, z, h: False
        for rise, walks in ((1.1, True), (1.5, False)):
            collision.floors = lambda x, y, rise=rise: [rise * x]
            self.assertIs(collision.walks((0, 0, 0), (6, 8, 6 * rise)), walks, rise)
            self.assertTrue(collision.walks((6, 8, 6 * rise), (0, 0, 0)), rise)

    def test_short_walks_do_not_add_up_to_a_climb_of_a_steep_face(self):
        collision = Collision(None, 0)
        collision.floors, collision.wall = lambda x, y: [max(0, 1.5 * x)], lambda p, q, z, h: False
        self.assertFalse(collision.walks((-1, 0, 0), (1, 0, 1.5)))
        self.assertFalse(collision.walks((1, 0, 1.5), (2, 0, 3)))
        self.assertTrue(collision.walks((2, 0, 3), (1, 0, 1.5)))

    def test_a_step_over_a_steep_riser_ends_on_ground_a_player_can_climb(self):
        for top, walks in ((1.5, True), (2.5, False)):
            self.assertIs(self.walks(lambda x, top=top: [min(top, max(0, 1.5 * (x - 2)))]), walks, top)

    def test_a_wall_in_any_raster_cell_a_stride_crosses_stops_it(self):
        collision = Collision(None, 0)
        for wall in (-0.1, 0.1):
            surfaces = SimpleNamespace(
                structure_at=lambda x, y: [],
                blocks_anchor=lambda u, v, z, h, wall=wall: (
                    min(u[0], v[0]) <= wall <= max(u[0], v[0])
                    and math.floor((u[0] + v[0]) / 2 / nav.CS) == math.floor(wall / nav.CS)
                ),
            )
            collision.at = lambda x, y, surfaces=surfaces: surfaces
            self.assertTrue(collision.wall((-0.2, 1), (0.3, 1), 0, 0), wall)

    def test_a_floor_overhead_is_not_a_step_up(self):
        collision = Collision(None, 0)
        slab = SimpleNamespace(
            structure_at=lambda x, y: [(1.5, True)] if x < 5 else [],
            terrain_at=lambda x, y: 0 if x < 5 else 1.5,
            blocks_anchor=lambda *_: False,
        )
        collision.at = lambda x, y: slab
        self.assertFalse(collision.walks((0, 0, 0), (6, 0, 1.5)))

    def test_a_gap_in_the_floor_or_a_wall_stops_it(self):
        self.assertFalse(self.walks(lambda x: [] if 2 < x < 4 else [0]))
        self.assertFalse(self.walks(lambda x: [0], lambda p, q, z, h: p[0] < 3 <= q[0]))


if __name__ == "__main__":
    unittest.main()
