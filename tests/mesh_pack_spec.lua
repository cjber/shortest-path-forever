-- The tile loader: tiles come from per-block LoadOnDemand addons, loaded on a block's first tile and never at idle.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")

local loaded, blocks = {}, {}
_G.C_AddOns = {
	LoadAddOn = function(name)
		loaded[#loaded + 1] = name
		local fill = blocks[name]
		if fill then
			fill()
		end
		return fill ~= nil
	end,
}

local function expect(got, want, what)
	if got ~= want then
		error(what .. ": got " .. tostring(got) .. ", want " .. tostring(want), 2)
	end
end

-- A built tile of two flat triangles.
local function flat(row, col)
	local tile = build.tile(row, col)
	build.grid(tile, { x0 = 16, y0 = 16, n = 1, m = 1, s = build.TILE_STEPS })
	return build.blob(tile)
end

-- Map 7 with tiles `keys` in blocks `of` (key -> block number): each block addon fills its own tiles, as
-- tools/baker/mesh_blocks.py's Tiles.lua does.
local function pack(T, of)
	ShortestPathForeverMesh = { [7] = { digest = "packed", index = {}, tiles = {} } }
	local data = ShortestPathForeverMesh[7]
	blocks = {}
	for key, n in pairs(of) do
		data.index[key] = n
		local name = T.Block(7, n)
		local fill = blocks[name] or function() end
		local text = env.store(flat(math.floor(key / build.ROW), key % build.ROW))
		blocks[name] = function()
			fill()
			data.tiles[key] = text
		end
	end
	loaded = {}
end

local ns = env.load()
local T = ns.MeshTile

expect(T.Block(0, 7), "ShortestPathForeverMesh0_007", "block 7 of map 0")

pack(T, { [52 * build.ROW + 30] = 1, [52 * build.ROW + 31] = 1, [52 * build.ROW + 35] = 2 })
expect(#loaded, 0, "loads at idle")
assert(T.Get(7, 52, 31), "tile 52_31")
expect(#loaded, 1, "loads after the first tile")
expect(loaded[1], "ShortestPathForeverMesh7_001", "the block loaded")
assert(T.Get(7, 52, 30), "tile 52_30")
expect(#loaded, 1, "loads after a second tile of the same block")
expect(T.Get(7, 52, 33), false, "a tile the index does not hold")
expect(#loaded, 1, "loads for a tile the index does not hold")
assert(T.Get(7, 52, 35), "tile 52_35")
expect(#loaded, 2, "loads after a tile of the next block")
expect(loaded[2], "ShortestPathForeverMesh7_002", "the next block")
print("mesh pack: blocks load on first use, once each")
