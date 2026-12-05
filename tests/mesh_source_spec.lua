-- A tile whose block addon fails to load is an error, not a tile the map lacks: the failure is raised with the
-- client's reason, and the next read loads the block again instead of finding a cached "no tile".
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local ns = env.load()
local T = ns.MeshTile
local KEY = 41 * T.ROW + 41

local loads, disabled = 0, true
_G.ShortestPathForeverMesh = { [7] = { index = { [KEY] = 1 }, tiles = {} } }
_G.C_AddOns = {
	LoadAddOn = function()
		loads = loads + 1
		if disabled then
			return false, "DISABLED"
		end
		ShortestPathForeverMesh[7].tiles[KEY] = "stored"
		return true
	end,
}

assert(T.source(7, 9999) == nil, "a tile the map lacks is nil")
assert(loads == 0, "an unindexed tile loads nothing")

local ok, err = pcall(T.source, 7, KEY)
assert(not ok and tostring(err):find("ShortestPathForeverMesh7_001") and tostring(err):find("DISABLED"), err)

local ok2 = pcall(T.Get, 7, 41, 41)
assert(not ok2, "Get raises too")
assert(T.Ready(7, 41, 41) == nil, "no tile cached for the failed load")

disabled = false
assert(T.source(7, KEY) == "stored", "the next read loads the block again")
print("source: a failed block load is an error and caches nothing")
