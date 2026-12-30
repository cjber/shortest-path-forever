-- A walk's surfaces determine which hostile towns it crosses.
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns = driver.ns
for _, file in ipairs({
	"Data/Taxi.lua",
	"Data/Routes.lua",
	"Data/Transports.lua",
	"Data/Zones.lua",
	"Data/ZoneCells.lua",
	"Data/TownAreas.lua",
	"Data/Walks.lua",
	"Data/WalkZones.lua",
	"Routing/PathGrid.lua",
	"Routing/Path.lua",
	"Routing/PathJobs.lua",
}) do
	driver.load(file)
end
assert(loadfile("tools/load_nav.lua"))(1, nil, driver.env, true)
ns.faction, ns.zoneAt = "Alliance", ns.Hazards.ZoneAt
driver.env.C_Map.GetMapInfo = function(id)
	return { name = ns.ZoneNames[id] }
end

local function point(x, y, z)
	return { map = 1, x = x, y = y, z = z }
end

local Path, Hazards = ns.Path, ns.Hazards
local from, to = point(-5680, -2420), point(-5290, -2360)
local hz = Hazards.Profile(from, to)
local post = ns.TaxiNodes[30]

-- The walk between the lower lift landings also has a baked price. Neither landing is on the mesa.
do
	local a, b = ns.Docks[1002].walk, ns.Docks[1004].walk
	local key = "dock1002 dock1004"
	local plan = ns.Planner.Plan({
		from = a,
		to = b,
		now = 0,
		walkSpeed = 7,
		faction = ns.faction,
		docks = { [1002] = ns.Docks[1002], [1004] = ns.Docks[1004] },
		walks = {
			{ from = a, to = a, cost = 0 },
			{ from = b, to = b, cost = 0 },
			{ from = a, to = b, cost = false },
		},
		baked = { [1] = { [key] = ns.Walks[1][key] } },
		bakedZones = ns.WalkZones,
		hazards = hz,
	})
	local baked = ns.Planner.BakedYards(ns.Walks[1][key], false)
	assert(plan.legs[1].yards == baked, ("lower landings %.2f yd, plain %.2f yd"):format(plan.legs[1].yards, baked))
	assert(hz.Segment(1, a.x, a.y, b.x, b.y, nil, a.z, b.z) == 1, "lower landings without baked shares")
	assert(Hazards.Profile(a, b).Point(1, post.x, post.y, post.z) == 6, "ending below town cannot exempt the mesa")
end

local function walk(a, b)
	assert(not hz.ConnectorWalk(a, b), "a short connector skips hazard pricing")
	local points, yards = Path.FindSync(1, a, b, nil, hz)
	assert(points, yards)
	local notes = Hazards.Notes(hz, { from = a, to = b }, points)
	local worst = 1
	for _, p in ipairs(points) do
		worst = math.max(worst, hz.Point(1, p.x, p.y, assert(p.z or p.ground)))
	end
	return yards, worst, notes and table.concat(notes, ", ") or ""
end

-- Neither endpoint supplies a player height. The chosen walk supplies both ends' ground.
local _, plain = Path.FindSync(1, from, to)
local yards, canyonFactor, canyonNote = walk(from, to)
local _, mesaFactor, mesaNote = walk(point(-5490, -2470), point(-5420, -2270))
assert(mesaFactor == 6 and mesaNote == ns.L["Hostile town: %s"]:format("Freewind Post"), mesaNote)
assert(
	math.abs(yards - plain) < 1e-6 and canyonFactor == 1 and canyonNote == "",
	("canyon %.2f yd, plain %.2f yd, factor %d, %s"):format(yards, plain, canyonFactor, canyonNote)
)
assert(math.abs(Path.FindManySync(1, to, { from }, nil, true, hz)[1] - plain) < 1e-6, "reverse canyon walk")

-- A capital uses the client's zone instead of a town mask. These two surfaces share a cell at Thunder Bluff.
local Grid, x, y = ns.PathGrid, -1373, -28
local st = Grid.State(1)
local k, cell = Grid.locate(st, x, y)
assert(Grid.grid(st, k))
local floor = Grid.surface(st, k, cell, 3)
local low, high = st.z[k][cell + 1], st.z[k][floor + 1]
local _, under, belowNote = walk(point(-1440, 210), point(x, y, low))
local _, above, upperNote = walk(point(-1028, -28), point(x, y, high))
assert(under == 1 and belowNote == "", "ground below Thunder Bluff")
assert(above == 6 and upperNote == ns.L["Hostile town: %s"]:format("Thunder Bluff"), "Thunder Bluff upper level")
local costs = st.hazards.cell[k]
assert(costs[cell] == 1 and costs[floor] == 6, "the two surfaces keep separate prices")

-- Price and name the actual surfaces of a street walk, even when a short connector skips detour search.
local function street(name, a, b)
	local points = assert(Path.FindSync(1, a, b, nil, hz))
	local notes = Hazards.Notes(hz, { from = a, to = b }, points)
	local price = hz.Point(1, a.x, a.y, a.z)
	local note = notes and table.concat(notes, ", ") or ""
	assert(price == 6 and note == ns.L["Hostile town: %s"]:format(name), ("%s walk: %dx, %q"):format(name, price, note))
	local shares = Hazards.Shares(1, a.x, a.y, b.x, b.y)
	for _, baked in ipairs({ false, shares }) do
		local factor = hz.Segment(1, a.x, a.y, b.x, b.y, baked or nil, a.z, b.z)
		assert(factor == 6, ("%s %s segment: %gx"):format(name, baked and "baked" or "sampled", factor))
	end
end

-- Street cells on the shipped walking map, from the west lift towards the middle of Thunder Bluff.
local streetStart, streetEnd = point(-1285.57, 155.22, 130), point(-1301.49, 35.82, 130)
street("Thunder Bluff", streetStart, streetEnd)
assert(not Hazards.Profile(streetStart, to).zones[1456], "starting in the street exempts Thunder Bluff")
assert(not Hazards.Profile(from, streetEnd).zones[1456], "ending in the street exempts Thunder Bluff")
-- Orgrimmar Grunts 11794 and 3389 in the Cleft of Shadow, and 7943 on the upper ledge (classic-db).
street("Orgrimmar", point(1817.08, -4357.14, -9.81641), point(1775.07, -4319.91, -7.87855))
assert(hz.Point(1, 1668.56, -4323.66, 61.3295 + 45) == 6, "upper ledge")
-- Undercity Guardian 34105 stands above the city at the lift doors.
assert(hz.Point(0, 1600.24, 276.667, 55.3257) == 6, "Undercity lift")

-- The Freewind Braves below the mesa guard their own approaches. Standing below the flight master misses them.
local guard = point(-5556.15, -2343.81, -43.9552) -- classic-db 21481
assert(hz.Point(1, guard.x, guard.y, guard.z) == 6 and hz.Point(1, post.x, post.y, guard.z) == 1, "lower guard")
assert(hz.Chord(1, guard.x, guard.y, guard.x, guard.y, guard.z, guard.z) == 6, "lower guard chord")
-- Both ends of this stretch lie outside the 18 yards that guard 21480 watches, and its middle passes within 10.
local passing = { point(-5419.98, -2547.71, -48), point(-5419.98, -2516.71, -48) }
assert(hz.Point(1, -5419.98, -2547.71, -48) == 1 and hz.Point(1, -5419.98, -2516.71, -48) == 1, "ends clear of a guard")
local passed = Hazards.Notes(hz, { from = passing[1], to = passing[2] }, passing)
assert(passed and passed[1] == ns.L["Hostile town: %s"]:format("Freewind Post"), "a guard between two samples is named")
assert(hz.Chord(1, -5419.98, -2547.71, -5419.98, -2516.71, -48, -48) > 1, "a guard between two samples is charged")
local approach = point(-5632.87, -2472.27, 15.1277) -- classic-db 21472
assert(hz.Chord(1, approach.x, approach.y, approach.x, approach.y, approach.z, approach.z) == 6, "mesa approach")
assert(Hazards.Profile(from, approach).Point(1, post.x, post.y, post.z) == 1, "ending on the approach exempts town")
-- The highest defender is Cliffwatcher Longhorn (classic-db 21336).
local top = 135.0237 -- 45 yards above z 90.0237
assert(hz.Point(1, post.x, post.y, top) == 6 and hz.Point(1, post.x, post.y, top + 0.01) == 1, "above")
assert(hz.Point(1, post.x, post.y) == 6, "an unknown height cannot rule out the town")

local camp = ns.TaxiNodes[3203]
assert(hz.Point(camp.map, camp.x, camp.y, camp.z + 100) == 6, "no spawn evidence keeps the whole town charged")
-- A journey can start under the mesa before the floor is known. Once it is, the town above is charged.
do
	local height
	ns.Floor = {
		Sample = function() end,
		Height = function()
			return height
		end,
		Band = function() end,
		Landing = function() end,
		Split = function()
			return height == nil and true or false
		end,
	}
	ns.JourneyPosition = function()
		return post.x, post.y, nil, 1
	end
	local profile
	local set = ns.JourneySearch.Walks.SetHazards
	ns.JourneySearch.Walks.SetHazards = function(hazards)
		profile = hazards
		return set(hazards)
	end
	local Search = ns.JourneySearch
	Search.Start(to, nil, { index = 1 }, function() end)
	assert(profile.Point(1, post.x, post.y, post.z) == 1, "an unknown floor may be the town's own")
	height = -48
	Search.Poll()
	assert(profile.Point(1, post.x, post.y, post.z) == 6, "a start found to be under the town leaves it charged")
	Search.Reset()
	ns.Floor, ns.JourneySearch.Walks.SetHazards = nil, set
end
ns.faction = "Horde"
local horde = Hazards.Profile(from, to)
-- Darnassus has no flight master. Ironforge has Coldmine Explorers high above the city (classic-db 191203).
assert(horde.Point(1, 9673.33, 2537.53, 1360.08) == 6 and horde.Point(1, 9673.33, 2537.53, 1200) == 1, "Darnassus")
assert(horde.Point(0, -4958.26, -1264.67, 717.511) == 6 and horde.Point(0, -4958.26, -1264.67, 610) == 1, "Ironforge")
-- Stormwind City Guard 79864 and the civilians at Thalanaar.
assert(horde.Point(0, -9095.62, 422.026, 92.0445 - 45) == 6, "Stormwind lower limit")
local thalanaar = ns.TaxiNodes[31]
assert(horde.Point(1, thalanaar.x, thalanaar.y, thalanaar.z - 100) == 6, "civilians alone cannot set a span")
-- The flight point in Lakeshire uses a circle. Descending through its lower limit clips half this chord.
local lake = ns.TaxiNodes[5]
local clipped = horde.Chord(0, lake.x, lake.y, lake.x + 10, lake.y, 32.44, 12.44)
assert(math.abs(clipped - 3.5) < 1e-6, ("Lakeshire descending chord: %gx"):format(clipped))
print("hostile_height_spec: ok")
