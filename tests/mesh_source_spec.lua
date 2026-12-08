-- A missing string for an indexed tile is a broken package. An unindexed tile is outside the mesh.
package.path = "tests/?.lua;" .. package.path
local T = require("mesh_env").load().MeshTile
local key = 41 * T.ROW + 41
ShortestPathForeverMesh = {
	[7] = {
		index = { [key] = 1 },
		tiles = {},
		far = { index = { [key] = 1 }, tiles = { [key] = "stored far group" } },
	},
}

assert(T.source(7, 9999) == nil, "an unindexed tile is absent")
assert(T.source(8, key) == nil, "an unindexed map is absent")
assert(T.source(7, key, true) == "stored far group", "far groups have a separate index")

local ok, err = pcall(T.Get, 7, 41, 41)
assert(not ok and err:find("mesh map 7 lacks indexed tile " .. key, 1, true), err)
assert(T.Ready(7, 41, 41) == nil, "a missing indexed tile is not cached")
ShortestPathForeverMesh[7].tiles[key] = "stored tile"
assert(T.source(7, key) == "stored tile", "the indexed string is returned directly")
print("mesh source: missing indexed tiles raise an error")
