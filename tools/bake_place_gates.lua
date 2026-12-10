-- Place gate rows from the walking mesh, run from the repo root on the pack the checkout holds:
-- luajit tools/bake_place_gates.lua PACK > Data/PlaceGates.lua
-- A place on no tile of the pack is left out and named on stderr, so a crop of the world bakes the rows it covers.
-- tools/baker/mesh_import.py runs this after importing a pack, with Data/Walks.lua and the rest.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")

local pack = assert(arg[1], "usage: luajit tools/bake_place_gates.lua PACK")
local ns = env.load()
for _, file in ipairs({
	"Data/Routes.lua",
	"Data/Transports.lua",
	"Data/Taxi.lua",
	"Data/Portals.lua",
	"Data/Teleports.lua",
}) do
	assert(loadfile(file))("ShortestPathForever", ns)
end
env.unpack(pack)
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

io.write(assert(loadfile("tools/place_gates.lua"))(ns, places))
