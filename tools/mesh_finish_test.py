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

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
sys.path.insert(0, str(ROOT / "tools" / "baker"))
import mesh_blocks  # noqa: E402
import mesh_finish  # noqa: E402
import mesh_gen  # noqa: E402
import mesh_gen_test  # noqa: E402
import mesh_sections  # noqa: E402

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
for _, key in ipairs(keys) do
	local tile = T.Get(map, math.floor(key / T.ROW), key % T.ROW)
	T.Pin(tile)
	T.Polygons(T.Geometry(tile))
	T.Graph(T.Bind(tile))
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


def tables(blobs, groups, work):
    """TABLES' lines for `blobs` and far `groups` packed under `work`."""
    lua = work / "lua"
    mesh_blocks.write(lua, blobs, groups)
    script = work / "tables.lua"
    script.write_text(TABLES)
    run = subprocess.run(["luajit", str(script), str(lua), "0"], cwd=ROOT, check=True, capture_output=True, text=True)
    return run.stdout.splitlines()


class Finish(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.work = tempfile.TemporaryDirectory()
        work = Path(cls.work.name)
        encoded = mesh_gen.encode_all(mesh_gen_test.pair(), 0, work / "bake")
        cls.raw = {(0, *rc): e.raw for rc, e in encoded.items()}
        cls.far = {(0, *rc): e.far for rc, e in encoded.items()}
        cls.blobs = {k: mesh_sections.compress(v) for k, v in cls.raw.items()}
        cls.fars = {k: mesh_sections.compress(v) for k, v in cls.far.items()}

    @classmethod
    def tearDownClass(cls):
        cls.work.cleanup()

    def test_finished_blobs_decode_to_the_same_tables(self):
        finished, groups = mesh_finish.finish_all(self.blobs, self.fars, 2)
        self.assertEqual({k: zlib.decompress(v) for k, v in groups.items()}, mesh_finish.far_groups(self.far))
        for data in finished.values():
            self.assertEqual(zlib.decompress(data)[6] & mesh_finish.FINISHED, mesh_finish.FINISHED)
        work = Path(self.work.name)
        (work / "encoded").mkdir()
        (work / "finished").mkdir()
        encoded = {k: mesh_sections.compress(v) for k, v in mesh_finish.far_groups(self.far).items()}
        before = tables(self.blobs, encoded, work / "encoded")
        after = tables(finished, groups, work / "finished")
        self.assertTrue(any(".to." in line for line in before))  # the graph is decoded
        self.assertTrue(any(".fall.1." in line for line in before))
        self.assertEqual(after, before)
        # the stored bits are what the sweep finds: corners, and a shore round A's water
        bits = {key: mesh_finish.swept_bits(raw, *key[1:]) for key, raw in self.raw.items()}
        self.assertTrue(all(any(b[: len(b) // 2]) for b in bits.values()))
        self.assertTrue(any(any(b[len(b) // 2 :]) for b in bits.values()))

    def test_a_finished_blob_is_left_as_it_is(self):
        key = next(iter(self.raw))
        once = mesh_finish.finish(self.raw[key], self.far[key], *key[1:])
        self.assertEqual(mesh_finish.finish(once, self.far[key], *key[1:]), once)

    def test_another_tiles_far_copy_is_refused(self):
        a, b = sorted(self.raw)
        with self.assertRaises(ValueError):
            mesh_finish.finish(self.raw[a], self.far[b], *a[1:])
        with self.assertRaises(ValueError):
            mesh_finish.finish(self.raw[a], self.raw[a], *a[1:])


if __name__ == "__main__":
    unittest.main()
