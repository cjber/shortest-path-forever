-- Pack strings are resident at login. Only tiles a route reads are decoded and cached.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")

local tiles = {}
for col = 30, 31 do
	local tile = build.tile(52, col)
	build.grid(tile, { x0 = 16, y0 = 16, n = 1, m = 1, s = build.TILE_STEPS })
	tiles[52 * build.ROW + col] = tile
end
build.install(env, 7, tiles, {})

local T = env.load().MeshTile
local inflate, decoded = T.inflate, 0
T.inflate = function(text)
	decoded = decoded + 1
	return inflate(text)
end

assert(T.Resident() == 0 and decoded == 0, "the pack must not decode tiles at login")
assert(T.Get(7, 52, 30) and decoded == 1, "first lookup decodes only its tile")
assert(T.Get(7, 52, 30) and decoded == 1, "the second lookup uses the tile cache")
assert(T.Get(7, 52, 33) == false and decoded == 1, "unindexed tiles never decode")
assert(T.Get(7, 52, 31) and decoded == 2, "the neighbouring tile decodes on demand")
print("mesh pack: compressed strings are resident, tiles decode on demand")
