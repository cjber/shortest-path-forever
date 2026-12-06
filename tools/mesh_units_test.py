"""Tests for tools/baker/mesh_units.py: a tile's reach from the cost search's contacts (tools/baker/mesh_flood.cpp).

python3 -I tools/mesh_units_test.py
"""

import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
sys.path.insert(0, str(ROOT / "tools" / "baker"))
import mesh_flood_test  # noqa: E402
import mesh_gen  # noqa: E402
import mesh_gen_test  # noqa: E402
import mesh_in  # noqa: E402
import mesh_sections  # noqa: E402
import mesh_units  # noqa: E402
import surface_gen  # noqa: E402
from grid import KEY  # noqa: E402
from mesh_in import GROUND, STEEP  # noqa: E402

RC = (54, 33)
X0 = mesh_in.XY_BIAS + 100  # the fixture's offset inside the tile, clear of its -X side
Y0 = mesh_in.XY_BIAS  # on its -Y side, so each quad's low edge is a gate the cost search walks between

# Quads of (x, y, z) corners in yd, each two triangles. In plan:
#   A (20) | S (steep, 20 down to 8) | B (8): A reaches B, B never A.
#   C (16) | U (steep, down to 4) | E (4) | V (steep, up to 16) | D (16): C and D reach E, never each other.
#   B and F (9) step to each other across a gap; F falls 9 yd to G (0), so G is reached from F only with falls.
#   M (20) | K (steep, 20 down to 12) joined to L (10) on its own vertices: M reaches L, L never M.
#   P (8) and Q (9) across a gap within mesh_sections.PORTAL_REACH, a two-way portal between their facing edges:
#   one component.
#   H (12) and J (11) across a gap, a one-way portal from H: H reaches J, J never H.
QUADS = {
    "A": ([(0, 0, 20), (12, 0, 20), (12, 12, 20), (0, 12, 20)], GROUND),
    "S": ([(12, 0, 20), (24, 0, 8), (24, 12, 8), (12, 12, 20)], STEEP),
    "B": ([(24, 0, 8), (36, 0, 8), (36, 12, 8), (24, 12, 8)], GROUND),
    "C": ([(40, 0, 16), (52, 0, 16), (52, 12, 16), (40, 12, 16)], GROUND),
    "U": ([(52, 0, 16), (56, 0, 4), (56, 12, 4), (52, 12, 16)], STEEP),
    "E": ([(56, 0, 4), (60, 0, 4), (60, 12, 4), (56, 12, 4)], GROUND),
    "V": ([(60, 0, 4), (64, 0, 16), (64, 12, 16), (60, 12, 4)], STEEP),
    "D": ([(64, 0, 16), (76, 0, 16), (76, 12, 16), (64, 12, 16)], GROUND),
    "F": ([(24, 20, 9), (36, 20, 9), (36, 32, 9), (24, 32, 9)], GROUND),
    "G": ([(24, 40, 0), (36, 40, 0), (36, 52, 0), (24, 52, 0)], GROUND),
    "M": ([(80, 0, 20), (92, 0, 20), (92, 12, 20), (80, 12, 20)], GROUND),
    "K": ([(92, 0, 20), (104, 0, 12), (104, 12, 12), (92, 12, 20)], STEEP),
    "L": ([(104, 0, 10), (116, 0, 10), (116, 12, 10), (104, 12, 10)], GROUND),
    "P": ([(150, 0, 8), (162, 0, 8), (162, 12, 8), (150, 12, 8)], GROUND),
    "Q": ([(162.4, 0, 9), (175, 0, 9), (175, 12, 9), (162.4, 12, 9)], GROUND),
    "H": ([(180, 0, 12), (192, 0, 12), (192, 12, 12), (180, 12, 12)], GROUND),
    "J": ([(192.4, 0, 11), (205, 0, 11), (205, 12, 11), (192.4, 12, 11)], GROUND),
}
# a quad's triangles: (q0, q1, q2) then (q0, q2, q3); the edges below are (quad, triangle, edge)
LOW_EDGE, RIGHT_EDGE, TOP_EDGE, LEFT_EDGE = (0, 0), (0, 1), (1, 1), (1, 2)


def fixture():
    verts, tris, cls, index = [], [], [], {}

    def vert(p):
        p = (X0 + round(p[0] * mesh_in.XY_STEPS), Y0 + round(p[1] * mesh_in.XY_STEPS), p[2] * mesh_in.Z_STEPS)
        if p not in index:
            index[p] = len(verts)
            verts.append(p)
        return index[p]

    first = {}
    for name, (q, kind) in QUADS.items():
        first[name] = len(tris)
        ids = [vert(p) for p in q]
        tris += [(ids[0], ids[1], ids[2]), (ids[0], ids[2], ids[3])]
        cls += [kind, kind]
    adj, _walls = mesh_in.adjacency(tris)
    joins = surface_gen.find_joins(verts, tris, adj)
    m = mesh_in.TileMesh(
        RC, mesh_in.tile_origin(RC), 0, verts, tris, cls, list(range(len(tris))), [], adj, joins, [], [], {}
    )

    def edge(name, which):
        return first[name] + which[0], which[1]

    m.portals = [
        mesh_in.Portal(edge("P", RIGHT_EDGE), edge("Q", LEFT_EDGE), True),
        mesh_in.Portal(edge("H", RIGHT_EDGE), edge("J", LEFT_EDGE), False),
    ]
    meshes = {RC: m}
    fall = mesh_gen_test.fall
    m.falls = [
        fall(meshes, mesh_in.STEP, RC, *edge("B", TOP_EDGE), RC, first["F"], 0.0),
        fall(meshes, mesh_in.STEP, RC, *edge("F", LOW_EDGE), RC, first["B"] + 1, 0.0),
        fall(meshes, mesh_in.FALL, RC, *edge("F", TOP_EDGE), RC, first["G"], 9.0),
    ]
    # pieces as mesh_prune makes them: steps and portals join two
    steps = [(f.start_tri, f.end_tri) for f in m.falls if f.kind == mesh_in.STEP]
    m.piece = mesh_in.pieces_of(tris, adj, joins, steps, m.portals)
    m.gates = mesh_in.build_gates(verts, tris, adj, cls, m.piece)
    mesh_in.match_gates(meshes)
    return meshes, first


class Units(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.meshes, cls.first = fixture()
        cls.work = tempfile.TemporaryDirectory()
        cls.enc = mesh_gen.encode_all(cls.meshes, 0, Path(cls.work.name) / "bake")[RC]

    @classmethod
    def tearDownClass(cls):
        cls.work.cleanup()

    def of(self, name):
        return self.enc.reach.comp[self.enc.lay.new[self.first[name]]]

    def closure(self, name, falls):
        """Components the stored arcs reach from `name`'s."""
        start = self.of(name)
        seen, todo = {start}, [start]
        while todo:
            v = todo.pop()
            for a, b, flag in self.enc.reach.arcs:
                if a == v and (falls or not flag) and b not in seen:
                    seen.add(b)
                    todo.append(b)
        return seen - {start}

    def test_components(self):
        reach, m = self.enc.reach, self.meshes[RC]
        self.assertEqual([c == 0 for c in reach.comp], [m.cls[t] == STEEP for t in self.enc.lay.old])
        self.assertEqual(self.of("B"), self.of("F"))  # a step each way
        self.assertEqual(self.of("P"), self.of("Q"))  # a two-way portal
        self.assertEqual(len({self.of(n) for n in "ABCDEGMLPHJ"}), 11)
        self.assertEqual(reach.ncomp, 11)

    def test_named_contacts(self):
        self.assertIn(self.of("B"), self.closure("A", False))
        self.assertNotIn(self.of("A"), self.closure("B", True))
        for a, b in (("C", "D"), ("D", "C")):
            self.assertIn(self.of("E"), self.closure(a, False))
            self.assertNotIn(self.of(b), self.closure(a, True))
        self.assertNotIn(self.of("G"), self.closure("F", False))
        self.assertIn((self.of("F"), self.of("G"), mesh_units.FALLS), self.enc.reach.arcs)
        self.assertIn(self.of("L"), self.closure("M", False))
        self.assertNotIn(self.of("M"), self.closure("L", True))
        self.assertIn((self.of("H"), self.of("J"), 0), self.enc.reach.arcs)  # a one-way portal is a step
        self.assertNotIn(self.of("H"), self.closure("J", True))

    def test_coding_1_stores_a_component_over_several_regions(self):
        # B and F are two regions of one component, so the coding names a component it has seen before
        regions = mesh_units.regions(self.meshes[RC], self.enc.lay)
        self.assertEqual(regions.ncomp, self.enc.reach.ncomp + 2)  # B and F, P and Q
        self.assertEqual(self.enc.raw[5], mesh_sections.PREDICTED)
        work = Path(self.work.name) / "decode"
        work.mkdir()
        dec = mesh_gen_test.decode(
            {(0, *RC): mesh_sections.compress(self.enc.raw)}, work, {(0, *RC): mesh_sections.compress(self.enc.far)}
        )
        tile = dec[RC[0] * KEY + RC[1]]
        self.assertEqual([row[8] for row in tile["t"]], self.enc.reach.comp)
        self.assertEqual(tile["a"], self.enc.reach.arcs)

    def test_the_search_crosses_portals_as_the_runtime(self):
        ((got, want),) = mesh_flood_test.run(self.meshes).values()
        self.assertEqual(mesh_flood_test.parse(got), mesh_flood_test.parse(want))
        gate = {name: self.gate(name) for name in "PQHJ"}
        # a portal joins its two edges' pieces, so the walking pass costs a crossing and the graph keeps it unflagged
        walks = {(a, b) for a, b, _ in self.enc.walks}
        self.assertTrue({(gate["P"], gate["Q"]), (gate["Q"], gate["P"]), (gate["H"], gate["J"])} <= walks)
        self.assertNotIn((gate["J"], gate["H"]), walks | {(a, b) for a, b, _ in self.enc.falls})
        nodes = {(a, b): flag for a, b, _cs, flag in self.enc.edges}
        self.assertEqual([nodes.get((gate["P"], gate["Q"])), nodes.get((gate["H"], gate["J"]))], [0, 0])

    def gate(self, name):
        """The gate on the low edge of `name`'s quad."""
        held = self.first[name] + LOW_EDGE[0], LOW_EDGE[1]
        return next(i for i, g in enumerate(self.meshes[RC].gates) if held in g.edges)


class Reach(unittest.TestCase):
    def test_strongly_connected_units_are_one_component_named_in_stored_order(self):
        units = [2, -1, 0, 1, 2, 3]
        u, n = (lambda i: ("u", i)), (lambda i: ("n", i))
        contacts = [
            (u(0), u(1), 0),
            (u(1), u(0), 0),
            (u(1), u(2), 0),
            (u(2), u(3), 1),  # falls join nothing
            (u(3), u(2), 0),
            (n(0), u(0), 0),
            (n(0), u(3), 1),
            (n(0), u(3), 0),  # walking wins over falls
            (u(2), n(1), 1),
            (u(0), u(1), 1),  # inside a component: no arc
        ]
        got = mesh_units.reach(units, contacts)
        self.assertEqual(got.comp, [1, 0, 2, 2, 1, 3])
        self.assertEqual(got.ncomp, 3)
        self.assertEqual(got.arcs, [(1, 3, 1), (1, 5, 1), (2, 1, 0), (3, 1, 0), (4, 2, 0), (4, 3, 0)])


if __name__ == "__main__":
    unittest.main()
