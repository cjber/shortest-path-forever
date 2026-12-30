"""Sealed ground and pockets the bake removes, and what enters them."""

import math
import unittest
from array import array
from unittest.mock import patch

# The module, not its class: an imported TestCase would run again here.
from tools import gen_nav_graph_test
from tools.baker import gen_nav
from tools.gen_nav_falls_test import square


class SealedGroundTest(unittest.TestCase):
    def setUp(self):
        # The ground here is invented, so a configured client's own collision must not judge its drops.
        maps = patch.object(gen_nav, "MAPS", "")
        maps.start()
        self.addCleanup(maps.stop)

    def test_ground_of_a_placed_component_that_no_place_enters_awaits_the_grid(self):
        # Poly 0 is the street and poly 2 the sealed ground: a one-way portal joins them in one undirected component.
        # The grid is asked about poly 2 whether its portal ends on a dead end or, by the navmesh, on the street.
        def square(z):
            return [(-8800.0, 800.0, z), (-8790.0, 800.0, z), (-8790.0, 810.0, z), (-8800.0, 810.0, z)]

        polys = [(0, square(100.0), False, False), (1, square(100.0), False, False), (2, square(100.0), False, False)]
        for links, want in (
            ([(0, 1, None, None), (2, 1, None, None)], {1: 1, 2: 2}),
            ([(0, 1, None, None), (1, 0, None, None), (2, 0, None, None)], {2: 2}),
        ):
            with (
                patch.object(gen_nav, "TILES", {(48, 30): "tile"}),
                patch.object(gen_nav, "BASE", {}),
                patch.object(gen_nav, "SIZE", array("i")),
                patch.object(gen_nav, "POCKET", {}),
                patch.object(gen_nav, "MIN_COMPONENT", 1),
                patch.object(gen_nav, "read_tile", lambda rc, li=links: (polys, li, [], [])),
            ):
                gen_nav.components([(-8795.0, 805.0, 101.0)])
                self.assertEqual(list(gen_nav.SIZE), [3, 3, 3])
                self.assertEqual(gen_nav.POCKET, want)


class EnteredGroupsTest(unittest.TestCase):
    def test_a_step_or_one_way_link_from_ground_that_stays_enters_a_removed_group(self):
        # Ground at cell 0 steps into removed cell 1, and a link lands in removed cell 2*GH from cell 4*GH; a link
        # out of removed cell 10*GH enters nothing. The navmesh-entered group 5 stays entered.
        gh = gen_nav.CELLS
        heights = dict.fromkeys((0, 1, 2 * gh, 4 * gh, 10 * gh), (1, 0.0))
        pocket = {1: 7, 2 * gh: 8, 10 * gh: 9}
        links = [(4 * gh, 2 * gh, 5.0), (10 * gh, 0, None)]
        with gen_nav_graph_test.GraphLegalityTest.world(self, heights, links=links) as (grid, _):
            got = gen_nav.entered_groups(grid, set(), pocket, {7, 8, 9}, {5})
        self.assertEqual(got, {5, 7, 8})


class StackedPocketsTest(unittest.TestCase):
    """Scraps stacked in one cell are removed together once the one on the grid is trapped (#1713)."""

    def stack(self, tops):
        """What a tile says its one cell would stand on as the pockets with the given roots go: scraps stacked within
        CLIMB of each other, one root per height, the highest on the grid."""
        c, cs = gen_nav.CELLS, gen_nav.CS
        polys = {
            root: square(10 * cs, 10 * cs, cs, z)
            | {"water": False, "size": 1, "pocket": root, "walk_low": math.inf, "walk_high": -math.inf}
            for root, z in tops.items()
        }
        with (
            patch.object(gen_nav, "TILES", {(0, 0): "tile"}),
            patch.object(gen_nav, "NX", 1),
            patch.object(gen_nav, "NY", 1),
            patch.object(gen_nav, "CX0", 31),
            patch.object(gen_nav, "CY0", 31),
            patch.object(gen_nav, "GW", c),
            patch.object(gen_nav, "GH", c),
            patch.object(gen_nav, "X0", 0.0),
            patch.object(gen_nav, "Y0", 0.0),
            patch.object(gen_nav, "load_window", lambda window: (polys, {}, {})),
            patch.object(gen_nav, "read_tile", lambda rc: ([], [], [], [])),
        ):
            result = gen_nav.rasterize_tile((0, 0))
        return result[7], result[-1], 10 * c + 10

    def test_a_tile_lists_the_scraps_under_the_one_on_the_grid_in_the_order_they_surface(self):
        pockets, stack, cell = self.stack({7: 10.0, 8: 11.0, 9: 12.0})
        self.assertEqual(pockets, [(cell, 12.0, 9)])
        self.assertEqual(stack, {cell: ([(9, 12.0)], [[(8, 11.0, 1)], [(7, 10.0, 1)]])})

    def test_a_pocket_that_stands_alone_hides_nothing(self):
        _, stack, cell = self.stack({7: 10.0})
        self.assertEqual(stack, {cell: ([(7, 10.0)], [])})

    def test_the_scraps_under_a_trapped_pocket_go_with_it_and_leave_their_markers(self):
        stack = {5: ([(9, 12.0)], [[(8, 11.0, 1)], [(7, 10.0, 1)]])}
        gone, marks = gen_nav.hidden_pockets(stack, {9}, {9})
        self.assertEqual(gone, {7, 8, 9})
        self.assertEqual(sorted(marks), [(5, 1, 10.0, 7), (5, 1, 11.0, 8)])

    def test_nothing_under_a_pocket_with_an_exit_goes(self):
        self.assertEqual(gen_nav.hidden_pockets({5: ([(9, 12.0)], [[(8, 11.0, 1)]])}, {9}, set()), (set(), []))

    def test_a_scrap_with_a_pocket_on_the_grid_elsewhere_is_left_to_trapped(self):
        stack = {5: ([(9, 12.0)], [[(8, 11.0, 1)], [(7, 10.0, 1)]])}
        self.assertEqual(gen_nav.hidden_pockets(stack, {9, 8}, {9}), ({9}, []))
        gone, marks = gen_nav.hidden_pockets(stack, {9, 8}, {9, 8})
        self.assertEqual((gone, marks), ({7, 8, 9}, [(5, 1, 11.0, 8), (5, 1, 10.0, 7)]))

    def test_a_cell_that_stands_on_another_pocket_that_stays_waits_for_it(self):
        stack = {5: ([(9, 12.0), (6, 12.0)], [[(8, 11.0, 1)]])}
        self.assertEqual(gen_nav.hidden_pockets(stack, {9, 6}, {9}), ({9}, []))

    def test_a_scrap_under_two_cells_leaves_a_marker_in_each(self):
        stack = {5: ([(9, 11.0)], [[(7, 10.0, 1)]]), 6: ([(8, 11.5)], [[(7, 10.5, 2)]])}
        gone, marks = gen_nav.hidden_pockets(stack, {8, 9}, {8, 9})
        self.assertEqual((gone, sorted(marks)), ({7, 8, 9}, [(5, 1, 10.0, 7), (6, 2, 10.5, 7)]))

    def test_a_ledge_more_than_a_step_under_a_trapped_pocket_is_left_to_trapped(self):
        # Group 8 can have an exit of its own 2.5 yards down, though cell 6 hides it within a step.
        stack = {5: ([(9, 12.5)], [[(8, 10.0, 1)]]), 6: ([(9, 12.5)], [[(8, 11.0, 1)]])}
        self.assertEqual(gen_nav.hidden_pockets(stack, {9}, {9}), ({9}, []))

    def test_a_group_visible_elsewhere_marks_its_hidden_surface_when_removed(self):
        stack = {5: ([(9, 12.0)], [[(8, 11.0, 1)]])}
        gone, marks = gen_nav.hidden_pockets(stack, {9, 8}, {9, 8})
        self.assertEqual((gone, marks), ({8, 9}, [(5, 1, 11.0, 8)]))

    def test_an_unentered_removed_group_leaves_no_marker_while_an_entered_one_does(self):
        marks = [(5, 1, 10.0, 7), (6, 2, 11.0, 8)]
        self.assertEqual(gen_nav.sealed_markers(marks, {8}), [(6, 2, 11.0)])
