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

-- What a walk derives from a tile (decoded sections, landings, gate rows) is charged to it, and the walk lets go of its
-- tiles when it ends, so the cache can release all of it.
-- Map 4: four tiles joined edge to edge.
local joined = {}
for col = 40, 43 do
	local tile = build.tile(ROW, col)
	build.grid(tile, { x0 = 16, y0 = 16, n = 20, m = 20, s = 100, piece = 0 })
	joined[ROW * build.ROW + col] = tile
end
build.gates(joined)
build.install(env, 4, joined)
T.Clear()
T.budget = 50 * 1024 * 1024
local header = T.Bytes(T.Get(4, ROW, 40))
T.Clear()
local ax, ay = build.world(ROW, 40, 100, 100)
local bx, by = build.world(ROW, 43, 1400, 1400)
assert(ns.Mesh.Walk(4, { x = ax, y = ay, z = 0 }, { x = bx, y = by, z = 0 }), "a walk across the four tiles")
local walked = T.Bytes(T.Get(4, ROW, 40))
assert(walked > header, ("what the walk derived is charged: %d bytes, the header alone %d"):format(walked, header))
T.budget = header * 1.5
T.Get(4, ROW, 43)
assert(T.Resident() == 1, "the ended walk holds nothing past the budget, resident " .. T.Resident())
T.Clear()
T.budget = 50 * 1024 * 1024
print("mesh budget: byte budget held, pins and decodes past it raise, a walk's derivations charged and released")

-- A diagonal topology probe may need all four tiles, while the exact search can trim intermediate tiles.
local diagonal = {}
for row = ROW, ROW + 1 do
	for col = ROW, ROW + 1 do
		local tile = build.tile(row, col)
		build.grid(tile, { x0 = 16, y0 = 16, n = 20, m = 20, s = 100, piece = 0 })
		diagonal[row * build.ROW + col] = tile
	end
end
build.gates(diagonal)
build.install(env, 9, diagonal, build.gateEdges(diagonal))
ax, ay = build.world(ROW, ROW, 950, 950)
bx, by = build.world(ROW + 1, ROW + 1, 950, 950)

local Mesh = ns.Mesh
local spread, isBudgetError = Mesh.Spread, T.IsBudgetError
local exhausted = false
Mesh.Spread = function()
	Mesh.Spread = spread
	return { cost = {} }, 0
end
T.IsBudgetError = function(reason)
	exhausted = isBudgetError(reason)
	return exhausted
end
T.budget = 160000
local walk = Mesh.Walk(9, { x = ax, y = ay, z = 0 }, { x = bx, y = by, z = 0 })
assert(exhausted, "the diagonal probe exceeded the tile budget")
assert(walk, "the exact search still found the walk after releasing the probe's pins")
assert(not Mesh.Running(), "the walk released its search state")
T.IsBudgetError = isBudgetError
T.Clear()
T.budget = 50 * 1024 * 1024
