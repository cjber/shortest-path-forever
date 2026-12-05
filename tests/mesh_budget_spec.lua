-- The tile cache holds decoded tiles under a byte budget (MeshTile.budget), not a tile count: the least recently used
-- unpinned tiles go when the resident bytes pass it, and a search that pins more than the budget holds fails instead
-- of growing the heap.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()
local T = ns.MeshTile

local ROW = 40
local tiles = {}
for col = 40, 43 do
	local tile = build.tile(ROW, col)
	build.grid(tile, { x0 = 16, y0 = 16, n = 20, m = 20, s = 75, piece = 0 })
	tiles[ROW * build.ROW + col] = tile
end
T.Clear()
build.install(env, 3, tiles)

local one = T.Bytes(T.Get(3, ROW, 40))
assert(one > 6000, "a tile's bytes count its strings, got " .. one)

-- room for two tiles: the third read evicts the oldest
T.Clear()
T.budget = one * 2.5
for col = 40, 42 do
	T.Get(3, ROW, col)
end
assert(T.Resident() == 2, "two tiles fit the budget, resident " .. T.Resident())
assert(not T.Ready(3, ROW, 40), "the least recently used tile went")

-- a pinned tile stays; pins past the budget raise instead of holding more
T.Clear()
T.budget = one * 2.5
local a = T.Get(3, ROW, 40)
T.Pin(a)
local b = T.Get(3, ROW, 41)
T.Pin(b)
local ok, err = pcall(T.Get, 3, ROW, 42)
assert(not ok and tostring(err):find("budget"), "pins past the budget raise, got " .. tostring(err))
assert(T.Resident() == 2, "the failed read cached nothing")
T.Unpin(a)
T.Unpin(b)

-- a pinned tile that grows past the budget as its sections decode raises too: Get weighs the header alone
T.Clear()
T.budget = one * 2 + 1
a = T.Get(3, ROW, 40)
T.Pin(a)
b = T.Get(3, ROW, 41)
T.Pin(b)
ok, err = pcall(T.Prepare, a)
assert(not ok and tostring(err):find("budget"), "a pinned tile decoding past the budget raises, got " .. tostring(err))
T.Unpin(a)
T.Unpin(b)
T.Clear()
T.budget = 50 * 1024 * 1024
print("mesh budget: tiles held under a byte budget, pins and decodes past it raise")
