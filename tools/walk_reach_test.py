import unittest
from math import inf

from tools.baker.walk_reach import WalkReach


def poly(i, steep=False):
    return i, [(0, 0, 0), (10, 0, 10), (10, 1, 10), (0, 1, 0)], False, steep


def portal(i, j, x):
    return i, j, (x, 0), (x, 1)


class WalkingReachTest(unittest.TestCase):
    def test_directed_off_mesh_arrival_and_return(self):
        graph = WalkReach()
        graph.add_tile([poly(0, True), poly(1, True), poly(2)], [portal(1, 2, 8)], {i: i for i in range(3)}, [])
        graph.add_drop(0, 2, 1, 9)
        self.assertEqual(list(graph.height_limits([(0, 1)])), [1, -inf, -inf])
        self.assertEqual(list(graph.height_limits([(0, 3)])), [3, 9, inf])
        self.assertEqual(list(graph.height_limits([(2, 0)], reverse=True)), [2, 8, -inf])
        self.assertEqual(list(graph.height_limits([(1, 10)], reverse=True)), [inf, 10, inf])

    def test_downhill_only_and_partial_seed(self):
        graph = WalkReach()
        links = [portal(0, 1, 8), portal(1, 0, 8), portal(1, 2, 2), portal(2, 1, 2)]
        graph.add_tile([poly(0), poly(1, True), poly(2)], links, {i: i for i in range(3)}, [])
        self.assertEqual(list(graph.height_limits([(0, 0)])), [inf, 8, inf])
        self.assertEqual(list(graph.height_limits([(2, 0)])), [-inf, 2, inf])
        self.assertEqual(list(graph.height_limits([(0, 0)], reverse=True)), [-inf, 8, inf])
        self.assertEqual(list(graph.height_limits([(1, 4)])), [-inf, 4, inf])
        self.assertEqual(list(graph.height_limits([(1, 4)], reverse=True)), [-inf, 4, inf])

    def test_cross_tile_steep_heights_use_the_native_side_of_each_polygon(self):
        graph = WalkReach()
        for node in range(2):
            graph.add_tile([poly(0, True)], [], {0: node}, [(None, 0)])
        graph.add_border(0, 1, ((6, 0), (6, 1)), ((6.001, 0), (6.001, 1)))
        self.assertEqual(list(graph.exit_low), [6, 6.001])
        self.assertEqual(list(graph.entry_high), [6.001, 6])

    def test_cross_tile_clipped_overlap_and_one_way_ordinary_portal(self):
        graph = WalkReach()
        graph.add_tile([poly(5), poly(9, True)], [portal(5, 9, 4)], {5: 0, 9: 1}, [(0, 9, 0, 0, 0)])
        graph.add_tile(
            [poly(4), poly(7), poly(2)],
            [portal(4, 7, 8), portal(7, 2, 8), portal(2, 7, 8)],
            {4: 2, 7: 3, 2: 4},
            [(0, 4, 0, 0, 0)],
        )
        graph.add_border(1, 2, ((6, 0), (7, 1)), ((6.001, 0), (7.001, 1)))
        self.assertEqual(list(graph.height_limits([(0, 0)])), [inf, 4, -inf, -inf, -inf])
        self.assertEqual(list(graph.height_limits([(2, 0)])), [-inf, 7, inf, inf, inf])
        self.assertEqual(list(graph.height_limits([(3, 0)])), [-inf, -inf, -inf, inf, inf])
        self.assertEqual(list(graph.height_limits([(3, 0)], reverse=True)), [inf, 6, -inf, -inf, -inf])
