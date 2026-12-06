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
	return (T.ORIGIN - ROW) * T.TILE_STEPS - T.XY_BIAS + ix, (T.ORIGIN - col) * T.TILE_STEPS - T.XY_BIAS + iy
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
		s = 50,
		skip = function(i, j)
			return i == 20 and j == 20
		end,
	})
	build.install(env, 1, { [ROW * build.ROW + COL] = tile })
	assert(line(1, 116, 72, 116, 1940), "along a lattice line, edge after edge")
	assert(line(1, 116, 116, 916, 916), "through the lattice's vertices")
	assert(line(1, 116, 916, 916, 116), "along the split diagonals")
	assert(line(1, 116, 116, 116, 116), "a point sees itself")
	-- the hole is the square [1016, 1066] by [1016, 1066]
	assert(not line(1, 938, 1041, 1138, 1041), "a wall stops the line")
	assert(line(1, 866, 816, 1266, 1216), "a line touching the wall's corner passes it")
	assert(not line(1, 1133, 949, 999, 1083), "a line past the corner into the wall stops")
	assert(line(1, 1016, 872, 1016, 1138) == line(1, 1016, 1138, 1016, 872), "along the wall's side, both ways alike")
	print("sight: edges, vertices and a wall's corner")
end

-- A line along a lattice line leaves each vertex by two triangles, the two sides of the edge it runs along. A far end
-- it cannot reach is refused once each triangle on the way has failed, not after every choice of sides (2 ^ 38 here) --
do
	local tile = build.tile(ROW, COL)
	build.grid(tile, {
		x0 = 16,
		y0 = 16,
		n = 40,
		m = 40,
		s = 50,
		skip = function(i, j)
			return (i == 39 and (j == 19 or j == 20)) or (j == 39 and (i == 19 or i == 20))
		end,
	})
	build.install(env, 5, { [ROW * build.ROW + COL] = tile })
	-- the holes are [1966, 2016] by [966, 1066] and [966, 1066] by [1966, 2016]
	assert(not line(5, 66, 1016, 1991, 1016), "a far end in a hole along one lattice line")
	assert(not line(5, 1016, 66, 1016, 1991), "and along the other")
	assert(line(5, 66, 1016, 1941, 1016), "the same line short of the hole reaches")
	print("sight: an unreachable end along a lattice line")
end

-- Jittered ground: every line between two points reaches. A corner moves at most 10 * sqrt(2) steps, under half the
-- 50 / sqrt(2) a triangle stands, so none folds over ----------------------------------------------------------------
do
	local tile = build.tile(ROW, COL)
	build.grid(tile, { x0 = 16, y0 = 16, n = 40, m = 40, s = 50, jitter = 10, rng = rng })
	build.install(env, 2, { [ROW * build.ROW + COL] = tile })
	for _ = 1, 300 do
		assert(line(2, rng(16, 2016), rng(16, 2016), rng(16, 2016), rng(16, 2016)), "open ground")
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
		s = 50,
		z = function(i)
			return math.max(0, math.min(50, (i - 10) * 10))
		end,
		steep = function(i)
			return i >= 10 and i < 15
		end,
	})
	build.install(env, 3, { [ROW * build.ROW + COL] = tile })
	assert(not line(3, 216, 283, 1206, 216, 0), "steep ground uphill stops the line")
	assert(line(3, 1206, 216, 216, 283, 50), "steep ground downhill passes")
	assert(line(3, 216, 283, 1206, 216, 0, true), "measuring passes steep ground both ways")
	print("sight: steep ground downhill only")
end

-- Mesh.Sight: a stacked floor, the standing floor, and the held tiles -------------------------------------------------
do
	local a, b = build.tile(ROW, COL), build.tile(ROW, COL + 1)
	build.grid(a, { x0 = 16, y0 = 16, n = 40, m = 40, s = 50 })
	build.grid(a, {
		x0 = 516,
		y0 = 516,
		n = 8,
		m = 8,
		s = 50,
		piece = 1,
		z = function()
			return 10
		end,
	})
	build.grid(b, { x0 = 16, y0 = 16, n = 40, m = 40, s = 50 })
	local tiles = { [ROW * build.ROW + COL] = a, [ROW * build.ROW + COL + 1] = b }
	build.gates(tiles)
	build.install(env, 4, tiles)
	local held = { [ROW * build.ROW + COL] = true, [ROW * build.ROW + COL + 1] = true }
	local get = getter(4)
	ns.Floor = {
		Held = function()
			return function(row, col)
				return held[row * build.ROW + col] and get(row, col) or nil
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
	local ground, under, upper = at(COL, 216, 216, 0), at(COL, 672, 672, 0), at(COL, 672, 672, 10)
	assert(sight(ground, under), "under the balcony on the ground floor")
	assert(not sight(ground, upper), "the balcony is another floor")
	assert(sight(upper, at(COL, 872, 816, 10)), "across the balcony")
	assert(not sight(upper, at(COL, 1138, 816, 0)), "the balcony's edge stops the line")
	assert(not sight({ x = ground.x, y = ground.y, z = 5 }, under), "standing on no floor sees nothing")
	local beyond = at(COL + 1, 216, 1672, 0)
	assert(sight(ground, beyond), "into the next tile")
	held[ROW * build.ROW + COL + 1] = nil
	assert(not sight(ground, beyond), "a tile the floor does not hold stops the line")
	print("sight: stacked floors and held tiles")
end
print("mesh_sight_spec: ok")
