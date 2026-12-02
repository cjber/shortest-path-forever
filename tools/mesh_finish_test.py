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
# Graph and every record), one "path value" line each, strings as hex. Leaves out the header fields that say which of
# the pass's changes a blob carries (graphFar), as they are what the pass changes.
TABLES = r"""
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local T = env.load().MeshTile
local dir, map = arg[1], tonumber(arg[2])
env.unpack(dir)
local PASS = { graphFar = true }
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
	else
		out:write(path, " ", tostring(v), "\n")
	end
end
for _, key in ipairs(keys) do
	local tile = T.Get(map, math.floor(key / 100), key % 100)
	T.Pin(tile)
	T.Polygons(T.Geometry(tile))
	T.Graph(T.Bind(tile))
	local fall = {}
	for f = 1, tile.nfalls do -- tile.fall decodes a record on read
		fall[f] = tile.fall[f]
	end
	tile.fall = fall
	dump(tostring(key), tile, {})
end
"""


def tables(blobs, fars, work):
    """TABLES' lines for `blobs` and `fars` packed under `work`."""
    lua = work / "lua"
    mesh_blocks.write(lua, blobs, fars)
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
        finished = mesh_finish.finish_all(self.blobs, self.fars)
        for key, data in finished.items():
            raw = zlib.decompress(data)
            self.assertEqual(raw[6] & mesh_finish.GRAPH_FAR, mesh_finish.GRAPH_FAR)
            self.assertLess(len(raw), len(self.raw[key]))
        work = Path(self.work.name)
        (work / "encoded").mkdir()
        (work / "finished").mkdir()
        before = tables(self.blobs, self.fars, work / "encoded")
        after = tables(finished, self.fars, work / "finished")
        self.assertTrue(any(".to." in line for line in before))  # the graph is decoded
        self.assertTrue(any(".fall.1." in line for line in before))
        self.assertEqual(after, before)

    def test_a_finished_blob_is_left_as_it_is(self):
        key = next(iter(self.raw))
        once = mesh_finish.finish(self.raw[key], self.far[key])
        self.assertEqual(mesh_finish.finish(once, self.far[key]), once)

    def test_another_tiles_far_copy_is_refused(self):
        a, b = sorted(self.raw)
        with self.assertRaises(ValueError):
            mesh_finish.finish(self.raw[a], self.far[b])
        with self.assertRaises(ValueError):
            mesh_finish.finish(self.raw[a], self.raw[a])


if __name__ == "__main__":
    unittest.main()
