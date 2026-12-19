import math
import unittest
from types import SimpleNamespace
from unittest.mock import patch

from tools.baker import gen_nav
from tools.baker.geometry import clip_convex, height, plane


def flat(z):
    """A square covering the fixture's points at height z, with the plane gen_nav's layer matching uses."""
    pts = [(-1.0, -1.0, z), (20.0, -1.0, z), (20.0, 20.0, z), (-1.0, 20.0, z)]
    c = tuple(sum(p[a] for p in pts) / len(pts) for a in range(3))
    return {"pts": [(p[0], p[1]) for p in pts], "plane": plane(pts, c), "steep": False, "water": False}


def square(x0, y0, side, z):
    """A square poly from (x0, y0) at height z."""
    pts = [(x0, y0, z), (x0 + side, y0, z), (x0 + side, y0 + side, z), (x0, y0 + side, z)]
    c = tuple(sum(p[a] for p in pts) / len(pts) for a in range(3))
    return {"pts": [(p[0], p[1]) for p in pts], "plane": plane(pts, c), "steep": False}


def crosses(box, a, b):
    """Whether the segment a-b passes through box = (x0, x1, y0, y1)."""
    return any(
        box[0] <= a[0] + (b[0] - a[0]) * t / 100 <= box[1] and box[2] <= a[1] + (b[1] - a[1]) * t / 100 <= box[3]
        for t in range(101)
    )


class FallStandTest(unittest.TestCase):
    def tile(self, drops, cover=1.5, slope=0.0, seam=None, water=False, ground_water=False, obstacle=None):
        """One cell's ground at 10 under a shelf at 20 that covers its centre, and a ledge at 14 in the next cell.
        The shelf's collision reaches `cover` yards each way. The ground is steep when it has a `slope` along x, and is
        two polygons when a `seam` cuts it that far past the centre, the second one `water` if
        asked; `ground_water` floods the first."""
        c, cs = gen_nav.CELLS, gen_nav.CS
        i, j = 10 * c + 10, 9 * c + 10
        x, y = (10.5 * cs, 10.5 * cs)
        source = SimpleNamespace(
            structure_at=lambda px, py: [(20, True)] if abs(px - x) <= cover else [],
            terrain_at=lambda px, py: None,
            standing_level=lambda px, py, z: z,
            blocks_anchor=lambda a, b, z, t: obstacle is not None and crosses(obstacle, a, b),
            buries_floor=lambda a, b, z, t: False,
            above=lambda px, py, z, water: (),
        )
        polys = {
            0: square(9 * cs, 10 * cs, 2 * cs, 10.0) | {"water": ground_water},
            1: square(x - 1.5, y - 1.5, 3, 20.0) | {"water": False},
            2: square(9 * cs, 10 * cs, cs, 14.0) | {"water": False},
        }
        adj, portal = {}, {}
        if seam:
            ground, cut = polys[0], x + seam
            edge = (cut, 10 * cs), (cut, 12 * cs)
            polys[0] = ground | {"pts": clip_convex(ground["pts"], (0, cut, 0, 99 * cs))}
            polys[3] = ground | {"pts": clip_convex(ground["pts"], (cut, 99 * cs, 0, 99 * cs)), "water": water}
            adj, portal = {0: {3}, 3: {0}}, {(0, 3): edge, (3, 0): edge}
        if slope:
            pts = [(px, py, 10.0 + slope * (px - x)) for px, py in polys[0]["pts"]]
            polys[0] |= {"plane": plane(pts, (x, y, 10.0)), "steep": True}
        layers = {
            i: [(10.0, 2 if ground_water else 1, (0, (x, y))), (20.0, 1, (1, (x, y)))],
            j: [(14.0, 1, (2, (9.5 * cs, y)))],
        }
        with (
            patch.object(gen_nav, "TILES", {(0, 0): "tile"}),
            patch.object(gen_nav, "MAPS", "maps"),
            patch.object(gen_nav, "ClusterSurfaces", lambda *a, **k: source),
            patch.object(gen_nav, "sample_cluster", return_value=None),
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
            patch.object(gen_nav, "read_tile", lambda rc: ([], [], [], drops(x, y))),
        ):
            result = gen_nav.rasterize_tile((0, 0))
        falls = [link[:4] for link in result[4] if isinstance(link[1], float)]
        return falls, {(cell, la): offset for cell, la, offset in result[8]}, i, j

    def test_a_landing_under_its_ledge_stands_where_the_fall_is_clear(self):
        falls, stands, i, _ = self.tile(lambda x, y: [((x + 1.4, y, 20.0), (x + 2.5, y, 10.0))])
        self.assertEqual(falls, [(i, 20.0, i, 10.0)])
        self.assertEqual(list(stands), [(i, 0)])
        step = gen_nav.CS / gen_nav.STAND_STEPS
        (sx, sy) = stands[i, 0]
        self.assertLess(math.dist(((sx + 0.5) * step, (sy + 0.5) * step), (gen_nav.CS / 2 + 2.5, gen_nav.CS / 2)), step)

    def test_a_ledge_an_obstacle_hides_from_the_anchor_stands_where_the_walk_round_it_leads(self):
        # A block between the cell's anchor and the ledge edge refuses every straight line to the edge, and the walk
        # round the block is clear (#1729). The fall is refused where the block fills the cell.
        def drops(x, y):
            return [((x + 1.4, y, 20.0), (x + 2.5, y, 10.0))]

        cs = gen_nav.CS
        x, y = 10.5 * cs, 10.5 * cs
        for obstacle, count in (((x + 0.4, x + 0.8, y - 0.6, y + 0.6), 1), ((x + 0.4, x + 0.8, y - cs, y + cs), 0)):
            falls, stands, i, _ = self.tile(drops, obstacle=obstacle)
            self.assertEqual(falls, [(i, 20.0, i, 10.0)] * count, obstacle)
            self.assertEqual(len(stands), 2 * count, obstacle)

    def test_a_fall_no_standing_point_clears_is_refused(self):
        falls, stands, *_ = self.tile(lambda x, y: [((x + 1.4, y, 20.0), (x + 2.5, y, 10.0))], cover=gen_nav.CS)
        self.assertEqual(falls, [])
        self.assertEqual(stands, {})

    def test_a_landing_across_the_border_stands_at_its_floors_nearest_place(self):
        falls, stands, i, _ = self.tile(lambda x, y: [((x - 1.4, y, 20.0), (10 * gen_nav.CS - 0.3, y, 10.0))])
        self.assertEqual(falls, [(i, 20.0, i, 10.0)])
        self.assertEqual([sx for sx, _ in stands.values()], [0])

    def test_a_landing_on_the_next_polygon_of_its_floor_moves_the_node_there(self):
        for ground, water in ((False, False), (False, True), (True, False), (True, True)):
            falls, stands, i, _ = self.tile(
                lambda x, y: [((x + 1.4, y, 20.0), (x + 2.5, y, 10.0))],
                cover=2.1,
                seam=2.0,
                water=water,
                ground_water=ground,
            )
            count = int(ground == water)  # Dry ground and water are not one floor.
            self.assertEqual(falls, [(i, 20.0, i, 10.0)] * count, (ground, water))
            self.assertEqual(list(stands), [(i, 0)] * count, (ground, water))

    def test_a_landing_more_than_a_step_off_its_floor_does_not_move_the_node(self):
        for off, count in ((1.9, 1), (2.1, 0)):
            falls, *_ = self.tile(lambda x, y, z=10.0 + off: [((x + 1.4, y, 20.0), (x + 2.5, y, z))])
            self.assertEqual(len(falls), count, off)

    def test_a_steep_landing_moves_the_node_only_where_the_walk_to_it_is_downhill(self):
        for slope, count in ((0.1, 1), (-0.1, 0)):
            falls, *_ = self.tile(
                lambda x, y, z=10.0 + 2.5 * slope: [((x + 1.4, y, 20.0), (x + 2.5, y, z))], slope=slope
            )
            self.assertEqual(len(falls), count, slope)

    def test_a_fall_past_the_limit_is_refused(self):
        def drops(x, y):
            return [((x + 1.4, y, 10.0 + gen_nav.FALL_LIMIT + 0.1), (x + 2.5, y, 10.0))]

        self.assertEqual(self.tile(drops)[0], [])

    def test_a_node_with_a_clear_fall_keeps_its_place(self):
        def drops(x, y):
            return [((x + 1.4, y, 20.0), (x + 2.5, y, 10.0)), ((9.9 * gen_nav.CS, y, 14.0), (x - 3, y, 10.0))]

        falls, stands, i, j = self.tile(drops)
        self.assertEqual(falls, [(j, 14.0, i, 10.0)])
        self.assertEqual(stands, {})


class SteepStepTest(unittest.TestCase):
    def tile(self, polys, adj, portal, layers):
        """What one tile emits for this navmesh: base values, floors, links and cuts."""
        c = gen_nav.CELLS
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
            _, vals, _, floors, links, own, *_ = gen_nav.rasterize_tile((0, 0))
        return vals, floors, links, own

    def face(self, x0, x1, z0, z1, steep, y=0):
        """A strip rising from z0 at x0 to z1 at x1, 8 yards deep, with the plane the bake reads heights from."""
        pts = [(x0, y, z0), (x1, y, z1), (x1, y + 8, z1), (x0, y + 8, z0)]
        c = tuple(sum(p[a] for p in pts) / len(pts) for a in range(3))
        return {"pts": [(p[0], p[1]) for p in pts], "plane": plane(pts, c), "c": c, "steep": steep,
                "water": False, "size": 1}  # fmt: skip

    def test_dry_corridor_checks_the_whole_doorway(self):
        c, cs = gen_nav.CELLS, gen_nav.CS
        i, j = 10 * c + 10, 11 * c + 10
        ax, bx = 10 * cs, 11 * cs
        seam = ((bx, ax + 0.4 * cs), (bx, ax + 0.6 * cs))
        a, b = (ax + cs / 2, ax + cs / 2), (bx + cs / 2, ax + cs / 2)
        polys = {0: self.face(ax, bx, 0, 0, False, y=ax), 1: self.face(bx, bx + cs, 0, 0, False, y=ax)}
        polys[0]["pts"] = [(ax, ax), (bx, ax), (bx, bx), (ax, bx)]
        polys[1]["pts"] = [(bx, ax), (bx + cs, ax), (bx + cs, bx), (bx, bx)]
        layers = {i: [(0, 1, (0, a))], j: [(0, 1, (1, b))]}
        adj = {0: {1}, 1: {0}}
        _, _, narrow, _ = self.tile(polys, adj, {(0, 1): seam, (1, 0): seam}, layers)
        self.assertEqual(narrow, [(i, 0, j, 0, "narrow"), (j, 0, i, 0, "narrow")])
        wide = ((bx, ax), (bx, bx))
        _, _, unrestricted, _ = self.tile(polys, adj, {(0, 1): wide, (1, 0): wide}, layers)
        self.assertEqual(unrestricted, [])

    def test_a_step_does_not_reach_a_floor_above_the_one_it_walks(self):
        # Stormwind's dry bed at 59.68 runs on under a floor at 62.18. The bake stepped up the 2.5 yards between them,
        # because the bed held the floor's point within a layer's 3 yards, and the bed reached the gate (#1651).
        c, cs = gen_nav.CELLS, gen_nav.CS
        i, j = 10 * c + 10, 11 * c + 10
        ax, bx = 10 * cs, 11 * cs
        a, b = (ax + cs / 2, ax + cs / 2), (bx + cs / 2, ax + cs / 2)
        seam = ((bx, ax), (bx, bx))
        for rise, steps in ((2.5, 0), (2.0, 1)):
            polys = {n: self.face(x, x + cs, z, z, False, y=ax) for n, x, z in ((0, ax, 0), (1, bx, 0), (2, bx, rise))}
            layers = {i: [(0, 1, (0, a))], j: [(rise, 1, (2, b))]}
            _, _, _, own = self.tile(polys, {0: {1}, 1: {0}}, {(0, 1): seam, (1, 0): seam}, layers)
            self.assertEqual(own[i].bit_count(), steps, rise)

    def test_a_diagonal_step_does_not_take_a_walk_round_through_the_cells_beside_it(self):
        # Two surfaces facing each other across a corner are joined only by polys deep in a third cell: that walk is
        # the two orthogonal steps' own, and taken as the diagonal's it priced a detour as one cell step (#1108).
        c, cs = gen_nav.CELLS, gen_nav.CS
        i, j = 10 * c + 10, 11 * c + 11

        def square(x0, x1, y0, y1):
            pts = [(x0, y0, 0.0), (x1, y0, 0.0), (x1, y1, 0.0), (x0, y1, 0.0)]
            centre = tuple(sum(p[a] for p in pts) / len(pts) for a in range(3))
            return {"pts": [p[:2] for p in pts], "plane": plane(pts, centre), "c": centre, "steep": False,
                    "water": False, "size": 1}  # fmt: skip

        lo, mid, hi = 10 * cs, 11 * cs, 12 * cs
        polys = {
            0: square(lo, mid, lo, mid),
            1: square(mid, hi, mid, hi),
            2: square(lo, mid, mid, mid + cs / 2),
            3: square(lo, mid, mid + cs / 2, hi),
        }
        a, b = (lo + cs / 2, lo + cs / 2), (mid + cs / 2, mid + cs / 2)
        layers = {i: [(0.0, 1, (0, a))], j: [(0.0, 1, (1, b))]}
        deep = ((lo, mid + cs / 2), (lo + 0.6 * cs, mid + cs / 2))  # well clear of both cells
        edges = {
            (0, 2): ((lo, mid), (mid, mid)),
            (2, 3): deep,
            (3, 1): ((mid, mid + cs / 2), (mid, hi)),
        }
        portal = {**edges, **{(w, u): e[::-1] for (u, w), e in edges.items()}}
        adj = {0: {2}, 2: {0, 3}, 3: {2, 1}, 1: {3}}
        _, _, links, own = self.tile(polys, adj, portal, layers)
        self.assertEqual((own[i], own[j]), (0, 0), "no diagonal bit for a walk through the cell beside")
        self.assertEqual(links, [])
        # the same walk through a portal at the corner itself is the diagonal step
        edges[2, 3] = ((mid - cs / 8, mid + cs / 2), (mid, mid + cs / 2))
        portal = {**edges, **{(w, u): e[::-1] for (u, w), e in edges.items()}}
        _, _, links, own = self.tile(polys, adj, portal, layers)
        self.assertEqual(own[i], 1 << gen_nav.DIRS[1, 1])

    def test_a_floor_step_bending_round_the_cells_beside_it_costs_its_walk(self):
        # A dock bending round a corner has no orthogonal step to stand for it: it is a link priced by the walk, not a
        # diagonal's one cell step and not dropped (the strait's dock, #1108).
        c, cs = gen_nav.CELLS, gen_nav.CS
        i, j = 10 * c + 10, 11 * c + 11

        def square(x0, x1, y0, y1):
            pts = [(x0, y0, 0.0), (x1, y0, 0.0), (x1, y1, 0.0), (x0, y1, 0.0)]
            centre = tuple(sum(p[a] for p in pts) / len(pts) for a in range(3))
            return {"pts": [p[:2] for p in pts], "plane": plane(pts, centre), "c": centre, "steep": False,
                    "water": False, "size": 1}  # fmt: skip

        lo, mid, hi = 10 * cs, 11 * cs, 12 * cs
        polys = {
            0: square(lo, mid, lo, mid),
            1: square(mid, hi, mid, hi),
            2: square(lo, mid, mid, mid + cs / 2),
            3: square(lo, mid, mid + cs / 2, hi),
        }
        a, b = (lo + cs / 2, lo + cs / 2), (mid + cs / 2, mid + cs / 2)
        layers = {i: [(0.0, 1, (0, a)), (2.0, 1, (0, a))], j: [(0.0, 1, (1, b))]}
        edges = {
            (0, 2): ((lo, mid), (mid, mid)),
            (2, 3): ((lo, mid + cs / 2), (lo + 0.6 * cs, mid + cs / 2)),
            (3, 1): ((mid, mid + cs / 2), (mid, hi)),
        }
        portal = {**edges, **{(w, u): e[::-1] for (u, w), e in edges.items()}}
        adj = {0: {2}, 2: {0, 3}, 3: {2, 1}, 1: {3}}
        _, _, links, _ = self.tile(polys, adj, portal, layers)
        costs = [link[4] for link in links if isinstance(link[4], float)]
        self.assertEqual(len(costs), 2, "one each way")
        for cost in costs:
            self.assertGreater(cost, math.hypot(cs, cs))
            self.assertLess(cost, 3 * cs)

    def test_floor_steps_keep_the_exact_landing_layer(self):
        # Two destinations have the same height, but only layer 1 meets the source face.
        c = gen_nav.CELLS
        i, j = 10 * c + 10, 11 * c + 10
        cs = gen_nav.CS
        polys = {
            0: self.face(10 * cs, 11 * cs, 236.0, 244.0, False, y=10 * cs),  # the cell's own ground
            1: self.face(10 * cs, 11 * cs, 240.0, 248.0, True, y=10 * cs),  # the face above it
            2: self.face(11 * cs, 12 * cs, 250.0, 250.0, False, y=10 * cs),
            3: self.face(11 * cs, 12 * cs, 250.0, 250.0, False, y=10 * cs),  # the ground it leads up to
        }
        y = 10 * cs
        polys[2]["pts"] = [(11 * cs, y), (12 * cs, y), (12 * cs, y + 1), (11 * cs, y + 1)]
        polys[3]["pts"] = [(11 * cs, y + 1), (12 * cs, y + 1), (12 * cs, y + 8), (11 * cs, y + 8)]
        layers = {
            i: [(236.0, 1, (0, (10 * cs + 2.0, 10 * cs + 2.0))), (248.0, 1, (1, (11 * cs, 10 * cs + 2.0)))],
            j: [(250.0, 1, (2, (11 * cs + 2.0, 10 * cs + 0.5))), (250.0, 1, (3, (11 * cs + 2.0, 10 * cs + 2.0)))],
        }
        ends = ((11 * cs, 10 * cs), (11 * cs, 11 * cs))
        _, floors, links, _ = self.tile(polys, {1: {3}, 3: {1}}, {(1, 3): ends, (3, 1): ends[::-1]}, layers)
        self.assertIn((i, [(1, 248.0)]), floors)
        self.assertEqual(set(links), {(i, 1, j, 1, gen_nav.WET_STEP), (j, 1, i, 1, gen_nav.NARROW_STEP)})

    def test_step_between_two_dry_cells_can_require_water(self):
        c, cs = gen_nav.CELLS, gen_nav.CS
        i, j = 10 * c, 11 * c
        polys = {
            0: self.face(10 * cs, 10.5 * cs, 0.0, 0.0, False),
            1: {**self.face(10.5 * cs, 11.5 * cs, 0.0, 0.0, False), "water": True},
            2: self.face(11.5 * cs, 12 * cs, 0.0, 0.0, False),
        }
        layers = {i: [(0.0, 1, (0, (10 * cs + 1, 1)))], j: [(0.0, 1, (2, (12 * cs - 1, 1)))]}
        left, right = ((10.5 * cs, 0), (10.5 * cs, 8)), ((11.5 * cs, 0), (11.5 * cs, 8))
        portals = {(0, 1): left, (1, 0): left, (1, 2): right, (2, 1): right}
        _, _, links, masks = self.tile(polys, {0: {1}, 1: {0, 2}, 2: {1}}, portals, layers)
        self.assertEqual((masks[i], masks[j]), (1, 2))
        self.assertEqual(set(links), {(i, 0, j, 0, gen_nav.WET_STEP), (j, 0, i, 0, gen_nav.WET_STEP)})

    def test_dry_detour_does_not_clear_the_straight_step(self):
        c, cs = gen_nav.CELLS, gen_nav.CS
        i, j = 10 * c, 11 * c
        left, right = 10.5 * cs, 11.5 * cs
        polys = {
            0: self.face(10 * cs, left, 0, 0, False),
            1: self.face(left, right, 0, 0, False),
            2: self.face(right, 12 * cs, 0, 0, False),
        }
        polys[1]["pts"] = [(left, 4), (right, 4), (right, 8), (left, 8)]
        layers = {i: [(0, 1, (0, (10 * cs + 1, 2)))], j: [(0, 1, (2, (12 * cs - 1, 2)))]}
        a, b = ((left, 4), (left, 8)), ((right, 4), (right, 8))
        portals = {(0, 1): a, (1, 0): a, (1, 2): b, (2, 1): b}
        _, _, links, masks = self.tile(polys, {0: {1}, 1: {0, 2}, 2: {1}}, portals, layers)
        self.assertEqual((masks[i], masks[j]), (1, 2))
        self.assertEqual(set(links), {(i, 0, j, 0, gen_nav.WET_STEP), (j, 0, i, 0, gen_nav.WET_STEP)})

    def test_ground_beside_a_steep_face_does_not_climb_it(self):
        # A flat cell shares an edge with the foot of a steep face whose anchor stands 6.75 yards up it. The walk
        # comes down the face onto the ground and cannot climb it, so only the downhill outgoing bit is set.
        c = gen_nav.CELLS
        i, j = 10 * c + 10, 11 * c + 10
        cs = gen_nav.CS

        def poly(pts, steep):
            centre = tuple(sum(p[a] for p in pts) / len(pts) for a in range(3))
            return {"pts": [p[:2] for p in pts], "plane": plane(pts, centre), "c": centre, "steep": steep,
                    "water": False, "size": 1}  # fmt: skip

        x0, x1, x2, y0, y1 = 10 * cs, 11 * cs, 12 * cs, 10 * cs, 11 * cs
        polys = {
            0: poly([(x0, y0, 437.0), (x1, y0, 437.0), (x1, y1, 437.0), (x0, y1, 437.0)], False),
            1: poly([(x1, y0, 437.0), (x2, y0, 446.0), (x2, y1, 446.0), (x1, y1, 437.0)], True),
        }
        a, b = (x0 + 4.0, y0 + 4.0), (x1 + 6.0, y0 + 4.0)
        zb = height(polys[1], *b)
        layers = {i: [(437.0, 1, (0, a))], j: [(zb, 1, (1, b))]}
        ends = ((x1, y0), (x1, y1))
        vals, _, links, own = self.tile(polys, {0: {1}, 1: {0}}, {(0, 1): ends, (1, 0): ends[::-1]}, layers)
        self.assertEqual(vals[j], 1)
        self.assertEqual(links, [(j, 0, i, 0, gen_nav.NARROW_STEP)])
        self.assertEqual((own[i], own[j]), (0, 2))
