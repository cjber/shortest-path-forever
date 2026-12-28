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
env.Enum = { PvPFaction = { Horde = 0, Alliance = 1 } }
env.UnitFactionGroup = value("Alliance")
env.UnitRace = function()
	return "Human", "Human", 1
end
env.UnitLevel, env.GetExpansionLevel = value(90), value(11)
env.C_Secrets = { ShouldSpellAuraBeSecret = value(false) }
env.C_UnitAuras = { GetPlayerAuraBySpellID = value(nil) }
local known = { [90265] = true, [100] = true }
env.C_SpellBook = {
	IsSpellKnown = function(id)
		return known[id]
	end,
}
local usable, hidden, collected, faction = true, false, true, nil
env.C_MountJournal = {
	GetCollectedDragonridingMounts = value({ 10 }),
	GetMountIDs = value({ 10, 11 }),
	GetMountInfoByID = function(id)
		return nil, id * 10, nil, false, usable, nil, nil, faction ~= nil, faction, hidden, collected, id, id == 11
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

local dorn = { map = 2552, uiMapID = 2339, x = 2500, y = -2900, z = 200 }
local nearby = { map = 2552, uiMapID = 2248, x = 2530, y = -2860, z = 200 }
local direct, first = plan(dorn, nearby)
assert(#direct.legs == 1 and direct.legs[1].yards == 50 and direct.arrive == first.now + 50 / 36.4 * 1000)
assert(not (direct.needsStart or direct.needsGoal or direct.charged) and #direct.pendingWalks == 0)
flown(direct.legs[1])

local stormwind = { map = 0, uiMapID = 84, x = -8800, y = 600 }
local ironforge = { map = 0, uiMapID = 87, x = -4900, y = -950 }
local orgrimmar = { map = 1, uiMapID = 85, x = 1600, y = -4400 }
local cities = plan(stormwind, ironforge)
assert(#cities.legs == 1)
flown(cities.legs[1])
local across = plan(stormwind, orgrimmar)
assert(#across.legs == 3 and across.legs[2].mode == "portal")
flown(across.legs[1])
flown(across.legs[3])
local isolated = context.Options(stormwind, orgrimmar)
isolated.portals = {}
assert(not ns.Planner.Plan(isolated), "there is no direct flight between continents")
-- Mount Hyjal has two different portal locations. The flight between them is
-- cached, but losing the mount must remove it even when both doors are known.
local east, west = ns.Portals[byEdge[7]], ns.Portals[byEdge[11]]
local shuttle = context.Options(east.from, west.to)
shuttle.portals, shuttle.cache = { east, west }, {}
assert(ns.Planner.Plan(shuttle))
shuttle.flySpeed = nil
assert(not ns.Planner.Plan(shuttle), "no cached flight from the landing to the return portal")
local silvermoon = { map = 0, uiMapID = 2393, x = 8600, y = -4600 }
assert(ns.RetailFlightRegion(silvermoon) == ns.RetailFlightRegion(stormwind))
local keep = { map = 1, uiMapID = 3, x = -250, y = -5100 }
assert(ns.RetailFlightRegion(keep) == ns.RetailFlightRegion(orgrimmar))
assert(not ns.RetailFlightRegion({ map = 1, uiMapID = 86, x = 1800, y = -4400 }), "Cleft of Shadow")
local isle = { map = 870, uiMapID = 554, x = -550, y = -5000 }
assert(not ns.RetailFlightRegion(isle), "Timeless Isle forbids flight")
local bastion = { map = 2222, uiMapID = 1533, x = -2000, y = -5000 }
local revendreth = { map = 2222, uiMapID = 1525, x = -2000, y = 5000 }
assert(ns.RetailFlightRegion(bastion) and ns.RetailFlightRegion(revendreth) and not plan(bastion, revendreth))
local azsuna = ns.Portals[byEdge[30]].to
assert(not ns.RetailFlightRegion({ map = azsuna.map, waypoint = azsuna.waypoint, x = 0, y = 0 }))
local tower, doors = plan(stormwind, azsuna)
assert(#tower.legs == 4)
flown(tower.legs[1])
assert(doors.portals[tower.legs[2].portal].edge == 24 and tower.legs[2].mode == "passage")
assert(doors.portals[tower.legs[3].portal].edge == 328 and tower.legs[3].mode == "passage")
assert(tower.legs[4].portal == byEdge[30])
assert(not ns.RetailFlightRegion(tower.legs[3].to), "no flight inside the Sanctum")
local back = plan(ns.Portals[byEdge[254]].from, stormwind)
assert(back.legs[1].portal == byEdge[254] and doors.portals[back.legs[2].portal].edge == 333)
assert(doors.portals[back.legs[3].portal].edge == 24)
for _, edge in ipairs({ 19, 137, 265, 353 }) do
	assert(not ns.RetailFlightRegion(ns.Portals[byEdge[edge]].from), "indoor departure " .. edge)
end
assert(not ns.RetailFlightRegion(ns.Portals[byEdge[75]].to), "Pathfinder's Den")
assert(not ns.RetailFlightRegion(ns.Portals[byEdge[165]].to), "Oribos")

local exodar, shattrath = ns.Portals[byEdge[18]].to, ns.Portals[byEdge[21]].to
local sanctum = ns.Portals[byEdge[24]]
assert(exodar.map == 530 and shattrath.map == 530 and not plan(exodar, shattrath))
assert(ns.RetailFlightRegion(shattrath) and not ns.RetailFlightRegion(exodar))
assert(not ns.RetailFlightRegion({ map = 530, uiMapID = 110, x = 9900, y = -7100 }))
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

-- The journal's usable flag can change indoors. The character still knows the same spells.
env.InCombatLockdown = value(true)
assert(plan(dorn, nearby).arrive == direct.arrive)
env.InCombatLockdown, env.IsOutdoors = value(false), value(false)
usable = false
assert(plan(dorn, nearby).arrive == direct.arrive)
env.UnitOnTaxi, env.UnitInVehicle, env.UnitIsDeadOrGhost = value(true), value(true), value(true)
env.GetUnitSpeed, env.C_PlayerInfo = error, { GetGlidingInfo = error }
assert(plan(dorn, nearby).arrive == direct.arrive)
hidden = true
assert(not plan(dorn, nearby))
hidden, faction = false, env.Enum.PvPFaction.Horde
assert(not plan(dorn, nearby), "a mount restricted to the other faction")
faction = nil
hidden, collected = false, secret
assert(not plan(dorn, nearby))
collected, known[100] = true, false
assert(not plan(dorn, nearby), "a collected mount from another character is insufficient")
known[110] = true
assert(plan(dorn, nearby).arrive == direct.arrive, "steady-only flyer")
known[110], known[276029] = false, true
assert(plan(dorn, nearby), "learned Flight Form")
known[276029], known[100], known[90265] = false, true, secret
assert(not plan(dorn, nearby), "inaccessible skill")
known[90265] = false
assert(not ns.Planner.Plan(context.Options(dorn, nearby)))
local crossing = plan(doorway.from, doorway.to)
assert(#crossing.legs == 1 and crossing.legs[1].mode == "portal")
known[34090] = true
assert(plan(dorn, nearby).arrive > direct.arrive)
known[34090], known[376777] = false, true
assert(plan(dorn, nearby).arrive > direct.arrive, "Skyriding before the style switch unlocks")

-- An ordinary Forever snapshot still uses the run speed and defers the walk for terrain proof.
env.GetUnitSpeed = function()
	return 0, 7
end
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
