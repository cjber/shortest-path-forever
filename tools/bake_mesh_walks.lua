-- Walking costs between every pair of fixed places the planner routes through, searched on the walking mesh by the
-- runtime's own search (tools/mesh_walks.lua). Run from the repo root on a pack tools/baker/mesh_blocks.py wrote:
-- luajit tools/bake_mesh_walks.lua PACK > Data/Walks.lua
-- A place on no tile of the pack is left out and named on stderr, so a crop of the world bakes the walks it covers.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")

local pack = assert(arg[1], "usage: luajit tools/bake_mesh_walks.lua PACK")
local ns = env.load()
for _, file in ipairs({
	"Data/Routes.lua",
	"Data/Transports.lua",
	"Data/Taxi.lua",
	"Data/Portals.lua",
	"Data/Teleports.lua",
	"Routing/Planner.lua",
}) do
	assert(loadfile(file))("ShortestPathForever", ns)
end
env.unpack(pack)
-- baked walks are each searched in full: the long-range layer only prices a batch's far places at run time
ShortestPathForeverMeshCoarse = nil
local T = ns.MeshTile

local places = {}
for map, list in pairs(assert(loadfile("tools/walk_places.lua"))(ns)) do
	local data = ShortestPathForeverMesh[map]
	for _, place in ipairs(list) do
		local p = place.point
		local row, col = T.At(p.x, p.y)
		if data and data.index[row * T.ROW + col] then
			places[map] = places[map] or {}
			table.insert(places[map], place)
		else
			io.stderr:write(("map %d: %s is on no tile of the pack, left out\n"):format(map, place.key))
		end
	end
end

local text = assert(loadfile("tools/mesh_walks.lua"))(ns, places, function(point)
	return ns.Planner.Landmass(point, ns.Landmasses)
end)
io.write(text)
