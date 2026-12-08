-- What the walking mesh costs at login (#1431): loading the compressed pack and mesh modules decodes no tile. Reports
-- both load times and the total heap they add before a route is requested.
-- luajit -joff tests/mesh_login_bench.lua
-- On the real walking mesh's index (Data/MeshIndex.lua or MESH_CROP) when there is one, else on built tiles of a map.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")

local inflates = 0

collectgarbage("collect")
local heap, t0 = collectgarbage("count"), os.clock()
local source
local shipped = io.open("Data/MeshIndex.lua")
if shipped then
	shipped:close()
	env.unpack(".")
	source = "shipped pack"
elseif os.getenv("MESH_CROP") then
	env.unpack(os.getenv("MESH_CROP") .. "/lua")
	source = "crop pack"
else
	local tiles = {}
	for row = 40, 41 do
		local tile = build.tile(row, 40)
		build.grid(tile, { x0 = 16, y0 = 16, n = 10, m = 10, s = 200 })
		tiles[row * build.ROW + 40] = tile
	end
	build.gates(tiles)
	build.install(env, 9, tiles)
	source = "built index (no walking pack)"
end
local packMS = (os.clock() - t0) * 1000

local t1 = os.clock()
local ns = env.load()
local modulesMS = (os.clock() - t1) * 1000
local inflate = ns.MeshTile.inflate
ns.MeshTile.inflate = function(text)
	inflates = inflates + 1
	return inflate(text)
end
collectgarbage("collect")
local kb = collectgarbage("count") - heap

local maps, keys = 0, 0
for _, data in pairs(ShortestPathForeverMesh) do
	maps = maps + 1
	for _ in pairs(data.index) do
		keys = keys + 1
	end
end
print(
	string.format(
		"%s: %d maps, %d tiles listed, pack %.1f ms, modules %.1f ms, heap %+.0f KB, %d decoded, %d kept",
		source,
		maps,
		keys,
		packMS,
		modulesMS,
		kb,
		inflates,
		ns.MeshTile.Resident()
	)
)
assert(inflates == 0 and ns.MeshTile.Resident() == 0, "tiles decoded before any route")
