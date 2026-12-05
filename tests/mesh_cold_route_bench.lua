-- The first walk after login against the next one (#1330): one sliced Mesh.Request with an empty tile cache, then the
-- same request again. Reports the frames each took, the worst frame against Mesh.budget and the issue's 2 ms frame,
-- and how many tiles each decoded. A repeated plan reuses the decoded tiles: the warm walk decodes none.
-- luajit -joff tests/mesh_cold_route_bench.lua
-- Built tiles always; on the real walking mesh (Data/MeshIndex.lua or MESH_CROP) also the issue's pairs the pack holds.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local repro = require("mesh_repro")
local ns = env.load()
local Mesh, T = ns.Mesh, ns.MeshTile

local decodes, loads = 0, 0
local parse = T.Parse
T.Parse = function(...)
	decodes = decodes + 1
	return parse(...)
end

local pending
Mesh.after = function(fn)
	pending = fn
end

-- One sliced request: its walk, frames, worst frame (ms and which) and tiles decoded.
local function request(map, a, b)
	local before, got, reason = decodes, nil, nil
	Mesh.Request(map, a, b, nil, function(walk, why)
		got, reason = walk, why
	end)
	local frames, worst, worstAt = 0, 0, 0
	while pending do
		local fn = pending
		pending = nil
		local t0 = T.clock()
		fn()
		frames = frames + 1
		local ms = T.clock() - t0
		if ms > worst then
			worst, worstAt = ms, frames
		end
	end
	return got, reason, frames, string.format("%5.2f ms (frame %d)", worst, worstAt), decodes - before
end

local function run(label, map, a, b, warmDecodes)
	T.Clear()
	local cold, reason, coldFrames, coldWorst, coldDecodes = request(map, a, b)
	if not cold then
		print(string.format("%-36s no walk (%s)", label, tostring(reason)))
		return
	end
	local warm, _, warmFrames, warmWorst, warmDecoded = request(map, a, b)
	assert(warm and warm.length == cold.length, label .. ": the warm walk differs from the cold one")
	if warmDecodes then
		assert(warmDecoded == 0, string.format("%s: the warm walk decoded %d tiles", label, warmDecoded))
	end
	print(
		string.format(
			"%-36s %7.1f yd  cold %3d frames, worst %s, %3d decodes  warm %3d frames, worst %s, %3d decodes"
				.. "  (budget %g ms, issue frame 2 ms)",
			label,
			cold.length,
			coldFrames,
			coldWorst,
			coldDecodes,
			warmFrames,
			warmWorst,
			warmDecoded,
			Mesh.budget
		)
	)
end

-- Built: two jittered flat tiles joined by gates (a walk through a third needs the in-tile edges the baker adds),
-- walked corner to corner.
do
	local seed = 1330
	local function rng(lo, hi)
		seed = (seed * 1103515245 + 12345) % 2147483648
		return lo + seed % (hi - lo + 1)
	end
	local tiles = {}
	for row = 40, 41 do
		local tile = build.tile(row, 40)
		build.grid(tile, { x0 = 16, y0 = 16, n = 20, m = 20, s = 100, jitter = 30, rng = rng })
		tiles[row * build.ROW + 40] = tile
	end
	build.gates(tiles)
	build.install(env, 9, tiles)
	local ax, ay = build.world(41, 40, 100, 100)
	local bx, by = build.world(40, 40, 1900, 1900)
	run("built 2 tiles, corner to corner", 9, { x = ax, y = ay, z = 0 }, { x = bx, y = by, z = 0 }, true)
end

local source = repro.pack()
if not source then
	print("real pairs: no walking pack (Data/MeshIndex.lua or MESH_CROP), they wait on the bake")
	return
end
local addon = C_AddOns.LoadAddOn
_G.C_AddOns = {
	LoadAddOn = function(name)
		loads = loads + 1
		return addon(name)
	end,
}
local routes = {
	{ "Goldshire -> Darkshire", 0, { x = -9459, y = 43 }, { x = -10515.46, y = -1261.65, z = 41.34 } },
	{ "Stormwind -> Sentinel Hill", 0, { x = -8849, y = 647.9, z = 98 }, { x = -10628.89, y = 1036.68, z = 34.06 } },
}
for _, v in ipairs(dofile("tests/fixtures/mesh_repros.lua").walks) do
	routes[#routes + 1] = {
		string.format("#%d %s", v[1], v[2]),
		v[3],
		{ x = v[4], y = v[5], z = v[6] },
		{ x = v[7], y = v[8], z = v[9] },
	}
end
for _, p in ipairs(routes) do
	if repro.covers(T, p[2], p[3]) and repro.covers(T, p[2], p[4]) then
		run(p[1], p[2], p[3], p[4], false)
	end
end
print(
	string.format("real pairs on the %s: %d block loads, tile cache budget %.0f MB", source, loads, T.budget / 1048576)
)
