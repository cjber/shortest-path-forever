-- Walks keep away from zones far above your level and from the other faction's towns (Journey/Hazards.lua): the
-- profile's costs, the walking search going round them on the walking mesh, baked walks weighed the same way, and the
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
	ns.db.flightAllowance = 3
	local withFlight = Hazards.Profile(west, east)
	assert(withFlight.flightAllowance == 3 and withFlight.key ~= profile.key, "flight allowance invalidates plans")
	ns.db.flightAllowance = 0
	assert(Hazards.Profile(west, east).key == profile.key, "zero restores the default policy")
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

-- The walk goes round a hostile town on the walking mesh, and every search agrees on its cost: the profile chooses
-- the route, while the cost reported is the walk's own running yards (#637). A goal inside the town is walked to and
-- the town named under the walk.
do
	package.path = "tests/?.lua;" .. package.path
	local menv = require("mesh_env")
	local build = require("mesh_build")
	local walking = menv.load()
	assert(loadfile("Routing/Path.lua"))("ShortestPathForever", walking)
	local Path = walking.Path
	local frames = {}
	walking.Mesh.after = function(fn)
		frames[#frames + 1] = fn
	end
	Path.after = walking.Mesh.after
	local function pump()
		while #frames > 0 do
			table.remove(frames, 1)()
		end
	end
	-- Flat ground 533 yards square, 4 by 4 sub-tiles, with a Horde flight master and its 150-yard town in the middle. A
	-- walk bends only at a corner, so a post 220 yards east of the town gives the way round one.
	local R0, MAP = 160, 21
	local tiles = {}
	for row = R0, R0 + 3 do
		for col = R0, R0 + 3 do
			local tile = build.tile(row, col)
			build.grid(tile, {
				x0 = 16,
				y0 = 16,
				n = 20,
				m = 20,
				s = 100,
				skip = function(i, j)
					return row == R0 and col == R0 + 2 and i == 12 and j == 19
				end,
			})
			tiles[row * build.ROW + col] = tile
		end
	end
	build.gates(tiles)
	-- Each tile's gate graph: a gate to the facing side costs the tile's width run, to a side it meets at a corner
	-- nothing.
	local edges = {}
	for key, tile in pairs(tiles) do
		local list = {}
		for i, g in ipairs(tile.gates) do
			for j, h in ipairs(tile.gates) do
				if i ~= j then
					local across = math.floor(g.side / 2) == math.floor(h.side / 2)
					list[#list + 1] = { i - 1, j - 1, across and math.floor(build.TILE_STEPS * 100 / (15 * 7)) or 0, 0 }
				end
			end
		end
		edges[key] = list
	end
	build.install(menv, MAP, tiles, edges)
	-- the middle of the square: step 3916 on both axes from the corner tile's vertex (0, 0)
	local cx, cy = build.world(R0 + 3, R0 + 3, 3916, 3916)
	local data = {
		L = L,
		db = { avoidHighZones = true },
		charDB = {},
		Init = function() end,
		Zones = {},
		ZoneMap = function() end,
		TaxiNodes = { [1] = { map = MAP, x = cx, y = cy, name = "Crossroads, The Barrens", faction = "Horde" } },
	}
	data.TaxiName = function(id)
		return data.TaxiNodes[id].name
	end
	level, faction = 60, "Alliance"
	setfenv(assert(loadfile("Journey/Hazards.lua")), env)("ShortestPathForever", data)
	local function closest(points)
		local best = math.huge
		for i = 2, #points do
			local a, b = points[i - 1], points[i]
			local dx, dy = b.x - a.x, b.y - a.y
			local length2 = dx * dx + dy * dy
			local t = length2 > 0 and math.max(0, math.min(1, ((cx - a.x) * dx + (cy - a.y) * dy) / length2)) or 0
			best = math.min(best, math.sqrt((a.x + t * dx - cx) ^ 2 + (a.y + t * dy - cy) ^ 2))
		end
		return best
	end
	local function drawn(points)
		local yards = 0
		for i = 2, #points do
			yards = yards + math.sqrt((points[i].x - points[i - 1].x) ^ 2 + (points[i].y - points[i - 1].y) ^ 2)
		end
		return yards
	end
	local function find(from, to, hz)
		local got
		Path.Find(MAP, from, to, function(points, cost)
			got = { points, cost }
		end, nil, hz)
		pump()
		return assert(got[1], "a walk"), got[2]
	end
	-- Both ends 230 yards either side of the town, past a connector's reach of its flight master.
	local from, to = { map = MAP, x = cx, y = cy - 230, z = 0 }, { map = MAP, x = cx, y = cy + 230, z = 0 }
	local hz = data.Hazards.Profile(from, to)
	assert(#hz.towns == 1 and not hz.towns[1].exempt, "the town between them is charged")
	local plain, plainCost = find(from, to)
	assert(closest(plain) < 150, "the walk without a profile crosses the town")
	local round, roundCost = find(from, to, hz)
	assert(closest(round) > 145, "goes round the town: " .. closest(round))
	assert(roundCost > plainCost, "the way round is longer")
	near(roundCost / drawn(round), 1, "the cost is the walk's own yards, without the town's multiplier")
	assert(not data.Hazards.Notes(hz, { from = from, to = to }, round), "it goes round, so nothing to say")
	local probed
	Path.FindCost(MAP, from, to, function(cost)
		probed = cost
	end, nil, hz)
	pump()
	near(probed, roundCost, "the probe")
	for _, reverse in ipairs({ false, true }) do
		local costs
		local origin, target = reverse and to or from, reverse and from or to
		Path.FindMany(MAP, origin, { target }, function(answered)
			costs = answered
		end, nil, reverse, nil, hz)
		pump()
		assert(costs and math.abs(costs[1] - roundCost) < 1e-6 * roundCost, "the batch, reverse " .. tostring(reverse))
	end

	-- A journey that ends in the town is never avoided there, and the town is named under the walk.
	local inside = { map = MAP, x = cx + 20, y = cy, z = 0 }
	local into = data.Hazards.Profile(from, inside)
	local points = find(from, inside, into)
	local notes = data.Hazards.Notes(into, { from = from, to = inside }, points)
	assert(notes and notes[1] == L["Hostile town: %s"]:format("Crossroads"), notes and notes[1])
	level, faction = 10, "Alliance"
	print("hazards: walking mesh: ok")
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
