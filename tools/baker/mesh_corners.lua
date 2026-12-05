-- The corner and shore bits of one tile, as Routing/MeshGeometry.lua's sweep finds them, and its stacked floors, for
-- tools/baker/mesh_finish.py to store (docs/nav-format.md 4.7). Run from the repository root:
--     luajit tools/baker/mesh_corners.lua BLOB ROW COL OUT STACKED
-- BLOB is tile (ROW, COL)'s inflated blob. OUT gets a bit a vertex for its corners, then a bit a vertex for its shore,
-- each string of bits packed eight to a byte, least significant first. STACKED gets a line per ground or steep
-- triangle that overlaps another of the tile's triangles in plan, over an area: its index and class, then x y z of
-- its three corners, x and y in global lattice steps and z in yards.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local blob, row, col, out, stacked = arg[1], tonumber(arg[2]), tonumber(arg[3]), arg[4], arg[5]
assert(blob and row and col and out and stacked, "usage: luajit tools/baker/mesh_corners.lua BLOB ROW COL OUT STACKED")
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

-- Each triangle's corners counter-clockwise in plan, as { x, y, z } triples.
T.Prepare(tile)
local P = {}
for t = 0, tile.nt - 1 do
	local a, b, c = T.corners(tile, t)
	local ax, ay, az = T.vertex(tile, a)
	local bx, by, bz = T.vertex(tile, b)
	local cx, cy, cz = T.vertex(tile, c)
	if (bx - ax) * (cy - ay) - (cx - ax) * (by - ay) < 0 then
		bx, by, bz, cx, cy, cz = cx, cy, cz, bx, by, bz
	end
	P[t] = { ax, ay, az, bx, by, bz, cx, cy, cz }
end

local function area(p)
	return (p[4] - p[1]) * (p[8] - p[2]) - (p[7] - p[1]) * (p[5] - p[2])
end

-- Whether an edge of p has every corner of q on it or outside: then the two share no area (exact, integer steps).
local function apart(p, q)
	for k = 0, 2 do
		local n = (k + 1) % 3
		local px, py, qx, qy = p[k * 3 + 1], p[k * 3 + 2], p[n * 3 + 1], p[n * 3 + 2]
		local outside = true
		for m = 0, 2 do
			if (qx - px) * (q[m * 3 + 2] - py) - (qy - py) * (q[m * 3 + 1] - px) > 0 then
				outside = false
				break
			end
		end
		if outside then
			return true
		end
	end
	return false
end

f = assert(io.open(stacked, "w"))
for t = 0, tile.nt - 1 do
	local p = P[t]
	local class = T.class(tile, t)
	if class < 2 and area(p) > 0 then
		local x0, x1 = math.min(p[1], p[4], p[7]) - tile.gx, math.max(p[1], p[4], p[7]) - tile.gx
		local y0, y1 = math.min(p[2], p[5], p[8]) - tile.gy, math.max(p[2], p[5], p[8]) - tile.gy
		local over = false
		T.Near(tile, x0, y0, x1, y1, function(u)
			local q = P[u]
			over = over or u ~= t and area(q) > 0 and not apart(p, q) and not apart(q, p)
		end)
		if over then
			f:write(t, " ", class, " ", table.concat(p, " "), "\n")
		end
	end
end
f:close()
