"""Generator tests: docks and routes render with their rounding, boarding surfaces and timetable units."""

import importlib.util
import re
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).parents[1]
sys.path.insert(0, str(ROOT / "tools"))
SPEC = importlib.util.spec_from_file_location("gen_routes", ROOT / "tools/gen_routes.py")
if SPEC is None or SPEC.loader is None:
    raise RuntimeError("cannot load tools/gen_routes.py")
GEN = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(GEN)

DOCKS = [(1, -1005.64, -3841.6, 0.0), (0, -14277.7, 582.9, -0.04), (1, 10.0, 20.0, 5.0)]
ROUTES = {
    241: {
        "kind": "boat",
        "period": 350.818,
        "stops": [{"dock": 0, "arrive": 1.0, "depart": 2.5}, {"dock": 1, "arrive": 100.0, "depart": 110.0}],
        "frames": [
            {"arrive": 1.0, "depart": 2.5, "map": 1, "pos": (-1005.6, -3841.6), "teleport": False},
            {"arrive": 100.0, "depart": 110.0, "map": 0, "pos": (-14277.7, 582.9), "teleport": True},
        ],
    }
}


def split(text):
    """The Routes table, which carries every raw transport field."""
    return text[text.index("ns.Routes = {") :]


class RenderTests(unittest.TestCase):
    def test_routes_carry_every_raw_transport_field(self):
        routes = split(GEN.render(ROUTES, DOCKS))
        self.assertIn("{ 1000, 2500, 1, -1005.6, -3841.6 },", routes)
        self.assertIn("{ 100000, 110000, 0, -14277.7, 582.9, 1 },", routes)
        self.assertIn("period = 350818,", routes)

    def test_docks_are_rounded_raw_positions_with_their_boarding_surface(self):
        text = GEN.render(ROUTES, DOCKS)
        docks = text.split("ns.Docks = {")[1].split("\n}")[0].splitlines()
        self.assertEqual(
            docks[1:],
            [
                "\t{ map = 1, x = -1005.6, y = -3841.6, z = 0.0, walk = " + GEN.BOARDING[(1, -1005.6, -3841.6)] + " },",
                "\t{ map = 0, x = -14277.7, y = 582.9, z = 0.0, walk = " + GEN.BOARDING[(0, -14277.7, 582.9)] + " },",
                "\t{ map = 1, x = 10.0, y = 20.0, z = 5.0 },",
            ],
        )
        self.assertEqual(len(re.findall(r"^\t\{ map = ", text, re.M)), len(DOCKS))
        self.assertTrue(text.endswith("}\n"))


if __name__ == "__main__":
    unittest.main()
