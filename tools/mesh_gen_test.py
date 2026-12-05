"""Tests for tools/baker/mesh_gen.py: tiles round-trip through the runtime decoder (Routing/MeshTile.lua, MeshGraph).

python3 -I tools/mesh_gen_test.py
"""

import collections
import math
import random
import subprocess
import sys
import tempfile
import unittest
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
sys.path.insert(0, str(ROOT / "tools" / "baker"))
import mesh_blocks  # noqa: E402
import mesh_finish  # noqa: E402
import mesh_gen  # noqa: E402
import mesh_in  # noqa: E402
import mesh_landing  # noqa: E402
import mesh_layout  # noqa: E402
import mesh_sections  # noqa: E402
import mesh_units  # noqa: E402
import surface_gen  # noqa: E402
from grid import KEY  # noqa: E402

A, B = (54, 33), (55, 33)  # B is across A's -X side (mesh_in.neighbour(A, 0))
LO, HI = mesh_in.XY_BIAS, mesh_in.XY_BIAS + mesh_in.TILE_STEPS
CELL = mesh_in.TILE_STEPS // 4  # steps, the synthetic grid's square: four to a tile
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
-- node n's edges by target, then flag: the stored order within a node is the coding's (mesh_sections.edge_order)
local function byTo(tile, n, swim)
	local to, cost, flag, list = {}, {}, {}, {}
	for i = 1, T.Edges(tile, n - 1, to, cost, flag, swim) do
		list[i] = { to = to[i], cost = cost[i], flag = flag[i] }
	end
	table.sort(list, function(a, b)
		return a.to < b.to or a.to == b.to and a.flag < b.flag
	end)
	return list
end
local function out(...)
	print(table.concat({ ... }, " "))
end
for _, key in ipairs(keys) do
	local tile = T.Get(map, math.floor(key / T.ROW), key % T.ROW)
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
		out("t", a, b, c, n0, n1, n2, string.byte(tile.c, t + 1), T.piece(tile, t), T.comp(tile, t))
	end
	for g, row in ipairs(tile.gate) do
		local edges = tile.gateEdges[g] or {}
		table.sort(edges)
		local peers, bound = table.concat(row.peers, " "), table.concat(edges, " ")
		out("g", row.side, row.floor, row.lo, row.hi, row.z0, row.z1, #row.peers / 3, peers, "|", bound)
	end
	for i = 0, tile.njoins * 2 - 1 do
		out("j", T.word(tile.joinKey, tile.jw, i), T.JoinTo(tile, i))
	end
	for f = 1, tile.nfalls do
		local rec = T.Record(tile, f)
		-- the landing tile's vertex (0, 0)
		local lx = (T.ORIGIN - rec.row) * T.TILE_STEPS - T.XY_BIAS
		local ly = (T.ORIGIN - rec.col) * T.TILE_STEPS - T.XY_BIAS
		local ledge = (rec.qx - tile.gx) .. " " .. (rec.qy - tile.gy)
		local into = (rec.row - tile.row) .. " " .. (rec.col - tile.col)
		out("f", rec.step and 1 or 0, rec.start, rec.edge, ledge, into, rec.finish, rec.lx - lx, rec.ly - ly,
			string.format("%.17g %.17g", rec.height, rec.cost))
	end
	for _, inc in ipairs(tile.incoming) do
		out("i", inc.row - tile.row, inc.col - tile.col, inc.f - 1, inc.finish, inc.lx - tile.gx, inc.ly - tile.gy)
	end
	for n = 1, tile.nnodes do
		out("n", tile.node[n], tile.ref[n])
	end
	for n = 1, tile.nnodes do
		for _, e in ipairs(byTo(tile, n)) do
			out("e", n - 1, e.to, math.floor(e.cost / 1.05 + 0.5), e.flag)
		end
		-- the swim edges, where the tile stores them
		for _, e in ipairs(tile.swimEdges and byTo(tile, n, true) or {}) do
			out("s", n - 1, e.to, math.floor(e.cost / 1.05 + 0.5), e.flag)
		end
	end
	for k = 1, tile.narcs do
		out("a", tile.arcFrom[k], tile.arcTo[k], tile.arcFalls[k] and 1 or 0)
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
        grid(verts, tris, LO + CELL, LO + 2 * CELL, LO + CELL, LO + 2 * CELL, z=40)
    else:
        grid(verts, tris, LO, HI, LO, HI)
        # a sliver over the -Y side's ground: its edge on the line faces out, its rim one step in faces in and is no
        # gate's edge, or its row would share the outer edge's key and bind no edge (mesh_in.faces_out)
        verts += [(LO + 104, LO, 40), (LO + 100, LO + 1, 40), (LO + 100, LO, 40)]
        tris.append((len(verts) - 1, len(verts) - 3, len(verts) - 2))
    cls = [cls_of(t) for t in range(len(tris))]
    adj, _walls = mesh_in.adjacency(tris)
    joins = surface_gen.find_joins(verts, tris, adj)
    piece = mesh_in.pieces_of(tris, adj, joins)
    gates = mesh_in.build_gates(verts, tris, adj, cls, piece)
    origin = mesh_in.tile_origin(rc)
    return mesh_in.TileMesh(rc, origin, 0, verts, tris, cls, list(range(len(tris))), piece, adj, joins, gates, [], {})


def fall(meshes, kind, start_tile, start_tri, edge, end_tile, end_tri, fallen, contact=False):
    """A fall off edge `edge` of start_tri of start_tile to end_tri of end_tile: the ledge at the edge's ledge point,
    the landing at the triangle's first corner (a lattice point of it), or with `contact` where the falls stage's
    contact rule puts it (mesh_landing), which S3 then leaves to the runtime."""
    src, land = meshes[start_tile], meshes[end_tile]
    corners = [src.verts[v] for v in src.tris[start_tri]]
    ledge = mesh_in.ledge_point(corners, edge)
    landing = land.verts[land.tris[end_tri][0]][:2]
    if contact:
        tri = [land.verts[v][:2] for v in land.tris[end_tri]]
        nx, ny, _ = mesh_landing.contact(corners[edge][:2], corners[(edge + 1) % 3][:2], tri, mesh_landing.Fragile())
        landing = mesh_landing.nearest_two(tri, nx, ny)[0]
    cost = 3.0 + fallen / 4
    cls = mesh_in.fall_class(fallen)
    return mesh_in.Fall(
        kind, (0, 0, 0), (0, 0, 0), start_tri, edge, end_tile, end_tri, fallen, cost, cls, ledge, landing
    )


def pair():
    """Tiles A and B. A's records: falls off three successive outline edges of the bridge within A, one link row, the
    last two onto one triangle, and a fall and a step off its fourth edge into B; B's: a step from its ground up onto
    A's bridge, the bridge's only way in, so A's graph leaves the bridge only by a falls edge."""
    steep = {0, 1}  # A's first square is steep, so A's -X side holds two gates
    a = tile(A, True, lambda t: mesh_in.STEEP if t in steep else mesh_in.WATER if t == 9 else mesh_in.GROUND)
    b = tile(B, False, lambda t: mesh_in.GROUND)
    bridge = len(a.tris) - 2
    meshes = {A: a, B: b}
    # the bridge's outline: its first triangle's edges 0 and 1, then its second's 1 and 2
    a.falls = [
        fall(meshes, mesh_in.STEP, A, bridge + 1, 2, B, 4, 0.0),
        fall(meshes, mesh_in.FALL, A, bridge + 1, 1, A, 12, 9.0, contact=True),
        fall(meshes, mesh_in.FALL, A, bridge, 0, A, 5, 9.0),
        fall(meshes, mesh_in.FALL, A, bridge + 1, 2, B, 3, 10.0),
        fall(meshes, mesh_in.FALL, A, bridge, 1, A, 12, 9.0),
    ]
    b.falls = [fall(meshes, mesh_in.STEP, B, 0, 0, A, bridge, 0.0)]
    mesh_in.match_gates(meshes)
    return meshes


# Prints each tile's crossing graph, as Routing/MeshWalk.lua reads it, from the full tile (arg[3] "full") or its
# far copy ("far"): gate rows, incoming list, nodes, edges and each ledge node's record.
CROSSING = r"""
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local T = env.load().MeshTile
local dir, map, copy = arg[1], tonumber(arg[2]), arg[3]
env.unpack(dir)
local keys = {}
for key in pairs(ShortestPathForeverMesh[map].index) do
	keys[#keys + 1] = key
end
table.sort(keys)
-- node n's edges by target, then flag: the stored order within a node is the coding's (mesh_sections.edge_order)
local function byTo(tile, n, swim)
	local to, cost, flag, list = {}, {}, {}, {}
	for i = 1, T.Edges(tile, n - 1, to, cost, flag, swim) do
		list[i] = { to = to[i], cost = cost[i], flag = flag[i] }
	end
	table.sort(list, function(a, b)
		return a.to < b.to or a.to == b.to and a.flag < b.flag
	end)
	return list
end
local function out(...)
	print(table.concat({ ... }, " "))
end
for _, key in ipairs(keys) do
	local row, col = math.floor(key / T.ROW), key % T.ROW
	local tile = copy == "far" and T.GetFar(map, row, col) or T.Geometry(T.Get(map, row, col))
	T.Graph(T.Gates(tile))
	out("tile", key, tile.far and 1 or 0)
	for _, g in ipairs(tile.gate) do
		out("g", g.side, g.floor, g.lo, g.hi, g.z0, g.z1, table.concat(g.peers, " "))
	end
	for _, inc in ipairs(tile.incoming) do
		out("i", inc.row, inc.col, inc.f, inc.finish, inc.lx, inc.ly)
	end
	for n = 1, tile.nnodes do
		out("n", tile.node[n], tile.ref[n])
		for _, e in ipairs(byTo(tile, n)) do
			out("e", e.to, string.format("%.17g", e.cost), e.flag)
		end
		for _, e in ipairs(tile.swimEdges and byTo(tile, n, true) or {}) do
			out("s", e.to, string.format("%.17g", e.cost), e.flag)
		end
		if tile.node[n] == 1 then
			local r = T.Record(tile, tile.ref[n] + 1)
			local far = string.format("%.17g %.17g", r.height, r.cost)
			out("f", r.step and 1 or 0, r.row, r.col, tostring(r.here), r.qx, r.qy, far)
		end
	end
end
"""


def crossing(lua, copy):
    script = lua.parent / "crossing.lua"
    script.write_text(CROSSING)
    return subprocess.run(
        ["luajit", str(script), str(lua), "0", copy], cwd=ROOT, check=True, capture_output=True, text=True
    ).stdout


def decode(blobs, work, fars):
    """Run DUMP over the packed blobs and far copies: {key: {"head", "v", "t", "g", "j", "f", "i", "n", "e", "s",
    "a"}}."""
    lua = work / "lua"
    groups = mesh_finish.far_groups({k: zlib.decompress(v) for k, v in fars.items()})
    mesh_blocks.write(lua, blobs, {k: mesh_sections.compress(v) for k, v in groups.items()})
    script = work / "dump.lua"
    script.write_text(DUMP)
    text = subprocess.run(
        ["luajit", str(script), str(lua), "0"], cwd=ROOT, check=True, capture_output=True, text=True
    ).stdout
    tiles, cur = {}, None
    for line in text.splitlines():
        kind, *rest = line.split(" ")
        if kind == "tile":
            cur = {"head": [int(v) for v in rest[1:]], **{k: [] for k in "vtgjfinesa"}}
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
        elif kind == "f":
            cur["f"].append((*(int(v) for v in rest[:-2]), *(float(v) for v in rest[-2:])))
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
        blobs = {(0, *rc): mesh_sections.compress(e.raw) for rc, e in cls.encoded.items()}
        fars = {(0, *rc): mesh_sections.compress(e.far) for rc, e in cls.encoded.items()}
        cls.decoded = decode(blobs, work, fars)

    @classmethod
    def tearDownClass(cls):
        cls.work.cleanup()

    def each(self):
        for rc, mesh in self.meshes.items():
            yield mesh, self.encoded[rc], self.decoded[rc[0] * KEY + rc[1]]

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
                self.assertEqual(row[6], mesh.cls[t])
                self.assertEqual(row[7], lay.piece[k])
                self.assertEqual(row[8], enc.reach.comp[k])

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

    def test_a_join_off_the_seams_is_refused(self):
        mesh = tile(A, True, lambda t: mesh_in.GROUND)
        lay = mesh_layout.layout(mesh)
        mesh_sections.check_joins(mesh, lay)
        # two edges of one triangle meet at a corner and lie on two lines, which the seam rule never joins
        mesh.joins.append(mesh_in.Join((0, 0), (0, 1), ()))
        with self.assertRaisesRegex(ValueError, "differ from the seams"):
            mesh_sections.check_joins(mesh, lay)

    def test_falls(self):
        # in blob order: the stored edge, ledge, landing tile, triangle and point as written; a record in the tile has
        # its height and cost derived from its two ends on their triangles' planes, one into another tile reads both
        for mesh, enc, dec in self.each():
            want = []
            for r in enc.records:
                f = r.fall
                end = self.encoded[f.end_tile].lay.new[f.end_tri]
                t, e = enc.lay.edge(f.start_tri, f.edge)
                if r.here:
                    h = plane_z(mesh, f.start_tri, f.ledge) - plane_z(mesh, f.end_tri, f.landing)
                    run = math.dist(f.ledge, f.landing)
                    cost = run if f.kind == mesh_in.STEP else run + RUN_FALL * math.sqrt(2 * h / GRAVITY)
                else:
                    h, cost = (
                        round(f.height * 4) / 4,
                        mesh_layout.centi(f.cost) * mesh_layout.RUN / 100 * mesh_in.XY_STEPS,
                    )
                want.append((int(f.kind == mesh_in.STEP), t, e, *f.ledge, *r.delta, end, *f.landing, h, cost))
            self.assertEqual([row[:-2] for row in dec["f"]], [row[:-2] for row in want])
            for got, row in zip(dec["f"], want, strict=True):
                self.assertAlmostEqual(got[-2], row[-2], places=9)
                self.assertAlmostEqual(got[-1], row[-1], places=6)
        # A: two link rows' worth of in-tile falls plus a step and a fall into B, each a row of its own
        self.assertEqual(
            sorted((r[0], r[5:7] != (0, 0)) for r in self.decoded[A[0] * KEY + A[1]]["f"]),
            [(0, False), (0, False), (0, False), (0, True), (1, True)],
        )
        self.assertEqual(len(mesh_sections.link_rows(self.meshes[A], self.encoded[A].lay, self.encoded[A].records)), 3)
        # the landing placed by the contact rule is left to the runtime, the one at a first corner is stored
        enc = self.encoded[A]
        derived = {
            (r.fall.start_tri, r.fall.edge, r.fall.end_tri): mesh_sections.landing_derived(enc.lay, r)
            for r in enc.records
            if r.here
        }
        bridge = len(self.meshes[A].tris) - 2
        self.assertTrue(derived[bridge + 1, 1, 12])
        self.assertFalse(derived[bridge, 0, 5])

    def test_a_fall_that_is_not_safe_is_refused(self):
        meshes = pair()
        meshes[A].falls.append(fall(meshes, mesh_in.FALL, A, 2, 0, A, 3, 30.0))
        with self.assertRaisesRegex(ValueError, "not safe"):
            mesh_layout.fall_records(meshes[A], lambda tile, t: t)

    def test_incoming(self):
        # each tile's incoming list is the other's records that land in it, decoded as written
        for mesh, enc, dec in self.each():
            other = B if mesh.rc == A else A
            want = [
                mesh_layout.Incoming((other[0] - mesh.rc[0], other[1] - mesh.rc[1]), i, r.end, r.fall.landing)
                for i, r in enumerate(self.encoded[other].records)
                if r.fall.end_tile == mesh.rc
            ]
            self.assertEqual(enc.incoming, want)
            self.assertEqual(dec["i"], [(*c.delta, c.record, c.end, *c.landing) for c in want])
        self.assertEqual(len(self.encoded[B].incoming), 2)

    def test_graph(self):
        for _mesh, enc, dec in self.each():
            self.assertEqual(dec["n"], enc.nodes)
            self.assertEqual(dec["e"], sorted(enc.edges))
            index = {n: i for i, n in enumerate(enc.nodes)}
            ledges = {index[n] for n in enc.nodes if n[0] == mesh_layout.LEDGE}
            landings = {index[n] for n in enc.nodes if n[0] == mesh_layout.INCOMING}
            self.assertEqual(ledges, {index[mesh_layout.LEDGE, i] for i, r in enumerate(enc.records) if not r.here})
            # a walk is never left at a ledge or entered at a landing
            self.assertFalse({a for a, *_ in enc.edges} & ledges)
            self.assertFalse({b for _, b, *_ in enc.edges} & landings)
            # the walking edges keep every walking distance, and with the falls edges every distance with falls
            n = len(enc.nodes)
            walking = [e for e in enc.edges if e[3] == 0]
            self.assertEqual(distances(n, walking), distances(n, [(*w, 0) for w in enc.walks]))
            self.assertEqual(distances(n, enc.edges), distances(n, [(*w, 0) for w in enc.walks + enc.falls]))
            # the swim edges, stored where a swum cost differs, keep every swum distance the same way
            self.assertEqual(dec["s"], sorted(enc.swim))
            if enc.swim:
                swum = [e for e in enc.swim if e[3] == 0]
                self.assertEqual(distances(n, swum), distances(n, [(*w, 0) for w in enc.swim_walks]))
                every = enc.swim_walks + enc.swim_falls
                self.assertEqual(distances(n, enc.swim), distances(n, [(*w, 0) for w in every]))
        # A's water is swum dearer than it is run; B is dry, so its edges are a swimmer's too
        self.assertTrue(self.encoded[A].swim)
        self.assertEqual((self.encoded[B].swim, self.encoded[B].swim_walks), ([], []))
        # in A the step onto the bridge lands where no walk leads off it: falls edges alone join it to the gates
        enc = self.encoded[A]
        index = {n: i for i, n in enumerate(enc.nodes)}
        landing, n = index[mesh_layout.INCOMING, 0], len(enc.nodes)
        gates = [index[mesh_layout.GATE, g] for g in range(len(self.meshes[A].gates))]
        walking, every = distances(n, [e for e in enc.edges if e[3] == 0]), distances(n, enc.edges)
        self.assertTrue(all(walking[landing][g] == math.inf for g in gates))
        # the gates it reaches are those another gate walks to (a steep gate is left only downhill)
        walked = {g for g in gates if any(walking[h][g] < math.inf for h in gates if h != g)}
        self.assertTrue(walked)
        self.assertEqual({g for g in gates if every[landing][g] < math.inf}, walked)

    def test_a_far_copy_crosses_as_the_full_tile(self):
        # A route that only crosses a tile reads its far copy (docs/nav-format.md 4.6): the same gates, graph and
        # ledge records, so every gate to gate cost over it is the full tile's.
        lua = Path(self.work.name) / "lua"
        full, far = crossing(lua, "full").splitlines(), crossing(lua, "far").splitlines()
        self.assertTrue(all(line.endswith(" 1") for line in far if line.startswith("tile")))  # read as far copies
        self.assertEqual(full, [line[:-1] + "0" if line.startswith("tile") else line for line in far])
        self.assertTrue(any(line.startswith("f ") for line in far))  # a cross-tile record is read
        self.assertTrue(any(line.startswith("e ") for line in far))
        self.assertTrue(any(line.startswith("s ") for line in far))  # and A's swim edges
        for enc in self.encoded.values():
            raw = enc.far
            self.assertEqual(raw[6] & mesh_sections.FAR_COPY, mesh_sections.FAR_COPY)
            self.assertLess(len(raw), len(enc.raw))

    def test_coding_1_records_and_graph_decode_as_coding_0(self):
        # coding 1 range codes the record columns and stores each placed edge's cost over its straight run
        # (mesh_sections.RecordColumns, edge_bound): the runtime reads the same records, graph and far copies
        blobs, fars = {}, {}
        for rc, enc in self.encoded.items():
            mesh = self.meshes[rc]
            raw = mesh_sections.blob(
                mesh, enc.lay, enc.records, enc.incoming, enc.reach, enc.edges, enc.swim, mesh_sections.PLAIN
            )
            far = mesh_sections.far_blob(
                mesh, enc.records, enc.incoming, enc.nodes, enc.edges, enc.swim, mesh_sections.PLAIN
            )
            self.assertEqual((raw[5], far[5], enc.raw[5]), (0, 0, 1))
            blobs[(0, *rc)], fars[(0, *rc)] = mesh_sections.compress(raw), mesh_sections.compress(far)
        work = Path(self.work.name) / "plain"
        work.mkdir()
        self.assertEqual(decode(blobs, work, fars), self.decoded)
        self.assertEqual(crossing(work / "lua", "far"), crossing(Path(self.work.name) / "lua", "far"))
        enc = self.encoded[A]
        places = [mesh_sections.node_place(self.meshes[A].gates, enc.incoming, n) for n in enc.nodes]
        bounded = [(cs, mesh_sections.edge_bound(places[a], places[b])) for a, b, cs, _ in enc.edges]
        self.assertTrue(any(b is not None and 0 < b <= cs for cs, b in bounded))

    def test_coding_1_edge_costs_are_runs_of_increments(self):
        # coding 1 orders each from node's edges by excess over edge_bound, then those with a ledge end by cost, and
        # stores each run's first value and then increments (mesh_sections.edge_order); the runtime's equal decode is
        # test_coding_1_records_and_graph_decode_as_coding_0
        for rc, enc in self.encoded.items():
            places = [mesh_sections.node_place(self.meshes[rc].gates, enc.incoming, n) for n in enc.nodes]
            order = mesh_sections.edge_order(places, enc.edges, mesh_sections.PREDICTED)
            got, run, last = [], None, 0
            for a, b, flag, v, signed in order:
                bound = mesh_sections.edge_bound(places[a], places[b])
                head = run != (a, bound is None)
                self.assertEqual(signed, head and bound is not None)
                self.assertTrue(head or v >= 0)
                last = v if head else last + v
                got.append((a, b, last + (bound or 0), flag))
                run = (a, bound is None)
            self.assertEqual(sorted(got), sorted(enc.edges))
            self.assertEqual([a for a, *_ in order], sorted(a for a, *_ in enc.edges))

    def test_reach(self):
        for mesh, enc, dec in self.each():
            reach, lay = enc.reach, enc.lay
            self.assertEqual([c == 0 for c in reach.comp], [mesh.cls[t] == mesh_in.STEEP for t in lay.old])
            first = list(dict.fromkeys(c for c in reach.comp if c))
            self.assertEqual(first, list(range(1, reach.ncomp + 1)))  # numbered in stored order
            node = {reach.ncomp + 1 + n: kind for n, (kind, _ref) in enumerate(enc.nodes)}
            self.assertTrue(all(1 <= a <= reach.ncomp + len(enc.nodes) and a != b for a, b, _ in reach.arcs))
            self.assertFalse([a for a, _, _ in reach.arcs if node.get(a) == mesh_layout.LEDGE])
            self.assertFalse([b for _, b, _ in reach.arcs if node.get(b) == mesh_layout.INCOMING])
            self.assertEqual(reach.arcs, sorted(set(reach.arcs)))
            self.assertEqual(dec["a"], reach.arcs)
            walks, falls = ({(a, b) for a, b, _ in costs} for costs in (enc.walks, enc.falls))
            for a, b, flag in reach.arcs:  # a node to node arc is a walk the cost search found
                if a > reach.ncomp and b > reach.ncomp:
                    pair = (a - reach.ncomp - 1, b - reach.ncomp - 1)
                    self.assertIn(pair, falls if flag else walks)
        # in A, B's step lands on the bridge, which A's ground reaches back only by its in-tile falls
        mesh, enc = self.meshes[A], self.encoded[A]
        reach, lay = enc.reach, enc.lay
        bridge, ground = (reach.comp[lay.new[t]] for t in (len(mesh.tris) - 2, 5))
        landing = reach.ncomp + 1 + enc.nodes.index((mesh_layout.INCOMING, 0))
        self.assertIn((landing, bridge, 0), reach.arcs)
        self.assertIn((bridge, ground, 1), reach.arcs)
        self.assertNotIn((ground, bridge, 0), reach.arcs)

    def test_walk_costs_are_straight_on_open_ground(self):
        # B's ground is one convex flat-bordered piece (the sliver over it is its own): gate midpoint to gate
        # midpoint is a straight line
        mesh, enc = self.meshes[B], self.encoded[B]
        mids = {}
        for i, g in enumerate(mesh.gates):
            if g.piece == mesh.piece[0]:
                m = (g.lo + g.hi) / 2
                line = LO if g.side % 2 == 0 else HI
                mids[i] = (line, m) if g.side < 2 else (m, line)
        self.assertEqual(len(mids), len(mesh.gates) - 1)
        costs = {(a, b): cs for a, b, cs in enc.walks}
        for a in mids:
            for b in mids:
                if a != b:
                    self.assertEqual(costs[a, b], mesh_layout.centi(math.dist(mids[a], mids[b]) / mesh_in.XY_STEPS))


class Reader:
    def __init__(self, buf, pos=0):
        self.buf, self.pos = buf, pos

    def varint(self):
        n, self.pos = mesh_layout.read_varint(self.buf, self.pos)
        return n


class Coded:
    """A reference decoder of S1's range coded stream (docs/nav-format.md 4.2), the n bytes of buf from pos."""

    def __init__(self, buf, pos, n):
        self.buf, self.at, self.stop = buf, pos + 5, pos + n
        self.code, self.range = int.from_bytes(buf[pos + 1 : pos + 5], "big"), 0xFFFFFFFF
        self.models = collections.defaultdict(lambda: [1024] * 192)

    def _more(self):
        while self.range < 1 << 24:
            assert self.at < self.stop, "the coder reads inside its stream"
            self.range, self.code, self.at = self.range << 8, self.code << 8 | self.buf[self.at], self.at + 1

    def bit(self, context, i):
        p = self.models[context]
        bound = (self.range >> 11) * p[i]
        b = int(self.code >= bound)
        if b:
            self.code, self.range, p[i] = self.code - bound, self.range - bound, p[i] - (p[i] >> 5)
        else:
            self.range, p[i] = bound, p[i] + ((2048 - p[i]) >> 5)
        self._more()
        return b

    def value(self, context):
        """A signed value and its slot, at most 8."""
        node = 1
        for _ in range(5):
            node = node * 2 + self.bit(context, node)
        s = node - 32
        if s == 0:
            return 0, 0
        neg, a, node = self.bit(context, 32 + s), 1, 1
        for k in range(s - 2, -1, -1):
            if k > s - 4:
                b = self.bit(context, 64 + 4 * s + node)
                node = node * 2 + b
            else:
                self.range >>= 1
                b = int(self.code >= self.range)
                self.code -= b * self.range
                self._more()
            a = a * 2 + b
        return (-a if neg else a), min(s, 8)


def positions(r, nv, tris, cases):
    """Coding 1's positions from the coded stream r: outline loops first, then the vertices left, then heights in
    that order."""
    count = {}
    for t in tris:
        for e in range(3):
            count[t[e], t[(e + 1) % 3]] = count.get((t[e], t[(e + 1) % 3]), 0) + 1
    # an open edge: its reverse not held exactly once, or itself held more than once (mesh_in.adjacency's walls)
    opens = [
        (3 * i + e, t[e], t[(e + 1) % 3])
        for i, t in enumerate(tris)
        for e in range(3)
        if count.get((t[(e + 1) % 3], t[e])) != 1 or count[t[e], t[(e + 1) % 3]] != 1
    ]
    out_of = {}
    for k, a, b in opens:
        out_of.setdefault(a, []).append((k, b))
    xy, order, last, sx = {}, [], (0, 0), 0

    def residual(kind):
        nonlocal sx
        rx, sx = r.value(("x", kind, sx))
        return rx, r.value(("y", kind, sx))[0]

    def add(v, p):
        nonlocal last
        xy[v], last = p, p
        order.append(v)

    def half_up(n, d):
        q, m = divmod(n, d)
        return q + (2 * m >= d)

    used = set()
    for k, a, b in opens:
        if k in used:
            continue
        used.add(k)
        loop = [a]
        while b != a:
            loop.append(b)
            nxt = [(kk, bb) for kk, bb in out_of[b] if kk not in used] if b in out_of else []
            if not nxt:
                break
            used.add(nxt[0][0])
            b = nxt[0][1]
        for i, v in enumerate(loop):
            if v in xy:
                continue
            if i >= 2 and xy[loop[i - 2]] != xy[loop[i - 1]]:
                (x2, y2), (x1, y1) = xy[loop[i - 2]], xy[loop[i - 1]]
                along, cross = residual("frame")
                # the previous step as the unit frame's first octant: mirror, then swap so 0 <= dy <= dx
                dx, dy = x1 - x2, y1 - y2
                mx, my = (-1 if dx < 0 else 1), (-1 if dy < 0 else 1)
                dx, dy = abs(dx), abs(dy)
                swap = dy > dx
                if swap:
                    dx, dy = dy, dx
                u, w = along, cross + half_up(along * dy, dx)
                if swap:
                    u, w = w, u
                add(v, (x1 + mx * u, y1 + my * w))
                cases.add("frame")
            else:
                base, (rx, ry) = (xy[loop[i - 1]] if i else last), residual("plain")
                add(v, (base[0] + rx, base[1] + ry))
                cases.add(
                    "plain loop start" if i == 0 else "plain loop second" if i == 1 else "plain after a zero step"
                )
    near = [set() for _ in range(nv)]
    for t in tris:
        for v in t:
            near[v].update(q for q in t if q != v)
    for v in range(nv):
        if v in xy:
            continue
        known = [xy[q] for q in near[v] if q in xy]
        rx, ry = residual("mean")
        if known:
            add(
                v,
                (
                    half_up(sum(p[0] for p in known), len(known)) + rx,
                    half_up(sum(p[1] for p in known), len(known)) + ry,
                ),
            )
            cases.add("mean")
        else:
            add(v, (last[0] + rx, last[1] + ry))
            cases.add("no placed neighbour")
    z, pz, sz = {}, 0, 0
    for v in order:
        known = [z[q] for q in near[v] if q in z]
        rz, sz = r.value(("z", sz, min(len(known), 4)))
        pz = z[v] = (half_up(sum(known), len(known)) if known else pz) + rz
    return [(*xy[v], z[v]) for v in range(nv)]


def predicted_s1(raw, cases=None):
    """A reference decoder of coding 1 (mesh_sections.encode_s1), kept apart from the encoder: the blob's (vertices,
    triangles, class bytes, pieces, components), S1 read to its end. `cases` (a set) collects the
    position predictions and attribute codes the tile used."""
    cases = set() if cases is None else cases
    head = Reader(raw, 11)
    sizes = [head.varint() for _ in range(4)]
    s0 = sizes[0] + head.pos
    r = Reader(raw, head.pos)
    nv, nt = r.varint(), r.varint()
    r.pos = s0
    n = r.varint()
    coded = Coded(raw, r.pos, n)
    r.pos += n
    tris, entry, stack = [], [], []
    placed, left, right = set(), {}, {}
    high, made, last = -1, [], "start"
    while len(tris) < nt:
        if stack:
            p, e = stack.pop()
            a, b = tris[p][e], tris[p][(e + 1) % 3]
            if (b, a) in placed:
                continue
            k = 0
            while k < 4 and coded.bit(("decide", e, made[p], last), k):
                k += 1
            last = k
            if k == 0:
                continue
            x, y = left.get(a), right.get(b)
            if k == 1:
                high = c = high + 1
            elif k == 2:
                assert x is not None and (a, x) not in placed
                c = x
            elif k == 3:
                assert y is not None and (y, b) not in placed
                c = y
            else:
                assert k == 4
                cases.add("old corner")
                c = high - coded.value("old")[0]
            ring = (b, a, c)
            low = ring.index(min(ring))
            tri, via = ring[low:] + ring[:low], (p, e)
        else:
            tri, k, last = [], "start", "start"
            for _ in range(3):
                d = coded.value("start")[0]
                tri.append(high + 1 if d == 0 else high - d + 1)
                high = max(high, tri[-1])
            tri, via = tuple(tri), None
        edges = [(tri[i], tri[(i + 1) % 3]) for i in range(3)]
        placed.update(edges)
        for u, v in edges:
            if (v, u) not in placed:
                left[v], right[u] = u, v
        tris.append(tri)
        entry.append(via)
        made.append(k)
        stack.extend((len(tris) - 1, e) for e in (2, 1, 0))
    verts = positions(coded, nv, tris, cases)
    attrs = raw[r.pos : r.pos + nt]
    r.pos += nt

    def first_use(count, what):
        k = r.varint()
        cases.add(f"{what} {'new' if k == 0 else 'seen'}")
        value = count if k == 0 else k - 1
        return value, max(count, value + 1)

    pieces, count = [], 0
    for t in range(nt):
        if entry[t]:
            pieces.append(pieces[entry[t][0]])
        else:
            piece, count = first_use(count, "piece")
            pieces.append(piece)
    # components: a varint per region of non-steep triangles joined by shared edges, steep triangles 0
    holders = {}
    for t, tri in enumerate(tris):
        for i in range(3):
            holders.setdefault((tri[i], tri[(i + 1) % 3]), []).append(t)

    def across(t, i):
        a, b = tris[t][i], tris[t][(i + 1) % 3]
        there, here = holders.get((b, a), []), holders[(a, b)]
        return there[0] if len(there) == 1 and len(here) == 1 else -1

    comps, count = [None if attrs[t] != mesh_in.STEEP else 0 for t in range(nt)], 0
    for t in range(nt):
        if comps[t] is None:
            c, count = first_use(count, "component")
            comps[t], todo = c + 1, [t]
            while todo:
                u = todo.pop()
                for i in range(3):
                    w = across(u, i)
                    if w >= 0 and comps[w] is None:
                        comps[w] = c + 1
                        todo.append(w)
    assert r.pos == s0 + sizes[1]
    return verts, tris, attrs, pieces, comps


def fan(rc):
    """A tile whose walk meets every coding 1 case: a fan closing on old corners, an interior hole, a directed edge two
    triangles hold, a closed surface (no outline, so its first vertex has no placed neighbour) and an upright triangle
    (an outline step of zero in plan)."""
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
    outer = [(LO + 13000 + 600 * i, LO + 13000 + 900 * (i % 3) + 200 * (i % 2), 30 * i) for i in range(6)]
    verts += outer
    base = len(ring) + 1
    tris += [(base, base + 1, base + 2), (base + 1, base + 3, base + 2), (base + 2, base + 3, base + 4)]
    tris += [(base + 1, base + 5, base + 3), (base + 1, base + 3, base + 4)]  # (base + 1, base + 3) held twice
    shell = len(verts)
    verts += [
        (LO + 3000, LO + 3000, 10),
        (LO + 3600, LO + 3000, 10),
        (LO + 3000, LO + 3600, 10),
        (LO + 3200, LO + 3200, 30),
    ]
    tris += [(shell, shell + 2, shell + 1), (shell, shell + 1, shell + 3), (shell + 1, shell + 2, shell + 3)]
    tris += [(shell + 2, shell, shell + 3)]
    upright = len(verts)
    verts += [(LO + 5000, LO + 3000, 10), (LO + 5000, LO + 3000, 20), (LO + 5500, LO + 3000, 10)]
    tris += [(upright, upright + 1, upright + 2)]
    nt = len(tris)
    piece = [0] * (n - 1) + [1] * 5 + [2] * 4 + [3]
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
        adj,
        surface_gen.find_joins(verts, tris, adj),
        [],
        [],
        {},
    )


class Predicted(unittest.TestCase):
    def test_decodes_to_the_stored_tile(self):
        cases = set()
        for m in [*pair().values(), fan(A)]:
            lay = mesh_layout.layout(m)
            regions = mesh_units.regions(m, lay)
            # pairs of regions as one component, as a join or a step both ways makes them, so a component recurs
            reach = mesh_units.Reach([(c + 1) // 2 for c in regions.comp], (regions.ncomp + 1) // 2, [])
            raw = mesh_sections.blob(m, lay, [], [], reach, [], [], mesh_sections.PREDICTED)
            self.assertEqual(raw[5], mesh_sections.PREDICTED)
            verts, tris, classes, pieces, comps = predicted_s1(raw, cases)
            self.assertEqual(tris, lay.tris)
            self.assertEqual(verts, [tuple(v) for v in lay.verts])
            self.assertEqual(classes, mesh_sections.classes(m, lay))
            self.assertEqual(pieces, lay.piece)
            self.assertEqual(comps, reach.comp)
        self.assertEqual(
            cases,
            {
                "frame",
                "plain loop start",
                "plain loop second",
                "plain after a zero step",
                "mean",
                "no placed neighbour",
                "old corner",
                "piece new",
                "piece seen",
                "component new",
                "component seen",
            },
        )


class LuaCoding1(unittest.TestCase):
    def test_runtime_decodes_coding_1_as_coding_0(self):
        tiles = {**pair(), (50, 30): fan((50, 30))}
        with tempfile.TemporaryDirectory() as work:
            dumps = []
            for coding in (mesh_sections.PLAIN, mesh_sections.PREDICTED):
                blobs = {}
                for rc, m in tiles.items():
                    lay = mesh_layout.layout(m)
                    raw = mesh_sections.blob(m, lay, [], [], mesh_units.regions(m, lay), [], [], coding)
                    self.assertEqual(raw[5], coding)
                    blobs[(0, *rc)] = mesh_sections.compress(raw)
                (Path(work) / str(coding)).mkdir()
                dumps.append(decode(blobs, Path(work) / str(coding), {}))
        self.assertEqual(dumps[1], dumps[0])
        for rc, m in tiles.items():
            lay = mesh_layout.layout(m)
            dec = dumps[1][rc[0] * KEY + rc[1]]
            self.assertEqual(dec["v"], [tuple(v) for v in lay.verts])
            self.assertEqual([row[:3] for row in dec["t"]], lay.tris)
            self.assertEqual([row[7] for row in dec["t"]], lay.piece)
            self.assertEqual([row[8] for row in dec["t"]], mesh_units.regions(m, lay).comp)
            self.assertEqual([row[3:6] for row in dec["t"]], stored_adjacency(m, lay))
        self.assertIn(mesh_in.WALL, [u for row in tiles[50, 30].adj for u in row])


class Prune(unittest.TestCase):
    def test_keeps_every_distance(self):
        rng = random.Random(3)
        for _ in range(20):
            n = rng.randint(2, 12)
            edges = [(a, b, rng.randint(1, 30), 0) for a in range(n) for b in range(n) if a != b and rng.random() < 0.5]
            kept = mesh_gen.prune(n, edges, mesh_gen.unlinked(n))
            self.assertLessEqual(len(kept), len(edges))
            self.assertEqual(distances(n, kept), distances(n, edges))

    def test_falls_edges_keep_both_graphs(self):
        # the walking edges alone keep every walking distance, and every edge every distance with falls; a falls edge
        # is kept only where the walk is dearer
        rng = random.Random(5)
        for _ in range(20):
            n = rng.randint(2, 12)
            walks = [(a, b, rng.randint(1, 30)) for a in range(n) for b in range(n) if a != b and rng.random() < 0.4]
            falls = [(a, b, rng.randint(1, 30)) for a in range(n) for b in range(n) if a != b and rng.random() < 0.4]
            kept = mesh_gen.graph_edges(n, walks, falls)
            walking = distances(n, [(*w, 0) for w in walks])
            self.assertEqual(distances(n, [e for e in kept if e[3] == 0]), walking)
            self.assertEqual(distances(n, kept), distances(n, [(*w, 0) for w in walks + falls]))
            for a, b, cs, flag in kept:
                if flag == mesh_gen.FALLS:
                    self.assertLess(cs, walking[a][b])


class NodeArcs(unittest.TestCase):
    def test_a_node_arc_must_be_a_walk_the_cost_search_found(self):
        # two components, nodes 0 to 2 (vertices 3 to 5): the cost search walks 0 -> 2 and, with falls, 0 -> 1
        walks, falls = [(0, 2, 90)], [(0, 1, 70), (0, 2, 80)]
        ok = mesh_units.Reach([1, 2], 2, [(1, 2, 0), (3, 4, 1), (3, 5, 0), (3, 5, 1)])
        mesh_units.check_node_arcs(ok, walks, falls)
        for arc in ((3, 4, 0), (5, 4, 1)):  # 0 -> 1 without falls, 2 -> 1 at all
            with self.subTest(arc=arc), self.assertRaises(ValueError):
                mesh_units.check_node_arcs(mesh_units.Reach([1, 2], 2, [arc]), walks, falls)


RUN_FALL = mesh_layout.RUN * mesh_in.XY_STEPS  # a fall's air time in lattice steps of running
GRAVITY = 19.2911


def plane_z(mesh, t, p):
    """The height (yd, from the tile's base) of triangle t's plane at lattice point p."""
    (ax, ay, az), (bx, by, bz), (cx, cy, cz) = (mesh.verts[v] for v in mesh.tris[t])
    den = (bx - ax) * (cy - ay) - (cx - ax) * (by - ay)
    u = ((p[0] - ax) * (cy - ay) - (cx - ax) * (p[1] - ay)) / den
    w = ((bx - ax) * (p[1] - ay) - (p[0] - ax) * (by - ay)) / den
    return (az + u * (bz - az) + w * (cz - az)) / mesh_in.Z_STEPS


def distances(n, edges):
    d = [[0 if a == b else math.inf for b in range(n)] for a in range(n)]
    for a, b, cs, _ in edges:
        d[a][b] = min(d[a][b], cs)
    for k in range(n):
        for i in range(n):
            for j in range(n):
                d[i][j] = min(d[i][j], d[i][k] + d[k][j])
    return d


class LandingChoice(unittest.TestCase):
    def test_equal_heights_go_to_the_contact_nearest_the_edges_midpoint(self):
        # map 0 47_39: two landings at one height under a ledge; the far one has the smaller index and a contact
        # nearer the edge, the near one a contact nearer the midpoint, which the runtime (landingTriangle) takes
        ledge = ((7204, 1659, 114.5), (7202, 1623, 115.0), (7230, 1640, 114.5))
        far = (7, ((7199, 1623, 100.0), (7171, 1851, 103.0), (7164, 1666, 103.0)))
        near = (9, ((7196, 1655, 100.0), (7198, 1636, 100.0), (7196, 1656, 100.5)))
        self.assertEqual(mesh_landing.landing_triangle(ledge, 0, [far, near], False), (9, False))


if __name__ == "__main__":
    unittest.main()
