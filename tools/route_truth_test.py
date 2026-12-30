import unittest
from unittest.mock import patch

from tools import route_truth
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


class WalkLimitTest(unittest.TestCase):
    def climb(self):
        # Steep b is crossed level at best, so the climb from a to c happens beside it.
        faces = {name: (square(i, i + 1, 0, 2, lambda _x, y: 2 * y), name == "b") for i, name in enumerate("abc")}
        truth = Truth.__new__(Truth)
        truth.g = mesh(faces, {("a", "b"): ((1, 0), (1, 2)), ("b", "c"): ((2, 0), (2, 2))})
        truth.g._clipped = {edge: truth.g._crossings(*edge) for edge in truth.g.portal}
        truth.g._index_reachability()
        truth.crop = (-9, 9, -9, 9)
        return truth

    def test_a_walk_past_the_limit_is_left_unjudged_and_the_next_starts_afresh(self):
        truth = self.climb()
        a, b = (0.1, 0.5, 1), (2.9, 1.5, 3)
        walk = truth.reference(a, b, [])
        self.assertGreater(walk, 0)
        needed = route_truth.Work.done
        self.assertGreater(needed, 0)
        with patch.object(route_truth, "WALK_LIMIT", needed - 1):
            self.assertIsNone(truth.reference(a, b, []))
        with patch.object(route_truth, "WALK_LIMIT", needed):
            self.assertEqual(truth.reference(a, b, []), walk)
            self.assertEqual(truth.reference(a, b, []), walk)

    def test_a_segment_has_its_own_higher_limit(self):
        truth = self.climb()
        a, b = (0.1, 0.5, 1), (2.9, 1.5, 3)
        self.assertGreater(route_truth.SEGMENT_LIMIT, route_truth.WALK_LIMIT)
        cls, length, _ = truth.segment(a, b, True)
        self.assertEqual(cls, "drop")
        needed = route_truth.Work.done
        self.assertGreater(needed, 0)
        # The reference's limit does not reach a segment, so its walk still decides.
        with patch.object(route_truth, "WALK_LIMIT", needed - 1):
            self.assertIsNone(truth.reference(a, b, []))
            self.assertEqual(truth.segment(a, b, True), (cls, length, False))
        with patch.object(route_truth, "SEGMENT_LIMIT", needed - 1):
            self.assertEqual(truth.segment(a, b, True)[0], "too-large")
            self.assertGreater(truth.reference(a, b, []), 0)
