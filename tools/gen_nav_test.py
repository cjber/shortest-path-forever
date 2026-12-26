import math
import os
import pickle
import unittest
from array import array
from collections import defaultdict
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from unittest.mock import patch

from tools.baker import gen_nav
from tools.baker.gen_nav import cell_centre, decode_road_runs, drop_cost, pick_floor, pick_surface, walkable
from tools.baker.geometry import centroid, clip_convex, height, plane
from tools.baker.overhead import crosses_standing_column
from tools.ceiling_encoding_test import CeilingEncodingTest as CeilingEncodingTest

# Include graph and overhead cases in the existing gen_nav_test unittest entry point.
from tools.gen_nav_falls_test import FallStandTest as FallStandTest
from tools.gen_nav_falls_test import SteepStepTest as SteepStepTest
from tools.gen_nav_falls_test import flat, square
from tools.gen_nav_graph_test import ClusterCrossingTest as ClusterCrossingTest
from tools.gen_nav_graph_test import GraphLegalityTest as GraphLegalityTest
from tools.gen_nav_layers_test import RasterizeLayersTest as RasterizeLayersTest
from tools.overhead_test import OverheadTest as OverheadTest
from tools.walk_reach_test import WalkingReachTest as WalkingReachTest


class WalkableTest(unittest.TestCase):
    def test_ground_under_liquid_is_not_walkable(self):
        triangle = [(0.0, 0.0, 0.0), (1.0, 0.0, 0.0), (0.0, 1.0, 0.0)]
        self.assertTrue(walkable(triangle, 0, 11, 0))
        self.assertFalse(walkable(triangle, 0x40, 11, 0))
        self.assertFalse(walkable(triangle, 0x80, 11, 0))
        self.assertFalse(walkable(triangle, 0x40 | 0x80, 11, 0))

    def test_matched_tile_edges_retain_both_native_side_coordinates(self):
        # External tile sides can differ by one float32 unit. Their matching bin is coarser than either side.
        raw_a, raw_b = -11199.9990234375, -11200.0
        for axis in ("x", "y"):
            with self.subTest(axis=axis):
                border = defaultdict(list)
                for tile, at, lo, hi in ((0, raw_a, -1, 4), (1, raw_b, 0, 5)):
                    points = ((at, lo), (at, hi), (at + 1, lo))
                    verts = tuple(v for x, y in points for v in ((y, 0, x) if axis == "x" else (x, 0, y)))
                    side = 2 if axis == "x" else 0
                    polygon = ([0, 1, 2], [0x8000 | side, 0, 0], 0, 11, 0)
                    with (
                        patch.object(gen_nav, "TILES", {tile: tile}),
                        patch.object(gen_nav, "load_tile", return_value=(verts, [polygon], [])),
                    ):
                        [(key, i, left, right, height, native)] = gen_nav.read_tile(tile)[2]
                    self.assertEqual(key, (axis, -11200.0))
                    border[key].append(((tile, i), left, right, height, native))
                [(a, b, departure, arrival)] = gen_nav.match_borders(border)
                self.assertEqual((a, b), ((0, 0), (1, 0)))
                sides = [((at, 0), (at, 4)) if axis == "x" else ((0, at), (4, at)) for at in (raw_a, raw_b)]
                self.assertEqual([departure, arrival], sides)

    def test_steep_ground_is_walkable_downhill(self):
        # ground the navmesh marks steep: its steps decide which way it may be crossed
        triangle = [(0.0, 0.0, 0.0), (1.0, 0.0, 0.0), (0.0, 1.0, 0.0)]
        self.assertTrue(walkable(triangle, 0, 10, 0))
        self.assertFalse(walkable(triangle, 0, 0, 0))


class DropCostTest(unittest.TestCase):
    def test_a_fall_costs_free_falls_time_at_run_speed(self):
        # 14.57 yards is the longest fall that does not hurt: sqrt(2 * 14.57 / 19.2911) seconds, run at 7 yd/s
        self.assertAlmostEqual(drop_cost(0.0, 14.57), 7.0 * (2 * 14.57 / 19.2911) ** 0.5)
        self.assertAlmostEqual(drop_cost(2.0, 4.0), 2.0 + 7.0 * (8.0 / 19.2911) ** 0.5)
        self.assertGreater(drop_cost(0.0, 14.57), drop_cost(0.0, 10.0))

    def test_fall_uses_the_packed_landing_column_and_outward_sweep(self):
        shelf_x = 20
        wall = ((6, 0, 20), (6, 8, 20), (6, 4, 22))
        source = SimpleNamespace(
            structure_at=lambda x, y: [(14, True)] if x == shelf_x else [],
            terrain_at=lambda x, y: None,
            blocks_anchor=lambda a, b, z, t: crosses_standing_column(wall, a, b, z, t),
            buries_floor=lambda a, b, z, t: False,
        )
        with (
            patch.object(gen_nav, "X0", 0),
            patch.object(gen_nav, "Y0", 0),
            patch.object(gen_nav, "CS", 8),
            patch.object(gen_nav, "GH", 1),
        ):

            def clear(i, za, j, zb):
                return gen_nav.clear_packed_fall(cell_centre(i), za, cell_centre(j), zb, lambda x, y: source)

            # The real drop is clear. Its projected centre drops straight through a shelf, as in Undercity.
            self.assertFalse(gen_nav.blocked_fall(source, (17, 4, 20), (18, 4, 10)))
            self.assertFalse(clear(2, 20, 2, 10))
            # Two different cells can put the packed landing on the same shelf, as in Orgrimmar.
            self.assertFalse(clear(1, 20, 2, 10))
            self.assertTrue(clear(2, 20, 1, 10))
            # The crossing takes place at ledge height before the descent, including inside the departure cell.
            self.assertFalse(clear(0, 20, 1, 10))
            self.assertTrue(clear(0, 24, 1, 14))
            # The 14.57 yard limit is the real fall's: two rounded levels can stand a little farther apart.
            self.assertTrue(clear(1, 25, 1, 10))
            self.assertFalse(clear(1, 10, 1, 10))
            # A landing stored beside the shelf falls past it.
            self.assertTrue(gen_nav.clear_packed_fall((17, 4), 20, (18, 4), 10, lambda x, y: source))

    def test_each_end_of_a_fall_is_tested_from_the_floor_its_level_stands_for(self):
        # Undercity's canal ledge is a model floor at -55.0 stored at -56: the sweep at the stored level crosses the
        # ledge's own slab. A Darnassus landing on a slope is stored at 1321 under ground at 1322.7: the descent at
        # the stored level crosses the landing's own ground.
        slab = ((0, -1, -55), (4, -1, -55), (4, 9, -55))
        ledge = SimpleNamespace(
            structure_at=lambda x, y: [(-55, True)] if x < 4 else [],
            terrain_at=lambda x, y: None,
            blocks_anchor=lambda a, b, z, t: crosses_standing_column(slab, a, b, z, t),
            buries_floor=lambda a, b, z, t: False,
        )
        self.assertTrue(ledge.blocks_anchor((3, 4), (5, 4), -56, -56))
        self.assertTrue(gen_nav.clear_packed_fall((3, 4), -56, (5, 4), -62, lambda x, y: ledge))
        slope = SimpleNamespace(
            structure_at=lambda x, y: [(1337.5, True)] if x < 4 else [],
            terrain_at=lambda x, y: 1322.7,
            blocks_anchor=lambda a, b, z, t: False,
            buries_floor=lambda a, b, z, t: False,
        )
        self.assertTrue(gen_nav.blocked_fall(slope, (3, 4, 1338), (5, 4, 1321)))
        self.assertTrue(gen_nav.clear_packed_fall((3, 4), 1338, (5, 4), 1321, lambda x, y: slope))


class PickSurfaceTest(unittest.TestCase):
    def test_a_surface_rasterized_in_a_neighbouring_cell_is_found(self):
        # The ground cell's anchor is at 10, but the ledge 20 yards up is rasterized in the next cell because the
        # cell centre missed its narrow bridge. The old nearest-anchor pick found no layer at all.
        polys = {0: flat(10.0), 1: flat(20.0)}
        layers = {0: [(10.0, 1, (0, (0.0, 0.0)))], 1: [(20.0, 1, (1, (0.0, 0.0)))]}
        got = pick_surface(layers, polys, [(0, 0, 0), (1, 1, 0)], 0.5, 0.5, 20.2, polys, apart)
        self.assertEqual(got, (1, 0))

    def test_surfaces_are_picked_by_the_poly_at_the_point_not_the_cell_anchor(self):
        polys = {0: flat(10.0), 1: flat(20.0)}
        layers = {0: [(10.0, 1, (0, (0.0, 0.0))), (20.0, 1, (1, (0.0, 0.0)))]}
        self.assertEqual(pick_surface(layers, polys, [(0, 0, 0)], 0.5, 0.5, 20.2, polys, apart), (0, 1))
        self.assertEqual(pick_surface(layers, polys, [(0, 0, 0)], 0.5, 0.5, 9.8, polys, apart), (0, 0))

    def test_an_endpoint_on_a_poly_its_cell_joins_to_the_anchor_finds_that_layer(self):
        # Undercity's canal floor under a ledge drop is one layer anchored on a neighbouring poly of the same floor.
        polys = {0: flat(10.0), 1: flat(10.0), 2: flat(20.0)}
        layers = {0: [(10.0, 1, (0, (0.0, 0.0))), (20.0, 1, (2, (0.0, 0.0)))]}
        self.assertIsNone(pick_surface(layers, polys, [(0, 0, 0)], 0.5, 0.5, 10.2, ends=[1], joined=apart))
        joined = lambda cell, pid, anchor: anchor[0] == 0  # noqa: E731
        self.assertEqual(pick_surface(layers, polys, [(0, 0, 0)], 0.5, 0.5, 10.2, ends=[1], joined=joined), (0, 0))


def apart(_cell, _pid, _anchor):
    return False


def one_cell(_x, _y):
    return [(0, 0, 0)]


class PickFloorTest(unittest.TestCase):
    def test_a_trigger_above_its_floor_finds_the_floor_under_it(self):
        # Stormwind's Sanctum trigger 702 floats 3.9 yards over the basement floor, past pick_surface's CLIMB; the
        # tower room 115 yards up is no floor of it.
        polys = {0: flat(29.6), 1: flat(148.6)}
        layers = {0: [(29.6, 1, (0, (0.0, 0.0))), (148.6, 1, (1, (0.0, 0.0)))]}
        self.assertIsNone(pick_surface(layers, polys, [(0, 0, 0)], 0.5, 0.5, 33.5, polys, apart))
        self.assertEqual(pick_floor(layers, polys, one_cell, 0.5, 0.5, 33.5, 7.0), (0, 0))
        self.assertEqual(pick_floor(layers, polys, one_cell, 0.5, 0.5, 151.6, 7.0), (0, 1))
        self.assertIsNone(pick_floor(layers, polys, one_cell, 0.5, 0.5, 40.0, 7.0))

    def test_the_floor_is_any_poly_under_the_trigger_not_only_the_layer_anchor(self):
        # The basement layer's anchor lies 1.8 yards from trigger 702; another poly of that floor lies under it.
        polys = {0: square(3.0, -1.0, 2.0, 29.6), 1: square(-0.5, -1.0, 2.0, 29.8), 2: flat(148.6)}
        layers = {0: [(29.6, 1, (0, (4.0, 0.5))), (148.6, 1, (2, (0.0, 0.0)))], 1: [(29.7, 1, (1, (0.5, 0.5)))]}
        self.assertEqual(pick_floor(layers, polys, lambda x, y: [(0, 0, 0), (1, 1, 0)], 0.5, 0.5, 33.5, 7.0), (0, 0))

    def test_a_trigger_over_a_hole_finds_the_floor_around_it(self):
        # Trigger 704's centre floats over the tower portal, where the navmesh has a hole; the floor beside it, inside
        # the trigger's radius, is its floor, in the cell of the floor's nearest point.
        polys = {0: square(4.0, -2.0, 4.0, 148.7), 1: square(-2.0, -2.0, 1.0, 30.0)}
        layers = {0: [(30.0, 1, (1, (0.0, 0.0)))], 1: [(148.7, 1, (0, (5.0, 0.0)))]}

        def around(x, _y):
            return [(1 if x >= 4.0 else 0, 0, 0)]

        self.assertEqual(pick_floor(layers, polys, around, 0.0, 0.0, 151.6, 7.0), (1, 0))
        self.assertIsNone(pick_floor(layers, polys, around, 0.0, 0.0, 151.6, 3.0))


class DiagonalTest(unittest.TestCase):
    def test_diagonal_uses_a_directed_mask_without_a_detour(self):
        # The walk takes both directions, despite differing stored heights and missing corner cells.
        c = gen_nav.CELLS
        i, j = 10 * c + 10, 11 * c + 11
        polys = {1: {**flat(10.0), "pts": [(70, 70), (100, 70), (100, 100), (70, 100)], "steep": True}}
        layers = {i: [(20.0, 1, (1, (0.0, 0.0)))], j: [(10.0, 1, (1, (0.0, 0.0)))]}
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
            patch.object(gen_nav, "rasterize_layers", return_value=layers),
            patch.object(gen_nav, "read_tile", lambda rc: ([], [], [], [])),
        ):
            _, vals, _, _, links, own, *_ = gen_nav.rasterize_tile((0, 0))
        self.assertEqual(vals[i], 1)
        self.assertEqual(links, [(i, 0, j, 0, gen_nav.NARROW_STEP), (j, 0, i, 0, gen_nav.NARROW_STEP)])
        self.assertEqual((own[i], own[j]), (16, 128))

    def test_a_ground_diagonal_across_a_cluster_edge_keeps_both_directions(self):
        # Each tile owns the outgoing bit for its source cell.
        c = gen_nav.CELLS
        polys = {1: {**flat(10.0), "pts": [(-1e4, -1e4), (1e4, -1e4), (1e4, 1e4), (-1e4, 1e4)]}}
        for nx, ny, (ix, iy), (jx, jy) in ((2, 1, (c - 1, 10), (c, 9)), (1, 2, (10, c), (11, c - 1))):
            gh = ny * c
            i, j = ix * gh + iy, jx * gh + jy
            layers = {i: [(10.0, 1, (1, (0.0, 0.0)))], j: [(10.0, 1, (1, (0.0, 0.0)))]}
            tiles = {(31 - x, 31 - y): "tile" for x in range(nx) for y in range(ny)}
            masks = {}
            with (
                patch.object(gen_nav, "TILES", tiles),
                patch.object(gen_nav, "NX", nx),
                patch.object(gen_nav, "NY", ny),
                patch.object(gen_nav, "CX0", 0),
                patch.object(gen_nav, "CY0", 0),
                patch.object(gen_nav, "GW", nx * c),
                patch.object(gen_nav, "GH", gh),
                patch.object(gen_nav, "X0", 0.0),
                patch.object(gen_nav, "Y0", 0.0),
                patch.object(gen_nav, "load_window", lambda window: (polys, {}, {})),
                patch.object(gen_nav, "rasterize_layers", return_value=layers),
                patch.object(gen_nav, "read_tile", lambda rc: ([], [], [], [])),
            ):
                for rc in tiles:
                    masks[gen_nav.cluster_of_tile(*rc)] = gen_nav.rasterize_tile(rc)[5]
            self.assertEqual(masks[ix // c * ny + iy // c][ix % c * c + iy % c], 32)
            self.assertEqual(masks[jx // c * ny + jy // c][jx % c * c + jy % c], 64)


class AssembleFloorsTest(unittest.TestCase):
    def assemble(self, links):
        c = gen_nav.CELLS
        base = array("f", [10.0] + [0.0] * (c * c - 1))
        floors = [(0, [(1, 20.0)])]
        with (
            patch.object(gen_nav, "GW", c),
            patch.object(gen_nav, "GH", c),
            patch.object(gen_nav, "NY", 1),
            patch.object(gen_nav, "CELLS", c),
            patch.object(gen_nav, "BASE_Z", base),
            patch.object(gen_nav, "FLOOR_CELL", array("i")),
            patch.object(gen_nav, "FLOOR_VAL", bytearray()),
            patch.object(gen_nav, "FLOOR_Z", array("f")),
            patch.object(gen_nav, "FLOOR_LAYER", bytearray()),
            patch.object(gen_nav, "LINKS", defaultdict(dict)),
            patch.object(gen_nav, "FLOORS_OF", defaultdict(list)),
            patch.object(gen_nav, "LINKED_OF", defaultdict(list)),
            patch.object(gen_nav, "FLOORS_AT", {}),
            patch.object(gen_nav, "FREE", set()),
        ):
            gen_nav.assemble_floors(floors, links)
            return gen_nav.LINKS[0][c * c], (0, c * c) in gen_nav.FREE

    def test_duplicate_collapsed_links_keep_the_cheapest(self):
        links = [(0, 10.0, 0, 20.0, 5.0), (0, 10.0, 0, 20.0, 3.0), (0, 10.0, 0, 20.0, 4.0)]
        self.assertEqual(self.assemble(links), (3.0, False))

    def test_a_free_step_from_a_worker_is_marked_free(self):
        # Tile links come back pickled from worker processes, so the marker is an equal string, not the same object.
        free = pickle.loads(pickle.dumps(gen_nav.FREE_STEP))
        self.assertEqual(self.assemble([(0, 10.0, 0, 20.0, 4.0), (0, 10.0, 0, 20.0, free)]), (None, True))

    def test_raw_links_read_back_exactly(self):
        # main holds the tiles' links in RawLinks, so it must hand assemble_floors the very tuples a list would.
        free = pickle.loads(pickle.dumps(gen_nav.FREE_STEP))
        sent = [
            (7, 0.1 + 0.2, 4_000_000, -1e-300, None),
            (0, 10.0, 3, 20.5, free),
            (5, 1.25, 6, 2.5, 3.0000000000000004),
        ]
        raw = gen_nav.RawLinks()
        raw.extend(sent[:1])
        raw.extend(sent[1:])
        self.assertEqual(len(raw), 3)
        self.assertEqual(list(raw), sent)
        for got, want in zip(raw, sent, strict=True):
            self.assertEqual([type(v) for v in got], [type(v) for v in want])
        both = gen_nav.RawLinks()
        both.extend([(0, 10.0, 0, 20.0, 5.0), (0, 10.0, 0, 20.0, 3.0), (0, 10.0, 0, 20.0, free)])
        self.assertEqual(self.assemble(both), (None, True))


class ReachableTest(unittest.TestCase):
    def setUp(self):
        # The ground here is invented, so a configured client's own collision must not judge its drops.
        maps = patch.object(gen_nav, "MAPS", "")
        maps.start()
        self.addCleanup(maps.stop)

    def components(self, spots, joins=(), drops=(), tiles=None, minimum=1, lift_stops=(), jobs=1):
        # A street and, 40 yards under it, sealed ground with no way between them, as under Stormwind.
        def square(z):
            return [(-8800.0, 800.0, z), (-8790.0, 800.0, z), (-8790.0, 810.0, z), (-8800.0, 810.0, z)]

        polys = [(0, square(100.0), False, False), (1, square(60.0), False, False)]
        tiles = tiles or {(48, 30): (polys, list(drops))}
        with (
            patch.object(gen_nav, "TILES", dict.fromkeys(tiles, "tile")),
            patch.object(gen_nav, "BASE", {}),
            patch.object(gen_nav, "SIZE", array("i")),
            patch.object(gen_nav, "MIN_COMPONENT", minimum),
            patch.object(gen_nav, "read_tile", lambda rc: (tiles[rc][0], [], [], tiles[rc][1])),
        ):
            gen_nav.components(spots, joins, lift_stops, jobs=jobs)
            return list(gen_nav.SIZE)

    def test_ground_no_fixed_place_stands_on_is_dropped(self):
        self.assertEqual(self.components([(-8795.0, 805.0, 101.0)]), [1, 0])
        self.assertEqual(self.components([(-8795.0, 815.0, 58.0)]), [0, 1])

    def test_lift_reaches_small_dry_landings_at_its_own_stop_heights(self):
        # The lift rests in a shaft, offset from both lips. Water in the shaft is closer than either lip.
        def square(y, z):
            return [(-8800.0, y, z), (-8790.0, y, z), (-8790.0, y + 4, z), (-8800.0, y + 4, z)]

        top, bottom, off_floor = (-8795.0, 800.0, 100.0), (-8795.0, 800.0, 60.0), (-8795.0, 800.0, 68.0)
        polys = [
            (0, square(805.0, 101.0), False, False),
            (1, square(805.0, 61.0), False, False),
            (2, square(798.0, 60.0), True, False),
            (3, square(798.0, 66.0), False, True),
            (4, square(798.0, 64.0), False, False),
            (5, square(810.0, 68.0), False, False),
        ]
        stops = [top, bottom, off_floor]
        self.assertEqual(
            self.components(stops, tiles={(48, 30): (polys, [])}, minimum=2, lift_stops=stops),
            [1, 1, 0, 0, 0, 0],
        )

    def test_a_hop_joins_the_ground_it_lands_on(self):
        # A teleport from the street down to the sealed ground keeps that ground, as one component with the street.
        hop = ((-8795.0, 805.0, 101.0), 7.0, (-8795.0, 805.0, 60.0))
        self.assertEqual(self.components([(-8795.0, 805.0, 101.0)], [hop]), [2, 2])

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

    def test_a_drop_keeps_the_ground_it_lands_on_and_never_its_ledge(self):
        drop = ((-8795.0, 805.0, 100.0), (-8795.0, 805.0, 60.0))
        self.assertEqual(self.components([(-8795.0, 805.0, 101.0)], drops=[drop]), [1, 1])
        self.assertEqual(self.components([(-8795.0, 805.0, 58.0)], drops=[drop]), [0, 1])

    def test_a_drop_whose_ledge_stands_on_no_poly_joins_nothing(self):
        # A wall top 5 yards over the street: the street is the ledge's nearest poly, but no way into the landing.
        drop = ((-8795.0, 805.0, 105.0), (-8795.0, 805.0, 60.0))
        self.assertEqual(self.components([(-8795.0, 805.0, 101.0)], drops=[drop]), [1, 0])

    def test_drop_passes_measure_height_at_the_same_point_on_a_sloped_edge(self):
        # At the middle of a sloping edge, extrapolation gives 105, within the vertex range.
        ramp = [(-8799, 800, 96), (-8795, 800, 100), (-8795, 808, 108), (-8799, 808, 104)]
        pit = [(x, y, 60) for x, y, _ in ramp]
        polys = [(0, ramp, False, False), (1, pit, False, False)]
        for z, matched in [(107, True), (108, False), (101, True)]:
            with self.subTest(z=z):
                ledge = (-8794, 804, z)
                landing = (-8797, 804, 60)
                tiles = {(48, 30): (polys, [(ledge, landing)])}
                self.assertEqual(self.components([ramp[0]], tiles=tiles), [1, int(matched)])
                surface = pick_surface(
                    {0: [(104, 1, (0, (-8795, 804)))]},
                    {0: {"pts": [p[:2] for p in ramp], "plane": plane(ramp, (-8797, 804, 102)), "zs": (96, 108)}},
                    [(0, 0, 0)],
                    *ledge,
                    [0],
                    lambda *_: False,
                )
                self.assertEqual(surface, (0, 0) if matched else None)

    def test_a_drop_keeps_a_speck_only_a_place_would_lose(self):
        # Under a minimum of 2 polys the one-poly pit is a speck: no place keeps it, a drop from kept ground does, and
        # whether the walk leaves it is then the grid's question, even with a place on it.
        def half(n, z, upper):
            corner = (-8790.0, 800.0, z) if upper else (-8800.0, 810.0, z)
            return (n, [(-8800.0, 800.0, z), corner, (-8790.0, 810.0, z)], False, False)

        polys = [half(0, 100.0, True), half(1, 100.0, False), half(2, 60.0, True)]
        drop = ((-8792.0, 802.0, 100.0), (-8792.0, 802.0, 60.0))
        street, pit = (-8795.0, 803.0, 101.0), (-8792.0, 802.0, 61.0)
        for drops, spots, want in (
            ([], [street], [2, 2, 0]),
            ([drop], [street], [2, 2, 1]),
            ([drop], [street, pit], [2, 2, 1]),
        ):
            with (
                patch.object(gen_nav, "TILES", {(48, 30): "tile"}),
                patch.object(gen_nav, "BASE", {}),
                patch.object(gen_nav, "SIZE", array("i")),
                patch.object(gen_nav, "POCKET", {}),
                patch.object(gen_nav, "MIN_COMPONENT", 2),
                patch.object(gen_nav, "read_tile", lambda rc, d=drops: (polys, [(0, 1, None, None)], [], d)),
            ):
                gen_nav.components(spots)
                self.assertEqual(list(gen_nav.SIZE), want)
                # The one-way street portal reaches poly 1. Its grid exit needs the same check as the pit.
                self.assertEqual(gen_nav.POCKET, {1: 1, 2: 2} if drops else {1: 1})

    def test_a_drop_landing_in_a_tile_read_before_its_ledge_counts(self):
        # The ledge's tile (48, 30) sorts after the landing's tile (47, 30), which is read first.
        lower = [(0, [(-8270.0, 800.0, 60.0), (-8260.0, 800.0, 60.0), (-8260.0, 810.0, 60.0)], False, False)]
        upper = [(0, [(-8800.0, 800.0, 100.0), (-8790.0, 800.0, 100.0), (-8790.0, 810.0, 100.0)], False, False)]
        drop = ((-8792.0, 802.0, 100.0), (-8262.0, 802.0, 60.0))
        tiles = {(47, 30): (lower, []), (48, 30): (upper, [drop])}
        self.assertEqual(self.components([(-8792.0, 802.0, 101.0)], tiles=tiles), [1, 1])

    def test_late_and_local_drops_share_one_landing_collision_load_in_a_worker(self):
        def surface(number, x, z):
            return number, [(x, 800, z), (x + 8, 800, z), (x, 808, z)], False, False

        local, remote, target = (-8269, 801, 70), (-8799, 801, 70), (-8268, 801, 60)
        blocked = local, target
        open_drop = remote, (-8267, 801, 60)
        tiles = {
            (47, 30): ([surface(0, -8270, 60), surface(1, -8270, 70)], [blocked]),
            (48, 30): ([surface(0, -8800, 70)], [open_drop]),
        }

        class Collision:
            def __init__(self, directory, map_id, row, col, cells):
                with (Path(directory) / "loads").open("a") as log:
                    print(os.getpid(), row, col, file=log)

            def terrain_at(self, x, y):
                return 65 if x == target[0] else None

            def structure_at(self, x, y):
                return ()

        with (
            TemporaryDirectory() as directory,
            patch.object(gen_nav, "MAPS", directory),
            patch.object(gen_nav, "ClusterSurfaces", Collision),
        ):
            for jobs in (1, 2):
                for seed, kept in ((remote, [1, 0, 1]), (local, [0, 1, 0])):
                    loads = Path(directory) / "loads"
                    loads.write_text("")
                    self.assertEqual(self.components([seed], tiles=tiles, jobs=jobs), kept)
                    self.assertEqual(gen_nav.WALK_HIGH[0], math.inf if seed == remote else -math.inf)
                    self.assertEqual(gen_nav.BLOCKED_DROPS, {blocked})
                    pid, row, col = map(int, loads.read_text().split())
                    self.assertEqual((row, col), (47, 30))
                    self.assertEqual(pid == os.getpid(), jobs == 1)

    def test_tiles_without_a_fixed_place_are_refused(self):
        with self.assertRaises(SystemExit):
            self.components([(0.0, 0.0, 0.0)])


class TrappedTest(unittest.TestCase):
    """A pocket a drop alone reaches is kept only where the grid walks out of it, as the router would."""

    def trapped(self, ground, pocket, links=()):
        heights = dict.fromkeys(ground, (1, 0.0))
        with GraphLegalityTest.world(self, heights, links=links) as (grid, _):
            return gen_nav.trapped(grid, set(), pocket)

    def test_a_pocket_with_no_step_out_is_trapped_and_one_a_step_leaves_is_not(self):
        # Kept ground at cells 0 and 1; pocket 7 (cell 1 + GH) steps onto it, pocket 8 (cell 10) has no neighbour.
        gh = gen_nav.CELLS
        drops = [(0, 10, 5.0), (1, 1 + gh, 5.0)]
        self.assertEqual(self.trapped([0, 1, 1 + gh, 10], {1 + gh: 7, 10: 8}, drops), {8})

    def test_a_pocket_left_through_another_pocket_is_not_trapped(self):
        # Pocket 8 at cell 10 drops into pocket 7 at cell 20, which steps out onto kept ground at cell 21.
        drops = [(0, 10, 5.0), (10, 20, 5.0)]
        self.assertEqual(self.trapped([0, 10, 20, 21], {10: 8, 20: 7}, drops), set())

    def test_a_pocket_whose_only_way_out_is_up_a_drop_is_trapped(self):
        # VALLEY: the drop in is one way, so standing in the pit holds no step back to the ledge.
        self.assertEqual(self.trapped([0, 10, 11], {10: 7, 11: 7}, [(0, 10, 5.0)]), {7})

    def test_a_step_or_one_way_link_from_ground_that_stays_enters_a_removed_group(self):
        # Ground at cell 0 steps into removed cell 1, and a link lands in removed cell 2*GH from cell 4*GH; a link
        # out of removed cell 10*GH enters nothing. The navmesh-entered group 5 stays entered.
        gh = gen_nav.CELLS
        heights = dict.fromkeys((0, 1, 2 * gh, 4 * gh, 10 * gh), (1, 0.0))
        pocket = {1: 7, 2 * gh: 8, 10 * gh: 9}
        links = [(4 * gh, 2 * gh, 5.0), (10 * gh, 0, None)]
        with GraphLegalityTest.world(self, heights, links=links) as (grid, _):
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


class JoinPartsTest(unittest.TestCase):
    """A street another floor crowds out is held where it is the only walk between two parts of the grid."""

    def joining(self, ground, streets, links=()):
        heights = dict.fromkeys(ground, (1, 0.0))
        with GraphLegalityTest.world(self, heights, links=links) as (grid, _):
            return gen_nav.join_parts(grid, set(), streets, 1)

    def test_a_run_of_crowded_streets_between_two_parts_is_held(self):
        # Undercity's lane: cells 0 and 10 hold ground at either end, and cells 4 and 5 only the kerb above it.
        a, b = (4, None, 70), (5, None, 71)
        streets = [(a, [(0, 0), b]), (b, [a, (10, 0)])]
        self.assertEqual(self.joining([0, 10], streets), {(4, 70), (5, 71)})

    def test_a_crowded_street_beside_ground_the_grid_walks_stays_out(self):
        self.assertEqual(self.joining([0, 1, 10], [((4, None, 70), [(0, 0), (1, 0)])]), set())
        self.assertEqual(self.joining([0, 10], [((4, None, 70), [(0, 0)])]), set())

    def test_a_drop_one_way_does_not_join_two_parts(self):
        streets = [((4, None, 70), [(0, 0), (10, 0)])]
        self.assertEqual(self.joining([0, 10], streets, [(0, 10, 5.0)]), {(4, 70)})
        self.assertEqual(self.joining([0, 10], streets, [(0, 10, 5.0), (10, 0, 5.0)]), set())


class EmitDeltaTest(unittest.TestCase):
    """A sorted cell or node delta, as a format 3 cluster's floor list and record list write it."""

    def test_a_small_delta_is_one_symbol(self):
        out = []
        gen_nav.emit_delta(out, 0)
        gen_nav.emit_delta(out, 62)
        self.assertEqual(out, [gen_nav.B64[0], gen_nav.B64[62]])

    def test_a_large_delta_is_a_symbol_then_three(self):
        out = []
        gen_nav.emit_delta(out, 63 + 12345)
        self.assertEqual(len(out[0]), 4)
        self.assertEqual(out[0][0], gen_nav.B64[63])
        self.assertEqual(out[0][1:], gen_nav.enc(12345, 3))

    def test_a_negative_delta_is_refused(self):
        with self.assertRaises(AssertionError):
            gen_nav.emit_delta([], -1)


class RoadsTest(unittest.TestCase):
    def test_a_run_string_names_its_road_cells(self):
        # An off run of 10 then an on run of 3: cells 10, 11 and 12 are road.
        self.assertEqual(decode_road_runs("AKAAD/"), {10: 1.0, 11: 1.0, 12: 1.0})

    def test_a_run_keeps_its_coverage(self):
        # Off for 10, then 3 cells at coverage 1/63: faint paint is a road cell with its own coverage, as the runtime
        # reads it, not a full road.
        self.assertEqual(decode_road_runs("AKAADB"), dict.fromkeys((10, 11, 12), 1 / 63))


class LayerEntranceTest(unittest.TestCase):
    def test_a_border_opening_preserves_the_straight_crossing_to_another_floor(self):
        c = gen_nav.CELLS
        u, v = (c - 1) * c + 10, c * c + 10
        side = v + 1
        with (
            GraphLegalityTest.world(self, {u: (1, -60), v: (1, -62), side: (1, -60)}, nx=2) as (grid, _),
            patch.object(gen_nav, "WET_STEPS", defaultdict(set)),
            patch.object(gen_nav, "NARROW_STEPS", defaultdict(set)),
        ):
            cuts = bytearray(len(grid))
            cuts[u] = (1 << gen_nav.DIRS[1, 0]) | (1 << gen_nav.DIRS[1, 1])
            cuts[v] = 1 << gen_nav.DIRS[0, 1]
            cuts[side] = 1 << gen_nav.DIRS[0, -1]
            gen_nav.WET_STEPS[0].update(((u, v), (u, side)))
            self.assertEqual(set(gen_nav.grid_entrances(grid, cuts)[1]), {(u, v)})
            # Both floors connect to the same neighbouring cell, so the cluster groups them in one border run.
            # Only the upper landing has a straight dry segment from the source. Both crossings are one way.
            gen_nav.assemble_floors(
                [(v, [(1, -56)])],
                [(u, 0, v, 1, gen_nav.NARROW_STEP), (v, 1, side, 0, None), (side, 0, v, 1, None)],
                directed=True,
            )
            self.assertEqual(set(gen_nav.grid_entrances(grid, cuts)[1]), {(u, v), (u, len(grid))})

    def test_a_drop_across_two_cells_beside_an_opening_is_no_grid_step(self):
        c = gen_nav.CELLS
        first, second = (c - 1) * c + 10, (c - 1) * c + 11
        ledge = second - 2 * c
        cells = {n: (1, -60) for n in (first, second, first + c, second + c, ledge)}
        with (
            GraphLegalityTest.world(self, cells, nx=2) as (grid, _),
            patch.object(gen_nav, "WET_STEPS", defaultdict(set)),
            patch.object(gen_nav, "NARROW_STEPS", defaultdict(set)),
        ):
            cuts = bytearray(len(grid))
            for n, side in ((first, 1), (second, -1)):
                cuts[n] = 1 << gen_nav.DIRS[1, 0] | 1 << gen_nav.DIRS[0, side]
                cuts[n + c] = 1 << gen_nav.DIRS[-1, 0] | 1 << gen_nav.DIRS[0, side]
            gen_nav.assemble_floors([], [(second, -60.0, ledge, -60.0, 9.0)], directed=True)
            edges = set(gen_nav.grid_entrances(grid, cuts)[1])
            self.assertEqual(edges, {(second, second + c), (second + c, second)}, "the two cells are one opening")


class RoadEntranceTest(unittest.TestCase):
    def test_a_road_crossing_gets_an_entrance_between_grid_ones(self):
        # One border, 67 crossings: the grid's runs put entrances near 9, 29, 49 and 63, but the road crosses at 10.
        c = gen_nav.CELLS
        grid = bytearray([1]) * (2 * c * c)
        u, w = (c - 1) * c + 10, c * c + 10
        with (
            patch.object(gen_nav, "CELLS", c),
            patch.object(gen_nav, "NX", 2),
            patch.object(gen_nav, "NY", 1),
            patch.object(gen_nav, "GW", 2 * c),
            patch.object(gen_nav, "GH", c),
            patch.object(gen_nav, "LINKS", defaultdict(dict)),
            patch.object(gen_nav, "LINKED_OF", defaultdict(list)),
            patch.object(gen_nav, "FLOOR_CELL", array("i")),
            patch.object(gen_nav, "ROAD_CELLS", {u: 1.0, w: 1.0}),
            patch.object(gen_nav, "BASE_Z", array("f", [0.0]) * len(grid)),
        ):
            nodes, edges = gen_nav.grid_hpa(grid, set())
        self.assertIn((u, w), edges, "the road crossing is an entrance")
        self.assertIn(u, nodes[0])
        self.assertIn(w, nodes[1])


class RoadCoveragePruneTest(unittest.TestCase):
    def test_faint_paint_does_not_prune_the_road_edge(self):
        # Entrances A, X and B on a straight lane painted at 1/63 coverage; a fully painted road bends from A to B
        # beside it. At the road factor the runtime charges the faint lane nearly the full off-road penalty, so the
        # road edge (A, B) is the only cheap way and must stay (#972). Counting faint cells as road would certify
        # A, X, B as a two-hop path at every factor and drop it.
        c = gen_nav.CELLS
        grid = bytearray(c * c)
        roads = {}
        for y in range(10, 51):
            grid[10 * c + y] = 1
            roads[10 * c + y] = 1 / 63
            grid[14 * c + y] = 1
            roads[14 * c + y] = 1.0
        for x in range(11, 14):
            for y in (10, 50):
                grid[x * c + y] = 1
                roads[x * c + y] = 1.0
        a, x, b = 10 * c + 10, 10 * c + 30, 10 * c + 50
        with (
            patch.object(gen_nav, "CELLS", c),
            patch.object(gen_nav, "NX", 1),
            patch.object(gen_nav, "NY", 1),
            patch.object(gen_nav, "GW", c),
            patch.object(gen_nav, "GH", c),
            patch.object(gen_nav, "LINKS", defaultdict(dict)),
            patch.object(gen_nav, "LINKED_OF", defaultdict(list)),
            patch.object(gen_nav, "FLOOR_CELL", array("i")),
            patch.object(gen_nav, "ROAD_CELLS", roads),
            patch.object(gen_nav, "BASE_Z", array("f", [0.0]) * len(grid)),
            patch.object(gen_nav, "_HPA", (grid, set(), {0: {a, x, b}})),
        ):
            found = gen_nav.cluster_edges(0)
        self.assertIn((a, x), found)
        self.assertIn((a, b), found, "the road edge survives faint paint beside it")


class MutualPruneTest(unittest.TestCase):
    def test_two_close_entrances_cannot_prune_each_others_edge(self):
        # A long corridor from A ends at a cell beside two entrances X and B, two cells apart. A to X and A to B cost
        # the same, and each is within the 2% prune slack of the other plus the short hop between them. Pruning
        # either against the other is fine alone, but both at once leave A with no edge to either (#1063): a
        # certificate's hops must each be shorter than the edge it prunes.
        c, length = 130, 120
        grid = bytearray(c * c)
        for y in range(0, length + 1):
            grid[10 * c + y] = 1
        for x in (9, 10, 11):
            grid[x * c + length + 1] = 1
        a, x, b = 10 * c, 9 * c + length + 1, 11 * c + length + 1
        with (
            patch.object(gen_nav, "CELLS", c),
            patch.object(gen_nav, "NX", 1),
            patch.object(gen_nav, "NY", 1),
            patch.object(gen_nav, "GW", c),
            patch.object(gen_nav, "GH", c),
            patch.object(gen_nav, "LINKS", defaultdict(dict)),
            patch.object(gen_nav, "LINKED_OF", defaultdict(list)),
            patch.object(gen_nav, "FLOOR_CELL", array("i")),
            patch.object(gen_nav, "ROAD_CELLS", {}),
            patch.object(gen_nav, "BASE_Z", array("f", [0.0]) * len(grid)),
            patch.object(gen_nav, "_HPA", (grid, set(), {0: {a, x, b}})),
        ):
            found = gen_nav.cluster_edges(0)
        self.assertTrue((a, x) in found or (a, b) in found, "A keeps an edge towards the pair")
        for edge in ((a, x), (a, b)):
            if edge in found:
                self.assertTrue(found[edge][-1], "the kept edge is a base edge")


class LinkedPortalBoxTest(unittest.TestCase):
    def test_a_steep_portal_cannot_borrow_height_outside_the_cells(self):
        c = gen_nav.CELLS
        i, j = 10 * c + 10, 11 * c + 10
        polys = {
            0: flat(0.0),
            1: {**flat(0.0), "steep": True, "plane": (85.0, 0.0, 0.0, 2.0, 0.0)},
            2: flat(8.0),
        }
        layers = {i: [(0.0, 1, (0, (83.0, 83.0)))], j: [(8.0, 1, (2, (91.0, 83.0)))]}
        # The entry touches the two-cell box near x=85, where the face is low. Its far end at x=95 is above
        # the exit, but outside the box in y: using that height invents a climb across the steep face.
        entry, exit = ((85.0, 86.0), (95.0, 100.0)), ((89.0, 82.0), (89.0, 84.0))
        portal = {(0, 1): entry, (1, 0): entry, (1, 2): exit, (2, 1): exit}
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
            patch.object(gen_nav, "load_window", lambda window: (polys, {0: {1}, 1: {0, 2}, 2: {1}}, portal)),
            patch.object(gen_nav, "rasterize_layers", return_value=layers),
            patch.object(gen_nav, "read_tile", lambda rc: ([], [], [], [])),
        ):
            _, _, _, _, links, own, *_ = gen_nav.rasterize_tile((0, 0))
        self.assertEqual(links, [(j, 0, i, 0, gen_nav.WET_STEP)])
        self.assertEqual((own[i], own[j]), (0, 2), "only the downhill direction remains walkable")

    def test_a_shared_edge_outside_the_cells_does_not_link_them(self):
        # Two surfaces whose polygons meet only at a doorway far outside the two cells: the old early return counted
        # that shared edge as a path between every facing pair of cells (#890).
        c = gen_nav.CELLS
        i, j = 10 * c + 10, 10 * c + 11
        polys = {0: flat(10.0), 1: flat(10.0)}
        layers = {i: [(10.0, 1, (0, (0.0, 0.0)))], j: [(10.0, 1, (1, (0.0, 0.0)))]}
        portal = {
            (0, 1): ((1000.0, 1000.0), (1000.0, 1008.0)),
            (1, 0): ((1000.0, 1008.0), (1000.0, 1000.0)),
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
            patch.object(gen_nav, "load_window", lambda window: (polys, {0: {1}, 1: {0}}, portal)),
            patch.object(gen_nav, "rasterize_layers", return_value=layers),
            patch.object(gen_nav, "read_tile", lambda rc: ([], [], [], [])),
        ):
            _, _, _, _, links, own, *_ = gen_nav.rasterize_tile((0, 0))
        self.assertEqual(links, [], "no step is written across the doorway")
        self.assertEqual((own[i], own[j]), (0, 0), "the facing cells cannot cross between them")


class WindingStepTest(unittest.TestCase):
    """A layered step whose only walk winds inside its two cells costs the walk, not one grid step (#1754)."""

    def rect(self, x0, x1, y0, y1, z):
        pts = [(x0, y0, z), (x1, y0, z), (x1, y1, z), (x0, y1, z)]
        c = tuple(sum(p[a] for p in pts) / len(pts) for a in range(3))
        return {"pts": [p[:2] for p in pts], "plane": plane(pts, c), "c": c, "steep": False, "water": False}

    def links(self, ramp, anchors=((83.0, 83.0), (91.0, 83.0))):
        # Two cells, each with ground at 0 and a floor at 8. The floors meet through the ramp's portals.
        c = gen_nav.CELLS
        i, j = 10 * c + 10, 11 * c + 10
        polys = {
            0: self.rect(79, 88, 79, 88, 0.0),
            1: self.rect(80, 86, 80, 86, 8.0),
            2: self.rect(80, 95, 86, 88, 8.0),
            3: self.rect(88, 95, 80, 86, 8.0),
            4: self.rect(88, 96, 79, 88, 0.0),
        }
        layers = {
            i: [(0.0, 1, (0, (83.0, 83.0))), (8.0, 1, (1, anchors[0]))],
            j: [(0.0, 1, (4, (91.0, 83.0))), (8.0, 1, (3, anchors[1]))],
        }
        return i, j, self.rasterize(polys, [(0, 4, (88.0, 79.0), (88.0, 88.0)), *ramp], layers)

    def rasterize(self, polys, portals, layers):
        c = gen_nav.CELLS
        portal = {}
        for a, b, p, q in portals:
            portal[(a, b)], portal[(b, a)] = (p, q), (q, p)
        adj = defaultdict(set)
        for a, b in portal:
            adj[a].add(b)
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
            patch.object(gen_nav, "load_window", lambda window: (polys, adj, portal)),
            patch.object(gen_nav, "rasterize_layers", return_value=layers),
            patch.object(gen_nav, "read_tile", lambda rc: ([], [], [], [])),
        ):
            return gen_nav.rasterize_tile((0, 0))[4]

    def poly(self, pts, z, fall=0.0):
        """A polygon at height z, or a face descending `fall` yards per yard of x from z at its first corner."""
        pts = [(x, y, z - fall * (x - pts[0][0])) for x, y in pts]
        c = tuple(sum(p[a] for p in pts) / len(pts) for a in range(3))
        return {"pts": [p[:2] for p in pts], "plane": plane(pts, c), "c": c, "steep": fall > 0, "water": False}

    def test_a_floor_lying_over_the_walk_does_not_shorten_it(self):
        # A switchback: the upper flight covers the lower floor in plan, and the walk still goes by the landing.
        c = gen_nav.CELLS
        i, j = 10 * c + 10, 10 * c + 11
        polys = {
            0: self.poly([(80, 80), (86, 80), (86, 88), (80, 88)], 0.0),
            1: self.poly([(86, 80), (88, 80), (88, 92), (86, 92)], 3.0),
            2: self.poly([(80, 81), (85, 81), (86, 88), (86, 92), (80, 92)], 6.0),
            3: self.poly([(78, 78), (98, 78), (98, 98), (78, 98)], -20.0),
        }
        layers = {
            i: [(-20.0, 1, (3, (84.0, 84.0))), (0.0, 1, (0, (81.0, 83.0)))],
            j: [(-20.0, 1, (3, (84.0, 92.0))), (6.0, 1, (2, (81.0, 88.2)))],
        }
        portals = [(0, 1, (86.0, 80.0), (86.0, 88.0)), (1, 2, (86.0, 88.0), (86.0, 92.0))]
        walks = [link[4] for link in self.rasterize(polys, portals, layers) if isinstance(link[4], gen_nav.Walk)]
        self.assertEqual([round(walk, 1) for walk in walks], [14.8, 14.8])

    def test_a_floor_over_the_corner_in_line_with_a_later_edge_does_not_shorten_the_walk(self):
        # The last flight is entered at y 80-83, in line with the landing's corner that the flight covers in plan.
        c = gen_nav.CELLS
        i, j = 10 * c + 10, 10 * c + 11
        polys = {
            0: self.poly([(78, 78), (80, 78), (80, 90), (78, 90)], 0.0),
            1: self.poly([(78, 90), (88, 90), (88, 92), (78, 92)], 0.0),
            2: self.poly([(88, 80), (90, 80), (90, 92), (88, 92)], 3.0),
            3: self.poly([(78, 80), (88, 80), (88, 91), (78, 91)], 6.0),
            4: self.poly([(70, 70), (100, 70), (100, 100), (70, 100)], -20.0),
        }
        start, end = (79.0, 82.0), (79.0, 89.0)
        layers = {
            i: [(-20.0, 1, (4, (84.0, 84.0))), (0.0, 1, (0, start))],
            j: [(-20.0, 1, (4, (84.0, 92.0))), (6.0, 1, (3, end))],
        }
        portals = [
            (0, 1, (78.0, 90.0), (80.0, 90.0)),
            (1, 2, (88.0, 90.0), (88.0, 92.0)),
            (2, 3, (88.0, 80.0), (88.0, 83.0)),
        ]
        with patch.object(gen_nav, "MARGIN", 6.0):
            links = self.rasterize(polys, portals, layers)
        corners = [start, (80.0, 90.0), (88.0, 90.0), (88.0, 83.0), end]
        walk = sum(math.dist(p, q) for p, q in zip(corners, corners[1:], strict=False))
        walks = [link[4] for link in links if isinstance(link[4], gen_nav.Walk)]
        self.assertEqual([round(w, 3) for w in walks], [round(gen_nav.CS + walk - 7, 3)] * 2)

    def test_a_sliver_between_two_floors_does_not_lengthen_the_walk(self):
        # The sliver has no width, so its own centre is on the edge and only float noise says which side it is on.
        c = gen_nav.CELLS
        i, j = 10 * c + 10, 11 * c + 10
        lean = 0.1 / 3
        line = [(88 + lean * (y - 84), y) for y in (80.0, 82.0, 83.1, 87.9)]
        polys = {
            0: self.poly([(80, 80), *line, (80, 87.9)], 8.0),
            1: self.poly(line, 8.0),
            2: self.poly([(96, 80), (96, 87.9), *line[::-1]], 8.0),
            3: self.poly([(70, 70), (105, 70), (105, 105), (70, 105)], -20.0),
        }
        start, end = (87.0, 87.0), (89.0, 87.0)
        layers = {
            i: [(-20.0, 1, (3, (84.0, 84.0))), (8.0, 1, (0, start))],
            j: [(-20.0, 1, (3, (92.0, 84.0))), (8.0, 1, (2, end))],
        }
        portals = [(0, 1, line[0], line[1]), (1, 2, line[0], line[1])]
        links = self.rasterize(polys, portals, layers)
        walk = math.dist(start, line[1]) + math.dist(line[1], end)
        walks = [link[4] for link in links if isinstance(link[4], gen_nav.Walk)]
        self.assertEqual([round(w, 3) for w in walks], [round(gen_nav.CS + walk - 2, 3)] * 2)

    def test_a_straight_leg_meets_its_gates_in_turn(self):
        start, end = (15.0, 5.0), (15.0, 15.0)
        # Two doors in one wall: the way out through the first does not come back through the second.
        doors = [((0.0, 8.0), (0.0, 10.0)), ((0.0, 18.0), (0.0, 20.0))]
        self.assertFalse(gen_nav.meets_gates(start, end, doors))
        self.assertFalse(gen_nav.meets_gates((0.0, 10.0), end, doors[1:]))
        self.assertTrue(gen_nav.meets_gates((0.0, 10.0), (0.0, 18.0), doors))
        # A tile border's two sides round apart, and a walk can cross there and come straight back.
        border = [((10.0, 10.0 + off), (20.0, 10.0 + off)) for off in (0.0, -0.0002, 0.0)]
        self.assertTrue(gen_nav.meets_gates(start, end, border))
        self.assertTrue(gen_nav.meets_gates(end, start, border))
        steps = [((10.0, y), (20.0, y)) for y in (8.0, 12.0)]
        self.assertTrue(gen_nav.meets_gates(start, end, steps))
        self.assertFalse(gen_nav.meets_gates(start, end, steps[::-1]))

    def test_no_walk_runs_down_a_steep_face(self):
        # A walk is a two-way step, and the face between the floors can only be slid down.
        c = gen_nav.CELLS
        i, j = 10 * c + 10, 11 * c + 11
        polys = {
            0: self.poly([(78, 78), (83, 78), (83, 98), (78, 98)], 10.0),
            1: self.poly([(83, 78), (86, 78), (86, 98), (83, 98)], 10.0, fall=2.0),
            2: self.poly([(86, 78), (98, 78), (98, 98), (86, 98)], 4.0),
            3: self.poly([(78, 78), (98, 78), (98, 98), (78, 98)], -20.0),
        }
        layers = {
            i: [(-20.0, 1, (3, (84.0, 84.0))), (10.0, 1, (0, (80.5, 87.9)))],
            j: [(-20.0, 1, (3, (92.0, 92.0))), (4.0, 1, (2, (88.2, 95.9)))],
        }
        portals = [(0, 1, (83.0, 90.0), (83.0, 98.0)), (1, 2, (86.0, 90.0), (86.0, 98.0))]
        links = self.rasterize(polys, portals, layers)
        self.assertFalse([link for link in links if isinstance(link[4], gen_nav.Walk)])

    def test_a_winding_ramp_costs_its_walk(self):
        # Up the strip at y 86 and back down: 16.3 yards between anchors 8 apart, so 8.3 past the grid's step.
        i, j, links = self.links([(1, 2, (80.0, 86.0), (82.0, 86.0)), (2, 3, (92.0, 86.0), (94.0, 86.0))])
        self.assertEqual([link[:4] for link in links], [(i, 8.0, j, 8.0), (j, 8.0, i, 8.0)])
        for link in links:
            self.assertIsInstance(link[4], gen_nav.Walk)
            self.assertAlmostEqual(link[4], gen_nav.CS + 2 + 2 * math.sqrt(10), places=6)

    def test_a_straight_floor_step_keeps_the_grid_price(self):
        # Anchors off the cell centres lengthen the walk between them, not the step the runtime takes.
        for anchors in (((83.0, 83.0), (91.0, 83.0)), ((83.0, 81.0), (91.0, 85.5))):
            _, _, links = self.links([(1, 3, (88.0, 80.0), (88.0, 86.0))], anchors)
            self.assertFalse(any(isinstance(link[4], gen_nav.Walk) for link in links), links)

    def test_a_detour_within_half_a_cell_keeps_the_grid_price(self):
        # Round the end of a wall, 9.8 yards between anchors 8 apart: a walker on a longer line does not touch both.
        i, j, links = self.links([(1, 3, (88.0, 80.0), (88.0, 80.2))])
        self.assertEqual([link[:4] for link in links], [(i, 1, j, 1), (j, 1, i, 1)])
        self.assertFalse(any(isinstance(link[4], gen_nav.Walk) for link in links), links)

    def test_a_flat_open_floor_clipped_to_a_corner_keeps_the_straight_price(self):
        # The floor is three rectangles. The diagonal cells clip the A-C portal to a sliver in the corner, and a
        # midpoint chain preferred it; the real walk crosses A-B and B-C straight between the cell centres.
        c = gen_nav.CELLS
        i, j = 10 * c + 10, 11 * c + 11
        polys = {
            0: self.rect(70, 105, 70, 105, 0.0),
            1: self.rect(70, 86.0724, 70, 105, 8.0),
            2: self.rect(86.0724, 105, 70, 88.3653, 8.0),
            3: self.rect(86.0724, 105, 88.3653, 105, 8.0),
        }
        portal = {}
        for u, v, p, q in [
            (1, 2, (86.0724, 70.0), (86.0724, 88.3653)),
            (2, 3, (86.0724, 88.3653), (105.0, 88.3653)),
            (1, 3, (86.0724, 88.3653), (86.0724, 105.0)),
        ]:
            portal[u, v], portal[v, u] = (p, q), (q, p)
        adj = defaultdict(set)
        for u, v in portal:
            adj[u].add(v)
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
            patch.object(gen_nav, "load_window", lambda window: (polys, adj, portal)),
            patch.object(gen_nav, "read_tile", lambda rc: ([], [], [], [])),
        ):
            ai, aj = cell_centre(i), cell_centre(j)
            layers = {
                i: [(0.0, 1, (0, ai)), (8.0, 1, (1, ai))],
                j: [(0.0, 1, (0, aj)), (8.0, 1, (3, aj))],
            }
            with patch.object(gen_nav, "rasterize_layers", return_value=layers):
                links = gen_nav.rasterize_tile((0, 0))[4]
        self.assertFalse(any(isinstance(link[4], gen_nav.Walk) for link in links), links)
        self.assertIn((i, 1, j, 1), [link[:4] for link in links])


class SliverTest(unittest.TestCase):
    """Map 0 tile (46, 34) poly 7089: a triangle whose float32 vertices are collinear in the horizontal plane."""

    PTS = [
        (-7565.86669921875, -1355.199951171875, 331.0),
        (-7565.33349609375, -1353.066650390625, 332.5),
        (-7566.39990234375, -1357.3333740234375, 333.0),
    ]
    BOX = (-7570.149253731344, -7562.188, -1353.233830845771, -1345.2736)

    def test_clipped_centroid_stays_inside_the_piece(self):
        piece = clip_convex([p[:2] for p in self.PTS], self.BOX)
        c = centroid(piece)
        self.assertIsNotNone(c)
        xs, ys = [p[0] for p in piece], [p[1] for p in piece]
        self.assertTrue(min(xs) - 1e-6 <= c[0] <= max(xs) + 1e-6, (c, piece))
        self.assertTrue(min(ys) - 1e-6 <= c[1] <= max(ys) + 1e-6, (c, piece))

    def test_height_stays_within_the_vertices(self):
        c = tuple(sum(p[a] for p in self.PTS) / 3 for a in range(3))
        p = {"plane": plane(self.PTS, c), "zs": (331.0, 333.0)}
        for x, y in ((-7549.0, -1350.2523148148148), (-7565.847040024495, -1355.2023423371702)):
            self.assertTrue(331.0 <= height(p, x, y) <= 333.0)


if __name__ == "__main__":
    unittest.main()
