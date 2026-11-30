-- Routing/MeshCorridor.lua on built tiles (tests/mesh_build.lua): a corridor is kept only once in-tile walks join its
-- ends. Steep ground walked down only cuts a shelf and a pit off from their tiles' gates; the corridor answers those
-- walks unreachable from its own tiles, as every tile does, and never searches the tiles beyond.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()
local Mesh, T = ns.Mesh, ns.MeshTile

local ROW, COL = 40, 40

-- A (ROW, COL) is flat at 50 yd across the whole tile. B beside it (COL + 1) is floor at 50 yd by the shared border,
-- then steep ground up to a shelf at 100 yd. C on A's other side (COL - 1) is floor at 50 yd by its border, then steep
-- ground down into a pit at 0 yd.
local a, b, c = build.tile(ROW, COL), build.tile(ROW, COL + 1), build.tile(ROW, COL - 1)
local function steep(_, j)
	return j >= 5 and j < 10
end
build.grid(a, {
	x0 = 16,
	y0 = 16,
	n = 10,
	m = 40,
	s = 200,
	z = function()
		return 50
	end,
})
build.grid(b, {
	x0 = 16,
	y0 = 5016,
	n = 10,
	m = 15,
	s = 200,
	z = function(_, j)
		return 50 + math.max(0, math.min(50, (10 - j) * 10))
	end,
	steep = steep,
})
build.grid(c, {
	x0 = 16,
	y0 = 16,
	n = 10,
	m = 15,
	s = 200,
	z = function(_, j)
		return 50 - math.max(0, math.min(50, (j - 5) * 10))
	end,
	steep = steep,
})
local tiles = { [ROW * 100 + COL] = a, [ROW * 100 + COL + 1] = b, [ROW * 100 + COL - 1] = c }
build.gates(tiles)
build.install(env, 1, tiles)

local function at(col, ix, iy, z)
	local x, y = build.world(ROW, col, ix, iy)
	return { x = x, y = y, z = z }
end
local ground, shelf, pit = at(COL, 1000, 4000, 50), at(COL + 1, 1000, 5300, 100), at(COL - 1, 1000, 2800, 0)

-- the tiles whose ground a walk searches
local bound
local bind = T.Bind
T.Bind = function(tile)
	if bound then
		bound[tile.col - COL] = true
	end
	return bind(tile)
end
local function walk(p, q, opts)
	bound = {}
	local w, why = Mesh.Walk(1, p, q, opts)
	local seen = bound
	bound = nil
	return w, why, seen
end

for _, case in ipairs({
	{ "floor to shelf", ground, shelf, -1 },
	{ "pit to floor", pit, ground, 1 },
}) do
	local name, p, q, beyond = case[1], case[2], case[3], case[4]
	local w, why, seen = walk(p, q)
	assert(not w and why == "unreachable", name .. ": no walk up steep ground")
	assert(not seen[beyond], name .. ": the tile beyond the corridor is never searched")
	assert(not walk(p, q, { corridor = false }), name .. ": every tile agrees")
	local back = assert(walk(q, p), name .. ": walked back down")
	local all = assert(walk(q, p, { corridor = false }), name .. ": walked back down, every tile")
	assert(math.abs(back.length - all.length) < 1e-9, name .. ": corridor and every tile")
	assert(not back.stats.fallback, name .. ": the corridor holds the walk back")
end
print("corridor: steep ground cuts the shelf and the pit off at once, walks back down agree")
