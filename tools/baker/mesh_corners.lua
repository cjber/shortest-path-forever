-- The corner and shore bits of one tile, as Routing/MeshGeometry.lua's sweep finds them, for tools/baker/mesh_finish.py
-- to store (docs/nav-format.md 4.7). Run from the repository root:
--     luajit tools/baker/mesh_corners.lua BLOB ROW COL OUT
-- BLOB is tile (ROW, COL)'s inflated blob. OUT gets a bit a vertex for its corners, then a bit a vertex for its shore,
-- each string of bits packed eight to a byte, least significant first.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local blob, row, col, out = arg[1], tonumber(arg[2]), tonumber(arg[3]), arg[4]
assert(blob and row and col and out, "usage: luajit tools/baker/mesh_corners.lua BLOB ROW COL OUT")
local T = env.load().MeshTile
local f = assert(io.open(blob, "rb"))
local tile = T.Parse(f:read("*a"), row, col)
f:close()
assert(not tile.swept, "the blob holds its bits already")
T.Geometry(tile)
local bytes, bits, bit = {}, 0, 1
for v = 0, tile.nv - 1 do
	bits = bits + (T.corner(tile, v) and bit or 0)
	if bit == 128 or v == tile.nv - 1 then
		bytes[#bytes + 1], bits, bit = string.char(bits), 0, 1
	else
		bit = bit * 2
	end
end
f = assert(io.open(out, "wb"))
f:write(table.concat(bytes), tile.shore)
f:close()
