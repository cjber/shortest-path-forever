import unittest
from collections import deque
from fractions import Fraction

from tools.baker import mesh_in, mesh_reach
from tools.baker.mesh_in import GROUND, STEEP

# A fixture of one-way and level contacts, every height on the lattice. In plan:
#   A (ground, 20) | S (steep, 20 down to 8) | B (ground, 8): A reaches B, B never A.
#   C (ground, 16) . T (steep) . D (ground, 16), T meeting C and D only at corners as high as theirs and E (ground, 4)
#   at its low corner: C and D reach E, never each other (a level move on steep ground is refused).
#   B and F step to each other; F falls to G, so G is reached from F only with falls.
#   M (ground, 20) | K (steep, 20 down to 12) joined to L (ground, 10) on one line: M reaches L, L never M.
#   K2 and R2 (steep) joined on a sloped line: a walk in K2 below part of the line crosses only that part.
#   P (ground, 8) and Q (ground, 9) across a gap, a two-way portal between their facing edges: one component.
#   H (ground, 12) and J (ground, 11) across a gap, a one-way portal from H: H reaches J, J never H.
QUADS = {
    "A": ([(0, 0, 20), (12, 0, 20), (12, 12, 20), (0, 12, 20)], GROUND),
    "S": ([(12, 0, 20), (24, 0, 8), (24, 12, 8), (12, 12, 20)], STEEP),
    "B": ([(24, 0, 8), (36, 0, 8), (36, 12, 8), (24, 12, 8)], GROUND),
    "C": ([(40, 0, 16), (52, 0, 16), (52, 12, 16), (40, 12, 16)], GROUND),
    "D": ([(64, 0, 16), (76, 0, 16), (76, 12, 16), (64, 12, 16)], GROUND),
    "F": ([(24, 20, 9), (36, 20, 9), (36, 32, 9), (24, 32, 9)], GROUND),
    "G": ([(24, 40, 0), (36, 40, 0), (36, 52, 0), (24, 52, 0)], GROUND),
    "M": ([(80, 0, 20), (92, 0, 20), (92, 12, 20), (80, 12, 20)], GROUND),
    "K": ([(92, 0, 20), (104, 0, 12), (104, 12, 12), (92, 12, 20)], STEEP),
    "L": ([(104, 0, 10), (116, 0, 10), (116, 12, 10), (104, 12, 10)], GROUND),
    "K2": ([(120, 0, 24), (132, 0, 12), (132, 12, 18), (120, 12, 30)], STEEP),
    "R2": ([(132, 0, 14), (144, 0, 2), (144, 12, 8), (132, 12, 20)], STEEP),
    "P": ([(150, 0, 8), (162, 0, 8), (162, 12, 8), (150, 12, 8)], GROUND),
    "Q": ([(163, 0, 9), (175, 0, 9), (175, 12, 9), (163, 12, 9)], GROUND),
    "H": ([(180, 0, 12), (192, 0, 12), (192, 12, 12), (180, 12, 12)], GROUND),
    "J": ([(193, 0, 11), (205, 0, 11), (205, 12, 11), (193, 12, 11)], GROUND),
}
TRIS = {
    "T": ([(52, 0, 16), (58, -12, 4), (64, 0, 16)], STEEP),
    "E": ([(58, -12, 4), (52, -24, 4), (64, -24, 4)], GROUND),
}


class Fixture:
    def __init__(self):
        self.verts, self.tris, self.cls, self.name = [], [], [], []
        index = {}

        def vert(p):
            if p not in index:
                index[p] = len(self.verts)
                self.verts.append(p)
            return index[p]

        def add(corners, cls, name):
            self.tris.append(tuple(vert(p) for p in corners))
            self.cls.append(cls)
            self.name.append(name)

        for name, (q, cls) in QUADS.items():
            add((q[0], q[1], q[2]), cls, name)
            add((q[0], q[2], q[3]), cls, name)
        for name, (t, cls) in TRIS.items():
            add(t, cls, name)
        self.adj, _ = mesh_in.adjacency(self.tris)
        self.points = []  # per triangle, its lattice points
        for tri in self.tris:
            corners = [self.verts[v] for v in tri]
            xs, ys = [c[0] for c in corners], [c[1] for c in corners]
            self.points.append(
                {
                    (x, y)
                    for x in range(min(xs), max(xs) + 1)
                    for y in range(min(ys), max(ys) + 1)
                    if mesh_in.contains((x, y), *corners)
                }
            )

    def holder(self, name, x, y):
        """The triangle of a named region holding (x, y)."""
        return next(
            t
            for t in range(len(self.tris))
            if self.name[t] == name and mesh_in.contains((x, y), *(self.verts[v] for v in self.tris[t]))
        )

    def on_edge(self, t, e):
        """The lattice points of triangle t's edge e."""
        a, b = (self.verts[self.tris[t][(e + i) % 3]] for i in (0, 1))
        return [(t, p) for p in self.points[t] if mesh_in.cross(a, b, p) == 0]

    def edge(self, a, b):
        """The (triangle, edge) running from plan point a to plan point b."""
        for t, tri in enumerate(self.tris):
            for e in range(3):
                if self.verts[tri[e]][:2] == a and self.verts[tri[(e + 1) % 3]][:2] == b:
                    return t, e
        raise KeyError((a, b))


def height(fx, t, x, y):
    """Exact height of triangle t's plane at (x, y)."""
    (ax, ay, az), (bx, by, bz), (cx, cy, cz) = (fx.verts[v] for v in fx.tris[t])
    det = (bx - ax) * (cy - ay) - (cx - ax) * (by - ay)
    u = Fraction((x - ax) * (cy - ay) - (cx - ax) * (y - ay), det)
    w = Fraction((bx - ax) * (y - ay) - (x - ax) * (by - ay), det)
    return az + u * (bz - az) + w * (cz - az)


class Brute:
    """Reachability over every lattice point of the fixture: within a triangle a point reaches every other on ground,
    and only a strictly lower one on steep ground; a point is one across the triangles sharing a corner with it at
    its height; joins and links join their points, and a portal every point of its ledge edge to every point of its
    landing edge."""

    def __init__(self, fx, joins, links, portals, falls):
        self.fx = fx
        self.points = fx.points
        self.same = {}
        for t, tri in enumerate(fx.tris):
            for u, other in enumerate(fx.tris):
                if set(tri) & set(other):
                    for p in self.points[t]:
                        if p in self.points[u] and height(fx, t, *p) == height(fx, u, *p):
                            self.same.setdefault((t, p), set()).add((u, p))
        self.jump = {}
        for j in joins:
            t, u = j.a[0], j.b[0]
            line = sorted([j.ends[0], j.ends[1]])
            for p in self.points[t]:
                if p in self.points[u] and line[0] <= p <= line[1] and mesh_in.cross(line[0], line[1], p) == 0:
                    self.jump.setdefault((t, p), set()).add((u, p))
                    self.jump.setdefault((u, p), set()).add((t, p))
        for t, p, u, q, fall in links:
            if falls or not fall:
                self.jump.setdefault((t, p), set()).add((u, q))
        for g in portals:
            for ledge, landing in [(g.ledge, g.landing)] + [(g.landing, g.ledge)] * g.both:
                for p in fx.on_edge(*ledge):
                    self.jump.setdefault(p, set()).update(fx.on_edge(*landing))

    def flood(self, seeds):
        seen, todo = set(seeds), deque(seeds)
        while todo:
            t, p = todo.popleft()
            h = height(self.fx, t, *p)
            nxt = set(self.same.get((t, p), ())) | self.jump.get((t, p), set())
            for q in self.points[t]:
                if self.fx.cls[t] != STEEP or height(self.fx, t, *q) < h:
                    nxt.add((t, q))
            for n in nxt - seen:
                seen.add(n)
                todo.append(n)
        return seen


class ReachTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        fx = cls.fx = Fixture()
        cls.joins = [
            mesh_in.Join(fx.edge((104, 12), (104, 0)), fx.edge((104, 0), (104, 12)), ((104, 0), (104, 12))),
            mesh_in.Join(fx.edge((132, 0), (132, 12)), fx.edge((132, 12), (132, 0)), ((132, 0), (132, 12))),
        ]
        b, f = fx.holder("B", 30, 10), fx.holder("F", 30, 22)
        cls.links = [
            (b, (30, 10), f, (30, 22), False),
            (f, (30, 22), b, (30, 10), False),
            (fx.holder("F", 30, 30), (30, 30), fx.holder("G", 30, 42), (30, 42), True),
        ]
        cls.portals = [
            mesh_in.Portal(fx.edge((162, 0), (162, 12)), fx.edge((163, 12), (163, 0)), True),
            mesh_in.Portal(fx.edge((192, 0), (192, 12)), fx.edge((193, 12), (193, 0)), False),
        ]
        cls.nodes = [
            ("gate", [fx.edge((24, 12), (12, 12))]),
            ("ledge", fx.holder("S", 18, 6), (18, 6)),
            ("landing", fx.holder("S", 14, 6), (14, 6)),
            ("gate", [fx.edge((40, 0), (52, 0)), fx.edge((64, 0), (76, 0))]),
            ("ledge", fx.holder("G", 30, 46), (30, 46)),
            ("ledge", fx.holder("S", 13, 1), (13, 1)),  # above the landing, across S's diagonal from it
            ("landing", fx.holder("K2", 130, 4), (130, 4)),  # 16: crosses the join where K2's side is below 16
            ("ledge", fx.holder("R2", 133, 11), (133, 11)),  # 18.5: above R2's side of that crossing (14 to 18)
        ]
        cls.comp, cls.arcs = mesh_reach.reach(
            fx.verts, fx.tris, fx.cls, fx.adj, cls.joins, cls.links, cls.portals, cls.nodes
        )

    def of(self, name):
        return ("c", self.comp[self.fx.name.index(name)])

    def closure(self, start, falls):
        """Vertices the stored arcs reach from `start`: components through components, and the nodes they reach."""
        seen, todo = {start}, [start]
        while todo:
            v = todo.pop()
            if v[0] == "n" and v != start:
                continue  # a walk ends at a node: it leaves the tile there
            for a, b, fall in self.arcs:
                if a == v and (falls or not fall) and b not in seen:
                    seen.add(b)
                    todo.append(b)
        return seen - {start}

    def brute(self, seeds, falls):
        reached = Brute(self.fx, self.joins, self.links, self.portals, falls).flood(seeds)
        out = {("c", self.comp[t]) for t, _ in reached if self.fx.cls[t] != STEEP}
        for i, node in enumerate(self.nodes):
            if node[0] == "gate":
                hit = any(q in reached for t, e in node[1] for q in self.fx.on_edge(t, e))
            elif node[0] == "ledge":
                hit = (node[1], node[2]) in reached
            else:
                hit = False  # a walk never ends at a landing
            if hit:
                out.add(("n", i))
        return out

    def test_components_hold_ground_joined_by_edges_and_steps_both_ways(self):
        fx = self.fx
        self.assertTrue(all((c == 0) == (k == STEEP) for c, k in zip(self.comp, fx.cls, strict=True)))
        self.assertEqual(self.of("B"), self.of("F"))  # one step each way
        self.assertEqual(self.of("P"), self.of("Q"))  # a two-way portal
        self.assertEqual(len({self.of(n) for n in "ABCDEGMLPHJ"}), 11)

    def test_processes_give_the_same_reach(self):
        fx = self.fx
        shared = mesh_reach.reach(
            fx.verts, fx.tris, fx.cls, fx.adj, self.joins, self.links, self.portals, self.nodes, jobs=3
        )
        self.assertEqual(shared, (self.comp, self.arcs))

    def test_named_contacts(self):
        self.assertIn(self.of("B"), self.closure(self.of("A"), False))
        self.assertNotIn(self.of("A"), self.closure(self.of("B"), True))
        for a, b in (("C", "D"), ("D", "C")):
            self.assertIn(self.of("E"), self.closure(self.of(a), False))
            self.assertNotIn(self.of(b), self.closure(self.of(a), True))
        self.assertNotIn(self.of("G"), self.closure(self.of("F"), False))
        self.assertIn(self.of("G"), self.closure(self.of("F"), True))
        self.assertIn((self.of("F"), self.of("G"), 1), self.arcs)
        self.assertIn(self.of("L"), self.closure(self.of("M"), False))
        self.assertNotIn(self.of("M"), self.closure(self.of("L"), True))
        self.assertIn((self.of("H"), self.of("J"), 0), self.arcs)  # a one-way portal is a step, not a fall
        self.assertNotIn(self.of("H"), self.closure(self.of("J"), True))

    def test_arcs_match_a_brute_force_flood(self):
        fx = self.fx
        for falls in (False, True):
            for name in sorted(set(fx.name)):
                if fx.cls[fx.name.index(name)] == STEEP:
                    continue
                seeds = [(t, p) for t in range(len(fx.tris)) if self.comp[t] == self.of(name)[1] for p in fx.points[t]]
                with self.subTest(source=name, falls=falls):
                    self.assertEqual(self.closure(self.of(name), falls), self.brute(seeds, falls) - {self.of(name)})
            for i, node in enumerate(self.nodes):
                if node[0] == "ledge":
                    continue  # a walk never starts at a ledge
                if node[0] == "gate":
                    seeds = [q for t, e in node[1] for q in fx.on_edge(t, e)]
                else:
                    seeds = [(node[1], node[2])]
                with self.subTest(node=i, falls=falls):
                    self.assertEqual(self.closure(("n", i), falls), self.brute(seeds, falls) - {("n", i)})


# A ring of two joins on steep ground: A1 and A2 (sharing an edge) joined to B1 along x = 10 (y 10 to 20) and to B2
# along y = 20 (x 0 to 5), and B1, B3, B4, B5, B2 a fan of shared edges round (10, 20). Each join lifts the walk a
# little (B lies above A along J1, A above B along J2), so laps of the ring enter A ever higher, towards a limit no lap
# reaches. Along J1 A rises 2 to 17 and B1 13 to 20: a walk in A below H crosses J1 where A is below H and enters B as
# high as 13 + (H - 2) * 7 / 15. The fan carries that height to B2 (every shared edge's high end is 20 or 22, above
# it). Along J2 B2 rises 8 to 22 and A2 14 to 17: back into A as high as 14 + (G - 8) * 3 / 14. One lap is
# F(H) = H / 10 + 1041 / 70, whose fixed point is A's height, 347 / 21, and B's, 13 + (347 / 21 - 2) * 7 / 15 = 178 / 9.
RING = {
    "A1": ([(10, 10, 2), (10, 20, 17), (5, 20, 17)], "A"),
    "A2": ([(10, 10, 2), (5, 20, 17), (0, 20, 14)], "A"),
    "B1": ([(10, 10, 13), (20, 20, 3), (10, 20, 20)], "B"),
    "B3": ([(10, 20, 20), (20, 20, 3), (10, 30, 6)], "B"),
    "B4": ([(10, 20, 20), (10, 30, 6), (5, 20, 22)], "B"),
    "B5": ([(5, 20, 22), (10, 30, 6), (5, 30, 2)], "B"),
    "B2": ([(0, 20, 8), (5, 20, 22), (5, 30, 2)], "B"),
}


class JoinLapTest(unittest.TestCase):
    def test_a_ring_of_joins_ends_at_its_limit(self):
        verts, tris, vid, edges = [], [], {}, {}
        for corners, surface in RING.values():
            tri = []
            for c in corners:
                if (surface, c) not in vid:
                    vid[surface, c] = len(verts)
                    verts.append(c)
                tri.append(vid[surface, c])
            for e in range(3):
                edges[tri[e], tri[(e + 1) % 3]] = (len(tris), e)
            tris.append(tri)
        adj = [[-1] * 3 for _ in tris]
        for (a, b), (t, e) in edges.items():
            adj[t][e] = edges.get((b, a), (-1,))[0]
        t = {name: i for i, name in enumerate(RING)}
        joins = [
            mesh_in.Join((t["A1"], 0), (t["B1"], 2), ((10, 10), (10, 20))),
            mesh_in.Join((t["A2"], 1), (t["B2"], 0), ((0, 20), (5, 20))),
        ]
        m = mesh_reach._Tile(verts, tris, [STEEP] * len(tris), adj, joins, [], [])
        f = mesh_reach._Flood(m, [0] * len(tris), False)
        f.enter(t["A1"], (9, 13))  # 13 / 2 high, below every lap
        f.run()
        a, b = Fraction(347, 21), Fraction(178, 9)
        self.assertEqual(f.h, {i: a if name[0] == "A" else b for name, i in t.items()})


if __name__ == "__main__":
    unittest.main()
