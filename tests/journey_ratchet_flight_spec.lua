-- The flight detour allowance buys a flight only where it replaces walking. Beside Ratchet's flight master every short
-- journey is a walk, however much allowance is set, while one whose flight saves walking still flies (#1698).
-- Real Journey and nav data, with only map 1's terrain loaded.
local FILES = {
	"Data/Routes.lua",
	"Data/Transports.lua",
	"Data/Taxi.lua",
	"Data/Portals.lua",
	"Data/Walks.lua",
	"Data/TownAreas.lua",
	"Data/Zones.lua",
	"Data/ZoneCells.lua",
	"Data/WalkZones.lua",
	"Data/RoadCells.lua",
	"Data/RoadEdges.lua",
	"Routing/PathCeiling.lua",
	"Routing/PathGrid.lua",
	"Routing/Path.lua",
	"Routing/PathJobs.lua",
}

local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns = driver.ns
for _, file in ipairs(FILES) do
	driver.load(file)
end
assert(loadfile("tools/load_nav.lua"))(1, ".", driver.env, true)

ns.faction, ns.level = "Horde", 15
ns.db.avoidHighZones, ns.db.followRoads = true, true
ns.db.roadDetour, ns.db.flightAllowance = 50, 5
ns.known = {}
for id in pairs(ns.TaxiNodes) do
	ns.known[id] = true
end
-- The zone of a point: the smallest Data/Zones.lua box holding it.
ns.zoneAt = function(map, x, y)
	local best, size
	for id, zone in pairs(ns.Zones) do
		if zone.map == map and x >= zone.minX and x <= zone.maxX and y >= zone.minY and y <= zone.maxY then
			local area = (zone.maxX - zone.minX) * (zone.maxY - zone.minY)
			if not size or area < size then
				best, size = id, area
			end
		end
	end
	return best
end
local nextFrame
ns.Path.after = function(fn)
	nextFrame = fn
end

local ratchet = { map = 1, x = -892, y = -3770, z = 12 }

local function journey(to)
	driver.move(ratchet)
	driver.begin(ratchet, to)
	local frames = 0
	while nextFrame do
		local fn = nextFrame
		nextFrame = nil
		frames = frames + 1
		fn()
		driver.update(1 / 60)
		assert(frames < 20000, "Ratchet journey did not settle")
	end
	local plan = assert(ns.JourneyPlan(), "a reachable journey")
	ns.ClearJourney()
	return plan
end

local function modes(plan)
	local list = {}
	for _, leg in ipairs(plan.legs) do
		list[#list + 1] = leg.mode
	end
	return table.concat(list, ",")
end

for _, goal in ipairs({ { -1000, -3800 }, { -1450, -3850 }, { -400, -3650 } }) do
	local plan = journey({ map = 1, x = goal[1], y = goal[2] })
	assert(#plan.legs == 1 and plan.legs[1].mode == "walk", ("a short journey walks, not %s"):format(modes(plan)))
	assert(not plan.preferred, "no flight detour replaces a walk this short")
end

-- Toward the Crossroads a flight walks less than the direct walk but arrives later: what the allowance is for.
local plan = journey({ map = 1, x = -620, y = -3060 })
assert(plan.preferred and modes(plan):find("flight"), "the allowance still buys a flight, got " .. modes(plan))

print("journey_ratchet_flight_spec: the allowance never adds walking: ok")
