"""tools/baker/mesh_flood.cpp against the search it ports: on mesh_gen_test's synthetic tiles (steep ground, water, a
join, a bridge, falls, a jump and steps) every cost the compiled flood writes is the double Mesh.Costs
(Routing/Mesh.lua) computes for the same walk.

python3 -I tools/mesh_flood_test.py
"""

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
sys.path.insert(0, str(ROOT / "tools" / "baker"))
import mesh_blocks  # noqa: E402
import mesh_gen  # noqa: E402
import mesh_gen_test  # noqa: E402
import mesh_layout  # noqa: E402
import mesh_sections  # noqa: E402
import mesh_units  # noqa: E402
import surface_build  # noqa: E402

# The walks mesh_flood.cpp costs, each by Mesh.Costs: from every node but a ledge to every node but a landing, within
# a piece with no falls, across the tile with them. "KIND KEY FROM TO G" lines, G to 17 significant digits.
REFERENCE = r"""
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local ns = env.load()
local Mesh, T = ns.Mesh, ns.MeshTile
local dir, map, key = arg[1], tonumber(arg[2]), tonumber(arg[3])
env.unpack(dir)
local row, col = math.floor(key / 100), key % 100
local tile = T.Get(map, row, col)
T.Pin(tile)
T.Bind(tile)
T.Graph(tile)
for g = 1, tile.ngates do
	if not tile.gateEdges[g] then
		print(string.format("unbound %d %d", key, g - 1))
	end
end
local all, byPiece = {}, {}
for n = 0, tile.nnodes - 1 do
	local kind, ref = tile.node[n + 1], tile.ref[n + 1] + 1
	local p
	if kind == 0 then
		p = T.GatePoint(tile, ref)
	elseif kind == 1 then
		local rec = T.Record(tile, ref)
		p = { t = rec.start, x = rec.qx, y = rec.qy }
	else
		local inc = tile.incoming[ref]
		p = { t = inc.finish, x = inc.lx, y = inc.ly }
	end
	if p then
		p = { row = row, col = col, t = p.t, x = p.x, y = p.y, n = n, from = kind ~= 1, to = kind ~= 3 }
		p.z = T.Height(tile, p.t, p.x, p.y)
		all[#all + 1] = p
		local k = T.piece(tile, p.t)
		byPiece[k] = byPiece[k] or {}
		table.insert(byPiece[k], p)
	end
end
local function costs(kind, list, falls)
	for _, from in ipairs(list) do
		local targets = {}
		for _, to in ipairs(list) do
			if to ~= from and to.to then
				targets[#targets + 1] = { row = row, col = col, t = to.t, x = to.x, y = to.y, z = to.z, n = to.n }
			end
		end
		if from.from and targets[1] then
			Mesh.Costs(map, from, targets, { [key] = true }, falls)
			for _, to in ipairs(targets) do
				if to.g then
					print(string.format("%s %d %d %d %.17g", kind, key, from.n, to.n, to.g))
				end
			end
		end
	end
end
for _, list in pairs(byPiece) do
	costs("edge", list, false)
end
for k = 1, tile.nfalls do
	local rec = T.Record(tile, k)
	if rec.here and not rec.step then
		costs("fall", all, true)
		break
	end
end
"""


def parse(text):
    """{(kind, from, to): cost} and the unbound gates of a tile's lines; the reach lines are mesh_units_test's."""
    costs, unbound = {}, set()
    for line in text.splitlines():
        kind, _key, *rest = line.split()
        if kind == "unbound":
            unbound.add(int(rest[0]))
        elif kind in ("edge", "fall"):
            costs[kind, int(rest[0]), int(rest[1])] = float(rest[2])
    return costs, unbound


def run(meshes):
    """{rc: (flood output, reference output)} for every tile of `meshes`, encoded as mesh_gen encodes them for the
    search: the kept records, no edges, the regions as components."""
    layouts = {rc: mesh_layout.layout(m) for rc, m in meshes.items()}
    records = {
        rc: mesh_layout.kept_records(m, layouts[rc], mesh_layout.fall_records(m, lambda tile, t: layouts[tile].new[t]))
        for rc, m in meshes.items()
    }
    incoming = {rc: mesh_layout.incoming_of(rc, records) for rc in meshes}
    blobs = {
        (0, *rc): mesh_sections.compress(
            mesh_sections.blob(m, layouts[rc], records[rc], incoming[rc], mesh_units.regions(m, layouts[rc]), [])
        )
        for rc, m in meshes.items()
    }
    flood = surface_build.binary(mesh_gen.FLOOD)
    out = {}
    with tempfile.TemporaryDirectory() as work:
        work = Path(work)
        lua = work / "lua"
        mesh_blocks.write(lua, blobs, {})  # the search reads no far copy
        script = work / "reference.lua"
        script.write_text(REFERENCE)
        for rc in meshes:
            key = str(rc[0] * 100 + rc[1])
            tile, got = work / f"{key}.flood", work / f"{key}.costs"
            export = ["luajit", "tools/baker/mesh_flood.lua", str(lua), "0", key, str(tile)]
            subprocess.run(export, cwd=ROOT, check=True)
            subprocess.run([flood, tile, got, str(mesh_gen.COST_THREADS)], check=True)
            reference = subprocess.run(
                ["luajit", str(script), str(lua), "0", key], cwd=ROOT, check=True, capture_output=True, text=True
            ).stdout
            out[rc] = got.read_text(), reference
    return out


class Flood(unittest.TestCase):
    def test_every_cost_is_the_runtime_search(self):
        kinds = set()
        for rc, (got, want) in run(mesh_gen_test.pair()).items():
            with self.subTest(tile=rc):
                got, want = parse(got), parse(want)
                self.assertEqual(got, want)
                kinds |= {kind for kind, _a, _b in got[0]}
        self.assertEqual(kinds, {"edge", "fall"})  # the fixture reaches both kinds of walk


if __name__ == "__main__":
    unittest.main()
