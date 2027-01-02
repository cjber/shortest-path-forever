-- The planning context through its own interface, against a small client stub, then the two callers that plan
-- with it: what they share, and the inputs each keeps for itself.
local secret = setmetatable({}, {
	__lt = function()
		error("secret speed compared")
	end,
})
local client = { speed = 7, moving = 0, faction = "Alliance", now = 100000 }
local known, teleports, ready, teleportState =
	{ [1] = true }, { { spell = 5, map = 1, x = 0, y = 0, cast = 10000 } }, { 0 }, { [1] = 0 }
local ns = {
	db = { otherFaction = true, hearthMinimumSavings = 90, teleportMinimumSavings = 45 },
	Docks = {
		[1] = { map = 1, x = 0, y = 0 },
		[2] = { map = 1, x = 5000, y = 0 },
	},
	Routes = {
		[9] = {
			kind = "boat",
			period = 100000,
			stops = { { dock = 1, arrive = 0, depart = 20000 }, { dock = 2, arrive = 50000, depart = 70000 } },
		},
	},
	TaxiNodes = {
		[1] = { map = 1, x = 100, y = 0, name = "Ours", faction = "Alliance" },
		[2] = { map = 1, x = 200, y = 0, name = "Theirs", faction = "Horde" },
	},
	TaxiPaths = {},
	Portals = {},
	Landmasses = { { map = 1, minX = -10, maxX = 150, minY = -10, maxY = 10 } },
	Walks = {},
	NowMs = function()
		return client.now
	end,
	KnownTaxiNodes = function()
		return known
	end,
	L = setmetatable({}, {
		__index = function(_, key)
			return key
		end,
	}),
	Init = function() end,
	UsableTeleports = function(now)
		assert(now == client.now, "teleport readiness is read at the plan's own time")
		return teleports, ready, teleportState
	end,
	CurrentRide = function()
		return client.ride
	end,
}
client.mounts, client.skills, client.forms = {}, {}, {}
local env = setmetatable({
	IsSwimming = function()
		return client.swimming
	end,
	InCombatLockdown = function()
		return client.fighting
	end,
	C_MountJournal = {
		GetMountIDs = function()
			local ids = {}
			for id in ipairs(client.mounts) do
				ids[id] = id
			end
			return ids
		end,
		GetMountInfoByID = function(id)
			local mount = client.mounts[id]
			return "Mount", 1, 0, false, mount.usable, 0, false, false, nil, false, mount.collected, id
		end,
		GetMountInfoExtraByID = function(id)
			return 1, "", "", false, client.mounts[id].kind
		end,
	},
	C_SpellBook = {
		IsSpellKnown = function(spell)
			return client.skills[spell] or client.forms[spell] or false
		end,
	},
	C_Spell = {
		IsSpellUsable = function(spell)
			return client.forms[spell] == "usable"
		end,
	},
	GetUnitSpeed = function()
		return client.moving, client.speed
	end,
	canaccessvalue = function(value)
		return value ~= secret
	end,
	UnitFactionGroup = function()
		return client.faction
	end,
	UnitClass = function()
		return "Hunter", "HUNTER"
	end,
	UnitRace = function()
		return "Human", "Human", 1
	end,
	GetRealmName = function()
		return "Test"
	end,
	GetServerTime = function()
		return 0
	end,
}, { __index = _G })
for _, file in ipairs({
	"Data/TravelSpeeds.lua",
	"Transport/Model.lua",
	"Transport/Timetable.lua",
	"Routing/Savings.lua",
	"Routing/PlanBounds.lua",
	"Routing/Planner.lua",
	"Routing/LegPoints.lua",
	"Core/PlanContext.lua",
}) do
	setfenv(assert(loadfile(file)), env)("ShortestPathForever", ns)
end
local Context = ns.PlanContext

assert(Context.RunSpeed() == 7)
client.speed = 14
assert(Context.RunSpeed() == 14, "standing still preserves mounted run speed")
client.speed, client.moving = 3.5, 3.5
assert(Context.RunSpeed() == 3.5, "slows below base speed are respected")
client.speed, client.moving = secret, secret
assert(Context.RunSpeed() == 3.5, "secret values preserve the last readable run speed")
for _, invalid in ipairs({ 0, -1, math.huge, 0 / 0, "14", false }) do
	client.speed = invalid
	assert(Context.RunSpeed() == 3.5, "invalid readings preserve the last readable speed")
end
client.speed = 7
assert(Context.RunSpeed() == 7, "dismounting or a slow expiring restores base speed")

-- A character that can ride plans the walk it would ride, standing in a city on foot or sitting on the mount. The
-- client reports the riding ranks in the spellbook as known (33388 Apprentice Riding, 33391 Journeyman Riding), never
-- the speed auras a mount applies (86457, 86458). A character with Apprentice Riding rides at 11.2 yd/s.
local onFoot = Context.SwimCost()
client.skills[33388] = true
client.now = client.now + 1000
assert(Context.RunSpeed() == 7 and Context.SwimCost() == onFoot, "riding skill without a mount changes nothing")
-- Mount type 470 is a fast horse and 469 a slow one.
client.mounts[1] = { usable = true, collected = true, kind = 470 }
client.now = client.now + 1000
assert(Context.RunSpeed() == 7 * (1 + 60 / 100), "a usable mount at the known riding skill")
assert(math.abs(Context.SwimCost() - onFoot * 1.6) < 1e-9, "and a swim costs more beside that ride")
client.skills[33388], client.skills[33391] = nil, true
client.now = client.now + 1000
assert(Context.RunSpeed() == 14, "the higher riding rank, which replaces the lower one")
client.skills[33388] = true
client.now = client.now + 1000
assert(Context.RunSpeed() == 14, "the best known riding skill")
client.speed = 14
assert(Context.RunSpeed() == 14, "mounted, the same speed it planned on foot")
client.speed = 7
client.mounts[1].kind = 469
client.now = client.now + 1000
assert(Context.RunSpeed() == 7 * (1 + 60 / 100), "a slow mount stays slow at the higher rank")
client.mounts[1].kind = 470
client.now = client.now + 1000
assert(Context.RunSpeed() == 14)
client.mounts[1].usable = false
for _, state in ipairs({ "swimming", "fighting" }) do
	client[state], client.now = true, client.now + 1000
	assert(Context.RunSpeed() == 14, state .. " keeps the speed of the walk beyond it")
	client[state] = nil
end
client.now = client.now + 1000
assert(Context.RunSpeed() == 7, "no usable mount, as indoors or without riding skill, runs")
assert(Context.SwimCost() == onFoot * 2, "and a route round the water does not change its mind there")
client.mounts[2] = { usable = true, collected = false, kind = 470 }
client.now = client.now + 1000
assert(Context.RunSpeed() == 7, "an uncollected mount does not count")
client.mounts, client.skills = {}, {}
client.forms[2645], client.forms[5118] = "usable", "usable"
client.now = client.now + 1000
assert(Context.RunSpeed() == 7 * (1 + 40 / 100), "the best usable travel form")
client.forms[2645] = true
client.now = client.now + 1000
assert(Context.RunSpeed() == 7 * (1 + 30 / 100), "a form the client cannot use here is passed over")
client.forms = {}
client.now = client.now + 1000
assert(Context.RunSpeed() == 7, "nothing to reach")
client.now = 100000 + 6000

local from, to = { map = 1, x = 0, y = 0 }, { map = 1, x = 70, y = 0 }
local options = Context.Options(from, to)
local expected = {
	from = from,
	to = to,
	now = client.now,
	walkSpeed = 7,
	faction = "Alliance",
	class = "HUNTER",
	raceID = 1,
	otherFaction = true,
	taxiKnown = known,
	docks = ns.Docks,
	routes = ns.Routes,
	taxiNodes = ns.TaxiNodes,
	taxiPaths = ns.TaxiPaths,
	portals = ns.Portals,
	teleports = teleports,
	teleportReady = ready,
	teleportState = teleportState,
	hearthMinimumSavings = 90,
	teleportMinimumSavings = 45,
	landmasses = ns.Landmasses,
	baked = ns.Walks,
}
for name, value in pairs(expected) do
	assert(options[name] == value, name)
end
for name in pairs(options) do
	assert(expected[name] ~= nil or name == "anchors", name .. " belongs to one caller, not the shared context")
end
assert(next(options.anchors) == nil, "no sightings yet")
assert(Context.Options(from, to) ~= options, "each plan gets its own table to add to")
assert(ns.Planner.Plan(options).arrive == client.now + 10000, "the planner takes it as gathered")
-- Before the saved file loads the timetable has nothing to read; the settings fall back to their defaults.
local db, timetable = ns.db, ns.Timetable
client.speed, client.faction, ns.db = secret, "Horde", nil
ns.Timetable = {
	Anchors = function()
		return {}
	end,
}
options = Context.Options(from, to)
assert(options.walkSpeed == 7 and options.faction == "Horde", "speed in combat and faction are read per plan")
assert(
	options.otherFaction == false and options.hearthMinimumSavings == 0 and options.teleportMinimumSavings == 0,
	"settings default before the db loads"
)
ns.db, ns.Timetable = db, timetable
-- Specs and the UI harness rebind the data tables after load.
local routes = ns.Routes
ns.Routes = {}
assert(Context.Options(from, to).routes == ns.Routes, "data tables are read per plan")
ns.Routes, client.faction, client.speed = routes, "Alliance", 7

-- Count each transport boundary exactly, including the real timetable snapshot producer.
do
	local common = Context.Options(from, to)
	local calls, originals = {}, {}
	local function count(owner, name)
		local original = owner[name]
		originals[#originals + 1] = function()
			owner[name] = original
		end
		calls[name] = 0
		owner[name] = function(...)
			calls[name] = calls[name] + 1
			return original(...)
		end
	end
	local party, times = { { map = 1, x = 60, y = 0 } }, { [1] = 42 }
	ns.PartyPortalPlaces = function(here)
		assert(here == from, "party portals use the plan's origin")
		return party
	end
	ns.TaxiTimes = {
		Snapshot = function()
			return times
		end,
	}
	count(ns, "UsableTeleports")
	count(ns, "PartyPortalPlaces")
	count(ns, "KnownTaxiNodes")
	count(ns.Timetable, "Anchors")
	count(ns.TaxiTimes, "Snapshot")
	local walking = Context.Options(from, to, "walking")
	local again = Context.Options(from, to, "walking")
	for name, total in pairs(calls) do
		assert(total == 0, name .. " must not run for walking: " .. total)
	end
	for _, name in ipairs({
		"taxiKnown",
		"anchors",
		"docks",
		"routes",
		"taxiNodes",
		"taxiPaths",
		"taxiTimes",
		"portals",
		"teleports",
		"teleportReady",
		"teleportState",
		"partyPortals",
	}) do
		assert(next(walking[name]) == nil and walking[name] == again[name], name .. " stays stably empty")
	end
	assert(walking ~= again and walking.routePolicy == "walking", "walking options remain caller-owned")
	for _, name in ipairs({
		"from",
		"to",
		"now",
		"walkSpeed",
		"faction",
		"otherFaction",
		"hearthMinimumSavings",
		"teleportMinimumSavings",
		"landmasses",
		"baked",
	}) do
		assert(walking[name] == common[name], name .. " remains common to both policies")
	end
	client.ride = 9
	assert(Context.Ride(walking) == nil, "walking cannot retain a current ride")
	client.ride = nil
	local normal = Context.Options(from, to, "normal")
	assert(normal.routePolicy == nil and normal.partyPortals == party and normal.taxiTimes == times)
	assert(normal.taxiKnown == known and normal.teleports == teleports and normal.teleportReady == ready)
	assert(normal.teleportState == teleportState and normal.routes == ns.Routes)
	local oldKnown, oldTeleports, oldReady, oldState = known, teleports, ready, teleportState
	known, teleports, ready, teleportState, party, times = {}, {}, {}, {}, {}, {}
	client.now = client.now + 1000
	local fresh = Context.Options(from, to)
	for name, total in pairs(calls) do
		assert(total == 2, name .. " runs once per normal plan: " .. total)
	end
	assert(fresh ~= normal and fresh.now == client.now, "normal options and time are fresh")
	assert(fresh.taxiKnown == known and fresh.teleports == teleports and fresh.teleportReady == ready)
	assert(fresh.teleportState == teleportState and fresh.partyPortals == party and fresh.taxiTimes == times)
	assert(fresh.anchors ~= normal.anchors, "normal plans collect fresh timetable anchors")
	known, teleports, ready, teleportState = oldKnown, oldTeleports, oldReady, oldState
	client.now = client.now - 1000
	for _, restore in ipairs(originals) do
		restore()
	end
	ns.PartyPortalPlaces, ns.TaxiTimes = nil, nil
end

local function ride(here)
	return Context.Ride(Context.Options(here, to))
end
assert(ride(from) == nil, "on foot")
client.ride = 9
local nextStop = ns.Timetable.NextStop
ns.Timetable.NextStop = function(routeID)
	assert(routeID == 9)
	return client.next, client.next and 30000
end
assert(ride(from) == nil, "no sighting, no schedule")
client.next = 2
local aboard = ride(from)
assert(aboard.route == 9 and aboard.dock == 2 and aboard.arrive == client.now + 30000, "unsighted ride")
-- Sighted so the boat is docked at dock 1 now.
ns.Timetable.Sighted(9, { epoch = client.now - 10000, seen = 0 })
assert(Context.Options(from, to).anchors[9].epoch == client.now - 10000, "plans take the sightings")
assert(ride(from) == nil, "standing at the dock the boat is at: disembarked, the ride lingers 30 s")
assert(ride({ map = 1, x = 300, y = 0 }) ~= nil, "250 yards clear of that dock")
assert(ride({ map = 2, x = 0, y = 0 }) ~= nil, "another map")
ns.Timetable.Sighted(9, { epoch = client.now - 30000, seen = 1 })
aboard = ride(from)
assert(aboard and aboard.dock == 2, "the boat has sailed: aboard at the same spot")
client.next = nil
assert(ride(from) == nil, "no next stop")
ns.Timetable.NextStop = nextStop
aboard = ride(from)
assert(aboard.dock == 2 and aboard.arrive == client.now + 20000, "the timetable names the next stop")
client.ride = nil

local function kinds(places)
	local list = {}
	for index, place in ipairs(places) do
		list[index] = place.kind .. place.id
	end
	return table.concat(list, " ")
end
local places, faction = Context.Places(teleports)
assert(kinds(places) == "dock1 dock2 taxi1 teleport5" and faction == "Alliance", kinds(places))
assert(kinds((Context.Places())) == "dock1 dock2 taxi1", "a landing's targets leave teleports out")
client.faction = "Horde"
places, faction = Context.Places()
assert(kinds(places) == "dock1 dock2 taxi2" and faction == "Horde")
client.faction = "Alliance"
assert(Context.Landmass(ns.Docks[1]) == 1 and Context.Landmass(ns.Docks[2]) == nil)
ns.Landmasses = nil
assert(Context.Landmass(ns.Docks[1]) == nil, "no landmass data")
local leg = { mode = "boat", route = 9, from = from, to = to }
assert(#Context.LegPoints(leg) == 2, "a route without frames draws its two ends")
print("plan context: speed, options, ride, places, landmass and leg points passed")

-- The same topology cache serves both searches. A saved exclusion must change its input identity.
local across = { map = 2, x = 0, y = 0 }
ns.Docks[2] = across
local topology = {}
local function crossing()
	local given = Context.Options(from, across)
	given.cache = topology
	return ns.Planner.Plan(given), given.routes
end
local original, originalRoutes = crossing()
assert(original and original.legs[1].route == 9, "the crossing uses boat 9")
ns.charDB = { avoided = { { kind = "boat", ids = { 9 }, name = "Test boat" } } }
local detour, filtered = crossing()
assert(not detour, "the avoided boat must be removed from the plan")
assert(
	filtered ~= originalRoutes and select(2, crossing()) == filtered,
	"filtered topology is stable until the list changes"
)
ns.charDB.avoided = {}
assert(crossing(), "clearing the avoid list restores the crossing")

-- Filter directed taxi hops without renumbering portals.
local hop, reverse = { from = 1, to = 2 }, { from = 2, to = 1 }
ns.TaxiPaths = { hop, reverse }
local firstPortal = { name = "Portal to One", from = from, to = to, kind = "portal", seconds = 5 }
local secondPortal = { name = "Portal to Two", from = from, to = across, kind = "passage", seconds = 5 }
ns.Portals = { firstPortal, secondPortal }
ns.charDB.avoided = {
	{ kind = "flight", ids = { "1:2" }, name = "Flight to Two" },
}
local remaining = Context.Options(from, across)
assert(#remaining.taxiPaths == 1 and remaining.taxiPaths[1] == reverse, "the reverse flight remains usable")
local passage = ns.Planner.Plan(remaining)
assert(passage and passage.legs[1].portal == 2, "the passage leg carries its original portal ID")

-- A live journey starts with a crossing, loses its only route, then gets the same connection back on Undo.
local journeyDriver = assert(loadfile("tests/journey_driver.lua"))()
local journeyFixture = journeyDriver.ns
journeyFixture.Docks = { from, across }
journeyFixture.Routes = ns.Routes
journeyDriver.move(from)
journeyFixture.StartJourney(across)
journeyDriver.path.settle()
local firstPlan = assert(journeyFixture.JourneyPlan(), "the active journey uses the crossing")
assert(firstPlan.legs[1].route == 9)
journeyFixture.AvoidJourneyTransport(firstPlan.legs[1])
journeyDriver.update(0.1)
local _, noRoute, noPlan = journeyFixture.JourneyInfo()
assert(not noPlan and noRoute[1].text == "No route remains without Boat to Dock. Right-click to undo.")
journeyFixture.UndoAvoidedTransport(assert(noRoute[1].undoAvoid))
journeyDriver.update(0.1)
assert(journeyFixture.JourneyPlan().legs[1].route == 9, "Undo replans the journey from the player's current position")

-- The ride under way cannot be avoided: the planner keeps a ride the player cannot leave, so the avoid would never
-- take and its Undo would be lost.
local realPlan = journeyFixture.JourneyPlan
local underway = realPlan()
journeyFixture.JourneyPlan = function()
	return underway, 1, true
end
assert(not journeyFixture.AvoidTransport.Allowed(underway.legs[1]), "the boarded step offers no avoid")
journeyFixture.AvoidJourneyTransport(underway.legs[1])
assert(#journeyFixture.PlanContext.Avoided() == 0, "avoiding the boarded step saves nothing")
journeyFixture.JourneyPlan = realPlan
assert(journeyFixture.AvoidTransport.Allowed(underway.legs[1]), "before boarding, the step can be avoided")

-- Save a real passage step, then load that save against reordered and missing portal data.
journeyFixture.ClearJourney()
journeyFixture.Routes = {}
journeyFixture.Portals = { firstPortal, secondPortal }
journeyDriver.move({ map = 1, x = 100, y = 0 })
journeyFixture.StartJourney(across)
journeyDriver.path.settle()
local portalStep = assert(journeyFixture.JourneyPlan()).legs[2]
assert(portalStep.portal == 2 and portalStep.mode == "passage")
journeyFixture.AvoidJourneyTransport(portalStep)
local saved = journeyFixture.PlanContext.Avoided()
assert(#saved == 1, "avoiding the unboarded passage saves one entry")
ns.charDB.avoided = saved
ns.Portals = { secondPortal, firstPortal }
remaining = Context.Options(from, across)
assert(not remaining.portals[1] and remaining.portals[2] == firstPortal, "the saved passage follows its identity")
ns.Portals = { firstPortal }
assert(Context.Options(from, across).portals == ns.Portals, "a missing saved passage is inert")
ns.charDB.avoided = { { kind = "portal", ids = { 1 }, name = "Legacy index" } }
assert(Context.Options(from, across).portals == ns.Portals, "a legacy portal index must be inert")
print("plan context: saved passage follows reordered data and legacy indexes are inert")

-- The journey and the estimate plan from the same context. What each adds is listed here so a change to either
-- shows up as a failure rather than as drift.
local driver = assert(loadfile("tests/journey_driver.lua"))()
driver.load("UI/Looks.lua")
driver.load("Core/APIInput.lua")
driver.load("Core/APIStops.lua")
driver.load("Core/API.lua")
local fixture, API = driver.ns, driver.env.ShortestPathForever.API
local function estimate(seconds)
	local found = API.Estimate(1, 0.5, 0.5, 1, 0.5014, 0.5)
	assert(math.abs(found - seconds) < 1e-6, "ETA and estimate cache follow readable run speed")
end
estimate(10)
fixture.speed = 14
estimate(5)
fixture.speed = 3.5
estimate(20)
fixture.speed = driver.secret
estimate(20)
fixture.speed = 7
local plan, planned = fixture.Planner.Plan, nil
fixture.Planner.Plan = function(given)
	planned = given
	return plan(given)
end
driver.begin({ map = 1, x = 0, y = 0, z = 0 }, { map = 1, x = 700, y = 0 })
assert(planned.walkSpeed == 7)
fixture.speed = 14
driver.update(0.1)
assert(planned.walkSpeed == 14, "mounting replans the active route before the five-second timer")
fixture.speed = 3.5
driver.update(0.1)
assert(planned.walkSpeed == 3.5, "slows replan the active route immediately")
fixture.speed = driver.secret
driver.update(0.1)
assert(planned.walkSpeed == 3.5, "secret combat speed retains the usable route speed")
fixture.speed = 7
driver.update(0.1)
assert(planned.walkSpeed == 7, "dismounting or expiring slow replans the active route")

fixture.known = {}
fixture.teleports, fixture.teleportReady = { { spell = 5, map = 1, x = 600, y = 0, cast = 10000 } }, { 0 }
fixture.CurrentRide, fixture.Timetable.NextStop = function()
	return 9
end, function()
	return 1, 30000
end
driver.update(6)
local journey = planned
assert(journey.ride and journey.ride.route == 9 and journey.walks, "the journey plans its ride and measured walks")
assert(journey.teleportReady == fixture.teleportReady, "and casts from where you stand")
local function estimated(x)
	planned = nil
	fixture.EstimateLegs({ map = 1, x = x, y = 0 }, { map = 1, x = 700, y = 0 })
	return planned
end
local near, far = estimated(10), estimated(400)
assert(near.ride == nil and near.walks == nil, "an estimate plans no ride and no measured walks")
assert(near.teleportReady == fixture.teleportReady, "an estimate from where you stand may cast")
assert(next(far.teleportReady) == nil, "an estimate from elsewhere does not know the cooldowns")
assert(near.cache and near.cache ~= journey.cache, "topology is never shared between the two")
for _, name in ipairs({
	"walkSpeed",
	"faction",
	"class",
	"otherFaction",
	"taxiKnown",
	"docks",
	"routes",
	"taxiNodes",
}) do
	assert(near[name] == journey[name], name)
end
for _, name in ipairs({
	"taxiPaths",
	"portals",
	"teleports",
	"hearthMinimumSavings",
	"teleportMinimumSavings",
	"landmasses",
	"baked",
}) do
	assert(near[name] == journey[name], name)
end
print("plan context: the journey and the estimate share it, each with its own additions")
