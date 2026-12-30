import math
import unittest
from collections import defaultdict
from tempfile import TemporaryDirectory
from unittest.mock import patch

from tools.baker import gen_nav as nav


class WalkTest(unittest.TestCase):
    def measurements(self, polys, links, points, pairs):
        mesh = nav.step_walks
        faces, gates, _ = mesh.dry_mesh(polys, links, lambda i: i)
        with TemporaryDirectory() as directory:
            rows = mesh.search(nav, mesh.build(directory), faces, gates, points, pairs)
            return list(rows)

    def measure(self, polys, links, points, pairs):
        return [row[0] for row in self.measurements(polys, links, points, pairs)]

    def test_only_remove_a_direction_with_a_surviving_witness(self):
        # 0 can still reach 3 through 2. The only entrance into 1 must stay.
        grid = bytearray([1] * 4)
        masks = bytearray([21, 0, 4, 128])
        wet = defaultdict(set, {0: {(0, 3), (0, 1), (0, 2)}})
        with patch.multiple(
            nav,
            GW=2,
            GH=2,
            NY=1,
            CELLS=2,
            CS=8,
            WET_STEPS=wet,
            STEP_YARDS=defaultdict(dict),
            LINKS={},
            WALKS=set(),
            TURNS=defaultdict(dict),
        ):
            missing = (-1, 0, 0, 0, 0)
            rows = [missing, missing, (10.6, 8, 0, 0, 0)]
            nav.step_walks.price(nav, grid, masks, [(0, [(0, 3), (0, 1), (0, 2)], rows)])
            self.assertEqual(masks, bytearray([5, 0, 4, 128]))
            self.assertEqual(dict(nav.moves(None, grid, masks, 0, (0, 1, 0, 1))), {1: 8, 2: 11})
            self.assertEqual(dict(nav.moves(None, grid, masks, 3, (0, 1, 0, 1))), {0: 8 * math.sqrt(2)})

    def test_projected_endpoint_cannot_replace_a_measured_walk(self):
        # The nearest polygon stops one yard short of the dock. Its clipped
        # walk does not measure the entire crossing between the two anchors.
        yards = defaultdict(dict)
        with patch.multiple(
            nav,
            GW=2,
            GH=2,
            NY=1,
            CELLS=2,
            CS=8,
            WET_STEPS=defaultdict(set),
            STEP_YARDS=yards,
            # Node 4 is the dock above base cell 3. Only layered steps enter WALKS.
            FLOOR_CELL=[3],
            FLOOR_VAL=[1],
            FLOOR_Z=[10],
            FLOOR_LAYER=[1],
            FLOORS_AT={3: [4]},
            FLOORS_OF={0: [4]},
            LINKED_OF={0: [0, 4]},
            LINKS={0: {4: 28}, 4: {0: 28}},
            WALKS={(0, 4), (4, 0)},
            TURNS=defaultdict(dict),
        ):
            rows = [(26.4, 11.9, 0, 0, 1), (26.4, 11.3, 0, 0, 0)]
            nav.step_walks.price(nav, bytearray([1] * 4), bytearray(4), [(0, [(0, 4), (4, 0)], rows)])
            self.assertEqual(yards[0], {(0, 4): 28, (4, 0): 26})
            stream = nav.encode_directed_floors(0, lambda node: node).split("[")[1]
            # Two landing prices in floor-then-base order, no separate base mask price.
            self.assertEqual(stream[:8], nav.enc(5, 3) + nav.enc(0, 3) + nav.enc(26, 1) + nav.enc(28, 1))

    def test_drop_shortens_only_the_intervals_it_crosses(self):
        with patch.multiple(nav, GW=10, GH=10, CS=8):
            xs, ys = nav.graph_axes({(11, 88): (7, 7)})
            self.assertLessEqual(math.hypot(xs[8] - xs[1], ys[8] - ys[1]), 700)
            self.assertEqual(xs[9] - xs[8], 800)

    def test_standing_points_on_overlapping_floors(self):
        # Identical footprints. Upstairs a wall leaves a two-yard opening. The
        # ground floor has the same opening and an open passage in the middle.
        polys, links = [], []
        for level in (0, 10):
            for x in (0, 8):
                pts = [(x, 0, level), (x + 8, 0, level), (x + 8, 8, level), (x, 8, level)]
                polys.append((len(polys), pts, False, False))
            u = len(polys) - 2
            for a, b in ((u, u + 1), (u + 1, u)):
                links.append((a, b, (8, 0), (8, 2 if level else 8)))
        points = [(4, 6, 10), (12, 6, 10), (4, 1, 10), (12, 1, 10), (4, 6, 0), (12, 6, 0)]
        with patch.object(nav, "CS", 8):
            rows = self.measurements(polys, links, points, [(0, 1), (1, 0), (2, 3), (4, 5)])
        for i, (yards, _, dx, dy, _) in enumerate(rows[:2]):
            self.assertAlmostEqual(yards, 2 * math.hypot(4, 4), places=5)
            self.assertNotEqual((dx, dy), (0, 0), "missing doorway turn")
            # Decode the lattice position as Path.lua does. The segment that crosses
            # the wall at x=8 must pass through its two-yard opening.
            x = 8 + (round(3.5 * (1 + (dx + points[i][0] - 8) / 8)) / 3.5 - 1) * 8
            y = 4 + (round(3.5 * (1 + dy / 8)) / 3.5 - 1) * 8
            crossing = y + (6 - y) * abs(x - 8) / max(x - 4, 12 - x)
            self.assertTrue(0 <= crossing <= 2, crossing)
        self.assertEqual([row[0] for row in rows[2:]], [0, 0])

    def test_uphill_and_downhill_are_separate_walks(self):
        pts = [(0, 0, 0), (16, 0, 16), (16, 8, 16), (0, 8, 0)]
        points = [(4, 4, 4), (12, 4, 12)]
        self.assertEqual(self.measure([(0, pts, False, True)], [], points, [(0, 1), (1, 0)]), [-1, 0])

    def test_steep_run_keeps_its_entry_ceiling_until_level_ground(self):
        step = nav.PLAYER_STEP / 2
        # Two equal one-step rises. Only the second has a non-steep landing.
        polys, links, points = [], [], []
        for y, landing in [(0, False), (16, True)]:
            base = len(polys)
            for x, end, z, steep in [(0, 6, 0, True), (6, 10, step, not landing), (10, 16, step, True)]:
                pts = [(x, y, z), (end, y, z), (end, y + 8, z), (x, y + 8, z)]
                polys.append((len(polys), pts, False, steep))
            for u, x in [(base, 6), (base + 1, 10)]:
                for a, b in [(u, u + 1), (u + 1, u)]:
                    links.append((a, b, (x, y), (x, y + 8)))
            points.extend([(4, y + 4, 0), (12, y + 4, step)])
        pairs = [(0, 1), (1, 0), (2, 3), (3, 2)]
        self.assertEqual(self.measure(polys, links, points, pairs), [-1, 0, 0, 0])
