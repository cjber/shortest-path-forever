-- The target's reverse component filter (Mesh.Reaching, `doomed` in Routing/Mesh.lua): flat ground the reach arcs say
-- no walk leaves for the target is not searched, and ground they name, or a walk out of the tile may come back through,
-- is.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()
local Mesh = ns.Mesh

local ROW, COL, S = 40, 40, 200
-- 12 by 5 quads. Left block (columns 0-2): component 1. Right block (columns 9-11): component 2. Between them a short
-- row (j = 2): component 3, and a long way round (j = 4): component 4; every other quad is a hole.
local function quad(i, j)
	if i <= 2 then
		return 1
	elseif i >= 9 then
		return 2
	elseif j == 2 then
		return 3
	elseif j == 4 then
		return 4
	end
end

local function fixture(map, arcs)
	local tile = build.tile(ROW, COL)
	build.grid(tile, {
		x0 = 216,
		y0 = 216,
		n = 12,
		m = 5,
		s = S,
		z = function()
			return 50
		end,
		skip = function(i, j)
			return not quad(i, j)
		end,
	})
	tile.comp, tile.ncomp, tile.arcs = {}, 4, arcs
	for i = 0, 11 do
		for j = 0, 4 do
			if quad(i, j) then
				for _ = 1, 2 do
					tile.comp[#tile.comp + 1] = quad(i, j)
				end
			end
		end
	end
	local set = { [ROW * 100 + COL] = tile }
	build.gates(set)
	build.install(env, map, set)
end

local function at(ix, iy)
	local x, y = build.world(ROW, COL, ix, iy)
	return { x = x, y = y, z = 50 }
end
local from, to = at(316, 716), at(2516, 716)

-- Component 3 is a dead end (an arc into it, none out): the walk round through 4 is the one the arcs allow.
fixture(1, { { 1, 3 }, { 1, 4 }, { 4, 2 } })
local reaching = Mesh.Reaching
Mesh.Reaching = function() end
local all = assert(Mesh.Walk(1, from, to), "unfiltered walk")
Mesh.Reaching = reaching
local kept = assert(Mesh.Walk(1, from, to), "filtered walk")
assert(all.length < kept.length - 1, "the dead end is not searched: the walk goes round it")

-- With an arc out of component 3 to the goal's, the short row is kept.
fixture(2, { { 1, 3 }, { 3, 2 }, { 1, 4 }, { 4, 2 } })
local open = assert(Mesh.Walk(2, from, to), "short row open")
assert(math.abs(open.length - all.length) < 1e-9, "an arc to the goal's component keeps the short row")
print("reaching: dead-end ground is pruned, ground the arcs reach is kept")
