-- Load the Retail TOC after the dependency check, before the player APIs are available.
local env = setmetatable({}, { __index = _G })
local core = dofile("tests/forever_core.lua").load(env, "ForeverCore", { "Core/SafeCall.lua" })
local ns = { core = core }
local function loadModule(addon, path)
	setfenv(assert(loadfile(path)), env)("ShortestPathForever", addon)
end
for index, path in ipairs(dofile("tests/toc_fields.lua").load("ShortestPathForever.toc", "retail").files) do
	if index > 2 then
		loadModule(ns, path)
	end
end

local secret = {}
local function value(v)
	return function()
		return v
	end
end
env.canaccessvalue = function(v)
	return not rawequal(v, secret)
end
env.GetTime = value(1)
env.UnitFactionGroup = value("Alliance")
env.UnitIsDeadOrGhost = value(false)
env.InCombatLockdown, env.UnitInVehicle, env.UnitOnTaxi = value(false), value(false), value(false)
env.IsOutdoors, env.IsFlyableArea, env.IsAdvancedFlyableArea = value(true), value(true), value(true)
env.IsFlying = value(true)
local glideSpeed
env.C_PlayerInfo = {
	GetGlidingInfo = function()
		return glideSpeed ~= nil, glideSpeed ~= nil, glideSpeed
	end,
}
local speed = 25
env.GetUnitSpeed = function()
	return 0, 7, speed
end
local usable = false
env.C_MountJournal = {
	IsDragonridingUnlocked = value(true),
	GetCollectedDragonridingMounts = value({ 10 }),
	GetMountInfoByID = function()
		return nil, nil, nil, false, usable, nil, nil, nil, nil, nil, true
	end,
}
local completed = true
env.C_QuestLog = {
	IsQuestFlaggedCompleted = function(id)
		if id == 84022 then
			return completed
		end
		return false
	end,
}

local byEdge = {}
for id, portal in ipairs(ns.Portals) do
	byEdge[portal.edge] = id
end
local burrow = byEdge[292]
local context, cache = ns.PlanContext, {}
local function plan(from, to)
	local options = context.Options(from, to)
	options.cache, options.feasibleOnly = cache, true
	options.waterCost = 100
	options.hazards = { goalZone = true, Charge = error, Segment = error }
	return ns.Planner.Plan(options), options
end

local function flown(leg)
	assert(leg.mode == "walk" and leg.travel == "fly" and leg.measured)
	assert(not (leg.walkError or leg.estimated or leg.walkPlaceholder or leg.walkDeferred))
	local points = context.LegPoints(leg)
	assert(points == leg.walkPoints and #points == 2 and points[1].x == leg.from.x and points[2].x == leg.to.x)
	assert(leg.wait == 0 and leg.arrive > leg.depart)
end

local dorn = { map = 2552, uiMapID = 2248, x = 2500, y = -2900, z = 200 }
local nearby = { map = 2552, uiMapID = 2248, x = 2530, y = -2860, z = 200 }
local direct, first = plan(dorn, nearby)
assert(#direct.legs == 1 and direct.legs[1].yards == 50 and direct.arrive == first.now + 2000)
assert(not (direct.needsStart or direct.needsGoal or direct.charged) and #direct.pendingWalks == 0)
flown(direct.legs[1])
speed = 20
assert(plan(dorn, nearby).arrive == first.now + 2500, "reprice a cached plan at the new speed")

local exodar, shattrath = ns.Portals[byEdge[18]].to, ns.Portals[byEdge[21]].to
local sanctum = ns.Portals[byEdge[24]]
assert(exodar.map == 530 and shattrath.map == 530 and not plan(exodar, shattrath))
assert(sanctum.from.map == sanctum.to.map and not plan(sanctum.from, sanctum.to))
local unknown = { map = 2552, x = 2500, y = -2900 }
local outside = { map = 2552, uiMapID = 2248, x = 6000, y = -2900 }
assert(not plan(unknown, nearby) and not plan(dorn, outside))
assert(not plan({ map = 2552, uiMapID = 2248, x = secret, y = -2900 }, nearby))
assert(not plan({ map = 2552, uiMapID = 2248, y = -2900 }, nearby))
local unproved = context.Options(unknown, unknown)
assert(not ns.Planner.Plan(unproved), "two unknown regions must not fall back to a same-map walk")

local kahet = { map = 2601, uiMapID = 2255, x = -400, y = -1500, z = -1080 }
local lower = { map = 2601, uiMapID = 2255, x = -400, y = -1500, z = -1400 }
assert(not plan(kahet, lower))
lower.z = nil
assert(not plan(kahet, lower))
local route, allowed = plan(dorn, kahet)
assert(allowed.portals == first.portals and #route.legs == 3)
local portal = route.legs[2]
assert(portal.mode == "portal" and portal.portal == burrow and portal.arrive - portal.depart == 5000)
assert(portal.from.volume == 1 and portal.to.volume == 2 and portal.to.waypoint == 445)
-- Preparing the whole journey must preserve both legs without any terrain or deferred jobs.
loadModule(ns, "Journey/JourneySearch.lua")
loadModule(ns, "Journey/JourneyWalks.lua")
ns.JourneyPosition = function()
	return dorn.x, dorn.y, dorn.z, dorn.map
end
ns.JourneySearch.Walks.Prepare(route, nil, 100, error)
flown(route.legs[1])
flown(route.legs[3])

for _, answer in ipairs({ false, secret }) do
	completed = answer
	local alternative, options = plan(dorn, kahet)
	assert(not options.portals[burrow] and allowed.portals[burrow], "old snapshots stay immutable")
	for _, place in ipairs(context.Places()) do
		assert(place.id ~= burrow * 2 - 1 and place.id ~= burrow * 2)
	end
	-- The same two maps are reachable through the Coreway, then the Trickling Abyss.
	assert(alternative.legs[2].portal == byEdge[270] and alternative.legs[3].portal == byEdge[289])
	assert(alternative.legs[5].portal == byEdge[290])
end

-- Test each gate independently. Keep only this portal so a passage cannot mask a missing route.
local doorway = ns.Portals[burrow]
ns.Portals = { doorway }
-- The two zone footprints overlap on map 2601. Without a connecting passage they are separate.
local deeps = { map = 2601, uiMapID = 2214, x = 500, y = -2450, z = -800 }
local overlap = { map = 2601, uiMapID = 2255, x = 500, y = -2450, z = -800 }
assert(ns.RetailFlightRegion(deeps) == 4 and ns.RetailFlightRegion(overlap) == 2)
assert(not plan(deeps, overlap))
doorway.condition, doorway.from.condition, doorway.to.condition = 0, 0, 0
assert(plan(dorn, kahet))
for _, gated in ipairs({ doorway, doorway.from, doorway.to }) do
	gated.condition = 118328
	completed = false
	assert(not plan(dorn, kahet))
	completed = secret
	assert(not plan(dorn, kahet))
	gated.condition = 0
end

speed = secret
assert(not plan(dorn, nearby))
glideSpeed = 50
assert(plan(dorn, nearby).arrive == first.now + 1000)
glideSpeed = secret
assert(not plan(dorn, nearby))
glideSpeed = nil
env.IsFlying = value(false)
assert(not plan(dorn, nearby), "a grounded character has no flight or terrain fallback")
assert(not ns.Planner.Plan(context.Options(dorn, nearby)))
local crossing = plan(doorway.from, doorway.to)
assert(#crossing.legs == 1 and crossing.legs[1].mode == "portal")
usable = secret
assert(not plan(dorn, nearby))
usable = true
assert(plan(dorn, nearby).arrive > direct.arrive, "a usable unmounted flight has a conservative estimate")
env.InCombatLockdown = value(true)
assert(not plan(dorn, nearby))
env.InCombatLockdown = value(false)
env.IsAdvancedFlyableArea = value(false)
assert(not plan(dorn, nearby))
env.IsAdvancedFlyableArea = value(true)
env.IsOutdoors = value(secret)
assert(not plan(dorn, nearby))

-- An ordinary Forever snapshot still uses the run speed and defers the walk for terrain proof.
local forever = {
	core = core,
	NowMs = value(1000),
	KnownTaxiNodes = value({}),
	UsableTeleports = value({}),
	Timetable = { Anchors = value({}) },
}
env.UnitClass, env.UnitRace = value("Hunter"), value("Human")
for _, path in ipairs({
	"Routing/Savings.lua",
	"Routing/PlanBounds.lua",
	"Routing/Planner.lua",
	"Core/PlanContext.lua",
}) do
	loadModule(forever, path)
end
local walk = forever.PlanContext.Options({ map = 0, x = 0, y = 0 }, { map = 0, x = 70, y = 0 })
local classic = forever.Planner.Plan(walk)
assert(#classic.legs == 1 and classic.arrive == 11000 and classic.needsStart)
assert(classic.legs[1].mode == "walk" and classic.legs[1].estimated and not classic.legs[1].travel)
print("retail_flight_spec: ok")
