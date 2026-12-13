-- Walks keep away from zones far above your level and from the other faction's towns (Journey/Hazards.lua): the
-- profile's costs, the walking search going round them on the shipped maps, baked walks weighed the same way, and the
-- lines a journey's walk shows.
local strings = {}
assert(loadfile("Locales/enUS.lua"))("ShortestPathForever", strings)
local L = strings.L

local function near(actual, expected, what)
	assert(math.abs(actual - expected) < 1e-6, string.format("%s: %s, expected %s", what, actual, expected))
end

-- The client a profile asks: your level and side, zone names, and a frame for PLAYER_LEVEL_UP.
local level, faction, created = 10, "Alliance", {}
local env = setmetatable({
	UnitLevel = function()
		return level
	end,
	UnitFactionGroup = function()
		return faction
	end,
	C_Map = {
		GetMapInfo = function(id)
			return { name = "Zone " .. id }
		end,
	},
	CreateFrame = function()
		local frame = {}
		frame.RegisterEvent = function() end
		function frame:SetScript(_, fn)
			self.OnEvent = fn
		end
		created[#created + 1] = frame
		return frame
	end,
}, { __index = _G })

-- A strip of zones along x, 2000 yards deep: 100 (levels 1-10) west of x = 0, 200 (18-30) up to x = 1000, 300
-- (13-20) up to 2000 and a Horde capital beyond.
local policy = 0
local journey = false
local ns = {
	L = L,
	db = { avoidHighZones = true },
	charDB = {},
	Init = function(fn)
		fn()
	end,
	HasJourney = function()
		return journey
	end,
	TravelPolicyChanged = function()
		policy = policy + 1
	end,
	ZoneMap = function(map, x, y)
		if map == 2 then
			return 500
		end
		if map ~= 1 or math.abs(y) > 1000 then
			return nil
		end
		return x < 0 and 100 or x < 1000 and 200 or x < 2000 and 300 or 400
	end,
}
ns.Zones = {
	[100] = { low = 1, high = 10, map = 1, minX = -1000, minY = -1000, maxX = 0, maxY = 1000 },
	[200] = { low = 18, high = 30, map = 1, minX = 0, minY = -1000, maxX = 1000, maxY = 1000 },
	[300] = { low = 13, high = 20, map = 1, minX = 1000, minY = -1000, maxX = 2000, maxY = 1000 },
	[400] = { city = "Horde", map = 1, minX = 2000, minY = -1000, maxX = 3000, maxY = 1000 },
}
-- 1 is a Horde town on its own; 2 shares its spot with 3, an Alliance flight master, like Booty Bay's two.
ns.TaxiNodes = {
	[1] = { map = 1, x = -500, y = 500, name = "Crossroads, The Barrens", faction = "Horde" },
	[2] = { map = 1, x = -500, y = -500, name = "Booty Bay, Stranglethorn", faction = "Horde" },
	[3] = { map = 1, x = -450, y = -500, name = "Booty Bay, Stranglethorn", faction = "Alliance" },
	[4] = { map = 1, x = -800, y = 0, name = "Goldshire", faction = "Alliance" },
}
ns.Docks = { [1] = { map = 1, x = 5000, y = 5000, walk = { map = 1, x = 5010, y = 5000 } } }
ns.TaxiName = function(id)
	return ns.TaxiNodes[id].name
end
setfenv(assert(loadfile("Journey/Hazards.lua")), env)("ShortestPathForever", ns)
local Hazards = ns.Hazards

do
	local west, east = { map = 1, x = -900, y = 0 }, { map = 1, x = -100, y = 0 }
	local profile = Hazards.Profile(west, east)
	near(profile.zones[200], 13 / 3, "zone eight levels above the player")
	assert(not profile.zones[300] and not profile.zones[100], "below the gap is free")
	assert(profile.zones[400] == 6, "the other faction's capital")
	-- One hostile town: the Horde flight master with no Alliance one beside it. Your own side's are never towns.
	assert(#profile.towns == 1 and profile.towns[1].id == 1, "a shared town is no hostile town")
	near(profile.Point(1, 500, 0), 13 / 3, "inside the avoided zone")
	near(profile.Point(1, 1500, 0), 1, "a zone not far enough above")
	near(profile.Point(1, -500, 450), 6, "inside a hostile town")
	near(profile.Point(1, -500, -500), 1, "a shared town")
	near(profile.Point(1, 2500, 0), 6, "a hostile capital")
	near(profile.Point(2, 500, 0), 1, "another continent")
	near(profile.Chord(1, -700, 500, -300, 500), 1 + 0.75 * 5, "300 of its 400 yards in the town")
	near(profile.Chord(1, -700, 200, -300, 200), 1, "a walk past it")
	assert(profile.Near(1, -400, 600, -300, 700) and not profile.Near(1, 0, 0, 100, 100), "a town near a box")
	-- A cluster whose box holds nothing the profile charges for is walked without reading a cell's factor.
	assert(profile.Charged(1, -600, 400, -400, 600), "a box with the town in it")
	assert(profile.Charged(1, 0, 0, 100, 100), "a box inside the avoided zone")
	assert(not profile.Charged(1, -900, -900, -800, -800), "a box in the zone the journey keeps")
	-- A straight walk half in the avoided zone weighs about half way between 1 and its factor.
	local half = profile.Segment(1, -500, 0, 500, 0)
	assert(half > 2.5 and half < 2.85, half)
	near(profile.Segment(1, -900, -900, -800, -900), 1, "a walk near no hazard")
	assert(
		profile.ConnectorWalk({ map = 1, x = -700, y = 0 }, { map = 1, x = -600, y = 0 }),
		"short walks beside a flight master are connectors"
	)
	assert(
		profile.ConnectorWalk({ map = 1, x = 5010, y = 5000 }, { map = 1, x = 5110, y = 5000 }),
		"short walks beside a dock's walking point are connectors"
	)
	assert(
		not profile.ConnectorWalk({ map = 1, x = -700, y = 0 }, { map = 1, x = -490, y = 0 }),
		"over 200 yards is not a connector"
	)
	assert(
		not profile.ConnectorWalk({ map = 1, x = -700, y = 0 }, { map = 2, x = -650, y = 0 }),
		"connectors stay on one map"
	)
	-- Follow roads is part of the profile: a separate cache key and the flag the walking search reads.
	assert(not profile.roads, "roads are off by default")
	ns.db.followRoads = true
	local withRoads = Hazards.Profile(west, east)
	assert(withRoads.roads == true and withRoads.key ~= profile.key, "a road search is keyed apart")
	assert(withRoads.roadFactor == 1.5, "missing saved allowance preserves the old 1.5 factor")
	ns.db.roadDetour = 200
	local stronger = Hazards.Profile(west, east)
	assert(stronger.roadFactor == 3 and stronger.key ~= withRoads.key, "the allowance invalidates cost caches")
	ns.db.roadDetour = 0
	assert(Hazards.Profile(west, east).roadFactor == 1, "zero gives no road preference")
	for _, invalid in ipairs({ false, "bad", 0 / 0 }) do
		ns.db.roadDetour = invalid
		assert(Hazards.Profile(west, east).roadFactor == 1.5, "invalid saves retain the default")
	end
	ns.db.roadDetour = math.huge
	assert(Hazards.Profile(west, east).roadFactor == 3, "out-of-range saves cannot create infinite costs")
	ns.db.followRoads = false
	local roadsOff = Hazards.Profile(west, east)
	ns.db.roadDetour = 0
	assert(Hazards.Profile(west, east).key == roadsOff.key, "the allowance has no effect with Follow roads off")
	ns.db.roadDetour = nil

	ns.db.flightAllowance = 3
	local withFlight = Hazards.Profile(west, east)
	assert(withFlight.flightAllowance == 3 and withFlight.key ~= roadsOff.key, "flight allowance invalidates plans")
	ns.db.flightAllowance = 0
	assert(Hazards.Profile(west, east).key == roadsOff.key, "zero restores the default policy")
	ns.db.flightAllowance = nil

	-- Where the journey starts or ends is never avoided: a goal in the high zone, or in the town.
	profile = Hazards.Profile(west, { map = 1, x = 500, y = 0 })
	assert(not profile.zones[200], "the goal's zone")
	near(profile.Point(1, 500, 0), 1, "the goal's zone costs nothing extra")
	profile = Hazards.Profile(west, { map = 1, x = -510, y = 480 })
	assert(profile.towns[1].exempt, "the goal's town")
	near(profile.Point(1, -500, 450), 1, "the goal's town costs nothing extra")
	local exemptKey = profile.key
	profile = Hazards.Profile(west, east)
	assert(profile.key ~= exemptKey, "the exemptions are part of the costs")

	-- A level-up that changes a zone's graded factor invalidates the cache key; one that changes no factor keeps it.
	level = 11
	local eleven = Hazards.Profile(west, east)
	level = 12
	local twelve = Hazards.Profile(west, east)
	assert(twelve.zones[200] < eleven.zones[200], "closer to the zone's level lowers its cost")
	assert(twelve.key ~= eleven.key, "a changed zone factor invalidates cached searches")
	level = 14
	local fourteen = Hazards.Profile(west, east)
	local atGap = fourteen.Point(1, 500, 0)
	near(atGap, 1, "four levels above starts at the base cost")
	assert(atGap < twelve.zones[200], "four levels above costs less than six levels above")
	level = 15
	local grown = Hazards.Profile(west, east)
	near(grown.Point(1, 500, 0), 1, "three levels above costs nothing extra")
	assert(grown.key == fourteen.key, "at and below the gap the cost is the same")
	level = 16
	assert(Hazards.Profile(west, east).key == grown.key, "a level-up that changes no zone factor keeps every search")
	level = 8
	local plus10 = Hazards.Profile(west, east)
	level = 6
	local plus12 = Hazards.Profile(west, east)
	level = 4
	local plus14 = Hazards.Profile(west, east)
	assert(plus12.zones[200] > 4, "twelve levels above is well above the old flat cost")
	near(plus12.zones[200], 6, "the ceiling is 6x: a higher one floods the walking search")
	assert(atGap < plus12.zones[200], "a zone 4 levels above costs less than one 12 levels above")
	assert(plus10.zones[200] == plus12.zones[200], "the cap starts at ten levels above")
	assert(plus14.zones[200] == plus12.zones[200], "factor caps once deep in skull range")
	-- A walk into a high-level goal zone is charged by the same graded factor.
	level = 13
	local mildDirect = Hazards.Profile(west, { map = 1, x = 500, y = 0 })
	level = 6
	local deadlyDirect = Hazards.Profile(west, { map = 1, x = 500, y = 0 })
	assert(
		mildDirect.Charge(1, -500, 0, 500, 0) < deadlyDirect.Charge(1, -500, 0, 500, 0),
		"direct walk into a +5 goal zone costs less than into a +12 goal zone"
	)
	-- Every walk into the goal from outside its zone crosses the same ground at the least, however it approaches.
	assert(
		deadlyDirect.Charge(1, -500, 0, 500, 0) > 0
			and deadlyDirect.Charge(1, -500, 0, 500, 0) == deadlyDirect.Charge(1, -300, 50, 500, 0),
		"a walk into the goal pays the same from any origin outside its zone"
	)
	assert(mildDirect.key ~= deadlyDirect.key, "different goal-zone factors produce distinct cache keys")
	level = 10
	ns.db.avoidHighZones = false
	local off = Hazards.Profile(west, east)
	assert(not off.zones[200] and off.zones[400] and #off.towns == 1, "the setting is only about zones")
	ns.db.avoidHighZones = true

	-- The lines under a walk: towns it passes, avoided zones it crosses, and avoided zones the straight way crossed that
	-- it went round. A town where the journey ends is still named.
	local hz = Hazards.Profile(west, { map = 1, x = 1500, y = 0 })
	local leg = { from = west, to = { map = 1, x = 1500, y = 0 } }
	local through = { west, { map = 1, x = -500, y = 500 }, { map = 1, x = 1500, y = 0 } }
	local notes = Hazards.Notes(hz, leg, through)
	assert(notes and #notes == 2, notes and table.concat(notes, " | "))
	assert(notes[1] == L["Hostile town: %s"]:format("Crossroads"), notes[1])
	assert(notes[2] == L["Crosses %s (level %s)"]:format("Zone 200", "18-30"), notes[2])
	local around = { west, { map = 1, x = -100, y = 2000 }, { map = 1, x = 1500, y = 2000 }, leg.to }
	notes = Hazards.Notes(hz, leg, around)
	assert(
		notes and #notes == 1 and notes[1] == L["Avoids %s (level %s)"]:format("Zone 200", "18-30"),
		notes and notes[1]
	)
	assert(not Hazards.Notes(hz, { from = west, to = east }, { west, east }), "nothing to say")
	assert(not Hazards.Notes(nil, leg, through), "no profile")
	local town = { map = 1, x = -500, y = 520 }
	hz = Hazards.Profile(west, town)
	notes = Hazards.Notes(hz, { from = west, to = town }, { west, town })
	assert(notes and notes[1] == L["Hostile town: %s"]:format("Crossroads"), "the goal's own town is still named")
	local capital = { map = 1, x = 2500, y = 0 }
	hz = Hazards.Profile({ map = 1, x = 1500, y = 0 }, capital)
	notes = Hazards.Notes(
		hz,
		{ from = { map = 1, x = 1500, y = 0 }, to = capital },
		{ { map = 1, x = 1500, y = 0 }, capital }
	)
	assert(notes and notes[1] == L["Hostile town: %s"]:format("Zone 400"), "a hostile capital, even as the goal")
	-- A level-up plans again during a journey, before UnitLevel has caught up.
	local events = created[1]
	events:OnEvent("PLAYER_LEVEL_UP", 11)
	assert(policy == 0, "no journey, no replan")
	journey = true
	events:OnEvent("PLAYER_LEVEL_UP", 15)
	assert(policy == 1 and Hazards.Level() == 15, "plans again for the new level")
	assert(not Hazards.Profile(west, east).zones[200], "the event's level counts")
	ns.db.avoidHighZones = false
	events:OnEvent("PLAYER_LEVEL_UP", 16)
	assert(policy == 1, "with the setting off a level-up changes nothing")
	ns.db.avoidHighZones, journey = true, false
	level = 10
	-- The level a profile plans for never drops below the last level-up's.
	assert(Hazards.Level() == 16)

	-- #895: level 21 standing in a level 35-45 zone the origin never named. The zone it is physically inside is
	-- exempt, while a hostile town inside it is still charged.
	level = 21
	ns.Zones[500] = { low = 35, high = 45, map = 2, minX = -1000, minY = -1000, maxX = 1000, maxY = 1000 }
	ns.TaxiNodes[6] = { map = 2, x = -500, y = 500, name = "Camp, High Zone", faction = "Horde" }
	local inside = Hazards.Profile(west, east, { map = 2, x = -500, y = 0 })
	assert(not inside.zones[500], "the zone the character stands in is never charged")
	near(inside.Point(2, -500, 0), 1, "the standing zone costs nothing")
	near(inside.Point(2, -500, 500), 6, "a town inside it is still charged")
	-- The walk after a transport starts in a zone the origin never named, even before the character is there.
	local landing = Hazards.Profile(west, east, nil, { map = 2, x = 500, y = 0 })
	assert(not landing.zones[500], "the zone the followed walk lands in is exempt for it")

	print("hazards: profile: ok")
end

-- The walking search goes round a hazard on the shipped maps where the way allows, and every search agrees on its cost.
do
	local walking = {}
	assert(loadfile("tools/load_nav.lua"))(0)
	for _, file in ipairs({ "Routing/PathGrid.lua", "Routing/Path.lua", "Routing/PathJobs.lua" }) do
		assert(loadfile(file))("ShortestPathForever", walking)
	end
	local Path = walking.Path
	local function closest(points, x, y)
		local best = math.huge
		for i = 2, #points do
			local a, b = points[i - 1], points[i]
			local dx, dy = b.x - a.x, b.y - a.y
			local length2 = dx * dx + dy * dy
			local t = length2 > 0 and math.max(0, math.min(1, ((x - a.x) * dx + (y - a.y) * dy) / length2)) or 0
			best = math.min(best, math.sqrt((a.x + t * dx - x) ^ 2 + (a.y + t * dy - y) ^ 2))
		end
		return best
	end
	-- A town of 120 yards on the road from Northshire down to Goldshire.
	local cx, cy, r = -9070.6, -43.8, 120
	local inside = function(x, y)
		return (x - cx) ^ 2 + (y - cy) ^ 2 <= r * r
	end
	local town = {
		key = "town",
		Point = function(_, x, y)
			return inside(x, y) and 6 or 1
		end,
		Charged = function()
			return true
		end,
		Chord = function(_, ax, ay, bx, by)
			for i = 0, 20 do
				if inside(ax + (bx - ax) * i / 20, ay + (by - ay) * i / 20) then
					return 6
				end
			end
			return 1
		end,
		Near = function(_, minX, minY, maxX, maxY)
			return cx >= minX - r and cx <= maxX + r and cy >= minY - r and cy <= maxY + r
		end,
	}
	local northshire, goldshire = { x = -8914, y = -135 }, { x = -9459, y = 43 }
	local plain, plainCost = Path.FindSync(0, northshire, goldshire)
	assert(closest(plain, cx, cy) < r, "the road runs through the town")
	local round, roundCost = Path.FindSync(0, northshire, goldshire, nil, town)
	-- Cells are charged at their centres, so a line round the town may cut into its circle by half a cell diagonal.
	local half = walking.PathGrid.State(0).cs * math.sqrt(2) / 2
	assert(closest(round, cx, cy) > r - half, "goes round the town")
	-- The hazard weights select the route. Its reported estimate uses the unweighted graph costs and is
	-- independent of which shortcuts the drawing pass can certify.
	assert(roundCost > plainCost and roundCost < plainCost * 1.5, roundCost)
	-- The plain search after the hazard one is not answered from its cache, nor the other way round.
	assert(select(2, Path.FindSync(0, northshire, goldshire)) == plainCost)
	assert(select(2, Path.FindSync(0, northshire, goldshire, nil, town)) == roundCost)
	near(Path.FindManySync(0, northshire, { goldshire }, nil, nil, town)[1], roundCost, "FindMany")
	near(Path.FindManySync(0, goldshire, { northshire }, nil, true, town)[1], roundCost, "a reverse batch")
	local connectorTo = { x = northshire.x + 100, y = northshire.y }
	local connectorHazard = {}
	for key, value in pairs(town) do
		connectorHazard[key] = value
	end
	connectorHazard.ConnectorWalk = function()
		return true
	end
	local _, connectorCost = Path.FindSync(0, northshire, connectorTo, nil, connectorHazard)
	near(connectorCost, select(2, Path.FindSync(0, northshire, connectorTo)), "a connector uses its real cost")
	near(
		Path.FindManySync(0, northshire, { connectorTo }, nil, nil, connectorHazard)[1],
		connectorCost,
		"FindMany keeps connector costs real"
	)
	local sliced
	local frames = {}
	Path.after = function(fn)
		frames[#frames + 1] = fn
	end
	Path.FindCost(0, northshire, goldshire, function(cost)
		sliced = cost
	end, nil, town)
	while #frames > 0 do
		table.remove(frames, 1)()
	end
	near(sliced, roundCost, "the sliced probe")
	print("hazards: walking search: ok")
end

-- String-pulling must not erase a detour the search made: a walk drawn across a hazard costs more than the one it was
-- chosen instead of, but the line must go round it too. A pulled segment may cross no cell the profile charges more
-- than the path entries it replaces (#637).
do
	local walking = {}
	assert(loadfile("tools/load_nav.lua"))(0)
	for _, file in ipairs({ "Routing/PathGrid.lua", "Routing/Path.lua", "Routing/PathJobs.lua" }) do
		assert(loadfile(file))("ShortestPathForever", walking)
	end
	local Path = walking.Path
	local function closest(points, x, y)
		local best = math.huge
		for i = 2, #points do
			local a, b = points[i - 1], points[i]
			local dx, dy = b.x - a.x, b.y - a.y
			local length2 = dx * dx + dy * dy
			local t = length2 > 0 and math.max(0, math.min(1, ((x - a.x) * dx + (y - a.y) * dy) / length2)) or 0
			best = math.min(best, math.sqrt((a.x + t * dx - x) ^ 2 + (a.y + t * dy - y) ^ 2))
		end
		return best
	end
	-- The reviewer's repro: a factor-50 town twelve yards across, halfway along a short walk in Elwynn.
	local cx, cy, r = -14458.67, 486.885, 12
	local inside = function(x, y)
		return (x - cx) ^ 2 + (y - cy) ^ 2 <= r * r
	end
	local town = {
		key = "repro",
		Point = function(_, x, y)
			return inside(x, y) and 50 or 1
		end,
		Charged = function()
			return true
		end,
		Chord = function(_, ax, ay, bx, by)
			for i = 0, 20 do
				if inside(ax + (bx - ax) * i / 20, ay + (by - ay) * i / 20) then
					return 50
				end
			end
			return 1
		end,
		Near = function(_, minX, minY, maxX, maxY)
			return cx >= minX - r and cx <= maxX + r and cy >= minY - r and cy <= maxY + r
		end,
	}
	local from, to = { map = 0, x = -14444.29, y = 509.62 }, { map = 0, x = -14473.05, y = 464.15 }
	local plain, plainCost = Path.FindSync(0, from, to)
	assert(plain and closest(plain, cx, cy) < r, "the walk without a profile crosses the town")
	local round, roundCost = Path.FindSync(0, from, to, nil, town)
	assert(
		round and roundCost > plainCost,
		string.format("the way round costs more: %s against %s", roundCost, plainCost)
	)
	for i = 2, #round do
		local a, b = round[i - 1], round[i]
		assert(closest({ a, b }, cx, cy) > r, string.format("segment %d of the drawn walk crosses the town", i - 1))
	end
	print("hazards: drawn round: ok")
end

-- The shipped data: walking north through the Barrens as Alliance, the walk goes round the Crossroads, the Horde's
-- town, and says nothing; a goal in the Crossroads is walked to and named.
do
	local data = {
		L = L,
		db = { avoidHighZones = true },
		charDB = {},
		Init = function() end,
	}
	assert(loadfile("Data/Taxi.lua"))("ShortestPathForever", data)
	assert(loadfile("Data/Zones.lua"))("ShortestPathForever", data)
	assert(loadfile("Data/TownAreas.lua"))("ShortestPathForever", data)
	data.TaxiName = function(id)
		return data.TaxiNodes[id].name
	end
	-- Zone boxes overlap; the smallest one holding a point stands in for the client's answer.
	data.ZoneMap = function(map, x, y)
		local best, area
		for id, zone in pairs(data.Zones) do
			if zone.map == map and x >= zone.minX and x <= zone.maxX and y >= zone.minY and y <= zone.maxY then
				local size = (zone.maxX - zone.minX) * (zone.maxY - zone.minY)
				if not area or size < area then
					best, area = id, size
				end
			end
		end
		return best
	end
	level, faction = 60, "Alliance"
	setfenv(assert(loadfile("Journey/Hazards.lua")), env)("ShortestPathForever", data)
	local walking = {}
	assert(loadfile("tools/load_nav.lua"))(1)
	for _, file in ipairs({ "Routing/PathGrid.lua", "Routing/Path.lua", "Routing/PathJobs.lua" }) do
		assert(loadfile(file))("ShortestPathForever", walking)
	end
	local crossroads = data.TaxiNodes[25]
	assert(crossroads.name:find("^Crossroads"), crossroads.name)
	local south, north = { map = 1, x = -1000, y = -2550 }, { map = 1, x = 150, y = -2650 }
	local hz = data.Hazards.Profile(south, north)
	local points = walking.Path.FindSync(1, south, north, nil, hz)
	for i = 2, #points do
		local a, b = points[i - 1], points[i]
		for t = 0, 1, 0.05 do
			local x, y = a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t
			near(hz.Point(1, x, y), 1, "the walk keeps out of the Crossroads")
		end
	end
	assert(not data.Hazards.Notes(hz, { from = south, to = north }, points), "nothing to say")
	local inside = { map = 1, x = crossroads.x + 20, y = crossroads.y }
	hz = data.Hazards.Profile(south, inside)
	points = walking.Path.FindSync(1, south, inside, nil, hz)
	local notes = data.Hazards.Notes(hz, { from = south, to = inside }, points)
	assert(notes and notes[1] == L["Hostile town: %s"]:format("Crossroads"), notes and notes[1])
	-- Booty Bay and Gadgetzan have a flight master for each side: no hostile town.
	for _, town in ipairs(hz.towns) do
		local name = data.TaxiNodes[town.id].name
		assert(not name:find("Booty Bay") and not name:find("Gadgetzan") and not name:find("Everlook"), name)
	end
	print("hazards: shipped data: ok")
end

-- A Horde walk from Dun Garok to a quest west of Southshore (#719): the hostile town's ground is the client's own
-- Southshore area, so the walk goes round the town its guards stand in instead of through it.
do
	local data = { L = L, db = { avoidHighZones = true }, charDB = {}, Init = function() end }
	assert(loadfile("Data/Taxi.lua"))("ShortestPathForever", data)
	assert(loadfile("Data/Zones.lua"))("ShortestPathForever", data)
	assert(loadfile("Data/TownAreas.lua"))("ShortestPathForever", data)
	data.TaxiName = function(id)
		return data.TaxiNodes[id].name
	end
	-- Zone boxes overlap; the smallest one holding a point stands in for the client's answer.
	data.ZoneMap = function(map, x, y)
		local best, area
		for id, zone in pairs(data.Zones) do
			if zone.map == map and x >= zone.minX and x <= zone.maxX and y >= zone.minY and y <= zone.maxY then
				local size = (zone.maxX - zone.minX) * (zone.maxY - zone.minY)
				if not area or size < area then
					best, area = id, size
				end
			end
		end
		return best
	end
	level, faction = 30, "Horde"
	setfenv(assert(loadfile("Journey/Hazards.lua")), env)("ShortestPathForever", data)
	local walking = {}
	assert(loadfile("tools/load_nav.lua"))(0)
	for _, file in ipairs({ "Routing/PathGrid.lua", "Routing/Path.lua", "Routing/PathJobs.lua" }) do
		assert(loadfile(file))("ShortestPathForever", walking)
	end
	local Path = walking.Path
	local function closest(points, x, y)
		local best = math.huge
		for i = 2, #points do
			local a, b = points[i - 1], points[i]
			local dx, dy = b.x - a.x, b.y - a.y
			local length2 = dx * dx + dy * dy
			local t = length2 > 0 and math.max(0, math.min(1, ((x - a.x) * dx + (y - a.y) * dy) / length2)) or 0
			best = math.min(best, math.sqrt((a.x + t * dx - x) ^ 2 + (a.y + t * dy - y) ^ 2))
		end
		return best
	end
	local function drawn(points)
		local yards = 0
		for i = 2, #points do
			local dx, dy = points[i].x - points[i - 1].x, points[i].y - points[i - 1].y
			yards = yards + math.sqrt(dx * dx + dy * dy)
		end
		return yards
	end
	-- The worst factor a walk's drawn line passes through, sampled finely enough to catch a corner cut.
	local function charged(hz, points)
		local worst = 1
		for i = 2, #points do
			local a, b = points[i - 1], points[i]
			local n = math.max(1, math.ceil(math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2) / 16))
			for step = 0, n do
				local x, y = a.x + (b.x - a.x) * step / n, a.y + (b.y - a.y) * step / n
				worst = math.max(worst, hz.Point(a.map, x, y))
			end
		end
		return worst
	end
	local southshore
	for _, node in pairs(data.TaxiNodes) do
		if node.name:find("^Southshore,") then
			southshore = node
		end
	end
	assert(southshore and southshore.faction == "Alliance", "Southshore's flight master")
	-- The town hall, from the client's own game objects, stands west of the flight master.
	local hall = { map = 0, x = -876.55, y = -520.65 }
	local dunGarok, quest = { map = 0, x = -1210, y = -1160 }, { map = 0, x = -750, y = -250 }

	-- The report ran on a 150-yard circle around the flight master, which does not reach the town hall or the guards
	-- west of it: its walk crossed the town, 35 yards from the hall.
	local areas = data.TownAreas
	data.TownAreas = nil
	local circle = data.Hazards.Profile(dunGarok, quest)
	near(circle.Point(0, hall.x, hall.y), 1, "the circle misses the town hall")
	local old = Path.FindSync(0, dunGarok, quest, nil, circle)
	assert(old and closest(old, hall.x, hall.y) < 40, "the circle's walk crosses the town")
	data.TownAreas = areas

	-- The town's ground is the client's own Southshore area (271), and a walk keeps out of all of it.
	local hz = data.Hazards.Profile(dunGarok, quest)
	local town
	for _, one in ipairs(hz.towns) do
		if one.id == 14 then
			town = one
		end
	end
	assert(town and town.area and town.area.area == 271, "Southshore's own ground")
	near(hz.Point(0, hall.x, hall.y), 6, "the town hall's ground is charged")
	near(hz.Point(0, southshore.x, southshore.y), 6, "the flight master's ground is charged")
	near(hz.Point(0, quest.x, quest.y), 1, "the quest's own ground")
	Path.ClearCaches()
	local plain, plainCost = Path.FindSync(0, dunGarok, quest)
	assert(charged(hz, plain) == 6, "the straight way crosses the town")
	local round, roundCost = Path.FindSync(0, dunGarok, quest, nil, hz)
	near(charged(hz, round), 1, "the walk goes round the town")
	assert(closest(round, hall.x, hall.y) > 100, "keeps well clear of the town hall")
	assert(roundCost > plainCost, "the way round is longer")
	-- The route chosen is weighted; the cost shown is the walk's own, without the hazard multiplier.
	local yards = drawn(round)
	-- The drawn line cuts the corners of the eight-direction walk the cost measures: up to 1 / cos 22.5 degrees on a
	-- straight run and more round a bend, so it is up to about 15% shorter. The town's multiplier (6) would add far more.
	assert(roundCost >= yards and roundCost < yards * 1.15, string.format("%s against %s drawn", roundCost, yards))
	-- It goes round, so the tracker says nothing about the town.
	local notes = data.Hazards.Notes(hz, { from = dunGarok, to = quest }, round)
	for _, note in ipairs(notes or {}) do
		assert(not note:find("Southshore"), note)
	end

	-- A journey that ends in the town is never avoided there, and the town is named under the walk.
	local into = data.Hazards.Profile(dunGarok, hall)
	near(into.Point(0, hall.x, hall.y), 1, "the town a journey ends in")
	local points = Path.FindSync(0, dunGarok, hall, nil, into)
	notes = data.Hazards.Notes(into, { from = dunGarok, to = hall }, points)
	assert(notes and notes[1] == L["Hostile town: %s"]:format("Southshore"), notes and notes[1])
	print("hazards: hostile town ground: ok")
end

-- A walk that starts and ends in one tile must keep out of a hostile town between them just as it does between
-- tiles: the tile's own cell search charges the profile's cost too, while the walk it reports stays real (#637).
do
	local data = { L = L, db = { avoidHighZones = true }, charDB = {}, Init = function() end }
	assert(loadfile("Data/Taxi.lua"))("ShortestPathForever", data)
	assert(loadfile("Data/Zones.lua"))("ShortestPathForever", data)
	assert(loadfile("Data/TownAreas.lua"))("ShortestPathForever", data)
	data.TaxiName = function(id)
		return data.TaxiNodes[id].name
	end
	-- Zone boxes overlap; the smallest one holding a point stands in for the client's answer.
	data.ZoneMap = function(map, x, y)
		local best, area
		for id, zone in pairs(data.Zones) do
			if zone.map == map and x >= zone.minX and x <= zone.maxX and y >= zone.minY and y <= zone.maxY then
				local size = (zone.maxX - zone.minX) * (zone.maxY - zone.minY)
				if not area or size < area then
					best, area = id, size
				end
			end
		end
		return best
	end
	level, faction = 60, "Alliance"
	setfenv(assert(loadfile("Journey/Hazards.lua")), env)("ShortestPathForever", data)
	assert(loadfile("tools/load_nav.lua"))(1)
	local walking = {}
	for _, file in ipairs({ "Routing/PathGrid.lua", "Routing/Path.lua", "Routing/PathJobs.lua" }) do
		assert(loadfile(file))("ShortestPathForever", walking)
	end
	local Grid, Path = walking.PathGrid, walking.Path
	local id, town = 77, data.TaxiNodes[77]
	assert(town.name:find("^Camp Taurajo"), town.name)
	-- Both ends, 230 yards either side of the town's flight master and outside its own ground, stand in the one tile
	-- around it, with the town between them.
	local from, to = { map = 1, x = town.x, y = town.y - 230 }, { map = 1, x = town.x, y = town.y + 230 }
	local st = Grid.State(1)
	local sk, gk = Grid.locate(st, from.x, from.y), Grid.locate(st, to.x, to.y)
	assert(sk and sk == gk, "one tile")
	local hz = data.Hazards.Profile(from, to)
	local exempt = true
	for _, one in ipairs(hz.towns) do
		if one.id == id then
			exempt = one.exempt
		end
	end
	assert(not exempt, "the town between them is not exempt")
	local function closest(points, x, y)
		local best = math.huge
		for i = 2, #points do
			local a, b = points[i - 1], points[i]
			local dx, dy = b.x - a.x, b.y - a.y
			local length2 = dx * dx + dy * dy
			local t = length2 > 0 and math.max(0, math.min(1, ((x - a.x) * dx + (y - a.y) * dy) / length2)) or 0
			best = math.min(best, math.sqrt((a.x + t * dx - x) ^ 2 + (a.y + t * dy - y) ^ 2))
		end
		return best
	end
	local function drawn(points)
		local yards = 0
		for i = 2, #points do
			local dx, dy = points[i].x - points[i - 1].x, points[i].y - points[i - 1].y
			yards = yards + math.sqrt(dx * dx + dy * dy)
		end
		return yards
	end
	local plain, plainCost = Path.FindSync(1, from, to)
	assert(plain, "the walk without a profile")
	local crossed = false
	for i = 2, #plain do
		local a, b = plain[i - 1], plain[i]
		for t = 0, 1, 0.05 do
			crossed = crossed or hz.Point(1, a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t) == 6
		end
	end
	assert(crossed, "the walk without a profile crosses the town")
	local round, roundCost = Path.FindSync(1, from, to, nil, hz)
	assert(round and closest(round, town.x, town.y) > 100, "goes round the town inside the tile")
	assert(roundCost > plainCost, "the way round is longer")
	-- The route chosen is weighted; the cost shown is the walk's own, without the hazard multiplier.
	local yards = drawn(round)
	assert(
		roundCost >= yards and roundCost < yards * 1.1,
		string.format("reported %s yards against %s drawn", roundCost, yards)
	)
	near(Path.FindManySync(1, from, { to }, nil, nil, hz)[1], roundCost, "the batch keeps the real cost too")
	print("hazards: one tile: ok")
end

-- A walk baked without hazards between two fixed places weighs the hazards on its straight way, so a flight that
-- was slower than the walk wins once the walk crosses a hostile town.
do
	local planning = {}
	assert(loadfile("Locales/enUS.lua"))("ShortestPathForever", planning)
	assert(loadfile("Transport/Model.lua"))("ShortestPathForever", planning)
	assert(loadfile("Routing/Savings.lua"))("ShortestPathForever", planning)
	assert(loadfile("Routing/PlanBounds.lua"))("ShortestPathForever", planning)
	assert(loadfile("Routing/Planner.lua"))("ShortestPathForever", planning)
	assert(loadfile("Routing/LegPoints.lua"))("ShortestPathForever", planning)
	local nodes = { [1] = { map = 1, x = 0, y = 0 }, [2] = { map = 1, x = 2000, y = 0 } }
	local function plan(hazards)
		return planning.Planner.Plan({
			from = nodes[1],
			to = nodes[2],
			now = 0,
			walkSpeed = 7,
			faction = "Alliance",
			taxiNodes = nodes,
			taxiKnown = { true, true },
			taxiPaths = { { from = 1, to = 2, seconds = 400, points = {} } },
			walks = {
				{ from = nodes[1], to = nodes[1], cost = 0 },
				{ from = nodes[2], to = nodes[2], cost = 0 },
				{ from = nodes[1], to = nodes[2], cost = false },
			},
			baked = { [1] = { ["taxi1 taxi2"] = { 2100, 2100 } } },
			hazards = hazards,
		})
	end
	local walked = plan(nil)
	assert(#walked.legs == 1 and walked.legs[1].mode == "walk" and walked.legs[1].yards == 2100, "300 s on foot")
	local crossing = {
		key = "crossing",
		Segment = function(map, ax, ay, bx, by)
			assert(map == 1 and ax == 0 and ay == 0 and bx == 2000 and by == 0)
			return 2
		end,
	}
	local flown = plan(crossing)
	local modes = {}
	for _, leg in ipairs(flown.legs) do
		modes[#modes + 1] = leg.mode
	end
	assert(table.concat(modes, ",") == "flight", table.concat(modes, ","))
	-- Close transport stops share the detailed search's connector exemption even inside a charged zone.
	nodes[2] = { map = 1, x = 175, y = 0 }
	local transfer = plan({
		key = "short transfer",
		ConnectorWalk = function(a, b)
			return a.map == b.map and math.abs(a.x - b.x) == 175
		end,
		Segment = function()
			error("the planner charged hazards on a short transport connection")
		end,
	})
	assert(#transfer.legs == 1 and transfer.legs[1].yards == 2100, "use the baked transfer cost")
	print("hazards: baked walks: ok")
end

-- Between two risky walks, the planner prefers the milder +5 zone over a shorter walk through a deadly +12 zone
-- (#1201). With avoidance off, the shorter walk wins.
do
	local planning = {
		L = L,
		db = { avoidHighZones = true },
		charDB = {},
		Init = function() end,
		TaxiNodes = {},
		TaxiName = tostring,
	}
	assert(loadfile("Transport/Model.lua"))("ShortestPathForever", planning)
	assert(loadfile("Routing/Savings.lua"))("ShortestPathForever", planning)
	assert(loadfile("Routing/PlanBounds.lua"))("ShortestPathForever", planning)
	assert(loadfile("Routing/Planner.lua"))("ShortestPathForever", planning)
	assert(loadfile("Routing/LegPoints.lua"))("ShortestPathForever", planning)
	-- Start and goal are in safe zone 10. Mild zone 20 (+5) lies between the start and the north hub. Deadly zone
	-- 30 (+12) lies between the start and the south hub. Either hub can reach the goal by an equal-time flight.
	planning.Zones = {
		[10] = { low = 1, high = 20, map = 1, minX = -100, minY = -2000, maxX = 6000, maxY = 2000 },
		[20] = { low = 25, high = 30, map = 1, minX = -100, minY = 100, maxX = 100, maxY = 900 },
		[30] = { low = 32, high = 40, map = 1, minX = -100, minY = -800, maxX = 100, maxY = -100 },
	}
	planning.ZoneMap = function(map, _, y)
		if map ~= 1 then
			return nil
		end
		if y >= 100 and y <= 900 then
			return 20
		end
		if y <= -100 and y >= -800 then
			return 30
		end
		return 10
	end
	local savedLevel, savedFaction = level, faction
	level, faction = 20, "Alliance"
	setfenv(assert(loadfile("Journey/Hazards.lua")), env)("ShortestPathForever", planning)
	local start = { map = 1, x = 0, y = 0 }
	local mildHub = { map = 1, x = 0, y = 1000 }
	local deadlyHub = { map = 1, x = 0, y = -900 }
	local goal = { map = 1, x = 5000, y = 0 }
	local nodes = { [1] = start, [2] = mildHub, [3] = deadlyHub, [4] = goal }
	local function choose(avoid)
		planning.db.avoidHighZones = avoid
		local hz = planning.Hazards.Profile(start, goal)
		return planning.Planner.Plan({
			from = start,
			to = goal,
			now = 0,
			walkSpeed = 7,
			faction = "Alliance",
			taxiNodes = nodes,
			taxiKnown = { true, true, true, true },
			taxiPaths = {
				{ from = 2, to = 4, seconds = 100, points = {} },
				{ from = 3, to = 4, seconds = 100, points = {} },
			},
			walks = {
				{ from = start, to = start, cost = 0 },
				{ from = start, to = mildHub, cost = false },
				{ from = start, to = deadlyHub, cost = false },
				{ from = start, to = goal, cost = false },
				{ from = goal, to = goal, cost = 0 },
			},
			baked = {
				[1] = {
					["taxi1 taxi2"] = { 1000, 1000 },
					["taxi1 taxi3"] = { 900, 900 },
				},
			},
			hazards = hz,
		})
	end
	local guarded = choose(true)
	assert(
		guarded.legs[1].to.y == mildHub.y,
		"prefers the milder +5 walk over the shorter +12 walk (went to y=" .. tostring(guarded.legs[1].to.y) .. ")"
	)
	local unguarded = choose(false)
	assert(
		unguarded.legs[1].to.y == deadlyHub.y,
		"with avoidance off, the shorter real walk wins (went to y=" .. tostring(unguarded.legs[1].to.y) .. ")"
	)
	level, faction = savedLevel, savedFaction
	print("hazards: graded high zones: ok")
end

-- A journey searches with the profile, shows its walk's lines under the step, and replans when the setting changes.
do
	local driver = assert(loadfile("tests/journey_driver.lua"))()
	local jns, walking = driver.ns, driver.path
	jns.db.avoidHighZones = true
	jns.level = 10
	jns.Zones = ns.Zones
	jns.TaxiNodes = { [1] = ns.TaxiNodes[1] }
	jns.zoneAt = ns.ZoneMap
	jns.TaxiName = function(id)
		return jns.TaxiNodes[id].name
	end
	jns.charDB.taxi = {}
	local mapInfo = driver.env.C_Map.GetMapInfo
	driver.env.C_Map.GetMapInfo = function(id)
		local info = mapInfo(id)
		info.name = "Zone " .. id
		return info
	end
	walking.draw = function(a, b)
		return { { map = a.map, x = a.x, y = a.y }, { map = 1, x = -500, y = 500 }, b }
	end
	driver.begin({ map = 1, x = -900, y = 0, z = 0 }, { map = 1, x = 1500, y = 0 })
	for _, list in ipairs({ walking.batches, walking.finds }) do
		for _, searched in ipairs(list) do
			assert(searched.hazards and searched.hazards.zones[200], "every search keeps away from the 18 zone")
		end
	end
	local _, rows = jns.JourneyInfo()
	local texts = {}
	for _, row in ipairs(rows) do
		texts[#texts + 1] = row.text
	end
	assert(
		rows[2] and rows[2].grey and rows[2].text == L["Hostile town: %s"]:format("Crossroads"),
		table.concat(texts, " | ")
	)
	assert(
		rows[3] and rows[3].text == L["Crosses %s (level %s)"]:format("Zone 200", "18-30"),
		table.concat(texts, " | ")
	)
	-- Walking on into another zone and an unrelated policy change keep the journey's costs: the start it exempts is
	-- where the journey began.
	local key = walking.batches[#walking.batches].hazards.key
	driver.move({ map = 1, x = 1200, y = 0, z = 0 })
	jns.TravelPolicyChanged()
	driver.update(0.1)
	assert(walking.batches[#walking.batches].hazards.key == key, "the same costs from wherever you are now")
	driver.move({ map = 1, x = -900, y = 0, z = 0 })
	-- Turning the setting off searches again without the zone.
	local before = #walking.batches
	jns.db.avoidHighZones = false
	jns.TravelPolicyChanged()
	driver.update(0.1)
	assert(#walking.batches > before, "searches again")
	assert(not walking.batches[#walking.batches].hazards.zones[200], "no zone avoided with the setting off")
	_, rows = jns.JourneyInfo()
	assert(rows[2] and rows[2].text == L["Hostile town: %s"]:format("Crossroads") and not rows[3], "the town stays")
	jns.ClearJourney()
	print("hazards: journey: ok")
end
-- Data/WalkZones.lua holds every baked walk's shares as sampling its way gives them, to the four places it keeps, and
-- weighing a baked walk by them gives the sampled weight for any side, level and setting.
do
	local data = { L = L, db = { avoidHighZones = true }, charDB = {}, Init = function() end }
	for _, file in ipairs({
		"Data/Routes.lua",
		"Data/Transports.lua",
		"Data/Taxi.lua",
		"Data/Portals.lua",
		"Data/Teleports.lua",
		"Data/Zones.lua",
		"Data/ZoneCells.lua",
		"Data/TownAreas.lua",
		"Data/Walks.lua",
		"Data/WalkZones.lua",
	}) do
		assert(loadfile(file))("ShortestPathForever", data)
	end
	data.ZoneMap = function(map, x, y)
		return data.Hazards.ZoneAt(map, x, y)
	end
	setfenv(assert(loadfile("Journey/Hazards.lua")), env)("ShortestPathForever", data)
	local places = assert(loadfile("tools/walk_places.lua"))(data)
	local walks, profiles = {}, {}
	local HALF = 5e-5 + 1e-12 -- half the fourth place a share keeps
	for map, pairs_ in pairs(data.WalkZones) do
		local points = {}
		for _, place in ipairs(places[map]) do
			points[place.key] = place.point
		end
		for key in pairs(data.Walks[map]) do
			local a, b = key:match("^(%S+) (%S+)$")
			walks[#walks + 1] = { map, points[a], points[b], pairs_[key] or {}, key }
		end
	end
	assert(#walks > 2500, "every baked walk on the zone cells' maps")
	for _, walk in ipairs(walks) do
		local map, a, b, baked, key = walk[1], walk[2], walk[3], walk[4], walk[5]
		local live, seen = data.Hazards.Shares(map, a.x, a.y, b.x, b.y), {}
		walk[6] = #live / 2
		for k = 1, #live, 2 do
			seen[live[k]] = live[k + 1]
		end
		for k = 1, #baked, 2 do
			local id = baked[k]
			assert(math.abs((seen[id] or 0) - baked[k + 1]) <= HALF, key .. ": " .. id)
			seen[id] = nil
		end
		for id, share in pairs(seen) do
			assert(share <= HALF, key .. ": " .. id .. " is not baked")
		end
	end
	for _, side in ipairs({ { "Alliance", 1 }, { "Horde", 1 }, { "Horde", 30 } }) do
		faction, level = side[1], side[2]
		profiles[#profiles + 1] = data.Hazards.Profile({ map = 1, x = 0, y = 0 }, { map = 1, x = 1, y = 0 })
	end
	data.db.avoidHighZones = false
	profiles[#profiles + 1] = data.Hazards.Profile({ map = 1, x = 0, y = 0 }, { map = 1, x = 1, y = 0 })
	for _, hz in ipairs(profiles) do
		for _, walk in ipairs(walks) do
			local map, a, b, baked, key = walk[1], walk[2], walk[3], walk[4], walk[5]
			local live = hz.Segment(map, a.x, a.y, b.x, b.y)
			-- Each share is off by at most HALF, weighed at most by the highest hazard extra cost.
			local bound = walk[6] * HALF * 9
			assert(math.abs(hz.Segment(map, a.x, a.y, b.x, b.y, baked) - live) <= bound, key .. " " .. hz.key)
		end
	end
	level, faction = 10, "Alliance"
	print("hazards: baked walk shares: ok")
end

-- The zone of a square comes from Data/ZoneCells.lua where it covers the square, and from C_Map only off its grid.
do
	local asked = 0
	local data = setmetatable({
		ZoneMap = function(map, x, y)
			asked = asked + 1
			return ns.ZoneMap(map, x, y)
		end,
		-- Map 1, columns -2 and -1 (x from -128 to 0), rows from -1: 100 for one square then none, all 100.
		ZoneCells = { [1] = { i0 = -2, j0 = -1, columns = { "100 1 0 2", "100 3" } } },
	}, { __index = ns })
	setfenv(assert(loadfile("Journey/Hazards.lua")), env)("ShortestPathForever", data)
	local ZoneAt = data.Hazards.ZoneAt
	assert(ZoneAt(1, -100, -10) == 100 and asked == 0, "a baked square")
	assert(ZoneAt(1, -100, 10) == nil and asked == 0, "a baked square in no zone")
	assert(ZoneAt(1, -10, 100) == 100 and asked == 0, "the next column")
	assert(ZoneAt(1, -10, 200) == 100 and asked == 1, "past the column's rows")
	assert(ZoneAt(1, 500, 0) == 200 and asked == 2, "off the grid")
	assert(ZoneAt(2, 0, 0) == 500 and asked == 3, "a map with no grid")
	print("hazards: baked zone cells: ok")
end
print("hazards_spec: ok")
