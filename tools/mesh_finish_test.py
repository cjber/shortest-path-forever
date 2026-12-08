"""Tests for tools/baker/mesh_finish.py: a finished blob decodes to the tables its encoded blob decodes to, field by
field, through the runtime decoder (Routing/MeshTile.lua and the modules it loads).

python3 -m unittest tools.mesh_finish_test
"""

import subprocess
import sys
import tempfile
import unittest
import zlib
from pathlib import Path
from types import SimpleNamespace

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
sys.path.insert(0, str(ROOT / "tools" / "baker"))
import mesh_blocks  # noqa: E402
import mesh_finish  # noqa: E402
import mesh_gen  # noqa: E402
import mesh_gen_test  # noqa: E402
import mesh_in  # noqa: E402
import mesh_sections  # noqa: E402
import surface_gen  # noqa: E402

from tools.baker.raw_extract import write_rawtri  # noqa: E402

# Prints every field of every tile of a packed map once the runtime has decoded it in full (Geometry, Polygons, Bind,
# Graph and every record), one "path value" line each, strings as hex. Leaves out the header fields that say the pass
# emptied the graph columns and moved the gate rows (graphFar, gatesFar), as that is what the pass changes, and the
# tile cache's weight (bytes, weighed), a measure of the tables' memory, not a decoded field, the bytes the searches'
# memos add (readBytes) and those memos.
TABLES = r"""
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local T = env.load().MeshTile
local dir, map = arg[1], tonumber(arg[2])
env.unpack(dir)
-- the packed graph (S3, its section offsets, tile.edges and tile.swimEdges) is laid out as the finish leaves it; its
-- decoded edges are compared instead, below
local PASS = { graphFar = true, bytes = true, weighed = true, readBytes = true, edges = true, s3 = true }
PASS.gatesFar = true
PASS.classPacked, PASS.arcPacked = true, true
-- the terrain runs are the pass's own addition (IsTerrain's test reads them)
PASS.terrain = true
PASS.swimEdges = true
PASS.s3start = true
-- the lazy key memos (Routing/MeshGates.lua) hold what the searches so far have asked, not decoded fields
for _, name in ipairs({ "Joined", "Portals", "PortalsInto" }) do
	PASS["memo" .. name] = true
end
local keys = {}
for key in pairs(ShortestPathForeverMesh[map].index) do
	keys[#keys + 1] = key
end
table.sort(keys)
local out = io.stdout
local function dump(path, v, seen)
	local kind = type(v)
	if kind == "string" then
		out:write(path, " ", (v:gsub(".", function(c) return string.format("%02x", c:byte()) end)), "\n")
	elseif kind == "number" then
		out:write(path, " ", string.format("%.17g", v), "\n")
	elseif kind == "table" then
		if seen[v] then
			out:write(path, " @", seen[v], "\n")
			return
		end
		seen[v] = path
		local names = {}
		for k in pairs(v) do
			names[#names + 1] = k
		end
		table.sort(names, function(a, b)
			if type(a) ~= type(b) then
				return type(a) == "number"
			end
			return a < b
		end)
		for _, k in ipairs(names) do
			if not PASS[k] then
				dump(path .. "." .. tostring(k), v[k], seen)
			end
		end
	elseif kind == "function" then -- a per-tile closure (tile.decodeRow): its address differs between loads
		out:write(path, " function\n")
	else
		out:write(path, " ", tostring(v), "\n")
	end
end
for key in pairs(ShortestPathForeverMesh[map].far.index) do
	local row, col = math.floor(key / T.ROW), key % T.ROW
	for dr = 0, 3 do
		for dc = 0, 3 do
			dump(("far.%d.%d"):format(row + dr, col + dc), T.FarBlob(map, row + dr, col + dc))
		end
	end
end
for _, key in ipairs(keys) do
	local tile = T.Get(map, math.floor(key / T.ROW), key % T.ROW)
	T.Pin(tile)
	T.Polygons(T.Geometry(tile))
	T.Graph(T.Bind(tile))
	local arcs = {}
	T.ReadReachArcs(tile, function(from, to, swim)
		arcs[#arcs + 1] = { from, to, swim }
	end)
	dump(tostring(key) .. ".arcs", arcs, {})
	local fall = {}
	for f = 1, tile.nfalls do
		fall[f] = T.Record(tile, f)
	end
	tile.fall = fall
	-- the graph stays packed in tile.edges and decodes per node (MeshTile.Edges): compare what it decodes to
	for _, swim in ipairs({ false, true }) do
		local to, cost, flag = {}, {}, {}
		for n = 1, tile.nnodes do
			to[n], cost[n], flag[n] = {}, {}, {}
			T.Edges(tile, n - 1, to[n], cost[n], flag[n], swim)
		end
		tile[swim and "swimTo" or "to"], tile[swim and "swimCost" or "cost"], tile[swim and "swimFlag" or "flag"] =
			to, cost, flag
	end
	dump(tostring(key), tile, {})
end
"""


# Prints "row col t" for each triangle of each tile that MeshTile.IsTerrain reads as terrain.
TERRAIN = r"""
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local T = env.load().MeshTile
local dir, map = arg[1], tonumber(arg[2])
env.unpack(dir)
for key in pairs(ShortestPathForeverMesh[map].index) do
	local tile = T.Get(map, math.floor(key / T.ROW), key % T.ROW)
	for t = 0, tile.nt - 1 do
		if T.IsTerrain(tile, t) then
			io.write(tile.row, " ", tile.col, " ", t, "\n")
		end
	end
end
"""


def terrain_raw(meshes, raw_dir, lift=0.0):
    """A raw tile under `raw_dir` for each of `meshes` holding its ground grid, `lift` yd higher, as the client's
    terrain: every triangle but the last few, which are A's bridge and B's sliver (mesh_gen_test.tile), in world
    yards."""
    for rc, m in meshes.items():
        ground = m.tris[: -2 if rc == mesh_gen_test.A else -1]
        ox, oy = (o * mesh_in.XY_STEPS - mesh_in.XY_BIAS for o in m.origin)
        coords = []
        for tri in ground:
            for v in tri:
                x, y, z = m.verts[v]
                coords += [(ox + x) / mesh_in.XY_STEPS, (oy + y) / mesh_in.XY_STEPS, z / mesh_in.Z_STEPS + lift]
        path = surface_gen.tile_path(raw_dir, 0, rc)
        path.parent.mkdir(parents=True, exist_ok=True)
        write_rawtri(path, coords, bytes(len(ground)), bytes(len(ground)))


def tables(blobs, groups, work):
    """TABLES' lines for `blobs` and far `groups` packed under `work`."""
    lua = work / "lua"
    mesh_blocks.write(lua, blobs, groups)
    script = work / "tables.lua"
    script.write_text(TABLES)
    run = subprocess.run(["luajit", str(script), str(lua), "0"], cwd=ROOT, check=True, capture_output=True, text=True)
    return run.stdout.splitlines()


class GateDirections(unittest.TestCase):
    def test_only_exact_steep_midpoint_edges_supply_a_direction(self):
        line = mesh_in.XY_BIAS
        gate = mesh_in.Gate(0, 40, 80, 7, 4, 3, 0, mesh_in.STEEP, [(0, 0)], [(40, 80, 7, 4)])
        mesh = SimpleNamespace(verts=[(line, 40, 7), (line, 80, 4), (line + 9, 40, 4)], tris=[(0, 1, 2)], gates=[gate])
        for z0, z1, expected in ((7, 4, 1), (4, 7, 2), (4, 4, 3)):
            gate.spans = [(40, 80, z0, z1)]
            rows, flags = mesh_sections.gate_rows(mesh)
            self.assertEqual(flags, mesh_sections.GATE_DIRECTIONS)
            self.assertEqual(mesh_finish.read_varint(rows, 0)[0], gate.side | gate.floor << 4 | expected << 2)
        mesh.verts[1] = (line + 1, 80, 4)
        self.assertEqual(mesh_sections.gate_rows(mesh)[1], 0)

    def test_shared_midpoint_requires_a_continuous_seam_with_consistent_grade(self):
        line = mesh_in.XY_BIAS
        gate = mesh_in.Gate(
            0,
            40,
            80,
            4,
            8,
            3,
            0,
            mesh_in.STEEP,
            [(0, 0), (1, 0)],
            [(40, 60, 4, 6), (60, 80, 6, 8)],
        )
        verts = [(line, 40, 4), (line, 60, 6), (line, 80, 8), (line + 9, 60, 6)]
        mesh = SimpleNamespace(verts=verts, tris=[(0, 1, 3), (1, 2, 3)])
        self.assertEqual(mesh_sections.gate_direction(mesh, gate), 2)
        for right_span in ((61, 80, 6, 8), (60, 80, 7, 8), (60, 80, 6, 5)):
            gate.spans[1] = right_span
            self.assertEqual(mesh_sections.gate_direction(mesh, gate), 0)
        gate.spans[1] = (60, 80, 6, 8)
        verts[2] = (line + 1, 80, 8)
        self.assertEqual(mesh_sections.gate_direction(mesh, gate), 0)


class Finish(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.work = tempfile.TemporaryDirectory()
        work = Path(cls.work.name)
        cls.meshes = mesh_gen_test.pair()
        encoded = mesh_gen.encode_all(cls.meshes, 0, work / "bake")
        cls.raw_dir = work / "raw"
        terrain_raw(cls.meshes, cls.raw_dir)
        cls.raw = {(0, *rc): e.raw for rc, e in encoded.items()}
        cls.far = {(0, *rc): e.far for rc, e in encoded.items()}
        cls.blobs = {k: mesh_sections.compress(v) for k, v in cls.raw.items()}
        cls.fars = {k: mesh_sections.compress(v) for k, v in cls.far.items()}

    @classmethod
    def tearDownClass(cls):
        cls.work.cleanup()

    def test_finished_blobs_decode_to_the_same_tables(self):
        finished, groups = mesh_finish.finish_all(
            self.blobs, self.fars, 2, self.raw_dir, mesh_blocks.pack_near_tile, mesh_blocks.pack_far_group
        )
        for data in finished.values():
            self.assertEqual(zlib.decompress(data)[6] & mesh_finish.FINISHED, mesh_finish.FINISHED)
        work = Path(self.work.name)
        (work / "encoded").mkdir()
        (work / "finished").mkdir()
        encoded = {k: mesh_sections.compress(v) for k, v in mesh_finish.far_groups(self.far).items()}
        transposed = {
            k: mesh_finish.pack(mesh_finish.transpose_far_group(v)) for k, v in mesh_finish.far_groups(self.far).items()
        }
        for key, packed in groups.items():
            self.assertEqual(
                len(mesh_blocks.quoted(packed)),
                min(
                    len(mesh_blocks.quoted(data))
                    for data in (mesh_finish.pack(zlib.decompress(encoded[key])), transposed[key])
                ),
            )
        (work / "transposed").mkdir()
        before = tables(self.blobs, encoded, work / "encoded")
        self.assertEqual(tables(finished, transposed, work / "transposed"), before)
        after = tables(finished, groups, work / "finished")
        for bits in (
            mesh_finish.CLASS_PACKED,
            mesh_finish.ARC_PACKED,
            mesh_finish.CLASS_PACKED | mesh_finish.ARC_PACKED,
        ):
            variant_dir = work / f"near-{bits}"
            variant_dir.mkdir()
            variants = {}
            used = False
            for key, raw in self.raw.items():
                stock = mesh_finish.finish(raw, self.far[key], key, self.raw_dir)
                alternative = next((v for v in mesh_finish.near_variants(stock) if v[5] ^ stock[5] == bits), None)
                used |= alternative is not None
                variants[key] = mesh_sections.compress(alternative if alternative is not None else stock)
            self.assertTrue(used, f"fixture has no near variant for coding bits {bits}")
            self.assertEqual(tables(variants, groups, variant_dir), before)
        self.assertTrue(any(".to." in line for line in before))  # the graph is decoded
        self.assertTrue(any(".fall.1." in line for line in before))
        self.assertEqual(after, before)
        # the stored bits are what the sweep finds: corners, and a shore round A's water
        bits = {key: mesh_finish.sweep(raw, *key[1:])[0] for key, raw in self.raw.items()}
        self.assertTrue(all(any(b[: len(b) // 2]) for b in bits.values()))
        self.assertTrue(any(any(b[len(b) // 2 :]) for b in bits.values()))
        # the runtime reads as terrain the ground under A's bridge and B's sliver, and neither the bridge nor the sliver
        # (at z = 40 steps, 20 yd), nor ground no other floor overlaps
        script = work / "terrain.lua"
        script.write_text(TERRAIN)
        run = subprocess.run(
            ["luajit", str(script), str(work / "finished" / "lua"), "0"],
            cwd=ROOT,
            check=True,
            capture_output=True,
            text=True,
        )
        read = {tuple(map(int, line.split())) for line in run.stdout.splitlines()}
        ground = set()
        for key, raw in self.raw.items():
            for t, _cls, corners in mesh_finish.sweep(raw, *key[1:])[1]:
                if any(z != 20 for _x, _y, z in corners):
                    ground.add((*key[1:], t))
        self.assertEqual({(r, c) for r, c, _t in ground}, {mesh_gen_test.A, mesh_gen_test.B})
        self.assertEqual(read, ground)

    def test_a_floor_is_terrain_within_the_height_bound(self):
        key = (0, *mesh_gen_test.B)
        floors = mesh_finish.sweep(self.raw[key], *key[1:])[1]
        bound = surface_gen.HEIGHT_ERROR[mesh_in.GROUND]
        work = Path(self.work.name)
        for name, lift, runs in (("in", bound - 0.01, 1), ("out", bound + 0.01, 0), ("none", None, 0)):
            if lift is not None:
                terrain_raw({mesh_gen_test.B: self.meshes[mesh_gen_test.B]}, work / name, lift)
            stored = mesh_finish.terrain_runs(mesh_finish.Terrain(work / name, key), floors)
            self.assertEqual(stored[0], runs, name)

    def test_a_finished_blob_is_left_as_it_is(self):
        key = next(iter(self.raw))
        once = mesh_finish.finish(self.raw[key], self.far[key], key, self.raw_dir)
        self.assertEqual(mesh_finish.finish(once, self.far[key], key, self.raw_dir), once)

    def test_another_tiles_far_copy_is_refused(self):
        a, b = sorted(self.raw)
        with self.assertRaises(ValueError):
            mesh_finish.finish(self.raw[a], self.far[b], a, self.raw_dir)
        with self.assertRaises(ValueError):
            mesh_finish.finish(self.raw[a], self.raw[a], a, self.raw_dir)


if __name__ == "__main__":
    unittest.main()
