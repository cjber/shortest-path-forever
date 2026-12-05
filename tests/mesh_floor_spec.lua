-- Routing/MeshFloor.lua on built stacked tiles: a balcony over a street, and a city of three floors joined by ramps.
-- Each case walks the player's (x, y) samples (UnitPosition has no height) and checks the floor chosen: by the band
-- when it names one, else by the floor the walk follows best, with the switch confirmed on a second re-check, doubt
-- where the walk cannot tell, and a replan after repeated doubt.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()

local now, air, swim = 0, false, false
_G.GetTime = function()
	return now
end
_G.IsFalling = function()
	return air
end
_G.IsSwimming = function()
	return swim
end
_G.InCombatLockdown = function()
	return false
end
_G.UnitOnTaxi = function()
	return false
end
ns.Init = function() end -- Band registers its ladder reset at login
assert(loadfile("Routing/Band.lua"))("SPF", ns)
local band, measured = nil, 0
ns.Band.Measure = function()
	measured = measured + 1
	return band
end
local replans = 0
ns.HasJourney = function()
	return true
end
ns.JourneySearch = {
	Replan = function()
		replans = replans + 1
	end,
}
ns.Mesh.after = function(fn)
	fn()
end
assert(loadfile("Routing/MeshFloor.lua"))("SPF", ns)
local Floor = ns.Floor

local ROW, COL, Q = 40, 40, 75 -- the tile, and the quad side in steps (5 yd)

-- Quads on a lattice of Q steps, a vertex shared wherever two quads meet at the same lattice point and height, so
-- surfaces at different heights over one spot stay apart and a ramp joins the floors it meets.
local function surfaces(spec)
	local tile = build.tile(ROW, COL)
	local vid = {}
	local function v(i, j, z)
		local iz = math.floor(z * 2 + 0.5)
		local key = i .. "," .. j .. "," .. iz
		if not vid[key] then
			tile.verts[#tile.verts + 1] = { 16 + i * Q, 16 + j * Q, iz }
			vid[key] = #tile.verts
		end
		return vid[key]
	end
	for _, s in ipairs(spec) do
		for i = s.i0, s.i1 - 1 do
			for j = s.j0, s.j1 - 1 do
				local a, b, c, d =
					v(i, j, s.z(i, j)),
					v(i + 1, j, s.z(i + 1, j)),
					v(i + 1, j + 1, s.z(i + 1, j + 1)),
					v(i, j + 1, s.z(i, j + 1))
				for _, tri in ipairs({ { a, b, d }, { b, c, d } }) do
					tile.tris[#tile.tris + 1] = tri
					tile.cls[#tile.cls + 1] = 0
					tile.piece[#tile.piece + 1] = 0
				end
			end
		end
	end
	return tile
end

local function flat(z)
	return function()
		return z
	end
end

-- World yards of lattice position (i, j) in quads.
local function at(i, j)
	return build.world(ROW, COL, 16 + i * Q, 16 + j * Q)
end

-- Samples along a polyline of quad positions, `step` yards apart, `dt` seconds apart.
local samples = 0
local function walk(map, points, step, dt)
	for k = 2, #points do
		local ax, ay = at(points[k - 1][1], points[k - 1][2])
		local bx, by = at(points[k][1], points[k][2])
		local n = math.max(1, math.ceil(math.sqrt((bx - ax) ^ 2 + (by - ay) ^ 2) / step))
		for s = (k == 2) and 0 or 1, n do
			now = now + dt
			samples = samples + 1
			Floor.Sample(map, ax + (bx - ax) * s / n, ay + (by - ay) * s / n)
		end
	end
end

-- Stands at quad position p for `seconds`, sampled each second as the travel clock does.
local function stand(map, p, seconds)
	local x, y = at(p[1], p[2])
	for _ = 1, seconds do
		now = now + 1
		Floor.Sample(map, x, y)
	end
end

local function height(map, p)
	local x, y = at(p[1], p[2])
	return Floor.Height(map, x, y)
end

local function expect(map, p, z, what)
	local got = height(map, p)
	assert(got and math.abs(got - z) < 0.01, string.format("%s: floor %s, want %.1f", what, tostring(got), z))
end

local function fresh()
	Floor.Forget()
	band, air, swim, replans = nil, false, false, 0
	now = now + 100
end

-- A balcony over a street ------------------------------------------------------------------------------------------
-- The street (z 0) runs i 0-40, j 0-5. A ramp (i 20-23, j 5-9) climbs off its edge to a landing (z 6, j 9-10) that
-- runs back over i 10-23 to the balcony (i 10-20, j 1-9), which overhangs the street at j 1-5.
local BALCONY = 1
do
	local ramp = function(_, j)
		return 6 * (j - 5) / 4
	end
	build.install(env, BALCONY, {
		[ROW * build.ROW + COL] = surfaces({
			{ i0 = 0, i1 = 40, j0 = 0, j1 = 5, z = flat(0) },
			{ i0 = 20, i1 = 23, j0 = 5, j1 = 9, z = ramp },
			{ i0 = 10, i1 = 23, j0 = 9, j1 = 10, z = flat(6) },
			{ i0 = 10, i1 = 20, j0 = 1, j1 = 9, z = flat(6) },
		}),
	})
end
local UNDER = { 15, 2.5 } -- under the balcony, over the street

-- Along the street to under the balcony: only the street holds the whole walk.
fresh()
walk(BALCONY, { { 2, 2.5 }, UNDER }, 0.7, 0.1)
stand(BALCONY, UNDER, 1)
expect(BALCONY, UNDER, 0, "street walk under the balcony")
assert(replans == 0, "a settled floor asked a replan")

-- Up the ramp, along the landing and out onto the balcony: only the balcony holds the climb.
fresh()
walk(BALCONY, { { 30, 2.5 }, { 21.5, 2.5 }, { 21.5, 9.5 }, { 15, 9.5 }, UNDER }, 0.7, 0.1)
stand(BALCONY, UNDER, 1)
expect(BALCONY, UNDER, 6, "climb onto the balcony")

-- A jump in place is not a floor change: the floor held before it holds after.
air = true
stand(BALCONY, UNDER, 2)
air = false
stand(BALCONY, UNDER, 2)
expect(BALCONY, UNDER, 6, "jump on the balcony")

-- Off the balcony's edge onto the street beside it, and back under it: the street holds the walk since the landing,
-- the balcony does not.
walk(BALCONY, { UNDER, { 15, 1.1 } }, 0.7, 0.1)
air = true
walk(BALCONY, { { 15, 1.1 }, { 15, 0.5 } }, 0.3, 0.1)
air = false
stand(BALCONY, { 15, 0.5 }, 1)
expect(BALCONY, { 15, 0.5 }, 0, "landed beside the balcony")
walk(BALCONY, { { 15, 0.5 }, UNDER }, 0.7, 0.1)
stand(BALCONY, UNDER, 1)
expect(BALCONY, UNDER, 0, "back under the balcony")

-- A fresh start under the balcony: the band names the floor at once.
fresh()
band = { lo = 5, hi = 7 }
stand(BALCONY, UNDER, 1)
expect(BALCONY, UNDER, 6, "band on the balcony")
fresh()
band = { lo = -1, hi = 1 }
stand(BALCONY, UNDER, 1)
expect(BALCONY, UNDER, 0, "band on the street")

-- Hysteresis: the band put you on the balcony after a street walk. Without it the street holds more of the walk, but
-- the switch waits for a second re-check that agrees.
fresh()
walk(BALCONY, { { 2, 2.5 }, UNDER }, 0.7, 0.1)
band = { lo = 5, hi = 7 }
stand(BALCONY, UNDER, 1)
expect(BALCONY, UNDER, 6, "band before the switch")
band = nil
stand(BALCONY, UNDER, 1)
expect(BALCONY, UNDER, 6, "one re-check does not switch")
stand(BALCONY, UNDER, 1)
expect(BALCONY, UNDER, 0, "a second agreeing re-check switches")

-- A band that holds no floor here is no measurement, and a fresh start nothing tells apart is doubt: no height, and
-- one replan once the doubt repeats.
fresh()
band = { lo = 100, hi = 101 }
stand(BALCONY, UNDER, 1)
assert(height(BALCONY, UNDER) == nil, "a band that holds no floor named one")
assert(replans == 0, "one doubtful re-check asked a replan")
stand(BALCONY, UNDER, 1)
assert(replans == 1, "repeated doubt asks a replan")
stand(BALCONY, UNDER, 3)
assert(replans == 1, "one doubt asked more than one replan")

-- The re-check runs once a second, weighing the band only where floors stack: 15 samples a tenth of a second apart
-- under the balcony re-check on the first and once a second after.
fresh()
measured = 0
walk(BALCONY, { { 12, 2.5 }, { 14, 2.5 } }, 0.7, 0.1)
assert(measured == 2, "re-checks in 1.5 s under the balcony: " .. measured)

-- A city of three floors ---------------------------------------------------------------------------------------------
-- Ground (z 0) over i 0-30, j 0-30. A ramp R1 (i 25-28, j 30-34) climbs off the ground's edge to the middle floor
-- (z 8, i 5-25, j 5-35, with a landing i 25-28, j 34-35), which overhangs the ground. A ramp R2 (i 1-5, j 6-9)
-- climbs off the middle floor's edge to the top floor (z 16): a walk at i 0-1, j 6-14, a bridge i 1-20, j 10-14 and
-- a plaza i 10-20, j 14-20, over both floors below.
local CITY = 2
do
	build.install(env, CITY, {
		[ROW * build.ROW + COL] = surfaces({
			{ i0 = 0, i1 = 30, j0 = 0, j1 = 30, z = flat(0) },
			{
				i0 = 25,
				i1 = 28,
				j0 = 30,
				j1 = 34,
				z = function(_, j)
					return (j - 30) * 2
				end,
			},
			{ i0 = 5, i1 = 25, j0 = 5, j1 = 35, z = flat(8) },
			{ i0 = 25, i1 = 28, j0 = 34, j1 = 35, z = flat(8) },
			{
				i0 = 1,
				i1 = 5,
				j0 = 6,
				j1 = 9,
				z = function(i)
					return 8 + (5 - i) * 2
				end,
			},
			{ i0 = 0, i1 = 1, j0 = 6, j1 = 14, z = flat(16) },
			{ i0 = 1, i1 = 20, j0 = 10, j1 = 14, z = flat(16) },
			{ i0 = 10, i1 = 20, j0 = 14, j1 = 20, z = flat(16) },
		}),
	})
end
local PLAZA = { 15, 15 } -- three floors stack here

fresh()
walk(CITY, { { 2, 2 }, PLAZA }, 0.7, 0.1)
stand(CITY, PLAZA, 1)
expect(CITY, PLAZA, 0, "city ground")

local UP_MIDDLE = { { 26.5, 25 }, { 26.5, 34.5 }, { 15, 34.5 }, PLAZA }
fresh()
walk(CITY, UP_MIDDLE, 0.7, 0.1)
stand(CITY, PLAZA, 1)
expect(CITY, PLAZA, 8, "city middle floor")

walk(CITY, { PLAZA, { 7, 7.5 }, { 2.5, 7.5 }, { 0.5, 7.5 }, { 0.5, 11.5 }, { 15, 11.5 }, PLAZA }, 0.7, 0.1)
stand(CITY, PLAZA, 1)
expect(CITY, PLAZA, 16, "city top floor")

-- Back and forth on the top floor past TRAIL samples: the ground and middle floor under it explain as many of them, so
-- the floor chosen stays. And the cost of a step over three stacked floors.
for _ = 1, 12 do
	walk(CITY, { { 15, 11.5 }, { 19.5, 19.5 }, { 10.5, 19.5 }, { 15, 11.5 } }, 0.7, 0.1)
end
local t0, n0 = os.clock(), samples
walk(CITY, { PLAZA, { 19.5, 15 } }, 0.7, 0.1)
local ms = (os.clock() - t0) * 1000 / (samples - n0)
expect(CITY, { 19.5, 15 }, 16, "top floor after a full trail")
print(string.format("mesh floor: a step over 3 stacked floors %.3f ms (LuaJIT)", ms))

-- The travel clock's own cadence without a journey: a sample a second, 7 yd apart at a run.
fresh()
walk(CITY, UP_MIDDLE, 7, 1)
stand(CITY, PLAZA, 1)
expect(CITY, PLAZA, 8, "city middle floor at one sample a second")

fresh()
band = { lo = 7, hi = 9 }
stand(CITY, PLAZA, 1)
expect(CITY, PLAZA, 8, "city band")

print("mesh floor: balcony and city cases pass")

-- A triangle key is one per (tile, triangle) however many triangles a tile has.
do
	local a = Floor.TriangleKey({ id = 400040 }, 65536)
	local b = Floor.TriangleKey({ id = 400041 }, 0)
	assert(a ~= b and a ~= Floor.TriangleKey({ id = 400040 }, 0), "triangle keys collide past 65535 triangles")
	print("mesh floor: triangle keys hold past 65535 triangles")
end
