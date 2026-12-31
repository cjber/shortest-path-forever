-- The client's highlight areas leave gaps between zones, where it names only the continent for a spot well inside a
-- zone's map (#1881: Badlands 42.1, 28.9). The map the spot was named on stands there, and nowhere else.
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns, env = driver.ns, driver.env
local vector = env.CreateVector2D
local WORLD, CONTINENT, BADLANDS, LOCH_MODAN = 0, 1415, 1418, 1432
local mapType = env.Enum.UIMapType
mapType.Zone, mapType.Dungeon, mapType.Micro = 3, 4, 5

-- Each map's box in world yards. The two zones' boxes overlap, as the client's do; `named` is where the client's hit
-- test names a zone, and the rest of the continent is the gap.
local maps = {
	[947] = { name = "Azeroth", mapType = 1, left = 40000, top = 40000, size = 80000 },
	[CONTINENT] = { name = "Eastern Kingdoms", mapType = 2, left = 20000, top = 20000, size = 40000 },
	[BADLANDS] = { name = "Badlands", mapType = 3, left = 0, top = 0, size = 2000 },
	[LOCH_MODAN] = { name = "Loch Modan", mapType = 3, left = 0, top = 1500, size = 2000 },
}
local function named(x)
	return x > -200 and LOCH_MODAN or x < -1000 and BADLANDS or nil
end
env.C_Map.GetMapInfo = function(id)
	local map = maps[id]
	return map and { mapID = id, name = map.name, mapType = map.mapType }
end
env.C_Map.GetWorldPosFromMapPos = function(id, at)
	local map = maps[id]
	return WORLD, vector(map.top - at.y * map.size, map.left - at.x * map.size)
end
env.C_Map.GetMapPosFromWorldPos = function(_, world, override)
	local id = override or CONTINENT
	local map = maps[id]
	if not map then
		return nil
	end
	return id, vector((map.left - world.y) / map.size, (map.top - world.x) / map.size)
end
env.C_Map.GetMapInfoAtPosition = function(id, _, y)
	local map = maps[id]
	return env.C_Map.GetMapInfo(named(map.top - y * map.size) or id)
end
env.ForeverCore.Register = function()
	return ns.core
end
env.hooksecurefunc = function(target, key, hook)
	local original = target[key]
	target[key] = function(...)
		original(...)
		hook(...)
	end
end
local due = {}
env.C_Timer = {
	After = function(_, fn)
		due[#due + 1] = fn
	end,
}
local init = ns.Init
driver.load("Core/Core.lua")
ns.Init = init
for _, file in ipairs({ "UI/Looks.lua", "Core/APIInput.lua", "Core/APIStops.lua", "Core/API.lua" }) do
	driver.load(file)
end
ns.WakeTravel = function() end
local notices = {}
ns.Notice = function(message)
	notices[#notices + 1] = message
end
driver.move({ map = WORLD, x = -1500, y = -800 })

local function equal(actual, expected, label)
	assert(actual == expected, label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
end
local function near(actual, expected, label)
	assert(math.abs(actual - expected) < 1e-6, label .. ": expected " .. expected .. ", got " .. tostring(actual))
end
local X, Y = 0.421, 0.289
-- The same spot on the continent's map.
local CX, CY = (20000 + X * 2000) / 40000, (20000 + Y * 2000) / 40000

-- The zone map's spot is accepted and stands on that zone.
driver.load("Journey/Resume.lua")
assert(ns.JourneyToMapPoint(BADLANDS, X, Y), "a spot on a zone's map is planned where the client names no zone")
driver.path.settle()
local function onBadlands(point, label)
	local at = assert(ns.Locate(point), label)
	equal(at.uiMap, BADLANDS, label .. " is on the zone")
	equal(at.zone, "Badlands", label .. " is named for it")
	near(at.x, X, label .. " keeps x")
	near(at.y, Y, label .. " keeps y")
end
onBadlands(ns.JourneyGoal(), "the goal")
equal(ns.JourneyInfo(), "Journey to Badlands", "the title names the zone")
local plan = assert(ns.JourneyPlan(), "the journey is planned")
local leg = plan.legs[#plan.legs]
onBadlands(leg.to, "the last leg's end")
local line = ns.PlanContext.LegPoints(leg)
onBadlands(line[#line], "the last leg's line")
local preview = ns.Planner.WalkPoints(plan.legs[1].from, leg.to)
onBadlands(preview[#preview], "the line drawn before the walk is found")

-- A reload keeps the zone with the journey.
local kept = ns.charDB.journey
ns.ClearJourney()
ns.charDB.journey = kept
driver.load("Journey/Resume.lua")
driver.fire("PLAYER_ENTERING_WORLD")
for _, fn in ipairs(due) do
	fn()
end
onBadlands(assert(ns.JourneyGoal(), "the journey resumes"), "the resumed goal")
ns.ClearJourney()

-- The same spot clicked on the continent's or the world's map is still on no zone.
for _, click in ipairs({ { CONTINENT, CX, CY }, { 947, (40000 + X * 2000) / 80000, (40000 + Y * 2000) / 80000 } }) do
	notices = {}
	assert(not ns.JourneyToMapPoint(click[1], click[2], click[3]), "map " .. click[1] .. " names no zone there")
	equal(notices[1], "no journey can be planned to that spot.", "and the refusal is said")
	assert(not ns.HasJourney(), "and nothing starts")
end

-- Where the client names a zone, that zone wins over the map clicked.
local over = assert(ns.WorldPoint(BADLANDS, 0.5, 0.05))
equal(ns.Locate(over).uiMap, LOCH_MODAN, "a click on the Badlands map in Loch Modan is in Loch Modan")
-- A source map the point does not lie on names nothing.
local off = { map = WORLD, x = -500, y = 5000, uiMapID = BADLANDS }
equal(ns.Locate(off).uiMap, CONTINENT, "a point off its source map stays on the continent")

-- The API reads a place back on the zone it was sent for, and a continent's place on the continent.
local place = assert(ns.APIInput.Place(ns.APIInput.Point(BADLANDS, X, Y)))
equal(place.map, BADLANDS, "a zone's place reads back on the zone")
near(place.x, X, "with its x")
near(place.y, Y, "and its y")
equal(ns.APIInput.Place(ns.APIInput.Point(CONTINENT, CX, CY)).map, CONTINENT, "a continent's place stays on it")

-- The goal's own zone costs nothing extra to walk in, wherever in it the goal stands.
ns.Zones = { [BADLANDS] = { low = 35, high = 45, map = WORLD, minX = -2000, maxX = 0, minY = -2000, maxY = 0 } }
ns.db.avoidHighZones, ns.level = true, 10
local goal = assert(ns.WorldPoint(BADLANDS, X, Y))
local start = { map = WORLD, x = 1000, y = 0 }
assert(not ns.Hazards.Profile(start, goal).zones[BADLANDS], "the goal's zone is not avoided")
assert(ns.Hazards.Profile(start, start).zones[BADLANDS], "another journey still avoids it")
print("zone fallback: ok")
