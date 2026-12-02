-- Routing/MeshGraph.lua nearestLattice (mesh_in.lattice_point): the lattice point of a triangle nearest a target, ties
-- to the smaller (x, y), found column by column. Random small triangles agree with a scan of every point in the
-- bounding box; a thin triangle whose only lattice points are its corners answers at once, where square rings around
-- the midpoint of its long edge ran about 3,000 rings of its perimeter.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local ns = env.load()
local nearest = ns.MeshTile.NearestLattice

local function side(ax, ay, bx, by, i, j)
	return (bx - ax) * (j - ay) - (by - ay) * (i - ax) >= 0
end

local function scan(x1, y1, x2, y2, x3, y3, tx, ty)
	local best, bi, bj
	for i = math.min(x1, x2, x3), math.max(x1, x2, x3) do
		for j = math.min(y1, y2, y3), math.max(y1, y2, y3) do
			if side(x1, y1, x2, y2, i, j) and side(x2, y2, x3, y3, i, j) and side(x3, y3, x1, y1, i, j) then
				local d = (i - tx) ^ 2 + (j - ty) ^ 2
				if not best or d < best or d == best and (i < bi or i == bi and j < bj) then
					best, bi, bj = d, i, j
				end
			end
		end
	end
	return bi, bj
end

math.randomseed(7)
local checked = 0
while checked < 3000 do
	local x1, y1, x2, y2, x3, y3 =
		math.random(-8, 8),
		math.random(-8, 8),
		math.random(-8, 8),
		math.random(-8, 8),
		math.random(-8, 8),
		math.random(-8, 8)
	if (x2 - x1) * (y3 - y1) - (y2 - y1) * (x3 - x1) > 0 then
		local tx, ty = math.random(-20, 20) / 2, math.random(-20, 20) / 2
		local i, j = nearest(x1, y1, x2, y2, x3, y3, tx, ty)
		local ri, rj = scan(x1, y1, x2, y2, x3, y3, tx, ty)
		assert(
			i == ri and j == rj,
			string.format(
				"(%d,%d) (%d,%d) (%d,%d) to (%g,%g): %s,%s vs %s,%s",
				x1,
				y1,
				x2,
				y2,
				x3,
				y3,
				tx,
				ty,
				i,
				j,
				ri,
				rj
			)
		)
		checked = checked + 1
	end
end

local i, j = nearest(0, 0, 1, 0, 6001, 1, 3000.5, 0.5)
assert(i == 1 and j == 0, "the thin triangle's long edge snaps to its nearer corner: " .. i .. "," .. j)
print("mesh lattice: " .. checked .. " random triangles match the scan; the thin triangle answers")
