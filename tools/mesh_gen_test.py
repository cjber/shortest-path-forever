"""Tests for tools/baker/mesh_gen.py: tiles round-trip through the runtime decoder (Routing/MeshTile.lua, MeshGraph).

python3 -I tools/mesh_gen_test.py
"""

import math
import random
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
sys.path.insert(0, str(ROOT / "tools" / "baker"))
import mesh_gen  # noqa: E402
import mesh_in  # noqa: E402
import pack_mesh  # noqa: E402
import surface_gen  # noqa: E402

A, B = (54, 33), (55, 33)  # B is across A's -X side (mesh_in.neighbour(A, 0))
LO, HI = mesh_in.XY_BIAS, mesh_in.XY_BIAS + mesh_in.TILE_STEPS
CELL = 2000  # steps, the synthetic grid's square
OPEN = 16777215  # MeshTile.OPEN

# Prints what Routing/MeshTile.lua and MeshGraph.lua decode from every tile of a packed map, one record a line.
DUMP = r"""
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local T = env.load().MeshTile
local dir, map = arg[1], tonumber(arg[2])
env.unpack(dir)
local keys = {}
for key in pairs(ShortestPathForeverMesh[map].index) do
	keys[#keys + 1] = key
end
table.sort(keys)
local function out(...)
	print(table.concat({ ... }, " "))
end
for _, key in ipairs(keys) do
	local tile = T.Get(map, math.floor(key / 100), key % 100)
	T.Bind(tile)
	T.Graph(tile)
	out("tile", key, tile.nv, tile.nt, tile.npieces, tile.falls and 1 or 0)
	for v = 0, tile.nv - 1 do
		local x, y, z = T.vertex(tile, v)
		out("v", x - tile.gx, y - tile.gy, math.floor((z - tile.zb) * 2 + 0.5))
	end
	for t = 0, tile.nt - 1 do
		local a, b, c = T.corners(tile, t)
		local n0, n1, n2 = T.across(tile, t, 0), T.across(tile, t, 1), T.across(tile, t, 2)
		out("t", a, b, c, n0, n1, n2, string.byte(tile.c, t + 1), T.piece(tile, t))
	end
	for g, row in ipairs(tile.gate) do
		local edges = tile.gateEdges[g] or {}
		table.sort(edges)
		local peers, bound = table.concat(row.peers, " "), table.concat(edges, " ")
		out("g", row.side, row.floor, row.lo, row.hi, row.z0, row.z1, #row.peers / 3, peers, "|", bound)
	end
	for k, list in pairs(tile.join) do
		for _, other in ipairs(list) do
			out("j", k, other)
		end
	end
	for _, rec in ipairs(tile.fall) do
		local cs = math.floor(rec.cost / 1.05 + 0.5)
		local lx, ly = (31 - rec.row) * 8000 - 16, (31 - rec.col) * 8000 - 16 -- the landing tile's vertex (0, 0)
		local ledge = (rec.qx - tile.gx) .. " " .. (rec.qy - tile.gy)
		local into = (rec.row - tile.row) .. " " .. (rec.col - tile.col)
		out("f", rec.jump and 1 or 0, rec.class, rec.start, ledge, into, rec.finish, rec.lx - lx, rec.ly - ly,
			rec.height * 4, cs)
	end
	for n = 1, tile.nnodes do
		out("n", tile.node[n], tile.ref[n])
	end
	for n = 1, tile.nnodes do
		for i = tile.first[n], tile.first[n + 1] - 1 do
			out("e", n - 1, tile.to[i], math.floor(tile.cost[i] / 1.05 + 0.5), tile.flag[i])
		end
	end
end
"""


def height(x, y):
    """Flat on the tile lines, so the two tiles' gates meet; uneven inside."""
    if x in (LO, HI) or y in (LO, HI):
        return 20
    return 20 + ((x // CELL) * 3 + y // CELL) % 4


def grid(verts, tris, x0, x1, y0, y1, z=None):
    """Squares of CELL steps over [x0, x1] by [y0, y1], two counter-clockwise triangles each, on fresh vertices."""
    ids = {}
    for x in range(x0, x1 + 1, CELL):
        for y in range(y0, y1 + 1, CELL):
            ids[x, y] = len(verts)
            verts.append((x, y, height(x, y) if z is None else z))
    for x in range(x0, x1, CELL):
        for y in range(y0, y1, CELL):
            a, b, c, d = ids[x, y], ids[x + CELL, y], ids[x + CELL, y + CELL], ids[x, y + CELL]
            tris += [(a, b, c), (a, c, d)]


def tile(rc, split, cls_of):
    """A synthetic TileMesh: the ground grid (split at x = LO + 2 CELL into two halves on their own vertices, so the
    seam between them is a join, when `split`), and over A a one-square bridge, a stacked surface of its own piece."""
    verts, tris = [], []
    if split:
        grid(verts, tris, LO, LO + 2 * CELL, LO, HI)
        grid(verts, tris, LO + 2 * CELL, HI, LO, HI)
        grid(verts, tris, LO + CELL, LO + 2 * CELL, LO + CELL, LO + 2 * CELL, z=60)
    else:
        grid(verts, tris, LO, HI, LO, HI)
    cls = [cls_of(t) for t in range(len(tris))]
    adj, _walls = mesh_in.adjacency(tris)
    joins = surface_gen.find_joins(verts, tris, adj)
    piece = mesh_in.pieces_of(tris, adj, joins)
    layer, above = mesh_in.stacking(verts, tris)
    gates = mesh_in.build_gates(verts, tris, adj, cls, piece)
    origin = mesh_in.tile_origin(rc)
    return mesh_in.TileMesh(
        rc, origin, 0, verts, tris, cls, list(range(len(tris))), piece, layer, above, adj, joins, gates, [], {}
    )


def fall(meshes, kind, start_tri, end_tile, end_tri, fallen):
    """A fall from A's start_tri to end_tri of end_tile, each end at its triangle's first corner (a lattice point of
    it); a landing tile outside `meshes` gets (0, 0)."""
    a, land = meshes[A], meshes.get(end_tile)
    ledge = a.verts[a.tris[start_tri][0]][:2]
    landing = land.verts[land.tris[end_tri][0]][:2] if land else (0, 0)
    cost = 3.0 + fallen / 4
    cls = mesh_in.fall_class(fallen)
    return mesh_in.Fall(kind, (0, 0, 0), (0, 0, 0), start_tri, end_tile, end_tri, fallen, cost, cls, ledge, landing)


def pair():
    """Tiles A and B with A's falls: one of every class and a jump off the bridge, one across to B, one onto ground a
    short walk reaches (pruned: the walk is cheaper), and one landing in a tile the encoder lacks (not written)."""
    steep = {0, 1}  # A's first square is steep, so A's -X side holds two gates
    a = tile(A, True, lambda t: mesh_in.STEEP if t in steep else mesh_in.WATER if t == 9 else mesh_in.GROUND)
    b = tile(B, False, lambda t: mesh_in.GROUND)
    bridge = len(a.tris) - 2
    meshes = {A: a, B: b}
    a.falls = [
        fall(meshes, mesh_in.FALL, bridge, A, 5, 6.0),
        fall(meshes, mesh_in.FALL, bridge, A, 6, 30.0),
        fall(meshes, mesh_in.FALL, bridge + 1, A, 7, 80.0),
        fall(meshes, mesh_in.JUMP, bridge + 1, A, 12, 2.0),
        fall(meshes, mesh_in.FALL, bridge, B, 3, 10.0),
        fall(meshes, mesh_in.FALL, 2, A, 3, 40.0),
        fall(meshes, mesh_in.FALL, bridge, (57, 33), 0, 10.0),
    ]
    mesh_in.match_gates(meshes)
    return meshes


def decode(blobs, work):
    """Run DUMP over the packed blobs: {key: {"head", "v", "t", "g", "j", "f", "n", "e"}}."""
    lua = work / "lua"
    pack_mesh.write(lua, blobs)
    script = work / "dump.lua"
    script.write_text(DUMP)
    text = subprocess.run(
        ["luajit", str(script), str(lua), "0"], cwd=ROOT, check=True, capture_output=True, text=True
    ).stdout
    tiles, cur = {}, None
    for line in text.splitlines():
        kind, *rest = line.split(" ")
        if kind == "tile":
            cur = {"head": [int(v) for v in rest[1:]], **{k: [] for k in "vtgjfne"}}
            tiles[int(rest[0])] = cur
        elif kind == "g":
            bar = rest.index("|")
            cur["g"].append(
                (
                    [int(v) for v in rest[:7]],
                    [int(v) for v in rest[7:bar] if v],
                    sorted(int(v) for v in rest[bar + 1 :] if v),
                )
            )
        else:
            cur[kind].append(tuple(int(float(v)) for v in rest))
    return tiles


def stored_adjacency(mesh, lay):
    """The producer's adjacency in stored numbering, an open edge or a folded ground wall as OPEN (the decoder links
    neither)."""
    return [
        tuple(lay.new[u] if u >= 0 else OPEN for u in (mesh.adj[t][(j + lay.rot[t]) % 3] for j in range(3)))
        for t in lay.old
    ]


class RoundTrip(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.meshes = pair()
        cls.work = tempfile.TemporaryDirectory()
        work = Path(cls.work.name)
        cls.encoded = mesh_gen.encode_all(cls.meshes, 0, work / "bake")
        blobs = {(0, *rc): mesh_gen.compress(e.raw) for rc, e in cls.encoded.items()}
        cls.decoded = decode(blobs, work)

    @classmethod
    def tearDownClass(cls):
        cls.work.cleanup()

    def each(self):
        for rc, mesh in self.meshes.items():
            yield mesh, self.encoded[rc], self.decoded[rc[0] * 100 + rc[1]]

    def test_header_and_geometry(self):
        for mesh, enc, dec in self.each():
            lay = enc.lay
            self.assertEqual(
                dec["head"], [len(lay.verts), len(lay.tris), len(set(mesh.piece)), 1 if enc.records else 0]
            )
            self.assertEqual(dec["v"], [tuple(v) for v in lay.verts])
            self.assertEqual([row[3:6] for row in dec["t"]], stored_adjacency(mesh, lay))
            for k, row in enumerate(dec["t"]):
                t = lay.old[k]
                self.assertEqual(row[:3], lay.tris[k])
                self.assertEqual(row[6], mesh.cls[t] | min(mesh.layer[t], 15) << 2 | (mesh.above[t] is not None) << 6)
                self.assertEqual(row[7], lay.piece[k])

    def test_stacked(self):
        mesh = self.meshes[A]
        self.assertTrue(any(n > 0 for n in mesh.layer) and any(a is not None for a in mesh.above))

    def test_gates_bind_to_their_edges(self):
        for mesh, enc, dec in self.each():
            self.assertEqual(len(dec["g"]), len(mesh.gates))
            for g, (row, peers, edges) in zip(mesh.gates, dec["g"], strict=True):
                self.assertEqual(row, [g.side, g.floor, g.lo, g.hi, g.z0, g.z1, len(g.peers)])
                self.assertEqual(peers, [n for p in g.peers for n in p])
                self.assertEqual(edges, sorted(3 * t + e for t, e in (enc.lay.edge(*k) for k in g.edges)))
        self.assertEqual(sum(1 for g in self.meshes[A].gates if g.side == 0), 2)
        self.assertTrue(all(g.peers for g in self.meshes[A].gates if g.side == 0))

    def test_joins(self):
        mesh, enc, dec = next(self.each())
        self.assertTrue(mesh.joins)
        want = set()
        for j in mesh.joins:
            ka, kb = (3 * t + e for t, e in (enc.lay.edge(*j.a), enc.lay.edge(*j.b)))
            want |= {(ka, kb), (kb, ka)}
        self.assertEqual(set(dec["j"]), want)

    def test_a_join_off_one_line_is_refused(self):
        mesh = tile(A, True, lambda t: mesh_in.GROUND)
        lay = mesh_gen.layout(mesh)
        mesh_gen.join_keys(mesh, lay)
        # two edges of one triangle meet at a corner and lie on two lines
        mesh.joins.append(mesh_in.Join((0, 0), (0, 1), ()))
        with self.assertRaisesRegex(ValueError, "off one line"):
            mesh_gen.join_keys(mesh, lay)

    def test_falls(self):
        mesh, enc, dec = next(self.each())
        lay_b = self.encoded[B].lay
        want = []
        for f in mesh.falls[:6]:
            into = (f.end_tile[0] - A[0], f.end_tile[1] - A[1])
            end = (enc.lay if f.end_tile == A else lay_b).new[f.end_tri]
            jump = 1 if f.kind == mesh_in.JUMP else 0
            h, cs = round(f.height * 4), mesh_gen.centi(f.cost)
            want.append((jump, f.cls, enc.lay.new[f.start_tri], *f.ledge, *into, end, *f.landing, h, cs))
        self.assertEqual(dec["f"], want)
        self.assertIn((1, 0), {r[5:7] for r in want})
        self.assertEqual({r[1] for r in want}, {mesh_in.SAFE, mesh_in.DAMAGING, mesh_in.LETHAL})

    def test_graph(self):
        for _mesh, enc, dec in self.each():
            self.assertEqual(dec["n"], enc.nodes)
            self.assertEqual(dec["e"], sorted(enc.edges))
        # in A: every in-tile fall has its edge, with the fall's cost, class and jump bit; no walk leaves a ledge
        enc = self.encoded[A]
        index = {n: i for i, n in enumerate(enc.nodes)}
        out = {(a, b): (cs, flag) for a, b, cs, flag in enc.edges}
        stored = [out.get((index[mesh_gen.LEDGE, i], index[mesh_gen.LANDING, i])) for i in (0, 1, 2, 3, 5)]
        falls = [enc.records[i].fall for i in (0, 1, 2, 3, 5)]
        jump = [mesh_gen.FLAG_JUMP if f.kind == mesh_in.JUMP else 0 for f in falls]
        self.assertEqual(stored, [(mesh_gen.centi(f.cost), f.cls | j) for f, j in zip(falls, jump, strict=True)])
        ledges = {index[n] for n in enc.nodes if n[0] == mesh_gen.LEDGE}
        self.assertEqual({a for a, *_ in enc.walks} & ledges, set())

    def test_walk_costs_are_straight_on_open_ground(self):
        # B is one convex flat-bordered piece: gate midpoint to gate midpoint is a straight line
        mesh, enc = self.meshes[B], self.encoded[B]
        mids = []
        for g in mesh.gates:
            m = (g.lo + g.hi) / 2
            line = LO if g.side % 2 == 0 else HI
            mids.append((line, m) if g.side < 2 else (m, line))
        costs = {(a, b): cs for a, b, cs in enc.walks}
        for a in range(len(mids)):
            for b in range(len(mids)):
                if a != b:
                    self.assertEqual(costs[a, b], mesh_gen.centi(math.dist(mids[a], mids[b]) / mesh_in.XY_STEPS))


class Reader:
    def __init__(self, buf, pos=0):
        self.buf, self.pos = buf, pos

    def varint(self):
        n, self.pos = mesh_gen.read_varint(self.buf, self.pos)
        return n

    def zigzag(self):
        n = self.varint()
        return (n >> 1) ^ -(n & 1)


def predicted_s1(raw):
    """A reference decoder of coding 1 (mesh_gen.encode_s1), kept apart from the encoder: the blob's (vertices,
    triangles, attribute bytes, pieces)."""
    head = Reader(raw, 11)
    s0 = [head.varint() for _ in range(4)][0] + head.pos
    r = Reader(raw, head.pos)
    nv, nt = r.varint(), r.varint()
    r.pos = s0
    tris, entry, basis, stack = [], [], [None] * nv, []
    placed, left, right = set(), {}, {}
    high = -1
    while len(tris) < nt:
        if stack:
            p, e = stack.pop()
            a, b, d = tris[p][e], tris[p][(e + 1) % 3], tris[p][(e + 2) % 3]
            if (b, a) in placed:
                continue
            k = r.varint()
            if k == 0:
                continue
            x, y = left.get(a), right.get(b)
            if k == 1:
                high = c = high + 1
                basis[c] = (a, b, d)
            elif k == 2:
                assert x is not None and (a, x) not in placed
                c = x
            elif k == 3:
                assert y is not None and (y, b) not in placed
                c = y
            else:
                c = high - k + 4
            ring = (b, a, c)
            low = ring.index(min(ring))
            tri, via = ring[low:] + ring[:low], (p, e)
        else:
            tri = []
            for _ in range(3):
                k = r.varint()
                tri.append(high + 1 if k == 0 else high - k + 1)
                high = max(high, tri[-1])
            tri, via = tuple(tri), None
        edges = [(tri[i], tri[(i + 1) % 3]) for i in range(3)]
        placed.update(edges)
        for u, v in edges:
            if (v, u) not in placed:
                left[v], right[u] = u, v
        tris.append(tri)
        entry.append(via)
        stack.extend((len(tris) - 1, e) for e in (2, 1, 0))
    res = [[0, 0, 0] for _ in range(nv)]
    for i in (0, 1):
        for v in range(nv):
            res[v][i] = r.zigzag() << 2
    for v in range(nv):
        res[v][0] |= raw[r.pos] & 3
        res[v][1] |= raw[r.pos] >> 2
        r.pos += 1
    for v in range(nv):
        res[v][2] = r.zigzag()
    verts, prev = [], (0, 0, 0)
    for v in range(nv):
        guess = prev
        if basis[v]:
            a, b, d = (verts[i] for i in basis[v])
            guess = tuple(a[i] + b[i] - d[i] for i in range(3))
        prev = tuple(guess[i] + res[v][i] for i in range(3))
        verts.append(prev)
    attrs = raw[r.pos : r.pos + nt]
    r.pos += nt
    pieces = []
    for t in range(nt):
        k = r.varint()
        pieces.append(pieces[entry[t][0]] if k == 0 else k - 1)
    return verts, tris, attrs, pieces


def fan(rc):
    """A tile whose walk meets every coding 1 case: a fan closing on old corners, an interior hole and a directed edge
    two triangles hold."""
    n = 7
    ring = [
        (
            LO + 9000 + int(3000 * math.cos(2 * math.pi * i / n)),
            LO + 9000 + int(3000 * math.sin(2 * math.pi * i / n)),
            50 + 7 * i,
        )
        for i in range(n)
    ]
    verts = [(LO + 9000, LO + 9000, 40), *ring]
    tris = [(0, 1 + i, 1 + (i + 1) % n) for i in range(n) if i != 3]
    outer = [(LO + 13000 + 600 * i, LO + 13000 + 900 * (i % 3), 30 * i) for i in range(6)]
    verts += outer
    base = len(ring) + 1
    tris += [(base, base + 1, base + 2), (base + 1, base + 3, base + 2), (base + 2, base + 3, base + 4)]
    tris += [(base + 1, base + 5, base + 3), (base + 1, base + 3, base + 4)]  # (base + 1, base + 3) held twice
    nt = len(tris)
    piece = [0] * (n - 1) + [1] * (nt - n + 1)
    adj = mesh_in.adjacency(tris)[0]
    return mesh_in.TileMesh(
        rc,
        (0, 0),
        0,
        verts,
        tris,
        [i % 4 for i in range(nt)],
        [0] * nt,
        piece,
        [0] * nt,
        [None] * nt,
        adj,
        [],
        [],
        [],
        {},
    )


class Predicted(unittest.TestCase):
    def test_decodes_to_the_stored_tile(self):
        for m in [*pair().values(), fan(A)]:
            lay = mesh_gen.layout(m)
            raw = mesh_gen.blob(m, lay, [], [], mesh_gen.PREDICTED)
            self.assertEqual(raw[5], mesh_gen.PREDICTED)
            verts, tris, attrs, pieces = predicted_s1(raw)
            self.assertEqual(tris, lay.tris)
            self.assertEqual(verts, [tuple(v) for v in lay.verts])
            self.assertEqual(attrs, mesh_gen.attributes(m, lay))
            self.assertEqual(pieces, lay.piece)


class LuaCoding1(unittest.TestCase):
    def test_runtime_decodes_coding_1_as_coding_0(self):
        tiles = {**pair(), (50, 30): fan((50, 30))}
        with tempfile.TemporaryDirectory() as work:
            dumps = []
            for coding in (mesh_gen.PLAIN, mesh_gen.PREDICTED):
                blobs = {}
                for rc, m in tiles.items():
                    raw = mesh_gen.blob(m, mesh_gen.layout(m), [], [], coding)
                    self.assertEqual(raw[5], coding)
                    blobs[(0, *rc)] = mesh_gen.compress(raw)
                (Path(work) / str(coding)).mkdir()
                dumps.append(decode(blobs, Path(work) / str(coding)))
        self.assertEqual(dumps[1], dumps[0])
        for rc, m in tiles.items():
            lay = mesh_gen.layout(m)
            dec = dumps[1][rc[0] * 100 + rc[1]]
            self.assertEqual(dec["v"], [tuple(v) for v in lay.verts])
            self.assertEqual([row[:3] for row in dec["t"]], lay.tris)
            self.assertEqual([row[7] for row in dec["t"]], lay.piece)
            self.assertEqual([row[3:6] for row in dec["t"]], stored_adjacency(m, lay))
        self.assertIn(mesh_in.WALL, [u for row in tiles[50, 30].adj for u in row])


class Prune(unittest.TestCase):
    def test_keeps_every_distance(self):
        rng = random.Random(3)
        for _ in range(20):
            n = rng.randint(2, 12)
            edges = [(a, b, rng.randint(1, 30), 0) for a in range(n) for b in range(n) if a != b and rng.random() < 0.5]
            kept = mesh_gen.prune(n, edges)
            self.assertLessEqual(len(kept), len(edges))
            self.assertEqual(distances(n, kept), distances(n, edges))


def distances(n, edges):
    d = [[0 if a == b else math.inf for b in range(n)] for a in range(n)]
    for a, b, cs, _ in edges:
        d[a][b] = min(d[a][b], cs)
    for k in range(n):
        for i in range(n):
            for j in range(n):
                d[i][j] = min(d[i][j], d[i][k] + d[k][j])
    return d


if __name__ == "__main__":
    unittest.main()
