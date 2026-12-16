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
