import math
import unittest
from collections import defaultdict
from unittest.mock import patch

from tools.baker import gen_nav
from tools.baker.geometry import downhill_portal, height, plane, portal_at_level
from tools.baker.overhead import crosses_standing_column


class RasterizeLayersTest(unittest.TestCase):
    """A cell's layers are the pieces of surface it stands on, not every time the bake sampled one."""

    def surface(self, x0, x1, z, steep=False):
        pts = [(x0, 0.0, z), (x1, 0.0, z), (x1, 8.0, z), (x0, 8.0, z)]
        c = tuple(sum(p[a] for p in pts) / len(pts) for a in range(3))
        return {"pts": [(p[0], p[1]) for p in pts], "plane": plane(pts, c), "c": c, "steep": steep,
                "water": False, "size": 1}  # fmt: skip

    def layers(self, polys, adj, portal, separation=None, crowded=None):
        with (
            patch.object(gen_nav, "X0", 0.0),
            patch.object(gen_nav, "Y0", 0.0),
            patch.object(gen_nav, "GW", gen_nav.CELLS),
            patch.object(gen_nav, "GH", gen_nav.CELLS),
        ):
            for poly in polys.values():
                poly.setdefault("walk_low", -math.inf)
                poly.setdefault("walk_high", math.inf)
            return gen_nav.rasterize_layers(polys, adj, portal, (0, 0, 0, 0), separation, crowded)

    def portal(self, a, b):
        return {(a, b): ((4.0, 0.0), (4.0, 8.0)), (b, a): ((4.0, 8.0), (4.0, 0.0))}

    def test_one_surface_sampled_twice_is_one_layer(self):
        # The cell centre stands on the lower half at 10; the passage fill samples the upper half at 20, ten yards
        # above. The navmesh joins them inside the cell, so they are one piece of ground, not a floor.
        polys = {0: self.surface(0.0, 4.0, 10.0), 1: self.surface(4.0, 8.0, 20.0)}
        layers = self.layers(polys, {0: {1}, 1: {0}}, self.portal(0, 1))
        self.assertEqual(len(layers[0]), 1)
        self.assertEqual(layers[0][0][0], 10.0)

    def test_supplemental_slope_uses_its_centre_beside_an_independent_upper_floor(self):
        # A continuous ramp rises from the centre onto a second polygon. A separate
        # landing off to the side stands within one step of the high end of the ramp.
        ramp = dict(self.surface(0, 7, 10), plane=(0, 4, 10, 1, 0.6))
        tip = dict(self.surface(7, 8, 17), plane=(7, 4, 17, 1, 0.6))
        seam = ((7, 0), (7, 8))
        polys = {0: self.surface(0, 8, 50), 1: ramp, 2: tip}
        for landing in (False, True):
            if landing:
                polys[3] = self.surface(5, 7, 17.25)
            with self.subTest(landing=landing):
                layers = self.layers(polys, {1: {2}, 2: {1}}, {(1, 2): seam, (2, 1): seam[::-1]})[0]
                centre = (gen_nav.CS / 2, gen_nav.CS / 2)
                self.assertEqual(layers[1], (height(ramp, *centre), 1, (1, centre)))
                self.assertEqual([pid for _, _, (pid, _) in layers], [0, 1, 3] if landing else [0, 1])

    def test_crowded_centre_keeps_the_original_passage_anchor(self):
        # The base already occupies the ramp's centre height. The first distinct
        # passage at 17 fits, before the alternate at 17.5 on the same slope.
        ramp = dict(self.surface(0, 7, 10), plane=(0, 4, 10, 1, 0.6))
        tip = dict(self.surface(7, 8, 17), plane=(7, 4, 17, 1, 0.6))
        seam = ((7, 0), (7, 8))
        polys = {0: self.surface(0, 8, 14), 1: ramp, 2: tip}
        layers = self.layers(polys, {1: {2}, 2: {1}}, {(1, 2): seam, (2, 1): seam[::-1]})[0]
        self.assertEqual(layers[1], (17, 1, (1, (7, 4))))

    def test_ordinary_one_way_portal_keeps_each_side_in_both_id_orders(self):
        seam = ((7, 0), (7, 8))
        ramp = dict(self.surface(0, 7, 10), plane=(0, 4, 10, 1, 0.6))
        tip = dict(self.surface(7, 8, 17), plane=(7, 4, 17, 1, 0.6))
        for reciprocal in (False, True):
            results = []
            for a, b in ((0, 1), (1, 0)):
                with self.subTest(reciprocal=reciprocal, ramp_id=a):
                    polys = {a: ramp, b: tip}
                    adj, portals = {a: {b}}, {(a, b): seam}
                    if reciprocal:
                        adj[b], portals[b, a] = {a}, seam[::-1]
                    layers = self.layers(polys, adj, portals)[0]
                    results.append([(z, point) for z, _, (_, point) in layers])
                    self.assertEqual([pid for _, _, (pid, _) in layers], [a] if reciprocal else [a, b])
                    if not reciprocal:
                        (_, _, (_, start)), (_, _, (_, end)) = layers
                        self.assertTrue(gen_nav.dry_segment(polys, adj, portals, a, start, b, end))
                        self.assertFalse(gen_nav.dry_segment(polys, adj, portals, b, end, a, start))
            self.assertEqual(results[0], results[1])

    def test_a_surface_the_cell_does_not_reach_stays_a_floor(self):
        # A bridge deck directly over the road: the two are not joined inside the cell, so both stay layers.
        polys = {0: self.surface(0.0, 8.0, 10.0), 1: self.surface(0.0, 8.0, 30.0)}
        layers = self.layers(polys, {}, {})
        self.assertEqual(sorted(z for z, _, _ in layers[0]), [10.0, 30.0])

    def test_a_passage_cell_takes_the_ramps_height_where_the_passage_crosses_it(self):
        # A ramp a yard wide climbs one yard per yard north, so the cell centre is off the mesh and only the passage
        # fill reaches the cell. The lower poly's centroid stands six yards south of the cell and six yards below it,
        # and stored there it made the next step up read as a climb past 50 degrees (#1011, the Dun Algaz tunnel).
        def ramp(x0, x1):
            pts = [(x0, 0.0, x0), (x1, 0.0, x1), (x1, 2.0, x1), (x0, 2.0, x0)]
            c = tuple(sum(p[a] for p in pts) / len(pts) for a in range(3))
            return {"pts": [(p[0], p[1]) for p in pts], "plane": plane(pts, c), "c": c, "steep": False,
                    "water": False, "size": 1}  # fmt: skip

        portal = {(0, 1): ((4.0, 0.0), (4.0, 2.0)), (1, 0): ((4.0, 2.0), (4.0, 0.0))}
        layers = self.layers({0: ramp(-16.0, 4.0), 1: ramp(4.0, 24.0)}, {0: {1}, 1: {0}}, portal)
        self.assertEqual(len(layers[0]), 1)
        z, _, (_, point) = layers[0][0]
        self.assertTrue(0.0 <= z <= gen_nav.CS, z)
        self.assertAlmostEqual(z, point[0])  # the ramp's own height at the anchor

    def test_a_street_off_the_cell_centre_stays_a_floor(self):
        # A stall on the cell centre leaves the street only on the cell's eastern half; the ground under the city
        # spans the cell twenty yards below. The street is still where the player stands, so it is a layer (#1046).
        polys = {0: self.surface(0.0, 8.0, 10.0), 1: self.surface(4.5, 8.0, 30.0)}
        layers = self.layers(polys, {}, {})
        self.assertEqual(sorted(z for z, _, _ in layers[0]), [10.0, 30.0])
        self.assertEqual(layers[0][0][0], 10.0)  # the centre's surface stays the base

    def test_off_centre_reachable_street_replaces_nearby_sealed_sample(self):
        sealed = dict(self.surface(0.0, 8.0, 10.0), walk_low=math.inf)
        street = self.surface(5.0, 8.0, 11.0)
        layers = self.layers({0: sealed, 1: street}, {}, {})
        self.assertEqual([(z, pid) for z, _, (pid, _) in layers[0]], [(11.0, 1)])

    def test_reachable_street_beats_a_higher_ledge_within_a_step(self):
        # Stormwind (-8951.2,553.2): a ledge at 97 that nothing walks up to, over a street at 95 in the same component.
        ledge = dict(self.surface(0, 8, 97), walk_high=-math.inf)
        street = self.surface(5, 8, 95)
        layers = self.layers({0: ledge, 1: street}, {}, {})
        self.assertEqual([(z, pid) for z, _, (pid, _) in layers[0]], [(95, 1)])

    def test_canal_layer_anchors_on_water_a_swimmer_can_enter(self):
        street = self.surface(0, 8, 94)
        pocket = dict(self.surface(0, 8, 72), water=True, walk_high=-math.inf)
        canal = dict(self.surface(5, 8, 72), water=True)
        for water in (True, False):
            with self.subTest(exit_only_water=water):
                pocket["water"] = water
                layers = self.layers({0: street, 1: pocket, 2: canal}, {}, {})
                self.assertEqual([(z, pid) for z, _, (pid, _) in layers[0]], [(94, 0), (72, 2)])

    def test_a_street_under_a_kerb_is_a_floor_where_it_joins_the_grid(self):
        # Undercity (1349.2,250.8): a lane at 62 beside a kerb at 64, both ground a player enters.
        polys = {0: self.surface(0, 6, 64), 1: self.surface(6, 8, 62)}
        crowded = defaultdict(list)
        self.assertEqual([z for z, _, _ in self.layers(polys, {}, {}, crowded=crowded)[0]], [64])
        self.assertEqual([pid for pid, _ in crowded[0]], [1])
        crowded.clear()
        with patch.object(gen_nav, "JOINING", {(0, 1)}):
            self.assertEqual([z for z, _, _ in self.layers(polys, {}, {}, crowded=crowded)[0]], [64, 62])
        self.assertFalse(crowded)

    def test_reachable_ramp_keeps_an_anchor_below_the_departure_floor(self):
        upper = dict(self.surface(0, 8, 20), walk_high=-math.inf)
        ramp = self.surface(5, 7.5, 17.8)
        ramp["plane"] = (*ramp["c"], -1, 0)
        landing = self.surface(7.5, 9, 16.55)
        polys = {0: upper, 1: ramp, 2: landing}
        seam = ((7.5, 0), (7.5, 8))
        layers = self.layers(polys, {1: {2}, 2: {1}}, {(1, 2): seam, (2, 1): seam[::-1]})[0]
        # The first ramp sample is too near the upper floor. Its lower end leaves room for both pieces.
        self.assertEqual(len(layers), 2)
        lower, higher = sorted(layers)
        self.assertEqual(higher[2][0], 0)
        self.assertIn(lower[2][0], (1, 2))
        self.assertGreaterEqual(higher[0] - lower[0], gen_nav.CLIMB)
        for z, _, (pid, point) in layers:
            self.assertTrue(gen_nav.point_in_convex(*point, polys[pid]["pts"]))
            self.assertAlmostEqual(z, height(polys[pid], *point))

    def test_reachable_partial_cell_without_centre_or_portal_gets_a_layer(self):
        fragment = self.surface(5, 7, 10)
        layers = self.layers({0: fragment}, {}, {}).get(0, [])
        self.assertEqual(len(layers), 1)
        z, _, (pid, point) = layers[0]
        self.assertEqual((z, pid), (10, 0))
        self.assertTrue(gen_nav.point_in_convex(*point, fragment["pts"]))

    def test_partial_cell_without_other_evidence_requires_round_trip_reach(self):
        for low, high in ((math.inf, -math.inf), (-math.inf, -math.inf), (math.inf, math.inf)):
            with self.subTest(walk_low=low, walk_high=high):
                fragment = dict(self.surface(5, 7, 10), walk_low=low, walk_high=high)
                self.assertFalse(self.layers({0: fragment}, {}, {}).get(0))

    def test_clipped_ground_across_a_model_wall_yields_to_ground_clear_of_the_cell_centre(self):
        wall = ((2, 0, 8), (2, 8, 8), (2, 4, 16))

        def walled(i, poly, anchor):
            centre = gen_nav.cell_centre(i)
            crossed = crosses_standing_column(wall, anchor, centre, height(poly, *anchor), height(poly, *centre))
            return "wall" if crossed else None

        behind = self.surface(0, 1, 10)
        near = self.surface(5, 7, 10)
        for surfaces in ((behind, near), (near, behind)):
            polys = dict(enumerate(surfaces))
            (layer,) = self.layers(polys, {}, {}, walled)[0]
            self.assertIs(polys[layer[2][0]], near)
        # With no clear ground at its height it stays, alone or under a balcony.
        self.assertEqual([v[0] for v in self.layers({0: behind}, {}, {}, walled)[0]], [10])
        balcony = self.surface(0, 8, 30)
        self.assertEqual([v[0] for v in self.layers({0: behind, 1: balcony}, {}, {}, walled)[0]], [30, 10])

    def test_clipped_ground_under_a_hillside_centre_is_no_floor(self):
        def buried(i, poly, anchor):
            return "terrain" if anchor != gen_nav.cell_centre(i) else None

        valley = self.surface(0, 1, 10)
        self.assertNotIn(0, self.layers({0: valley}, {}, {}, buried))
        # Ground that spans the centre is sampled there, where nothing buries it.
        self.assertEqual([v[0] for v in self.layers({0: self.surface(0, 8, 10)}, {}, {}, buried)[0]], [10])

    def test_clipped_only_base_uses_component_rank_in_both_polygon_orders(self):
        fragment = self.surface(0, 1, 11)
        street = dict(self.surface(5, 7, 10), size=100)
        for ordered in ((fragment, street), (street, fragment)):
            with self.subTest(street_first=ordered[0] is street):
                polys = dict(enumerate(ordered))
                layers = self.layers(polys, {}, {})[0]
                self.assertEqual([z for z, _, _ in layers], [10])
                self.assertIs(polys[layers[0][2][0]], street)

    def test_partial_slope_at_a_height_covered_by_the_winning_piece(self):
        # The centre sits below the seam. The slope's clipped tip is a different anchor at a
        # height already present on the centre's ramp. Only a local round trip represents it.
        ramp = self.surface(0, 7, 10)
        ramp["plane"] = (0, 4, 10, 1, 0.6)
        tip = self.surface(7, 8, 17.5, steep=True)
        tip["plane"] = (7, 4, 17, 1.3, 0.6)
        seam = ((7, 0), (7, 8))
        for back in (False, True):
            with self.subTest(reciprocal=back):
                portals = {(0, 1): seam}
                if back:
                    portals[1, 0] = seam[::-1]
                adj = {0: {1}, 1: {0} if back else set()}
                layers = self.layers({0: ramp, 1: tip}, adj, portals)[0]
                self.assertEqual([pid for _, _, (pid, _) in layers], [0] if back else [0, 1])
                if back:
                    packed = round(layers[0][0] / gen_nav.ZQ) * gen_nav.ZQ
                    for level in (14, 18):
                        self.assertLess(abs(packed - level), gen_nav.CLIMB)

    def test_steep_portal_arrival_uses_the_reachable_part_of_the_seam(self):
        # The unreachable high end of the Dustwallow portal in #1663 let the walk
        # reach another steep face high enough to leave through an uphill exit.
        seam = ((0, 0), (0, 8))
        source = {"plane": (0, 0, 6, 0, 2), "zs": (8, 16)}
        target = {"plane": (0, 0, 5, 0, 1)}
        for ends in (seam, seam[::-1]):
            reachable = downhill_portal(source, ends, 12)
            self.assertAlmostEqual(max(height(target, *p) for p in reachable), 8.005)
            self.assertEqual(downhill_portal(source, ends, 16), ends)
            self.assertIsNone(downhill_portal(source, ends, 7))

    def test_common_portal_height_requires_the_same_point_on_both_faces(self):
        seam = ((0, 0), (0, 8))
        rising = {"plane": (0, 0, 0, 0, 1)}
        shifted = {"plane": (0, 0, 2, 0, 1)}
        self.assertFalse(portal_at_level((rising, shifted), seam, 4))
        # Beyond y=2 the second face is clamped at its highest vertex. Both meet at y=4.
        self.assertTrue(portal_at_level((rising, dict(shifted, zs=(2, 4))), seam, 4))

    def test_connected_polygon_elsewhere_cannot_supply_the_winning_anchors_contact(self):
        # Thunder Bluff has an ordinary piece that descends to the tip elsewhere in
        # the cell. A round trip through that piece cannot put the anchor on the tip.
        ramp = dict(self.surface(0, 6.5, 10), plane=(0, 4, 10, 1, 0.6))
        middle = dict(self.surface(6.5, 7, 16.75), plane=(0, 4, 10, 1, 0.6))
        tip = dict(self.surface(7, 8, 17.5, steep=True), plane=(7, 4, 17, 1.3, 0.6))
        portals = {(0, 1): ((6.5, 0), (6.5, 8)), (1, 2): ((7, 0), (7, 8))}
        portals.update({(j, i): ends[::-1] for (i, j), ends in list(portals.items())})
        layers = self.layers({0: ramp, 1: middle, 2: tip}, {0: {1}, 1: {0, 2}, 2: {1}}, portals)[0]
        self.assertEqual([pid for _, _, (pid, _) in layers], [0, 2])

    def test_shared_slope_preserves_the_boundary_with_an_independent_floor(self):
        # As in Orgrimmar cells 3507 and 740, the tip and ramp share a walk but sit
        # above or below another layer. Shifting either outside height moves the
        # midpoint at which a query selects the independent floor.
        ramp = dict(self.surface(0, 7, 10), size=10, plane=(0, 4, 10, 1, 0.6))
        tip = dict(self.surface(7, 8, 17.5, steep=True), size=10, plane=(7, 4, 17, 1.3, 0.6))
        seam = ((7, 0), (7, 8))
        for other in (0, 40):
            with self.subTest(other=other):
                polys = {0: ramp, 1: tip, 2: self.surface(0, 8, other)}
                layers = self.layers(polys, {0: {1}, 1: {0}}, {(0, 1): seam, (1, 0): seam[::-1]})[0]
                self.assertEqual(sorted(round(z) for z, _, _ in layers), sorted([other, 14, 18]))

    def test_floor_above_a_merged_tip_is_checked_against_the_final_anchor(self):
        ramp = dict(self.surface(0, 7, 10), size=10, plane=(0, 4, 10, 1, 0.6))
        tip = dict(self.surface(7, 8, 17.5, steep=True), size=10, plane=(7, 4, 17, 1.3, 0.6))
        deck = self.surface(0, 8, 20)
        seam = ((7, 0), (7, 8))
        layers = self.layers({0: ramp, 1: tip, 2: deck}, {0: {1}, 1: {0}}, {(0, 1): seam, (1, 0): seam[::-1]})[0]
        self.assertEqual([pid for _, _, (pid, _) in layers], [0, 2])

    def test_stormwind_ramp_and_steep_tip_need_two_packed_heights(self):
        # Stormwind tile (48, 31), cell 1800. Coordinates are relative to the cell corner.
        # The ordinary ramp reaches the steep tip and back. Its centre packs at 88, while
        # the tip packs at 91, within a quarter yard of the recorded trail height.
        ramp = self.surface(0, 8, 88)
        ramp.update(
            pts=[(-7.231, 5.242), (-7.231, 1.242), (-2.698, 0.708), (4.769, 0.708), (6.369, 7.642), (-4.564, 7.642)],
            plane=(-1.7645, 3.8639, 86.68177, 0.26007, -0.91300),
            zs=(83.68177, 91.18177),
        )
        tip = self.surface(0, 8, 91, steep=True)
        tip.update(
            pts=[(1.835, -3.025), (3.436, -1.692), (4.769, 0.708), (-2.698, 0.708), (-2.431, -3.558)],
            plane=(0.9822, -1.3717, 93.98177, 0.02485, -1.48840),
            zs=(90.68177, 97.18177),
        )
        for poly in (ramp, tip):
            poly["c"] = poly["plane"][:3]
        seam = ((-2.698, 0.708), (4.769, 0.708))
        layers = self.layers({0: ramp, 1: tip}, {0: {1}, 1: {0}}, {(0, 1): seam, (1, 0): seam[::-1]})[0]
        base, floor = layers
        self.assertEqual((round(base[0] / gen_nav.ZQ) * gen_nav.ZQ, round(floor[0])), (88, 91))

    def test_layer_spacing_is_checked_against_the_winners(self):
        upper = dict(self.surface(0, 0.9, 12), size=100)
        middle = dict(self.surface(1, 1.9, 10), size=10)
        lower = self.surface(2, 2.9, 8)
        for centres in ([], [dict(self.surface(0, 8, 30), size=100)]):
            for clipped in ((upper, middle, lower), (middle, lower, upper)):
                with self.subTest(centre=bool(centres), upper_first=clipped[0] is upper):
                    polys = dict(enumerate([*centres, *clipped]))
                    heights = sorted(z for z, _, _ in self.layers(polys, {}, {})[0])
                    self.assertEqual(heights, [8, 12, 30] if centres else [8, 12])

    def test_a_surface_walled_off_from_the_cell_centre_yields_only_to_its_equals(self):
        roof = dict(self.surface(0, 8, 30), size=100)
        for size, expected in ((10, [10, 30]), (100, [12, 30])):
            upper = dict(self.surface(0, 0.9, 12), size=size)
            middle = dict(self.surface(1, 1.9, 10), size=10)
            with self.subTest(size=size):
                polys = dict(enumerate((roof, middle, upper)))
                levels = self.layers(polys, {}, {}, lambda i, poly, anchor: height(poly, *anchor) == 12)[0]
                self.assertEqual(sorted(z for z, _, _ in levels), expected)

    def test_larger_reachable_component_wins_between_nearby_extra_layers(self):
        roof = self.surface(0, 8, 150)
        small = dict(self.surface(0, 8, 109.031), size=6)
        street = dict(self.surface(5, 7, 106.182), size=126412)
        # The roof holds the base. A small centre sample must let the larger off-centre street compete.
        roof["size"] = street["size"]
        layers = self.layers({0: roof, 1: small, 2: street}, {}, {})[0]
        self.assertEqual([(z, pid) for z, _, (pid, _) in layers], [(150, 0), (106.182, 2)])

    def test_one_way_departure_above_another_floor_stays_a_layer(self):
        ridge = dict(self.surface(0.0, 8.0, 62.0), walk_high=-math.inf)
        lower = self.surface(0.0, 8.0, -56.0)
        layers = self.layers({0: ridge, 1: lower}, {}, {})
        self.assertEqual(sorted(z for z, _, _ in layers[0]), [-56.0, 62.0])

    def test_discarded_centre_cannot_hide_a_ridge_with_a_walk_out(self):
        ground = self.surface(0, 8, -56)
        sealed = dict(self.surface(0, 8, 10), walk_low=math.inf, walk_high=-math.inf)
        ridge = dict(self.surface(5, 7, 11), walk_high=-math.inf)
        for with_sealed in (False, True):
            polys = {0: ground, 2: ridge}
            if with_sealed:
                polys[1] = sealed
            self.assertEqual([(z, pid) for z, _, (pid, _) in self.layers(polys, {}, {})[0]], [(-56, 0), (11, 2)])
        # Without a round-trip witness the sealed centre stays and still occupies its height.
        self.assertEqual([z for z, _, _ in self.layers({1: sealed, 2: ridge}, {}, {})[0]], [10])
        # Off-centre round-trip ground can stand on its own, but cannot support an unrelated clipped departure.
        clipped_ground = self.surface(5, 7, -56)
        for extra in ({}, {1: sealed}):
            polys = {0: clipped_ground, 2: ridge, **extra}
            self.assertEqual([z for z, _, _ in self.layers(polys, {}, {})[0]], [-56])
        # A ridge with no walk out has no claim on the slot discarded with the sealed surface.
        ridge["walk_low"] = math.inf
        self.assertEqual([z for z, _, _ in self.layers({0: ground, 1: sealed, 2: ridge}, {}, {})[0]], [-56])

    def test_first_surviving_passage_supplies_the_base_after_admission(self):
        sealed = dict(self.surface(0.0, 8.0, 0.0), walk_low=math.inf)
        first = self.surface(5.0, 6.0, 10.0)
        other = self.surface(6.0, 7.0, 20.0)
        layers = self.layers({0: sealed, 1: first, 2: other}, {}, {})
        self.assertEqual([(z, pid) for z, _, (pid, _) in layers[0]], [(10.0, 1), (20.0, 2)])

    def test_drop_pocket_below_street_survives_until_grid_exit_check(self):
        pocket = dict(self.surface(0.0, 8.0, 10.0), walk_low=math.inf, pocket=42)
        layers = self.layers({0: pocket, 1: self.surface(0.0, 8.0, 30.0)}, {}, {})
        self.assertEqual(sorted(z for z, _, _ in layers[0]), [10.0, 30.0])

    def test_a_tunnel_under_water_stays_a_floor(self):
        # The ruins' water lies far above the Apothecarium ramp with solid ground between: the patch leaves the ramp
        # ground, so it stays a layer under the water rather than being dropped as a lake bed (#1015).
        water = dict(self.surface(0.0, 8.0, 33.0), water=True)
        layers = self.layers({0: water, 1: self.surface(0.0, 8.0, -77.0)}, {}, {})
        self.assertEqual(sorted(z for z, _, _ in layers[0]), [-77.0, 33.0])

    def test_ground_wins_over_a_steep_face_within_a_step(self):
        # A steep sliver two yards above a ledge is not the cell's surface: as the base it left the ledge's ground no
        # way out, since steep ground is only walked down (#1015, Lord Melenas).
        polys = {0: self.surface(0.0, 8.0, 10.0), 1: self.surface(0.0, 8.0, 12.0, steep=True)}
        layers = self.layers(polys, {}, {})
        self.assertEqual([(z, v) for z, v, _ in layers[0]], [(10.0, 1)])

    def test_off_centre_ground_wins_over_a_nearby_steep_face(self):
        polys = {0: self.surface(0.0, 4.5, 11.0, steep=True), 1: self.surface(4.5, 8.0, 10.0)}
        layers = self.layers(polys, {}, {})
        self.assertEqual([(z, pid) for z, _, (pid, _) in layers[0]], [(10.0, 1)])

    def test_steep_ground_is_never_the_same_layer_as_the_ground_it_leads_to(self):
        # A face from 50 to 61.6 degrees is walked down and never across, so joining it to the flat ground beside it
        # inside one cell must not lose the level it leads up to.
        polys = {0: self.surface(0.0, 4.0, 10.0), 1: self.surface(4.0, 8.0, 20.0, steep=True)}
        layers = self.layers(polys, {0: {1}, 1: {0}}, self.portal(0, 1))
        self.assertEqual(sorted(z for z, _, _ in layers[0]), [10.0, 20.0])
