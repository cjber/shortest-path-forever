"""Generator fixture walk labels stay unique and lift landings follow numeric dock IDs."""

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


if __name__ == "__main__":
    unittest.main()
