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
	build.grid(tile, { x0 = 16, y0 = 16, n = 1, m = 1, s = 7968 })
	return build.blob(tile)
end

-- Map 7 with tiles (row, col) at side `side`: each block addon fills its own tiles, as pack_mesh's Tiles.lua does.
local function pack(T, side, keys)
	ShortestPathForeverMesh = { [7] = { side = side, digest = "packed", index = {}, tiles = {} } }
	local data = ShortestPathForeverMesh[7]
	blocks = {}
	for _, key in ipairs(keys) do
		data.index[key] = true
		local name = T.Block(7, key, side)
		local fill = blocks[name] or function() end
		local text = env.store(flat(math.floor(key / 100), key % 100))
		blocks[name] = function()
			fill()
			data.tiles[key] = text
		end
	end
	loaded = {}
end

local ns = env.load()
local T = ns.MeshTile

expect(T.Block(0, 5231, 4), "ShortestPathForeverMesh0_13_07", "block of 52_31 at side 4")
expect(T.Block(1, 6363, 64), "ShortestPathForeverMesh1_00_00", "one block per continent at side 64")

pack(T, 4, { 5230, 5231, 5235 })
expect(#loaded, 0, "loads at idle")
assert(T.Get(7, 52, 31), "tile 52_31")
expect(#loaded, 1, "loads after the first tile")
expect(loaded[1], "ShortestPathForeverMesh7_13_07", "the block loaded")
assert(T.Get(7, 52, 30), "tile 52_30")
expect(#loaded, 1, "loads after a second tile of the same block")
expect(T.Get(7, 52, 33), false, "a tile the index does not hold")
expect(#loaded, 1, "loads for a tile the index does not hold")
assert(T.Get(7, 52, 35), "tile 52_35")
expect(#loaded, 2, "loads after a tile of the next block")
expect(loaded[2], "ShortestPathForeverMesh7_13_08", "the next block")

pack(T, 64, { 101, 6262 })
assert(T.Get(7, 1, 1) and T.Get(7, 62, 62), "tiles at both corners of a continent")
expect(#loaded, 1, "one load per continent at side 64")
print("mesh pack: blocks load on first use, once each")
