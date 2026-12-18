"""Generator fixture walk labels stay unique and lift landings follow numeric dock IDs."""

import math
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import gen_caves_cities as GEN


class LiftLandingTest(unittest.TestCase):
    def test_shared_landings_get_their_dock_id_and_unique_landings_keep_their_label(self):
        docks = {
            "1027": {
                "map": 1,
                "x": -1308.38,
                "y": 185.29,
                "z": 130.084,
                "site": "Thunder Bluff, west lift",
                "name": "Top",
                "walk": {"x": -1308.38, "y": 180, "z": 130},
            },
            "99": {"map": 0, "x": 1.0, "y": 2.0, "z": 3.0, "site": "Great Lift", "name": "Top"},
            "1005": {
                "map": 1,
                "x": -1286.24,
                "y": 189.72,
                "z": 130.08,
                "site": "Thunder Bluff, west lift",
                "name": "Top",
            },
        }
        with patch.object(GEN, "lua_json", return_value=docks):
            self.assertEqual(
                GEN.lifts(),
                [
                    (0, 1.0, 2.0, 3.0, "Great Lift Top", None),
                    (1, -1286.24, 189.72, 130.08, "Thunder Bluff, west lift Top (dock 1005)", None),
                    (1, -1308.38, 185.29, 130.084, "Thunder Bluff, west lift Top (dock 1027)", (-1308.38, 180, 130)),
                ],
            )

    def test_boarding_pairs_keep_both_centre_directions_and_use_both_static_lips(self):
        docks = [
            (1, 0, 0, 0, "North", (1, 0, 0)),
            (1, 3, 0, 0, "West", (2, 0, 0)),
        ]
        with (
            patch.object(GEN, "lifts", return_value=docks),
            patch.object(GEN, "capitals", return_value={9: ("City", 1, -5, -5, 5, 5)}),
            patch.dict(GEN.os.environ),
            patch.object(GEN, "Graph") as graph,
        ):
            graph.return_value.length.return_value = (5, 1)
            walks = GEN.city_walks(None, [], "unused", {1: "unused"}, 1)
            self.assertEqual(graph.return_value.length.call_count, 4)
        self.assertEqual(
            [(name, a[0], b[0]) for name, _, a, b, _ in walks],
            [
                ("9 North -> West", 0, 3),
                ("9 North boarding point -> West boarding point", 1, 2),
                ("9 West -> North", 3, 0),
                ("9 West boarding point -> North boarding point", 2, 1),
            ],
        )

    def test_boarding_point_equal_at_fixture_precision_reuses_the_centre(self):
        dock = {"site": "Lift", "name": "Top", "map": 0, "x": 1, "y": 2, "z": 3}
        dock["walk"] = {"x": 1.01, "y": 2, "z": 3}
        with patch.object(GEN, "lua_json", return_value={"99": dock}):
            self.assertIsNone(GEN.lifts()[0][-1])

    def test_duplicate_walk_names_fail_generation(self):
        with self.assertRaisesRegex(SystemExit, "duplicate walk names"):
            GEN.check_walk_names([("same walk", 0), ("other walk", 0), ("same walk", 1)])


def native_poly(corners):
    from baker.geometry import plane

    centre = tuple(sum(p[a] for p in corners) / len(corners) for a in range(3))
    return {
        "pts": corners,
        "xy": [p[:2] for p in corners],
        "plane": plane(corners, centre),
        "zs": (min(p[2] for p in corners), max(p[2] for p in corners)),
    }


class ClosestTest(unittest.TestCase):
    def graph(self, *corner_sets):
        from types import SimpleNamespace

        return SimpleNamespace(polys={i: native_poly(c) for i, c in enumerate(corner_sets)})

    def test_a_slope_puts_ground_inside_the_sphere_that_the_vertical_gap_misses(self):
        graph = self.graph([(0, 0, 0), (10, 0, 10), (10, 10, 10), (0, 10, 0)])
        distance, point = GEN.closest(graph, 0, (5, 5, 11))
        self.assertAlmostEqual(distance, math.sqrt(18))
        self.assertAlmostEqual(point[0], 8)
        self.assertAlmostEqual(point[2], 8)
        self.assertLessEqual(distance, GEN.INTERACTION)

    def test_flat_ground_keeps_the_vertical_gap(self):
        graph = self.graph([(0, 0, 4), (10, 0, 4), (10, 10, 4), (0, 10, 4)])
        self.assertEqual(GEN.closest(graph, 0, (5, 5, 9)), (5, (5, 5, 4)))

    def test_a_point_on_the_surface_is_at_zero(self):
        graph = self.graph([(0, 0, 0), (10, 0, 10), (10, 10, 10), (0, 10, 0)])
        self.assertAlmostEqual(GEN.closest(graph, 0, (3, 7, 3))[0], 0)

    def test_the_nearest_point_stays_on_the_outline(self):
        # Above the high edge the plane's foot lies outside the footprint, so the nearest point is on the rim.
        graph = self.graph([(0, 0, 0), (10, 0, 10), (10, 10, 10), (0, 10, 0)])
        distance, point = GEN.closest(graph, 0, (9, 5, 30))
        self.assertAlmostEqual(distance, math.dist((9, 5, 30), (10, 5, 10)))
        self.assertAlmostEqual(point[0], 10)

    def test_a_warped_polygon_matches_a_dense_sample_of_its_clamped_surface(self):
        from baker.geometry import height

        corners = [(0, 0, 0), (12, 0, 1), (12, 8, 9), (0, 8, 1)]
        poly = native_poly(corners)
        graph = self.graph(corners)
        for p in ((6, 4, 12), (6, 4, -3), (2, 7, 8), (11, 1, 5), (6, 4, 4)):
            exact, point = GEN.closest(graph, 0, p)
            sampled = min(
                math.dist(p, (x / 20, y / 20, height(poly, x / 20, y / 20))) for x in range(241) for y in range(161)
            )
            self.assertLessEqual(exact, sampled + 1e-9, p)
            self.assertGreaterEqual(exact, sampled - 0.06, p)
            self.assertAlmostEqual(point[2], height(poly, point[0], point[1]), places=6)


if __name__ == "__main__":
    unittest.main()
