-- Exercise the Retail planner in TOC order before player APIs are available.
local env = setmetatable({}, { __index = _G })
env.CreateFrame = function()
	return { RegisterEvent = function() end, RegisterUnitEvent = function() end, SetScript = function() end }
end
local core = dofile("tests/forever_core.lua").load(env, "ForeverCore", { "Core/SafeCall.lua" })
local ns = { core = core }
local function loadModule(addon, path)
	setfenv(assert(loadfile(path)), env)("ShortestPathForever", addon)
end
dofile("tests/retail_planner.lua")(env, ns)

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
local known = { [90265] = true }
env.C_SpellBook = {
	IsSpellKnown = function(id)
		return known[id]
	end,
}
local usable, hidden, collected, faction = true, false, true, nil
local sky = { 10 }
env.C_MountJournal = {
	GetCollectedDragonridingMounts = value(sky),
	GetMountIDs = value({ 10 }),
	GetMountInfoByID = function(id)
		return nil, id * 10, nil, false, usable, nil, nil, faction ~= nil, faction, hidden, collected, id, id == 11
	end,
}
local completed, intact = true, false
env.C_QuestLog = {
	IsQuestFlaggedCompleted = function(id)
		if id == 84022 then
			return completed
		elseif id == 54411 then
			return intact
		end
		return false
	end,
}

local byEdge = {}
for id, portal in ipairs(ns.Portals) do
	byEdge[portal.edge] = id
end
local function live(point, map)
	return { map = point.map, x = point.x, y = point.y, z = point.z, uiMapID = map }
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
first.grounded = true
assert(not ns.Planner.Plan(first), "a collected mount does not allow takeoff indoors")
first.grounded = nil

local stormwind = { map = 0, uiMapID = 84, x = -8800, y = 600 }
local ironforge = { map = 0, uiMapID = 87, x = -4900, y = -950 }
local orgrimmar = { map = 1, uiMapID = 85, x = 1600, y = -4400 }

local function sliced(options, budget)
	local job, elapsed, longest, frames = {}, 0, 0, 0
	local task = coroutine.create(function()
		return ns.Planner.Plan(options, job)
	end)
	local ok, result
	repeat
		local start = ns.Path.clock()
		ns.Path.Deadline(start + budget)
		ok, result = coroutine.resume(task)
		local duration = ns.Path.clock() - start
		ns.Path.Deadline(math.huge)
		assert(ok, result)
		elapsed, longest, frames = elapsed + duration, math.max(longest, duration), frames + 1
	until coroutine.status(task) == "dead"
	assert(result and not options.cache.busy)
	if budget < 0 then
		assert(frames > 1 and result.arrive == direct.arrive, "an exhausted slice must pause and resume")
	else
		local edges = 0
		for _, adjacent in ipairs(options.cache.topology.edges) do
			edges = edges + #adjacent
		end
		print(("%d portals, %d edges, %.3f ms, longest %.3f ms"):format(#options.portals, edges, elapsed, longest))
	end
end

if arg and arg[1] == "--timings" then
	local points = {}
	for _, p in ipairs(ns.Portals) do
		for _, point in ipairs({ p.from, p.to }) do
			if ns.RetailFlightRegion(point) == 13 then
				points[#points + 1] = point
			end
		end
	end
	local dense = {}
	for i = 1, 150 do
		local a, b = points[(i - 1) % #points + 1], points[i % #points + 1]
		dense[i] = { from = a, to = b, kind = "portal", seconds = 5, name = "Test" }
	end
	for _, portals in ipairs({ { unpack(ns.Portals, 1, 150) }, ns.Portals, dense }) do
		local options = context.Options(stormwind, portals == dense and ironforge or orgrimmar)
		options.portals, options.cache = portals, {}
		for _ = 1, 2 do
			collectgarbage("collect")
			sliced(options, ns.Path.budget)
		end
	end
	return
end
first.cache = {}
sliced(first, -1)
sliced(first, -1)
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
local function excluded(maps)
	for _, id in ipairs(maps) do
		assert(not ns.RetailFlightRegions[id], "unproved phase, unlock or indoor floor " .. id)
	end
end
excluded({ 390, 1530, 249, 1527, 14, 2451, 17, 18, 2070, 62, 70, 81, 379, 2369 })
excluded({ 582, 590, 646, 2118, 2151, 2199, 2262, 2393, 2395, 2405, 2413, 2509 })
excluded({ 3, 4, 391, 392, 393, 394 })
for _, edge in ipairs({ 110, 160, 210 }) do
	assert(not ns.Portals[byEdge[edge]].from.waypoint, "a neighbouring zone must not admit " .. edge)
end
local stage = { map = 2552, uiMapID = 2328, x = 2200, y = -3200 }
assert(not ns.RetailFlightRegion(stage))
env.C_UnitAuras.GetPlayerAuraBySpellID = function(id)
	if id == 429507 then
		return {}
	end
end
assert(ns.RetailFlightRegion(stage))
env.C_UnitAuras.GetPlayerAuraBySpellID = value(nil)
local lodge = { map = 1220, uiMapID = 739, x = 4400, y = 5100 }
local grove = { map = 1220, uiMapID = 747, x = 4000, y = 7000 }
for _, class in ipairs({ 8, 3, 11, secret }) do
	env.UnitClass = function()
		return nil, nil, class
	end
	assert((ns.RetailFlightRegion(lodge) ~= nil) == (class == 3))
	assert((ns.RetailFlightRegion(grove) ~= nil) == (class == 11))
end
env.UnitClass = nil
assert(not ns.RetailFlightRegion({ map = 1, uiMapID = 86, x = 1800, y = -4400 }), "Cleft of Shadow")
local isle = { map = 870, uiMapID = 554, x = -550, y = -5000 }
assert(not ns.RetailFlightRegion(isle), "Timeless Isle forbids flight")
local bastion = { map = 2222, uiMapID = 1533, x = -2000, y = -5000 }
local revendreth = { map = 2222, uiMapID = 1525, x = -2000, y = 5000 }
assert(ns.RetailFlightRegion(bastion) and ns.RetailFlightRegion(revendreth) and not plan(bastion, revendreth))
local entrance, azsuna = ns.Portals[byEdge[30]].from, ns.Portals[byEdge[30]].to
-- WaypointSafeLocs 7305, as three client floats.
local inside = { map = 0, uiMapID = 84, x = -9053.8603515625, y = 991.80499267578125, z = 73.99990081787109375 }
for _, start in ipairs({ entrance, inside }) do
	local hop = plan(start, azsuna)
	assert(hop and #hop.legs == 1 and hop.legs[1].portal == byEdge[30], "already at the portal")
end
known[90265] = false
assert(plan(inside, azsuna))
inside.z = inside.z + 1
assert(not plan(inside, azsuna), "a different floor is not the entrance")
known[90265] = true
inside.z = nil
assert(plan(inside, azsuna).legs[1].portal == byEdge[30], "the client gives no height, so the exact position is enough")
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
for _, edge in ipairs({ 19, 137 }) do
	assert(not ns.RetailFlightRegion(ns.Portals[byEdge[edge]].from), "indoor departure " .. edge)
end
for point, map in pairs({
	[ns.Portals[byEdge[75]].to] = 85,
	[ns.Portals[byEdge[265]].from] = 2339,
	[ns.Portals[byEdge[353]].from] = 2393,
}) do
	assert(not point.waypoint and not ns.RetailFlightRegion(live(point, map)), "unconnected room " .. map)
end
assert(not ns.RetailFlightRegion(ns.Portals[byEdge[165]].to), "Oribos")

local exodar, shattrath = ns.Portals[byEdge[18]].to, ns.Portals[byEdge[21]].to
local sanctum = ns.Portals[byEdge[24]]
assert(exodar.map == 530 and shattrath.map == 530 and not plan(exodar, shattrath))
assert(ns.RetailFlightRegion(shattrath) and not ns.RetailFlightRegion(exodar))
assert(not ns.RetailFlightRegion({ map = 530, uiMapID = 110, x = 9900, y = -7100 }))
local exit = plan(sanctum.from, sanctum.to)
assert(#exit.legs == 1 and exit.legs[1].mode == "passage")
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
kahet.z = nil
lower.z, lower.uiMapID = nil, 2256
assert(not plan(kahet, lower), "the lower layer has its own map")
local route, allowed = plan(dorn, kahet)
assert(allowed.portals == first.portals and #route.legs == 3)
local portal = route.legs[2]
assert(portal.mode == "portal" and portal.portal == burrow and portal.arrive - portal.depart == 5000)
assert(portal.from.volume == 1 and portal.to.volume == 2 and portal.to.waypoint == 445)
flown(route.legs[1])
flown(route.legs[3])

local volumes = { 2248, 2255, 2215, 2214 }
for _, transition in ipairs(ns.Portals) do
	local landing = transition.to
	assert(ns.RetailFlightRegion(landing) == ns.RetailFlightRegion(live(landing, transition.uiMapID)), transition.edge)
	for _, point in ipairs({ transition.from, transition.to }) do
		if point.volume then
			assert(ns.RetailFlightRegion(point) == point.volume)
			assert(ns.RetailFlightRegion(live(point, volumes[point.volume])) == point.volume)
		end
	end
end
for edge, map in pairs({ [276] = 2215, [277] = 2215, [278] = 2255, [280] = 2255 }) do
	local crossing = ns.Portals[byEdge[edge]]
	local point = crossing.uiMapID == map and crossing.to or crossing.from
	assert(not point.waypoint and not ns.RetailFlightRegion(live(point, map)), "outside volume " .. edge)
end

local tree = ns.Portals[byEdge[157]]
local glen = { map = 1, uiMapID = 460, x = 10500, y = 800 }
local city = { map = 1, uiMapID = 89, x = 9800, y = 2400 }
for _, answer in ipairs({ false, true, secret }) do
	intact = answer
	local onward, options = plan(tree.to, city)
	assert((onward ~= nil) == (answer == true), "Darnassus needs intact Teldrassil")
	assert((ns.RetailFlightRegion(live(tree.to, 57)) ~= nil) == (answer == true))
	assert((ns.RetailFlightRegion(glen) ~= nil) == (answer == true))
	for _, edge in ipairs({ 157, 158 }) do
		assert((options.portals[byEdge[edge]] ~= nil) == (answer == true), "Rut'theran phase " .. edge)
	end
end
intact = false

local nagrand = ns.Portals[byEdge[314]]
for _, rival in ipairs({ false, true, secret }) do
	env.C_QuestLog.IsOnQuest = function(id)
		if id == 88659 then
			return rival
		end
		return id == 88661
	end
	local crossing, options = plan(nagrand.from, nagrand.to)
	assert((crossing ~= nil) == (rival == false), "two possible K'aresh landings promise neither")
	assert(not options.portals[byEdge[315]])
end
env.C_QuestLog.IsOnQuest = nil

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
collected = true
assert(plan(dorn, nearby), "a collected flyer needs no spellbook entry")
sky[1] = nil
assert(not plan(dorn, nearby), "no compatible mount")
env.C_MountJournal.GetMountIDs = value({ 11 })
assert(plan(dorn, nearby).arrive == direct.arrive, "steady-only flyer")
env.C_MountJournal.GetMountIDs = value({})
known[276029] = true
assert(plan(dorn, nearby), "learned Flight Form")
known[276029], sky[1], known[90265] = false, 10, secret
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
