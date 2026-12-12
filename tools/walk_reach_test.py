import unittest

from tools.baker.walk_reach import WalkReach


def poly(i, steep=False):
    return i, [(0, 0, 0), (10, 0, 10), (10, 1, 10), (0, 1, 0)], False, steep


def portal(i, j, x):
    return i, j, (x, 0), (x, 1)


class WalkingReachTest(unittest.TestCase):
    def test_directed_off_mesh_arrival_and_return(self):
        graph = WalkReach()
        graph.add_tile([poly(0, True), poly(1, True), poly(2)], [portal(1, 2, 8)], {i: i for i in range(3)}, [])
        # A teleport from a steep face to another one higher up starts at the arrival point's height.
        graph.add_drop(0, 2, 1, 9)
        self.assertEqual(graph.membership([(0, 1)], include_drops=True), bytes([1, 0, 0]))
        self.assertEqual(graph.membership([(0, 3)]), bytes([1, 0, 0]))
        self.assertEqual(graph.membership([(0, 3)], include_drops=True), bytes([1, 1, 1]))
        self.assertEqual(graph.membership([2], include_drops=True), bytes([0, 0, 1]))
        self.assertEqual(graph.membership([2], reverse=True, include_drops=True), bytes([1, 1, 1]))
        self.assertEqual(graph.membership([(1, 10)], reverse=True, include_drops=True), bytes([0, 1, 0]))

    def test_downhill_only_and_partial_seed(self):
        graph = WalkReach()
        links = [portal(0, 1, 8), portal(1, 0, 8), portal(1, 2, 2), portal(2, 1, 2)]
        graph.add_tile([poly(0), poly(1, True), poly(2)], links, {i: i for i in range(3)}, [])
        self.assertEqual(graph.membership([0]), bytes([1, 1, 1]))
        self.assertEqual(graph.membership([2]), bytes([0, 1, 1]))
        self.assertEqual(graph.membership([0], reverse=True), bytes([1, 1, 0]))
        self.assertEqual(graph.membership([(1, 4)]), bytes([0, 1, 1]))
        self.assertEqual(graph.membership([(1, 4)], reverse=True), bytes([1, 1, 0]))

    def test_cross_tile_clipped_overlap_and_one_way_ordinary_portal(self):
        graph = WalkReach()
        graph.add_tile([poly(5), poly(9, True)], [portal(5, 9, 4)], {5: 0, 9: 1}, [(0, 9, 0, 0, 0)])
        graph.add_tile(
            [poly(4), poly(7), poly(2)],
            [portal(4, 7, 8), portal(7, 2, 8), portal(2, 7, 8)],
            {4: 2, 7: 3, 2: 4},
            [(0, 4, 0, 0, 0)],
        )
        graph.add_border(1, 2, ((6, 0), (7, 1)))
        self.assertEqual(graph.membership([0]), bytes([1, 1, 0, 0, 0]))
        self.assertEqual(graph.membership([2]), bytes([0, 1, 1, 1, 1]))
        self.assertEqual(graph.membership([3]), bytes([0, 0, 0, 1, 1]))
        self.assertEqual(graph.membership([3], reverse=True), bytes([0, 1, 1, 1, 1]))
