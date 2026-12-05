-- A search pins the tiles its open frontier stands in, not every tile it crossed: a route over more tiles than the
-- cache budget holds still finds its walk (MeshTile.budget).
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()
local Mesh, T = ns.Mesh, ns.MeshTile

local ROW, COLS = 40, 8
local tiles = {}
for col = 40, 40 + COLS - 1 do
	local tile = build.tile(ROW, col)
	build.grid(tile, {
		x0 = 16,
		y0 = 16,
		n = 50,
		m = 50,
		s = 40,
		z = function()
			return 80
		end,
	})
	tiles[ROW * build.ROW + col] = tile
end
build.gates(tiles)
-- Each tile's gate graph: a gate to the facing side costs the tile's width run, to a side it meets at a corner nothing.
local edges = {}
for key, tile in pairs(tiles) do
	local list = {}
	for i, g in ipairs(tile.gates) do
		for j, h in ipairs(tile.gates) do
			if i ~= j then
				local across = math.floor(g.side / 2) == math.floor(h.side / 2)
				list[#list + 1] = { i - 1, j - 1, across and math.floor(build.TILE_STEPS * 100 / (15 * 7)) or 0, 0 }
			end
		end
	end
	edges[key] = list
end
T.Clear()
build.install(env, 9, tiles, edges)
local function at(col, ix, iy)
	local x, y = build.world(ROW, col, ix, iy)
	return { x = x, y = y, z = 80 }
end

-- the bytes of one tile once a walk has read what it needs
assert(Mesh.Walk(9, at(40, 137, 137), at(40, 637, 1887)), "a walk inside one tile")
local one = T.Bytes(T.Get(9, ROW, 40))
T.Clear()
T.budget = one * 4
local walk, why = Mesh.Walk(9, at(40, 262, 1012), at(40 + COLS - 1, 262, 1012))
assert(walk, "a walk over " .. COLS .. " tiles on a budget of a few tiles: " .. tostring(why))
assert(walk.length > 7 * build.TILE_STEPS / 15, "the walk crosses every tile, " .. walk.length)
T.Clear()
T.budget = 50 * 1024 * 1024
print("mesh trim: a search over more tiles than the budget holds, " .. string.format("%.0f yd", walk.length))
