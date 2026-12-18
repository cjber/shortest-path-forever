import unittest

from tools.nav_reference_test import mesh, square
from tools.route_truth import Truth


class RayCeilingTest(unittest.TestCase):
    def ray(self, ordinary, x):
        def hillside(x, y):
            return 2 * (y - 1) + 0.008 * x

        def bank(x, _y):
            return 0.008 * x

        faces = {}
        for i, name in enumerate(("a", "b", "c")):
            steep = name != ordinary
            faces[name] = (square(i, i + 1, 0, 2, hillside if steep else bank), steep)
        truth = Truth.__new__(Truth)
        truth.g = mesh(faces, {("a", "b"): ((1, 0), (1, 2)), ("b", "c"): ((2, 0), (2, 2))})
        return truth.ray("a", (0.1, 1, 0.0008), (x, 1, 0.008 * x))

    def test_contiguous_steep_faces_share_their_entry_ceiling(self):
        self.assertIsNone(self.ray(None, 1.6))  # Goal lies on the second steep face.
        self.assertIsNone(self.ray("c", 2.2))  # Crossing onto the final bank is already too high.

    def test_ordinary_bank_between_steep_faces_resets_the_ceiling(self):
        self.assertEqual(self.ray("b", 2.2), "c")
