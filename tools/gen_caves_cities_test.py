"""Checks for native interaction points and generated fixture labels."""

import math
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import gen_caves_cities as GEN
from baker.geometry import height, plane


class InteractionSurfaceTest(unittest.TestCase):
    def check_contact(self, heights, query, expected):
        xy = [(0, 0), (10, 0), (10, 10), (0, 10)]
        pts = [(*point, z) for point, z in zip(xy, heights, strict=True)]
        center = tuple(sum(axis) / len(pts) for axis in zip(*pts, strict=True))
        face = {"pts": pts, "xy": xy, "plane": plane(pts, center), "zs": (min(heights), max(heights))}
        graph = object.__new__(GEN.Graph)
        graph.g = SimpleNamespace(polys={0: face}, height=lambda key, x, y: height(face, x, y))
        graph.index = {(0, 0): [0], (0, 1): [0], (1, 0): [0], (1, 1): [0]}
        distance, point = graph.reach(query)[0]
        self.assertAlmostEqual(distance, math.dist(query, expected))
        for actual, wanted in zip(point, expected, strict=True):
            self.assertAlmostEqual(actual, wanted)

    def test_slope_interior_and_edge(self):
        self.check_contact([0, 10, 10, 0], (5, 5, 11), (8, 5, 8))
        self.check_contact([0, 10, 10, 0], (5, -2, 9), (7, 0, 7))

    def test_flat_interaction_boundary(self):
        self.check_contact([3] * 4, (5, 5, 8), (5, 5, 3))

    def test_warped_edge_plateaus_and_seams(self):
        # The fitted plane is (x + y - 5) / 2, reflected for the upper plateau.
        for sign in (-1, 1):
            heights = [0, 0, 10 * sign, 0]
            for query, expected in [
                ((1, 1, -2 * sign), (1, 1, 0)),
                ((3, 3, -3 * sign), (2.5, 2.5, 0)),
                ((7, -2, sign), (7, 0, sign)),
            ]:
                with self.subTest(query=query, heights=heights):
                    self.check_contact(heights, query, expected)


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
                    (0, 1.0, 2.0, 3.0, "Great Lift Top"),
                    (1, -1286.24, 189.72, 130.08, "Thunder Bluff, west lift Top (dock 1005)"),
                    (1, -1308.38, 185.29, 130.084, "Thunder Bluff, west lift Top (dock 1027)"),
                ],
            )

    def test_duplicate_walk_names_fail_generation(self):
        with self.assertRaisesRegex(SystemExit, "duplicate walk names"):
            GEN.check_walk_names([("same walk", 0), ("other walk", 0), ("same walk", 1)])


if __name__ == "__main__":
    unittest.main()
