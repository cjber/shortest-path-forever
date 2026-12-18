import math
import os
import unittest
from pathlib import Path
from types import SimpleNamespace

from tools import nav_reference
from tools.baker import gen_nav
from tools.baker.geometry import downhill_portal, plane
from tools.gen_caves_cities import Graph
from tools.nav_reference import Reference
from tools.route_truth import Truth


def mesh(polys, portals):
    """A Reference over hand-made polys: name -> (corners (x, y, z), steep); portals: (a, b) -> two ends, both ways."""
    ref = Reference.__new__(Reference)
    ref._bank_landings = {}
    ref.polys, ref.adj, ref.portal, ref.drops, ref.cells = {}, {}, {}, {}, {}
    for key, (pts, steep) in polys.items():
        c = tuple(sum(p[a] for p in pts) / len(pts) for a in range(3))
        ref.polys[key] = {
            "pts": pts,
            "xy": [p[:2] for p in pts],
            "plane": plane(pts, c),
            "steep": steep,
            "water": False,
            "zs": (min(p[2] for p in pts), max(p[2] for p in pts)),
        }
        xs, ys = [p[0] for p in pts], [p[1] for p in pts]
        for bx in range(int(min(xs) // 8), int(max(xs) // 8) + 1):
            for by in range(int(min(ys) // 8), int(max(ys) // 8) + 1):
                ref.cells.setdefault((bx, by), []).append(key)
    for (a, b), (p1, p2) in portals.items():
        ref.adj.setdefault(a, set()).add(b)
        ref.adj.setdefault(b, set()).add(a)
        ref.portal[(a, b)], ref.portal[(b, a)] = (p1, p2), (p2, p1)
    return ref


def square(x0, x1, y0, y1, z=lambda x, y: 0.0):
    return [(x, y, z(x, y)) for x, y in ((x0, y0), (x1, y0), (x1, y1), (x0, y1))]


class WalkTest(unittest.TestCase):
    """Reference.walk over a hand-made navmesh."""

    def test_clamp_gap_and_hidden_opening(self):
        # Two ramps rise at different positions along the seam. Their separation
        # reaches four yards in the middle and vanishes at either end.
        ref = mesh(
            {"a": (square(-1, 0, 0, 8), False), "b": (square(0, 1, 0, 8), False)},
            {("a", "b"): ((0, 0), (0, 8))},
        )
        ref.polys["a"].update(plane=(0, 0, 0, 0, 1), zs=(0, 4))
        for offset, limits, bands in [
            (-4, (0, 4), [(0, 2), (6, 8)]),
            (-1, (3, 7), [(1, 7)]),
            (0, (6, 10), [(4, 6)]),
            (2, (6, 10), [(4, 4)]),
            (0, (0, 4), [(0, 8)]),
        ]:
            ref.polys["b"].update(plane=(0, 0, offset, 0, 1), zs=limits)
            ref._clipped = {edge: ref._crossings(*edge) for edge in ref.portal}
            ref._index_reachability()
            for u, v in ref.portal:
                with self.subTest(offset=offset, limits=limits, direction=(u, v)):
                    gates = ref._clipped[u, v]
                    self.assertEqual(sorted(tuple(sorted((p[1], q[1]))) for p, q in gates), bands)
                    for y in (0, 4, 8):
                        x = -1 if u == "a" else 1
                        start = (x, y, ref.height(u, x, y))
                        end = (-x, y, ref.height(v, -x, y))
                        walk = ref.walk(start, end, (u, v))
                        shift = min(max(lo - y, y - hi, 0) for lo, hi in bands)
                        self.assertAlmostEqual(walk.length, 2 * math.hypot(1, shift))

    def test_point_gate_before_another_portal(self):
        ref = mesh(
            {name: (square(x, x + 1, 0, 8), False) for x, name in enumerate(("a", "b", "c"))},
            {("a", "b"): ((1, 0), (1, 8)), ("b", "c"): ((2, 0), (2, 8))},
        )
        ref.polys["a"].update(plane=(0, 0, 0, 0, 1), zs=(0, 4))
        for name in ("b", "c"):
            ref.polys[name].update(plane=(0, 0, 2, 0, 1), zs=(6, 10))
        start, goal = (0, 1, 1), (3, 2, 6)
        for a, b, faces in ((start, goal, ("a", "c")), (goal, start, ("c", "a"))):
            walk = ref.walk(a, b, faces)
            self.assertIsNotNone(walk)
            self.assertAlmostEqual(walk.length, math.hypot(1, 3) + math.hypot(2, 2))

    def test_singleton_on_visibility_boundary(self):
        ref = mesh(
            {name: (square(i, i + 1, 0, 8), False) for i, name in enumerate("abcd")},
            {("a", "b"): ((1, 0), (1, 2)), ("b", "c"): ((2, 0), (2, 6)), ("c", "d"): ((3, 6), (3, 6))},
        )
        # From the origin, the ray through (1, 2) divides the next gate at
        # (2, 4). Both arrival windows meet there on the way to the point gate.
        start, goal = (0, 0, 0), (4, 8, 0)
        walk = ref.walk(start, goal, ("a", "d"))
        self.assertIsNotNone(walk)
        self.assertAlmostEqual(walk.length, math.dist(start, goal))

    def test_run_down_dry_shore_between_disjoint_openings(self):
        ref = mesh(
            {"bank": (square(-1, 0, 0, 8), False), "dry": (square(0, 1, 0, 8), True)},
            {("bank", "dry"): ((0, 0), (0, 8))},
        )
        ref.polys["bank"].update(water=True, plane=(0, 0, -4, 0, 1), zs=(0, 4))
        ref.polys["dry"].update(plane=(0, 0, 0, 0, 1), zs=(0, 4))
        walk = ref.walk((-0.1, 5.9, 1.9), (-0.1, 0, 0), ("bank", "bank"), running=True)
        self.assertEqual(walk.polys, ["bank", "dry", "bank"])
        crossings = [y for x, y, _ in walk.points if x == 0]
        self.assertEqual(max(crossings), 6)
        self.assertLessEqual(min(crossings), 2)
        offset = 0.1 / math.sqrt(gen_nav.SWIM**2 - 1)
        self.assertAlmostEqual(walk.cost, gen_nav.SWIM * (math.hypot(0.1, 0.1) + math.hypot(0.1, offset)) + 6 - offset)

    def test_split_shore_landings_stay_on_the_return_gate(self):
        ref = mesh(
            {"bank": (square(-1, 0, 0, 8), False), "dry": (square(0, 1, 0, 8), True)},
            {("bank", "dry"): ((0, 0), (0, 8))},
        )
        ref.polys["bank"].update(water=True, plane=(0, 0, -4, 0, 1), zs=(0, 4))
        ref.polys["dry"].update(plane=(0, 0, 0, 0, 1), zs=(0, 4))
        for u, v in ref.portal:
            gates = ref._crossings(u, v)
            self.assertEqual(len(gates), 2)
            for gate, other in (gates, gates[::-1]):
                cur = SimpleNamespace(poly=u, previous=SimpleNamespace(poly=v), drop=None, interface=True, gate=gate)
                landings = ref._bank_shore(cur, v, gate)
                self.assertEqual(set((landings[0], landings[-1])), set(gate))
                self.assertIsNone(ref._bank_shore(cur, v, other))

    def test_wetlands_native_portal_witnesses(self):
        # Raw portal coordinates, fitted face planes and native vertex extrema from #1727.
        cases = [
            (
                (41, 37),
                1015,
                752,
                ((-5269.33349609375, -2901.333251953125), (-5269.33349609375, -2922.66650390625)),
                (
                    (
                        (
                            -5257.65341796875,
                            -2911.253173828125,
                            341.181787109375,
                            -0.14652896171327146,
                            -0.2917331316986096,
                        ),
                        (337.581787109375, 348.081787109375),
                    ),
                    (
                        (
                            -5280.0001953125,
                            -2910.8798828125,
                            342.381787109375,
                            -0.004386767736914465,
                            -0.5330903884948266,
                        ),
                        (337.081787109375, 348.081787109375),
                    ),
                ),
                (-5269.33349609375, -2921.331978562952),
                False,
                None,
            ),
            (
                (39, 36),
                22,
                28,
                ((-4256.533203125, -2606.13330078125), (-4266.66650390625, -2616.2666015625)),
                (
                    (
                        (
                            -4257.86650390625,
                            -2611.6798828125,
                            79.86678466796874,
                            -0.08299510954039614,
                            0.37397751139270674,
                        ),
                        (76.26678466796875, 81.76678466796875),
                    ),
                    (
                        (
                            -4261.9332275390625,
                            -2609.9332275390625,
                            82.14178466796875,
                            -1.1619092567682028,
                            0.977047877013206,
                        ),
                        (79.76678466796875, 84.76678466796875),
                    ),
                ),
                (-4265.432387702487, -2615.0324853587367),
                True,
                None,
            ),
            (
                (39, 36),
                560,
                593,
                ((-4224.0, -2432.0), (-4236.2666015625, -2432.0)),
                (
                    (
                        (
                            -4230.533284505208,
                            -2435.333251953125,
                            239.26678466796875,
                            -0.36567176224393366,
                            -0.4589526519653083,
                        ),
                        (233.76678466796875, 241.76678466796875),
                    ),
                    (
                        (
                            -4230.9332275390625,
                            -2430.5333251953125,
                            238.01678466796875,
                            -0.750022888882107,
                            -0.23861006998289197,
                        ),
                        (233.76678466796875, 241.76678466796875),
                    ),
                ),
                (-4236.175389531417, -2432.0),
                True,
                2,
            ),
        ]
        for tile, a, b, edge, faces, witness, legal, count in cases:
            ref = mesh({k: (square(0, 1, 0, 1), False) for k in (a, b)}, {(a, b): edge})
            for key, (coefficients, limits) in zip((a, b), faces, strict=True):
                ref.polys[key].update(plane=coefficients, zs=limits)
            axis = max(range(2), key=lambda i: abs(edge[0][i] - edge[1][i]))
            for u, v in ref.portal:
                with self.subTest(tile=tile, direction=(u, v)):
                    gates = ref._crossings(u, v)
                    if count is not None:
                        self.assertEqual(len(gates), count)
                    spans = [sorted((p[axis], q[axis])) for p, q in gates]
                    self.assertEqual(any(lo <= witness[axis] <= hi for lo, hi in spans), legal)
                    for gate in gates:
                        for xy in gate:
                            self.assertLessEqual(abs(ref.height(u, *xy) - ref.height(v, *xy)), gen_nav.PLAYER_STEP)

                    # Approach the witness across the side along its normal. Verify the
                    # traceback's actual crossing, including a bend to the step boundary.
                    p, q = edge
                    length = math.dist(p, q)
                    nx, ny = (q[1] - p[1]) / length, (p[0] - q[0]) / length
                    x, y = witness
                    first, last = (x - nx, y - ny), (x + nx, y + ny)
                    walk = ref.walk((*first, ref.height(u, *first)), (*last, ref.height(v, *last)), (u, v))
                    incoming, outgoing = walk.points[1:-1]
                    self.assertEqual(incoming[:2], outgoing[:2])
                    self.assertLessEqual(abs(incoming[2] - outgoing[2]), gen_nav.PLAYER_STEP)
                    if legal:
                        self.assertAlmostEqual(walk.length, math.dist(first, last))
                    else:
                        self.assertGreater(walk.length, math.dist(first, last))

    def test_adding_a_steep_entry_keeps_the_cheapest_corridor(self):
        def slope(x, y):
            return 2 * (y - x)

        ref = mesh(
            {
                "start": (square(-10, 0, 0, 25, slope), False),
                "ledge": ([(x, y, slope(x, y)) for x, y in ((0, 18.5), (0, 20), (5, 20), (5, 15))], False),
                "steep": (square(0, 5, 0, 20, slope), True),
                "goal": (square(0, 8, 20, 25, lambda x, y: 36), False),
                "bank": (square(5, 6, 10, 20, lambda x, y: 2 * y - 10), False),
                "path": (square(6, 8, 10, 20, lambda x, y: 10 + 2.6 * (y - 10)), False),
            },
            {
                ("start", "steep"): ((0, 0), (0, 10)),
                ("start", "ledge"): ((0, 18.5), (0, 20)),
                ("steep", "goal"): ((1.5, 20), (2, 20)),
                ("steep", "bank"): ((5, 10), (5, 20)),
                ("bank", "path"): ((6, 10), (6, 10.5)),
                ("path", "goal"): ((6, 20), (8, 20)),
            },
        )
        start, goal = (-5, 15, 40), (1.5, 22, 36)
        z = slope(5, 15.005)
        for running in (False, True):
            ref.drops.clear()
            baseline = ref.walk(start, goal, ("start", "goal"), running=running)
            self.assertEqual(baseline.polys, ["start", "steep", "bank", "path", "goal"])
            ref.drops["ledge"] = [("steep", (5, 15.005, z + 0.01), (5, 15.005, z))]
            walk = ref.walk(start, goal, ("start", "goal"), running=running)
            self.assertEqual(walk.polys, baseline.polys)
            self.assertAlmostEqual(walk.cost, baseline.cost)

    def test_rounded_exit_from_steep_face_keeps_entry_ceiling(self):
        face = {
            "plane": (
                -11733.1552734375,
                -172.35564168294272,
                43.90746561686198,
                1.4065934065934067,
                -0.9375143053330282,
            )
        }
        p, q = (-11733.134294569318, -172.50194124149095), (-11733.3330078125, -172.80007934570312)
        start = (-11733.196049125145, -172.58392777824784)
        goal = (-11733.18620398859, -172.59048970034345)
        ceiling = nav_reference.height(face, *start) + 0.01
        gate = nav_reference.Interface(nav_reference.PointSource(start, 0, 1), p, q, 1, None, (face, ceiling))
        price, _, exit_xy, _ = gate.sample(goal)
        self.assertLessEqual(nav_reference.height(face, *exit_xy), ceiling)
        self.assertAlmostEqual(price, math.dist(start, goal), places=12)

    def test_zero_analytic_rise_with_distinct_represented_heights(self):
        face = {"plane": (0.3, 0.7, 10.0, 1.3, -1.3)}
        p = (10000.14, 10000.14)
        q = (p[0] + 0.3, p[1] + 0.3)
        limit = min(nav_reference.height(face, *xy) for xy in (p, q))
        for ends in ((p, q), (q, p)):
            clip = downhill_portal(face, ends, limit - 0.01)
            self.assertIsNotNone(clip)
            self.assertTrue(all(nav_reference.height(face, *xy) <= limit for xy in clip))

    def test_level_portal_has_feasible_rounded_steep_entry(self):
        # steep-41: separately rounded XY on an exactly level native edge.
        face = {
            "plane": (
                -11733.1552734375,
                -172.35564168294272,
                43.90746561686198,
                -1.4065934065934067,
                0.9375143053330282,
            )
        }
        p = (-11733.134294569318, -172.50194124149095)
        q = (-11733.3330078125, -172.80007934570312)
        goal = (-11733.3, -172.7398897879452)
        start = (-11732.972563403498, -172.26995545712097)
        gate = nav_reference.Interface(nav_reference.PointSource(start, 0, 1), p, q, 1, face)
        price, _, entry, _ = gate.sample(goal)
        self.assertLessEqual(nav_reference.height(face, *goal), nav_reference.height(face, *entry) + 0.01)
        self.assertEqual(price, math.dist(start, entry) + math.dist(entry, goal))
        self.assertAlmostEqual(price, math.dist(start, goal), places=12)

    def setUp(self):
        # A steep face rises one yard per yard north, 0 at its south edge and 10 at its north edge. The goal is off
        # its east edge at height 9, so it is reached only by coming onto the face from above, round the west.
        self.ref = mesh(
            {
                "s": (square(0, 10, -10, 0), False),
                "w": (square(-10, 0, -10, 20, lambda x, y: (y + 10) / 3), False),
                "h": (square(0, 10, 10, 20, lambda x, y: 10.0), False),
                "steep": (square(0, 10, 0, 10, lambda x, y: y), True),
                "t": (square(10, 20, 8, 10, lambda x, y: 9.0), False),
            },
            {
                ("s", "steep"): ((0, 0, 0), (10, 0, 0)),
                ("s", "w"): ((0, -10, 0), (0, 0, 0)),
                ("w", "h"): ((0, 10, 10), (0, 20, 10)),
                ("h", "steep"): ((0, 10, 10), (10, 10, 10)),
                ("steep", "t"): ((10, 8, 8), (10, 10, 10)),
            },
        )

    def test_steep_ground_entered_low_still_lets_a_higher_entry_through(self):
        # Straight up from s the face is entered at 0 and cannot be left at 9; the walk round by w and h enters it at
        # 10. Keying the search by poly alone let the cheaper low entry claim the face and the goal read unreachable.
        walk = self.ref.walk((5, -5, 0), (15, 9, 9))
        self.assertIsNotNone(walk)
        self.assertEqual(walk.polys, ["s", "w", "h", "steep", "t"])

    def test_bank_allows_reentry_higher_on_the_same_steep_face(self):
        a, b, c = (0, 0, 4), (10, -5, 1), (3, 7, 8)
        ref = mesh(
            {"slope": ([a, b, c], True), "bank": ([b, (12, 5, 3), c], False), "goal": ([a, c, (-11, 7, 6)], False)},
            {("slope", "bank"): (b[:2], c[:2]), ("slope", "goal"): (a[:2], c[:2])},
        )
        start, goal = (7, -1, ref.height("slope", 7, -1)), (-3, 5, ref.height("goal", -3, 5))
        for running in (False, True):
            walk = ref.walk(start, goal, running=running)
            self.assertIsNotNone(walk)
            self.assertEqual(walk.polys, ["slope", "bank", "slope", "goal"])
            self.assertAlmostEqual(walk.length, 14.04, places=2)
        # Two steep faces sharing this same edge both descend south. Neither
        # supplies the new ceiling that made the bank excursion possible.
        ref.polys["bank"]["steep"] = True
        self.assertIsNone(ref.walk(start, goal))

    def test_reachability_indexes_the_attached_face_at_each_drop_end(self):
        # Native off-mesh record heights may differ from the face below the same XY.
        # Each half tests a steep entry whose eligibility changes between those heights.
        cases = [
            (lambda x, y: 10 + 2 * y, True, lambda x, y: 2, False, 10.4, 2, 0.1, -10),
            (lambda x, y: 20, False, lambda x, y: 15 + y + 2, True, 20, 14.6, 8, -2.2),
        ]
        for upper, steep_upper, lower, steep_lower, ledge_z, land_z, start_y, goal_y in cases:
            with self.subTest(steep_upper=steep_upper):
                ref = mesh(
                    {
                        "upper": (square(0, 10, 0, 10, upper), steep_upper),
                        "lower": (square(0, 10, -20, -2, lower), steep_lower),
                    },
                    {},
                )
                ref.drops["upper"] = [("lower", (5, 0, ledge_z), (5, -2, land_z))]
                ref._clipped = {}
                ref._index_reachability()
                walk = ref.walk((5, start_y, upper(5, start_y)), (5, goal_y, lower(5, goal_y)), running=True)
                self.assertIsNotNone(walk)
                self.assertAlmostEqual(walk.cost, start_y + gen_nav.drop_cost(2, ledge_z - land_z) + abs(goal_y + 2))

    def test_steep_ground_is_left_only_below_its_entry(self):
        self.ref.adj["s"].discard("w")  # only the low entry is left
        self.assertIsNone(self.ref.walk((5, -5, 0), (15, 9, 9)))

    def test_goal_on_steep_face_requires_a_high_enough_entry(self):
        truth = Truth.__new__(Truth)
        truth.g, truth.crop = self.ref, (-20, 30, -20, 30)
        # Packed heights can coincide even when the actual surface rises.
        low, high = (5, 2, 5), (5, 8, 5)
        self.assertIsNone(truth.ray("steep", low, high))
        self.assertIsNone(truth.ray("s", (5, -5, 0), high))
        self.assertEqual(truth.segment(high, low, False)[0], "on-mesh")
        self.assertEqual(truth.segment(low, high, False)[0], "bend")
        self.assertEqual(self.ref.walk(low, high).polys, ["steep", "s", "w", "h", "steep"])
        self.ref.adj["s"].remove("w")
        self.assertIsNone(self.ref.walk(low, high))
        self.assertIsNone(self.ref.walk(low, (5, 4, 5)))
        self.assertIsNone(truth.ray("steep", low, (5, 4, 5)))
        self.assertEqual(truth.segment(low, high, False)[0], "no-walk")
        self.assertIsNotNone(self.ref.walk(high, low))

    def test_ray_rejects_a_seam_above_player_step(self):
        ref = mesh(
            {"low": (square(0, 10, 0, 10), False), "ramp": (square(10, 20, 0, 10, lambda x, y: y), False)},
            {("low", "ramp"): ((10, 0), (10, 10))},
        )
        truth = Truth.__new__(Truth)
        truth.g = ref
        self.assertEqual(truth.ray("low", (5, 2, 0), (15, 2, 2)), "ramp")
        self.assertIsNone(truth.ray("low", (5, 3, 0), (15, 3, 3)))

    def test_a_point_far_off_the_mesh_has_no_poly(self):
        self.assertEqual(self.ref.locate((5, -5, 0)), "s")
        self.assertEqual(self.ref.locate((5, -20, 0)), "s")  # 10 yd off the mesh
        self.assertIsNone(self.ref.locate((5, -40, 0)))  # 30 yd off the mesh

    def test_a_drop_end_is_the_nearest_poly_not_the_floor_under_it(self):
        # A ledge point half a yard off its poly's outline, twenty yards above a floor whose outline holds it.
        tile = (28, 40)
        floor, ledge = (tile, 0), (tile, 1)
        ref = mesh(
            {floor: (square(0, 10, 0, 10, lambda x, y: -20.0), False), ledge: (square(0, 4.5, 0, 10), False)}, {}
        )
        self.assertEqual(ref.locate((5, 5, 0)), floor)
        self.assertEqual(ref.nearest((5, 5, 0), 0.5, tile), ledge)
        self.assertIsNone(ref.nearest((5, 5, 0), 0.49, tile))
        self.assertIsNone(ref.nearest((5, 5, 3), 0.5, tile))

    def test_a_long_drop_lands_at_its_own_height(self):
        # A ledge 100 yd above the floor it drops to: the landing is looked up from its own height, not the ledge's,
        # which is beyond locate()'s reach of the floor.
        ref = mesh(
            {"top": (square(0, 10, 0, 10, lambda x, y: 100.0), False), "bottom": (square(10, 30, 0, 10), False)}, {}
        )
        ref.drops["top"] = [("bottom", (10, 5, 100), (12, 5, 0))]
        walk = ref.walk((5, 5, 100), (25, 5, 0))
        self.assertEqual(walk.polys, ["top", "bottom"])
        self.assertEqual([p[2] for p in walk.points], [100, 100, 0, 0])

    def test_fall_row_uses_running_yards_and_keeps_its_horizontal_length(self):
        high = square(0, 10, 0, 10, lambda x, y: 10.0)
        ref = mesh({"high": (high, False), "low": (square(12, 30, 0, 10), False)}, {})
        ref.drops["high"] = [("low", (10, 5, 10), (12, 5, 0))]
        a, b = (5, 5, 10), (25, 5, 0)
        walk = ref.walk(a, b, running=True)
        self.assertAlmostEqual(walk.length, 20)
        expected = 18 + gen_nav.drop_cost(2, 10)
        self.assertAlmostEqual(walk.cost, expected)
        graph = Graph(SimpleNamespace(load=lambda *_: ref), 0, [])
        self.assertEqual(graph.length(a, b), (round(expected, 1), 0.0))

    def test_water_row_charges_only_the_submerged_distance(self):
        ref = mesh(
            {"land": (square(0, 10, 0, 10), False), "water": (square(10, 30, 0, 10), False)},
            {("land", "water"): ((10, 0), (10, 10))},
        )
        ref.polys["water"]["water"] = True
        a, b = (2, 5, 0), (24, 5, 0)
        graph = Graph(SimpleNamespace(load=lambda *_: ref), 0, [])
        expected = 8 + 14 * gen_nav.SWIM
        for start, end in ((a, b), (b, a)):
            self.assertAlmostEqual(ref.walk(start, end, running=True).length, 22)
            self.assertEqual(graph.length(start, end), (expected, 0.0))
        self.assertEqual(graph.length((2, 5, 0), (8, 5, 0)), (6.0, 0.0))

    def test_running_yards_choose_the_dry_bank_around_a_pond(self):
        ref = mesh(
            {
                "start": (square(-5, 0, -2, 4), False),
                "pond": (square(0, 10, -2, 2), False),
                "bank": (square(0, 10, 2, 4), False),
                "goal": (square(10, 15, -2, 4), False),
            },
            {
                ("start", "pond"): ((0, -2), (0, 2)),
                ("start", "bank"): ((0, 2), (0, 4)),
                ("pond", "bank"): ((0, 2), (10, 2)),
                ("pond", "goal"): ((10, -2), (10, 2)),
                ("bank", "goal"): ((10, 2), (10, 4)),
            },
        )
        ref.polys["pond"]["water"] = True
        a, b = (-4, 0, 0), (14, 0, 0)
        self.assertAlmostEqual(ref.walk(a, b).length, 18)
        bank = ref.walk(a, b, running=True)
        self.assertAlmostEqual(bank.cost, 2 * math.hypot(4, 2) + 10)
        self.assertAlmostEqual(bank.length, bank.cost)

    def test_a_drop_joins_weak_components_even_when_the_landing_is_visited_first(self):
        ref = mesh(
            {
                "floor": (square(10, 30, 0, 10), False),
                "ledge": (square(0, 10, 0, 10, lambda x, y: 10.0), False),
                "island": (square(40, 50, 0, 10), False),
            },
            {},
        )
        ref.drops["ledge"] = [("floor", (10, 5, 10), (12, 5, 0))]
        labels = ref.weak_components()
        self.assertEqual(labels["ledge"], labels["floor"])
        self.assertNotEqual(labels["island"], labels["floor"])
        self.assertIsNotNone(ref.walk((5, 5, 10), (25, 5, 0)))
        self.assertIsNone(ref.walk((25, 5, 0), (5, 5, 10)))

    def test_creature_interaction_uses_the_nearest_reachable_floor_at_fixture_coordinates(self):
        ref = mesh(
            {"floor": (square(0, 10, 0, 10), False), "ledge": (square(0, 30, 0, 10, lambda x, y: 3.0), False)}, {}
        )
        ref.drops["ledge"] = [("floor", (10, 5, 3), (9, 5, 0))]
        graph = Graph(SimpleNamespace(load=lambda *_: ref), 0, [])
        # The closest floor to the first NPC cannot climb to the other. Both can be talked to from the ledge.
        self.assertEqual(graph.length((5.04, 5, 0), (24.96, 5, 3)), (20.0, 3.0))
        self.assertIsNone(graph.length((5, 5, -3), (25, 5, 3)))

    def test_ends_off_the_mesh_have_no_walk(self):
        self.assertIsNone(self.ref.walk((5, -40, 0), (15, 9, 9)))
        self.assertIsNone(self.ref.walk((100000, 100000, 0), (100100, 100100, 0)))


class CorridorTest(unittest.TestCase):
    def test_an_open_corridor_wins_at_its_inner_edge(self):
        # The upper doors extend to y=100. Visiting their midpoints makes the lower detour look shorter.
        graph = mesh(
            {
                "start": (square(0, 2, 0, 100), False),
                "lower": (square(2, 8, 0, 8), False),
                "upper": (square(2, 8, 10, 100), False),
                "goal": (square(8, 10, 0, 100), False),
            },
            {
                ("start", "lower"): ((2, 0), (2, 8)),
                ("lower", "goal"): ((8, 0), (8, 8)),
                ("start", "upper"): ((2, 10), (2, 100)),
                ("upper", "goal"): ((8, 10), (8, 100)),
            },
        )
        for running in (False, True):
            walk = graph.walk((1, 11, 0), (9, 11, 0), running=running)
            self.assertEqual(walk.polys, ["start", "upper", "goal"])
            self.assertEqual(walk.length, 8)
            self.assertEqual(walk.cost, 8)

    def test_a_corner_bends_the_walk_at_its_inner_vertex(self):
        graph = mesh(
            {
                "west": (square(0, 9, -1, 1), False),
                "corner": (square(9, 11, -1, 1), False),
                "north": (square(9, 11, 1, 10), False),
            },
            {
                ("west", "corner"): ((9, -1), (9, 1)),
                ("corner", "north"): ((9, 1), (11, 1)),
            },
        )
        walk = graph.walk((0, 0, 0), (10, 10, 0))
        self.assertAlmostEqual(walk.length, 2 * math.hypot(9, 1))
        self.assertIn((9, 1, 0), walk.points)

    def test_a_river_refracts_the_walk_at_both_shores(self):
        graph = mesh(
            {
                "west": (square(0, 10, 0, 100), False),
                "river": (square(10, 20, 0, 100), False),
                "east": (square(20, 60, 0, 100), False),
            },
            {("west", "river"): ((10, 0), (10, 100)), ("river", "east"): ((20, 0), (20, 100))},
        )
        graph.polys["river"]["water"] = True
        # Choose the direction on land. Equal tangential running cost at both shores gives
        # the optimal direction in water, independent of any search implementation.
        tangent = 0.6
        swim = gen_nav.SWIM
        run_slope = tangent / math.sqrt(1 - tangent * tangent)
        swim_slope = tangent / math.sqrt(swim * swim - tangent * tangent)
        west = 10 + 5 * run_slope
        east = west + 10 * swim_slope
        destination = (50, east + 30 * run_slope, 0)
        walk = graph.walk((5, 10, 0), destination, running=True)
        self.assertAlmostEqual(walk.points[1][1], west)
        self.assertAlmostEqual(walk.points[2][1], east)
        self.assertAlmostEqual(walk.cost, 35 * math.hypot(1, run_slope) + 10 * swim * math.hypot(1, swim_slope))

    def test_a_dry_bank_can_be_used_between_points_on_the_same_shore(self):
        graph = mesh(
            {"bank": (square(0, 10, 0, 100), False), "river": (square(10, 20, 0, 100), False)},
            {("bank", "river"): ((10, 0), (10, 100))},
        )
        graph.polys["river"]["water"] = True
        walk = graph.walk((11, 10, 0), (11, 90, 0), running=True)
        swim = gen_nav.SWIM
        offset = 1 / math.sqrt(swim * swim - 1)
        self.assertEqual(walk.polys, ["river", "bank", "river"])
        self.assertAlmostEqual(walk.cost, 2 * swim * math.hypot(1, offset) + 80 - 2 * offset)

    def test_a_wide_dry_goal_bank_finishes_the_shortest_river_crossing(self):
        graph = mesh(
            {n: (square(x, x + 10, -200, 200), False) for x, n in ((0, "west"), (10, "water"), (20, "east"))},
            {("west", "water"): ((10, -200), (10, 200)), ("water", "east"): ((20, -200), (20, 200))},
        )
        graph.polys["water"]["water"] = True
        tangent = -0.9
        dry_slope = tangent / math.sqrt(1 - tangent * tangent)
        wet_slope = tangent / math.sqrt(gen_nav.SWIM**2 - tangent * tangent)
        walk = graph.walk((5, 0, 0), (25, 10 * (dry_slope + wet_slope), 0), running=True)
        self.assertEqual(walk.polys, ["west", "water", "east"])
        self.assertAlmostEqual(walk.cost, 10 * (math.hypot(1, dry_slope) + gen_nav.SWIM * math.hypot(1, wet_slope)))

    def test_reused_shore_crossings_follow_the_same_refraction_law(self):
        swim = gen_nav.SWIM
        start = nav_reference.PointSource((0, 0), 0, 1)
        wet = nav_reference.Interface(start, (5, -200), (5, 200), swim, None)
        dry = nav_reference.Interface(wet, (15, -200), (15, 200), 1, None)
        for i in range(-48, 49):
            tangent = i / 49
            dry_slope = tangent / math.sqrt(1 - tangent * tangent)
            wet_slope = tangent / math.sqrt(swim * swim - tangent * tangent)
            target = (20, 10 * (dry_slope + wet_slope))
            cost, gradient, crossing, _ = dry.sample(target)
            self.assertAlmostEqual(cost, 10 * (math.hypot(1, dry_slope) + swim * math.hypot(1, wet_slope)))
            self.assertAlmostEqual(gradient[1], tangent)
            self.assertAlmostEqual(crossing[1], 5 * dry_slope + 10 * wet_slope)

    def test_a_step_in_the_arrival_cost_keeps_its_cheaper_side(self):
        # West of x = 0 the plane dips below the face's floor, so that whole stretch of the first portal closes once
        # the second crossing rises a step above the floor. The cheapest second crossing is right before that.
        def at(x, y):
            return x - 11290.3, y - 307.7

        face = {"plane": (*at(0, 0), 0, 1, 0), "zs": (0, 10)}
        start = nav_reference.PointSource(at(-4, -1), 0, 1)
        first = nav_reference.Interface(start, at(-5, 0), at(5, 0), 1, face)
        for x in (5, 5.05, 5.1, 5.15):
            goal = at(x, 6.75)
            second = nav_reference.Interface(first, at(-1, 4), at(3, 4), 1, None)
            ends = (at(i / 200, 4) for i in range(-200, 601))
            sampled = min(first.sample(xy)[0] + math.dist(xy, goal) for xy in ends)
            self.assertLessEqual(second.sample(goal)[0], sampled + 1e-9)

    def test_a_steep_destination_uses_its_actual_entry_height(self):
        def slope(x, y):
            return 2 * x

        graph = mesh(
            {"approach": (square(0, 20, -10, 0, slope), False), "steep": (square(0, 20, 0, 10, slope), True)},
            {("approach", "steep"): ((0, 0), (20, 0))},
        )
        walk = graph.walk((2, -5, 4), (8, 9, 16))
        entry = (16 - 0.01) / 2
        self.assertAlmostEqual(walk.points[1][0], entry)
        self.assertAlmostEqual(walk.length, math.hypot(entry - 2, 5) + math.hypot(8 - entry, 9))

    def test_a_constrained_crossing_can_bend_at_an_interior_contour(self):
        def slope(x, y):
            return 2 * x

        graph = mesh(
            {
                name: (square(0, width, y, y + 1, slope), name == "steep")
                for name, width, y in (("entry", 1, -1), ("steep", 10, 0), ("bank", 10, 1), ("goal", 10, 2))
            },
            {
                ("entry", "steep"): ((0, 0), (1, 0)),
                ("steep", "bank"): ((0, 1), (10, 1)),
                ("bank", "goal"): ((0, 2), (10, 2)),
            },
        )
        walk = graph.walk((0.5, -0.5, 1), (9, 2.5, 18))
        x = 1 + 0.01 / 2
        self.assertAlmostEqual(walk.length, math.hypot(0.5, 0.5) + math.hypot(x - 1, 1) + math.hypot(9 - x, 1.5))


@unittest.skipUnless(os.environ.get("NAV_MM") and os.environ.get("NAV_MAPS"), "set NAV_MM and NAV_MAPS for Kalimdor")
class DorasTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.graph = Graph(nav_reference, 1, [(28, 40)])
        if cls.graph.g.source.get("build") != "1.60.1.71346":
            raise unittest.SkipTest("the Doras controls use the 71346 extraction")

    def check_bank(self, banker, witnessed_horizontal):
        # Use the checked-in NPC interaction points at the closest reachable native endpoints.
        start, goal = self.graph.reach((1676.2, -4313.4, 61.7)), self.graph.reach(banker)
        _, u, v = min(
            (da + db, u, v)
            for u, (da, _) in start.items()
            for v, (db, _) in goal.items()
            if self.graph.part[u] == self.graph.part[v]
        )
        # The three source-validated drops of both witnesses fall 6.5, 8 and 13 yd.
        premium = sum(gen_nav.drop_cost(0, fall) for fall in (6.5, 8, 13))
        for running in (False, True):
            walk = self.graph.g.walk(start[u][1], goal[v][1], (u, v), running=running)
            if running:
                self.assertLessEqual(walk.cost, witnessed_horizontal + premium)
            else:
                self.assertLessEqual(walk.length, witnessed_horizontal)
            self.assertGreater(walk.cost, walk.length)

    def test_doras_to_koma(self):
        self.check_bank((1632.4, -4382, 11.8), 148.814)

    def test_doras_to_soran(self):
        self.check_bank((1622.9, -4369.1, 11.8), 143.9692)


class BankShoreTest(unittest.TestCase):
    def test_materialized_uphill_and_downhill_shore_costs(self):
        for rise in (0.015, 0.516):
            with self.subTest(rise=rise):

                def shore(x, y, rise=rise):
                    return rise * x / 10

                def slope(x, y):
                    return shore(x, y) + 2 * y

                graph = mesh(
                    {"bank": (square(0, 10, -2, 0, shore), False), "dry": (square(0, 10, 0, 2, slope), True)},
                    {("bank", "dry"): ((0, 0), (10, 0))},
                )
                graph.polys["bank"]["water"] = True
                a, b = (0, -0.25, 0), (10, -0.25, rise)
                for start, goal in ((a, b), (b, a)):
                    walk = graph.walk(start, goal, ("bank", "bank"), running=True)
                    # Two symmetric swims refract into the dry line at sin(theta) = 1 / SWIM.
                    expected = 10 + 0.5 * math.sqrt(gen_nav.SWIM**2 - 1)
                    self.assertAlmostEqual(walk.cost, expected)
                    xs = list(dict.fromkeys(p[0] for p in walk.points[1:-1]))
                    self.assertTrue(all(p[1] == 0 for p in walk.points[1:-1]))
                    self.assertTrue(
                        all(
                            graph.height("dry", y, 0) <= graph.height("dry", x, 0) + 0.01
                            for x, y in zip(xs, xs[1:], strict=False)
                        )
                    )
                    self.assertEqual(walk.polys.count("dry"), len(xs) - 1)
                    self.assertEqual(walk.polys.count("bank"), len(xs))
                    swims = math.dist(start[:2], walk.points[1][:2]) + math.dist(walk.points[-2][:2], goal[:2])
                    self.assertAlmostEqual(
                        walk.cost, gen_nav.SWIM * swims + sum(abs(y - x) for x, y in zip(xs, xs[1:], strict=False))
                    )

    def test_both_ends_on_dry_ground_can_reset_at_the_bank(self):
        graph = mesh(
            {"wet": (square(0, 10, -1, 0), False), "dry": (square(0, 10, 0, 1, lambda x, y: 0.05 * x + 2 * y), True)},
            {("wet", "dry"): ((0, 0), (10, 0))},
        )
        graph.polys["wet"]["water"] = True
        walk = graph.walk((0, 0, 0), (10, 0, 0.5), ("dry", "dry"), running=True)
        self.assertAlmostEqual(walk.cost, 10)
        self.assertEqual((walk.polys[0], walk.polys[-1]), ("dry", "dry"))
        self.assertGreater(walk.polys.count("wet"), 1)


class StranglethornSeamTest(unittest.TestCase):
    @unittest.skipUnless(
        os.environ.get("NAV_MAPS") and (Path(os.environ.get("NAV_MM", "")) / "0000_54_34.mmtile").is_file(),
        "set NAV_MM and NAV_MAPS for the Stranglethorn crop",
    )
    def test_seam_x_51_crosses_the_native_side(self):
        graph = Reference(0, [(54, 34), (53, 34)])
        if graph.source.get("build") != "1.60.1.71346":
            self.skipTest("the seam-x-51 control uses the 71346 extraction")
        start, across, goal = ((54, 34), 13028), ((53, 34), 509), ((53, 34), 504)
        p = (-11737.313432835821, -1158.208955223881, 180)
        q = (-11729.353233830845, -1166.169154228856, 180)
        for u, v in ((start, across), (across, start)):
            self.assertEqual([xy[0] for xy in graph.portal[u, v]], [-11733.3330078125] * 2)
        truth = Truth.__new__(Truth)
        truth.g = graph
        self.assertEqual(truth.ray(start, p, q), goal)


class ContiguousSteepTest(unittest.TestCase):
    def index(self, graph):
        graph._clipped = {edge: graph._crossings(*edge) for edge in graph.portal}
        graph._index_reachability()
        return graph

    def test_only_upper_opening_supports_contiguous_steep_goal(self):
        graph = mesh(
            {"u": (square(-1, 0, 0, 8), True), "v": (square(0, 1, 0, 8), True)},
            {("u", "v"): ((0, 0), (0, 8))},
        )
        graph.polys["u"].update(plane=(0, 0, 0, 0, 1), zs=(0, 4))
        graph.polys["v"].update(plane=(0, 0, -4, 0, 1), zs=(0, 4))
        self.index(graph)
        goal = (1, 7, 3)
        # Every crossing of the upper opening leaves u at height 4. The lower
        # opening reaches v at zero, too low to descend to this goal.
        self.assertEqual(graph._goal_heights("v", goal[:2])["u"], 4 - 0.01)
        self.assertIsNone(graph.walk((-1, 3.5, 3.5), goal, ("u", "v")))
        self.assertIsNotNone(graph.walk((-1, 4, 4), goal, ("u", "v")))

    def test_steep_seam_preserves_the_required_ceiling(self):
        graph = self.index(
            mesh(
                {k: (square(x, x + 5, 0, 10, lambda x, y: y), True) for k, x in (("u", -5), ("v", 0))},
                {("u", "v"): ((0, 0), (0, 10))},
            )
        )
        self.assertEqual(graph._goal_heights("v", (2, 9)), {"u": 8.99, "v": 8.99})

    def test_split_hillside_cannot_restore_a_steep_run_ceiling(self):
        def z(x, y):
            return y

        side = (square(10, 15, 0, 10, lambda x, y: 6.5 - 2 * (x - 10)), True)
        start, goal = (5, 5, 5), (5, 6.4, 6.4)
        whole = self.index(
            mesh({"slope": (square(0, 10, 0, 10, z), True), "side": side}, {("slope", "side"): ((10, 0), (10, 10))})
        )
        split = self.index(
            mesh(
                {"lo": (square(0, 10, 0, 6, z), True), "hi": (square(0, 10, 6, 10, z), True), "side": side},
                {
                    ("lo", "hi"): ((0, 6), (10, 6)),
                    ("lo", "side"): ((10, 0), (10, 6)),
                    ("hi", "side"): ((10, 6), (10, 10)),
                },
            )
        )
        self.assertIsNone(whole.walk(start, goal, ("slope", "slope")))
        self.assertIsNone(split.walk(start, goal, ("lo", "hi")))

    def test_ordinary_bank_restores_height_after_a_contiguous_steep_run(self):
        def slope(x, y):
            return y

        graph = self.index(
            mesh(
                {
                    "lo": (square(0, 10, 0, 6, slope), True),
                    "hi": (square(0, 10, 6, 10, slope), True),
                    "side": (square(10, 15, 0, 10, lambda x, y: 6.5 - 2 * (x - 10)), True),
                    "bank": (square(-2, 0, 0, 10, slope), False),
                },
                {
                    ("lo", "hi"): ((0, 6), (10, 6)),
                    ("lo", "side"): ((10, 0), (10, 6)),
                    ("hi", "side"): ((10, 6), (10, 10)),
                    ("lo", "bank"): ((0, 0), (0, 6)),
                    ("hi", "bank"): ((0, 6), (0, 10)),
                },
            )
        )
        walk = graph.walk((9, 5, 5), (9, 6.4, 6.4), ("lo", "hi"))
        self.assertEqual(walk.polys, ["lo", "bank", "hi"])
        self.assertAlmostEqual(walk.length, 2 * math.hypot(9, 0.01) + 1.38)

    def test_optimize_both_ends_of_a_steep_run_under_one_ceiling(self):
        # The second steep face is one player step above the first. Symmetry
        # places the binding entry and exit equally far from the y=5 centre.
        def ground(x, y):
            return y

        def raised(x, y):
            return y + 1.8

        graph = self.index(
            mesh(
                {
                    "flat": (square(-3, 0, 0, 12, ground), False),
                    "a": (square(0, 3, 0, 12, ground), True),
                    "b": (square(3, 6, 0, 12, raised), True),
                    "end": (square(6, 10, 0, 12, raised), False),
                },
                {("flat", "a"): ((0, 0), (0, 12)), ("a", "b"): ((3, 0), (3, 12)), ("b", "end"): ((6, 0), (6, 12))},
            )
        )
        walk = graph.walk((-2, 3, 3), (8, 7, 8.8), ("flat", "end"))
        self.assertEqual(walk.polys, ["flat", "a", "b", "end"])
        entry = next(p for p in walk.points if p[0] == 0)
        exit = next(p for p in walk.points if p[0] == 6)
        self.assertLessEqual(exit[2], entry[2] + 0.01)
        self.assertAlmostEqual(entry[1], 5.895)
        self.assertAlmostEqual(exit[1], 4.105)
        self.assertAlmostEqual(walk.length, 2 * math.hypot(2, 2.895) + math.hypot(6, 1.79))


if __name__ == "__main__":
    unittest.main()
