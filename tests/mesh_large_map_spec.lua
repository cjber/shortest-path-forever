-- The same three tiles walk the same on map 2991 as on map 11. A search key joins a tile and a polygon or gate node in
-- one number; with the map id in it, map 2991's keys passed 2^53 and nodes a few apart shared one key.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()
local Mesh = ns.Mesh

local ROW, COL = 40, 40
local function tiles()
	local a, b, c = build.tile(ROW, COL), build.tile(ROW, COL + 1), build.tile(ROW, COL + 2)
	build.grid(a, { x0 = 16, y0 = 16, n = 20, m = 20, s = 100 })
	build.grid(b, { x0 = 16, y0 = 16, n = 20, m = 20, s = 100 })
	build.grid(c, { x0 = 16, y0 = 16, n = 20, m = 20, s = 100 })
	local set = { [ROW * build.ROW + COL] = a, [ROW * build.ROW + COL + 1] = b, [ROW * build.ROW + COL + 2] = c }
	build.gates(set)
	return set
end

local function walk(map)
	build.install(env, map, tiles())
	local ax, ay = build.world(ROW, COL, 300, 1700)
	local bx, by = build.world(ROW, COL + 2, 1700, 300)
	local w = assert(Mesh.Walk(map, { x = ax, y = ay, z = 0 }, { x = bx, y = by, z = 0 }), "a walk on map " .. map)
	assert(w.stats.mode == "gates", "the walk crosses the gate graph on map " .. map)
	return w
end

local small, large = walk(11), walk(2991)
assert(
	math.abs(small.length - large.length) < 1e-6 and #small.points == #large.points,
	string.format(
		"map 2991 walks %.2f yd in %d points, map 11 %.2f yd in %d",
		large.length,
		#large.points,
		small.length,
		#small.points
	)
)
print(string.format("mesh large map: %.1f yd on maps 11 and 2991", large.length))
