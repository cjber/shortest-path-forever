"""Which steps the bake takes between layered cells, and what a winding one costs."""

import math
import unittest
from collections import defaultdict
from unittest.mock import patch

# The module, not its class: an imported TestCase would run again here.
from tools import gen_nav_graph_test
from tools.baker import gen_nav
from tools.baker.gen_nav import cell_centre
from tools.baker.geometry import plane


class DropBesideOpeningTest(unittest.TestCase):
    def test_a_drop_across_two_cells_beside_an_opening_is_no_grid_step(self):
        c = gen_nav.CELLS
        first, second = (c - 1) * c + 10, (c - 1) * c + 11
        ledge = second - 2 * c
        cells = {n: (1, -60) for n in (first, second, first + c, second + c, ledge)}
        with (
            gen_nav_graph_test.GraphLegalityTest.world(self, cells, nx=2) as (grid, _),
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
