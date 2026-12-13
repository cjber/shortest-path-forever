import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import climb_truth  # noqa: E402

from tools.nav_reference_test import mesh, square  # noqa: E402
from tools.route_truth import Truth  # noqa: E402


class Faces:
    def __init__(self, blocked=False):
        self.blocked, self.swept = blocked, []

    def blocks(self, a, b):
        self.swept.append((a, b))
        return self.blocked


def ledge(rise):
    """Flat ground, then flat ground rise yards higher across a portal at x = 1."""
    faces = {
        "low": (square(0, 1, 0, 2, lambda _x, _y: 0), False),
        "high": (square(1, 2, 0, 2, lambda _x, _y: rise), False),
    }
    truth = Truth.__new__(Truth)
    truth.g = mesh(faces, {("low", "high"): ((1, 0), (1, 2))})
    return truth


class JudgeTest(unittest.TestCase):
    def judge(self, rise, collision, z=None):
        return climb_truth.judge(ledge(rise), collision, (0.5, 1, 0), (1.5, 1, rise if z is None else z))

    def test_sweeps_the_ground_either_side_of_a_step(self):
        faces = Faces()
        self.assertIsNone(self.judge(1.5, faces))
        self.assertEqual(faces.swept, [((0.5, 1, 0), (1, 1, 0)), ((1, 1, 1.5), (1.5, 1, 1.5))])

    def test_refuses_what_the_player_cannot_walk(self):
        self.assertEqual(self.judge(2.5, Faces()), "leaves the navmesh")
        self.assertEqual(self.judge(1.5, Faces(), z=40), "off the navmesh")
        self.assertEqual(self.judge(1.5, Faces(blocked=True)), "crosses original collision")


if __name__ == "__main__":
    unittest.main()
