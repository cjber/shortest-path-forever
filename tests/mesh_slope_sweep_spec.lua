-- Walks over a region never climb steep ground (#1283): seeded walks between random points, each checked step by step
-- for a steep triangle crossed uphill (mesh_repro.uphill). First on a built ridge, a 50 yd face too steep to climb
-- with a ramp beside it, then on the Barrens tiles of the real walking mesh: the box the report's pairs span (the Gold
-- Road, Camp Taurajo and the ridge of tests/barrens_ridge_spec.lua).
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local repro = require("mesh_repro")
local ns = env.load()
local Mesh, T = ns.Mesh, ns.MeshTile

local seed = 1283
local function rng(lo, hi)
	seed = (seed * 1103515245 + 12345) % 2147483648
	return lo + seed % (hi - lo + 1)
end

-- The built ridge: rows i 10 to 14 of quads rise 10 yd each over 5 yd (63 degrees, steep) where j < 20; where j >= 20
-- a ramp climbs the same 50 yd over i 5 to 14 at 5 yd a quad (45 degrees, ground).
local ROW, COL = 40, 40
do
	local tile = build.tile(ROW, COL)
	build.grid(tile, {
		x0 = 16,
		y0 = 16,
		n = 26,
		m = 26,
		s = 75,
		z = function(i, j)
			if j < 20 then
				return math.max(0, math.min(50, (i - 10) * 10))
			end
			return math.max(0, math.min(50, (i - 5) * 5))
		end,
		steep = function(i, j)
			return j < 20 and i >= 10 and i < 15
		end,
	})
	build.install(env, 6, { [ROW * build.ROW + COL] = tile })
	local function at(ix, iy)
		local x, y = build.world(ROW, COL, ix, iy)
		return { x = x, y = y, X = x * T.STEPS, Y = y * T.STEPS }
	end

	-- the check sees a climb: a hand-made walk straight up the face
	local foot, top = at(600, 600), at(1400, 600)
	foot.z, top.z = 0, 50
	assert(repro.uphill(ns, 6, { points = { foot, top } }), "a walk up the face climbs steep ground")
	assert(not repro.uphill(ns, 6, { points = { top, foot } }), "the same walk down does not")

	local walks, up, none = 0, 0, 0
	for _ = 1, 200 do
		local p, q = at(rng(30, 1940), rng(30, 1940)), at(rng(30, 1940), rng(30, 1940))
		local walk = Mesh.Walk(6, p, q)
		if walk then
			walks = walks + 1
			local climb = repro.uphill(ns, 6, walk)
			assert(not climb, climb and string.format("ridge walk climbs steep ground at %.1f, %.1f", climb.x, climb.y))
			up = up + (walk.points[#walk.points].z > walk.points[1].z + 25 and 1 or 0)
		else
			none = none + 1
		end
	end
	assert(up > 0, "some walks climb the ridge, by the ramp")
	print(string.format("ridge: %d walks, %d climb by the ramp, none up the face; %d without a walk", walks, up, none))
end

-- The Barrens on the real mesh ----------------------------------------------------------------------------------------
local source = repro.pack()
if not source then
	print("barrens sweep: no walking pack (Data/MeshIndex.lua or MESH_CROP), waits on the bake")
	return
end
local MAP = 1
local ends = { { 1575, -2625 }, { -2380.67, -1882.67 }, { -1771.144279, -1906.467662 } }
local r0, r1, c0, c1 = math.huge, -math.huge, math.huge, -math.huge
for _, e in ipairs(ends) do
	local row, col = repro.tileOf(T, { x = e[1], y = e[2] })
	r0, r1, c0, c1 = math.min(r0, row), math.max(r1, row), math.min(c0, col), math.max(c1, col)
end
-- Each tile of the box the pack holds, with its ground (class 0) triangles; a tile of steep ground only has no start.
local tiles, listed = {}, 0
for row = r0, r1 do
	for col = c0, c1 do
		local tile = T.Get(MAP, row, col)
		if tile then
			listed = listed + 1
			T.Geometry(tile)
			local ground = {}
			for t = 0, tile.nt - 1 do
				if T.class(tile, t) == 0 then
					ground[#ground + 1] = t
				end
			end
			if #ground > 0 then
				tiles[#tiles + 1] = { row, col, ground }
			end
		end
	end
end
if #tiles == 0 then
	print(
		string.format(
			"barrens sweep: the %s holds no tile of rows %d-%d cols %d-%d, waits on the bake",
			source,
			r0,
			r1,
			c0,
			c1
		)
	)
	return
end

-- The centre of a random ground triangle of a random tile in the box.
local function anywhere()
	local pick = tiles[rng(1, #tiles)]
	local tile = T.Geometry(T.Get(MAP, pick[1], pick[2]))
	local t = pick[3][rng(1, #pick[3])]
	local x, y, z = 0, 0, 0
	for _, v in ipairs({ T.corners(tile, t) }) do
		local vx, vy, vz = T.vertex(tile, v)
		x, y, z = x + vx / 3, y + vy / 3, z + vz / 3
	end
	return { x = x / T.STEPS, y = y / T.STEPS, z = z }
end

local walks, none = 0, 0
for _ = 1, 40 do
	local p, q = anywhere(), anywhere()
	local walk = Mesh.Walk(MAP, p, q)
	if walk then
		walks = walks + 1
		local at = repro.uphill(ns, MAP, walk)
		assert(
			not at,
			at
				and string.format(
					"barrens walk %.1f, %.1f -> %.1f, %.1f climbs steep ground at %.1f, %.1f",
					p.x,
					p.y,
					q.x,
					q.y,
					at.x,
					at.y
				)
		)
	else
		none = none + 1
	end
end
print(
	string.format(
		"barrens sweep on the %s, %d of %d tiles in rows %d-%d cols %d-%d: %d walks, none up steep ground; %d without a walk",
		source,
		listed,
		(r1 - r0 + 1) * (c1 - c0 + 1),
		r0,
		r1,
		c0,
		c1,
		walks,
		none
	)
)
