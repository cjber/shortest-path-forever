-- Routing/MeshSight.lua on built tiles (tests/mesh_build.lua): a straight line over the walking mesh reaches its far
-- end through vertices and along edges, stops at a wall and at steep ground uphill, keeps to one floor of a stack, and
-- Mesh.Sight reads only the tiles the player's floor holds.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()
local Mesh, T, MeshSight = ns.Mesh, ns.MeshTile, ns.MeshSight

local ROW, COL = 40, 40
local seed = 11
local function rng(lo, hi)
	seed = (seed * 1103515245 + 12345) % 2147483648
	return lo + seed % (hi - lo + 1)
end

-- Global steps of a local lattice point of tile (ROW, col).
local function steps(col, ix, iy)
	return (31 - ROW) * T.TILE_STEPS - T.XY_BIAS + ix, (31 - col) * T.TILE_STEPS - T.XY_BIAS + iy
end

local function getter(map)
	return function(row, col)
		local tile = T.Get(map, row, col)
		return tile and T.Prepare(tile) or nil
	end
end

-- The line from local (ax, ay) to (bx, by) of tile (ROW, COL) on `map`, standing at height z: whether it reaches, and
-- that the triangles it crosses cover the segment once, in order, the last holding the far end.
local function line(map, ax, ay, bx, by, z, either)
	local get = getter(map)
	local tile = get(ROW, COL)
	local X0, Y0 = steps(COL, ax, ay)
	local X1, Y1 = steps(COL, bx, by)
	local t = T.Locate(tile, X0, Y0, z or 0)
	local upTo = 0
	local far, u = MeshSight.Walk(tile, t, X0, Y0, X1, Y1, get, function(_, _, s0, s1)
		assert(s0 == upTo and s1 >= s0, "the triangles cover the segment in order")
		upTo = s1
	end, either)
	if far then
		assert(upTo == 1, "the last triangle reaches the far end")
		assert(T.Touches(far, u, X1, Y1, X1, Y1), "the far triangle holds the far end")
	end
	return far ~= nil
end

-- Flat ground on a regular lattice: lines along edges and through vertices ------------------------------------------
do
	local tile = build.tile(ROW, COL)
	build.grid(tile, {
		x0 = 16,
		y0 = 16,
		n = 40,
		m = 40,
		s = 75,
		skip = function(i, j)
			return i == 20 and j == 20
		end,
	})
	build.install(env, 1, { [ROW * 100 + COL] = tile })
	assert(line(1, 166, 100, 166, 2900), "along a lattice line, edge after edge")
	assert(line(1, 166, 166, 1366, 1366), "through the lattice's vertices")
	assert(line(1, 166, 1366, 1366, 166), "along the split diagonals")
	assert(line(1, 166, 166, 166, 166), "a point sees itself")
	-- the hole is the square [1516, 1591] by [1516, 1591]
	assert(not line(1, 1400, 1550, 1700, 1550), "a wall stops the line")
	assert(line(1, 1291, 1216, 1891, 1816), "a line touching the wall's corner passes it")
	assert(not line(1, 1691, 1416, 1491, 1616), "a line past the corner into the wall stops")
	assert(line(1, 1516, 1300, 1516, 1700) == line(1, 1516, 1700, 1516, 1300), "along the wall's side, both ways alike")
	print("sight: edges, vertices and a wall's corner")
end

-- Jittered ground: every line between two points reaches. A corner moves at most 15 * sqrt(2) steps, under half the
-- 75 / sqrt(2) a triangle stands, so none folds over ----------------------------------------------------------------
do
	local tile = build.tile(ROW, COL)
	build.grid(tile, { x0 = 16, y0 = 16, n = 40, m = 40, s = 75, jitter = 15, rng = rng })
	build.install(env, 2, { [ROW * 100 + COL] = tile })
	for _ = 1, 300 do
		assert(line(2, rng(16, 3016), rng(16, 3016), rng(16, 3016), rng(16, 3016)), "open ground")
	end
	print("sight: 300 lines over jittered open ground")
end

-- Steep ground passes downhill only, unless measuring ------------------------------------------------------------
do
	local tile = build.tile(ROW, COL)
	build.grid(tile, {
		x0 = 16,
		y0 = 16,
		n = 30,
		m = 10,
		s = 75,
		z = function(i)
			return math.max(0, math.min(50, (i - 10) * 10))
		end,
		steep = function(i)
			return i >= 10 and i < 15
		end,
	})
	build.install(env, 3, { [ROW * 100 + COL] = tile })
	assert(not line(3, 300, 400, 1800, 300, 0), "steep ground uphill stops the line")
	assert(line(3, 1800, 300, 300, 400, 50), "steep ground downhill passes")
	assert(line(3, 300, 400, 1800, 300, 0, true), "measuring passes steep ground both ways")
	print("sight: steep ground downhill only")
end

-- Mesh.Sight: a stacked floor, the standing floor, and the held tiles -------------------------------------------------
do
	local a, b = build.tile(ROW, COL), build.tile(ROW, COL + 1)
	build.grid(a, { x0 = 16, y0 = 16, n = 40, m = 40, s = 75 })
	build.grid(a, {
		x0 = 766,
		y0 = 766,
		n = 8,
		m = 8,
		s = 75,
		piece = 1,
		z = function()
			return 10
		end,
	})
	build.grid(b, { x0 = 16, y0 = 5016, n = 40, m = 40, s = 75 })
	local tiles = { [ROW * 100 + COL] = a, [ROW * 100 + COL + 1] = b }
	build.gates(tiles)
	build.install(env, 4, tiles)
	local held = { [ROW * 100 + COL] = true, [ROW * 100 + COL + 1] = true }
	local get = getter(4)
	ns.Floor = {
		Held = function()
			return function(row, col)
				return held[row * 100 + col] and get(row, col) or nil
			end
		end,
	}
	local function at(col, ix, iy, z)
		local x, y = build.world(ROW, col, ix, iy)
		return { x = x, y = y, z = z }
	end
	local function sight(from, to)
		return Mesh.Sight(4, from.x, from.y, from.z, to)
	end
	local ground, under, upper = at(COL, 300, 300, 0), at(COL, 1000, 1000, 0), at(COL, 1000, 1000, 10)
	assert(sight(ground, under), "under the balcony on the ground floor")
	assert(not sight(ground, upper), "the balcony is another floor")
	assert(sight(upper, at(COL, 1300, 1200, 10)), "across the balcony")
	assert(not sight(upper, at(COL, 1700, 1200, 0)), "the balcony's edge stops the line")
	assert(not sight({ x = ground.x, y = ground.y, z = 5 }, under), "standing on no floor sees nothing")
	local beyond = at(COL + 1, 300, 7500, 0)
	assert(sight(ground, beyond), "into the next tile")
	held[ROW * 100 + COL + 1] = nil
	assert(not sight(ground, beyond), "a tile the floor does not hold stops the line")
	print("sight: stacked floors and held tiles")
end
print("mesh_sight_spec: ok")
