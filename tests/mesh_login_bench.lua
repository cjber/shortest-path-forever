-- What the walking mesh costs at login (#1431): reading the mesh index and loading the mesh modules, with no route
-- asked for, loads no block addon and decodes no tile. Reports the index's and the modules' load times and the heap
-- they add (a built index's time is the time to build it).
-- luajit -joff tests/mesh_login_bench.lua
-- On the real walking mesh's index (Data/MeshIndex.lua or MESH_CROP) when there is one, else on built tiles of a map.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")

local loads, inflates = 0, 0
local function count()
	local addon = C_AddOns.LoadAddOn
	_G.C_AddOns = {
		LoadAddOn = function(name)
			loads = loads + 1
			return addon(name)
		end,
	}
end

collectgarbage("collect")
local heap, t0 = collectgarbage("count"), os.clock()
local source
local shipped = io.open("Data/MeshIndex.lua")
if shipped then
	shipped:close()
	env.unpack(".")
	source = "shipped index"
elseif os.getenv("MESH_CROP") then
	env.unpack(os.getenv("MESH_CROP") .. "/lua")
	source = "crop index"
else
	local tiles = {}
	for row = 40, 41 do
		local tile = build.tile(row, 40)
		build.grid(tile, { x0 = 16, y0 = 16, n = 10, m = 10, s = 200 })
		tiles[row * build.ROW + 40] = tile
	end
	build.gates(tiles)
	build.install(env, 9, tiles)
	_G.C_AddOns = {
		LoadAddOn = function()
			return false
		end,
	}
	source = "built index (no walking pack)"
end
local indexMS = (os.clock() - t0) * 1000
count()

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
		"%s: %d maps, %d tiles listed, index %.1f ms, modules %.1f ms, heap %+.0f KB, %d block loads, %d decoded, %d kept",
		source,
		maps,
		keys,
		indexMS,
		modulesMS,
		kb,
		loads,
		inflates,
		ns.MeshTile.Resident()
	)
)
assert(loads == 0, loads .. " block addons loaded before any route")
assert(inflates == 0 and ns.MeshTile.Resident() == 0, "tiles decoded before any route")
