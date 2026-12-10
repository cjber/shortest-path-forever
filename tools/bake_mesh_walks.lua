-- Walking costs between every pair of fixed places the planner routes through, searched on the walking mesh by the
-- runtime's own search (tools/mesh_walks.lua). Run from the repo root on a pack tools/baker/mesh_blocks.py wrote:
-- luajit tools/bake_mesh_walks.lua PACK [JOBS] > Data/Walks.lua
-- A place on no tile of the pack is left out and named on stderr, so a crop of the world bakes the walks it covers.
-- With JOBS above 1 the batches run in that many child processes (WALKS_SHARD=K/N), each writing its rows to a file,
-- and this one formats them all.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")

local pack = assert(arg[1], "usage: luajit tools/bake_mesh_walks.lua PACK [JOBS]")
local jobs = tonumber(arg[2] or 1)
local shard
if os.getenv("WALKS_SHARD") then
	local k, n = os.getenv("WALKS_SHARD"):match("^(%d+)/(%d+)$")
	shard = { k = tonumber(k), n = tonumber(n) }
elseif jobs > 1 then
	-- each child ends its file with "done", so a child that failed leaves a file this one refuses
	local base = os.tmpname()
	local run =
		"for k in $(seq 0 %d); do WALKS_SHARD=$k/%d luajit tools/bake_mesh_walks.lua '%s' > '%s.'$k & done; wait"
	assert(not pack:find("'") and os.execute(run:format(jobs - 1, jobs, pack, base)))
	local rows = {}
	for k = 0, jobs - 1 do
		local f = assert(io.open(base .. "." .. k, "rb"))
		local text = f:read("*a")
		f:close()
		os.remove(base .. "." .. k)
		assert(text:sub(-5) == "done\n", ("walk shard %d/%d failed"):format(k, jobs))
		rows[#rows + 1] = text:sub(1, -6)
	end
	os.remove(base)
	shard = { rows = table.concat(rows) }
end
local ns = env.load()
for _, file in ipairs({
	"Data/Routes.lua",
	"Data/Transports.lua",
	"Data/Taxi.lua",
	"Data/Portals.lua",
	"Data/Teleports.lua",
	"Routing/LabelHeap.lua",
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
end, shard)
io.write(text, shard and shard.k and "done\n" or "")
