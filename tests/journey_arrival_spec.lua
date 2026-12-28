local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns = driver.ns
for _, file in ipairs({
	"Data/Routes.lua",
	"Data/Transports.lua",
	"Data/Taxi.lua",
	"Data/Portals.lua",
	"Data/Walks.lua",
}) do
	driver.load(file)
end
ns.Path.IsLoaded = function(map)
	return map == 1
end
local goal = ns.TaxiNodes[67]
driver.begin(ns.TaxiNodes[26], goal)
local followed = assert(driver.shown())
local index = #followed.legs
local leg = followed.legs[index]
assert(leg.mode == "walk" and leg.from.map == 0 and leg.walkDeferred and not leg.measured)
local finds = #driver.path.finds
-- Resume the retained journey at its landing, through the same-journey branch in JourneySearch.
driver.move(leg.from)
local published
ns.JourneySearch.Start(goal, followed, { index = index }, function(route)
	published = route
end)
driver.path.settle()
assert(published == followed, "arrival should preserve the retained journey")
assert(#driver.path.finds > finds, "arrival did not request the deferred geometry")
assert(leg.measured and leg.walkDrawn and not leg.walkDeferred and not leg.walkError)
assert(#leg.walkPoints >= 2)
assert(not ns.SkipJourneyStep(index + 1), "manual skip rejects a stale non-current leg")
print("journey_arrival_spec: retained journey refines deferred geometry on arrival")

local manual = assert(loadfile("tests/journey_driver.lua"))()
local journey = manual.ns
journey.teleports = { { map = 1, x = 6930, y = 0, spell = 8690, item = 6948, bind = true, cast = 10000 } }
journey.teleportReady = { 0 }
local origin, destination = { map = 1, x = 0, y = 0 }, { map = 1, x = 7000, y = 0 }
manual.begin(origin, destination)
assert(manual.shown().legs[1].teleport.item == 6948, "the journey initially chooses Hearthstone")
assert(not journey.SkipJourneyStep(2), "a stale step cannot complete the current Hearthstone")
manual.env.InCombatLockdown = function()
	return true
end
assert(not journey.SkipJourneyStep(1), "manual completion waits until combat ends")
manual.env.InCombatLockdown = function()
	return false
end
assert(journey.SkipJourneyStep(1), "the current Hearthstone can be skipped")
assert(journey.JourneyWithoutHearth(), "Hearthstone refusal lasts for this journey")
assert(
	journey.PlanContext.Options(origin, destination).withoutHearth == nil,
	"estimates do not inherit a journey refusal"
)
manual.update(5)
for _, remaining in ipairs(manual.shown().legs) do
	assert(
		not (remaining.teleport and remaining.teleport.item == 6948),
		"timed replans do not restore the refused Hearthstone"
	)
end
manual.begin(origin, destination)
assert(
	not journey.JourneyWithoutHearth() and manual.shown().legs[1].teleport.item == 6948,
	"a new journey can use Hearthstone again"
)
assert(journey.SkipJourneyStep(1) and journey.SkipJourneyStep(2), "current steps can be completed manually")
assert(not journey.HasJourney(), "completing the final step ends the journey")
print("journey_arrival_spec: manual completion and journey-local Hearthstone refusal ok")

-- A stop inside a dungeon is planned to the instance's door and completed by going in, not by standing at the door:
-- the next stop, inside too, starts once you are in.
local dungeon = assert(loadfile("tests/journey_driver.lua"))()
local game = dungeon.ns
local instance = 0
dungeon.env.GetInstanceInfo = function()
	return "", "none", 0, "", 0, 0, false, instance
end
dungeon.env.GetRealZoneText = function()
	return ""
end
game.Entrances = { [36] = { name = "Deadmines", map = 1, x = 3000, y = 0 } }
local boss, chest = { map = 36, x = 10, y = 10, label = "Boss" }, { map = 36, x = 20, y = 20, label = "Chest" }
local started
game.NextJourneyStop = function(point)
	started = point
	return point.stop == boss and chest or nil
end
dungeon.move({ map = 1, x = 0, y = 0 })
assert(game.StartJourney(boss))
dungeon.path.settle()
local planned = assert(dungeon.shown(), "the dungeon stop plans a journey")
local last = planned.legs[#planned.legs].to
assert(last.map == 1 and last.x == 3000 and last.y == 0 and last.label == "Boss", "it ends at the door")
dungeon.move({ map = 1, x = 3000, y = 0 })
dungeon.update(1)
assert(game.HasJourney() and started == nil, "standing at the door does not complete the stop")
dungeon.fire("PLAYER_ENTERING_WORLD")
assert(game.HasJourney() and started == nil, "loading into another place is not going in")
instance = 36
dungeon.fire("PLAYER_ENTERING_WORLD")
assert(started and started.stop == boss, "going in completes the stop the door stood for")
assert(game.HasJourney(), "the next stop inside the dungeon starts")
print("journey_arrival_spec: a dungeon stop is completed by going in ok")

-- Arrival distance (#733): the setting decides how close counts at the journey's final destination, a stop with
-- another after it keeps the fixed reach, and a map pin that was the destination is cleared rather than put back.
local function arrivalDriver(setting)
	local driven = assert(loadfile("tests/journey_driver.lua"))()
	local map = driven.env.C_Map
	-- Where a point stands on its zone map, as Core.Locate reads it, rather than the harness's fixed map centre.
	driven.ns.Locate = function(point)
		local uiMap, position = map.GetMapPosFromWorldPos(point.map, driven.env.CreateVector2D(point.x, point.y))
		local x, y = position:GetXY()
		return { uiMap = uiMap, x = x, y = y, zone = "Test" }
	end
	driven.ns.db.arrivalDistance = setting
	return driven
end
local function mapPin(driven, x, y)
	-- The stub's map position for a world point: world x grows from map y, world y from map x.
	return driven.env.UiMapPoint.CreateFromCoordinates(1, 0.5 - y / 50000, 0.5 - x / 50000)
end
local camp = { map = 1, x = 0, y = 0, label = "The Camp" }

local close = arrivalDriver(15)
close.move({ map = 1, x = 0, y = 100, z = 0 })
assert(close.ns.StartJourney(camp))
close.path.settle()
close.update(0.1)
close.move({ map = 1, x = 0, y = 20, z = 0 })
close.update(0.1)
assert(close.ns.HasJourney(), "20 yards is not arrival at the default 15")
close.move({ map = 1, x = 0, y = 15, z = 0 })
close.update(0.1)
assert(not close.ns.HasJourney(), "15 yards arrives at the default 15")

local wide = arrivalDriver(30)
wide.move({ map = 1, x = 0, y = 100, z = 0 })
assert(wide.ns.StartJourney(camp))
wide.path.settle()
wide.update(0.1)
wide.move({ map = 1, x = 0, y = 30, z = 0 })
wide.update(0.1)
assert(not wide.ns.HasJourney(), "30 yards arrives when the setting is 30")
print("journey_arrival_spec: the setting decides the arrival distance ok")

local narrow = arrivalDriver(5)
narrow.move({ map = 1, x = 0, y = 100, z = 0 })
assert(narrow.ns.StartJourney(camp))
narrow.path.settle()
narrow.update(0.1)
narrow.move({ map = 1, x = 0, y = 12, z = 0 })
narrow.update(0.1)
assert(narrow.ns.HasJourney(), "12 yards is not arrival when the setting is 5")
narrow.move({ map = 1, x = 0, y = 4, z = 0 })
narrow.update(0.1)
assert(not narrow.ns.HasJourney(), "4 yards arrives when the setting is 5")
print("journey_arrival_spec: the setting reaches the last walk leg ok")

local multi = arrivalDriver(50)
local first = { map = 1, x = 0, y = 0, label = "First" }
local second = { map = 1, x = 0, y = -300, label = "Second" }
local current
multi.ns.NextJourneyStop = function(point)
	return point == first and second or nil
end
multi.ns.JourneyChanged = function(point)
	current = point
end
multi.move({ map = 1, x = 0, y = 100, z = 0 })
assert(multi.ns.StartJourney(first))
multi.path.settle()
multi.update(0.1)
multi.move({ map = 1, x = 0, y = 40, z = 0 })
multi.update(0.1)
assert(current == first and multi.ns.HasJourney(), "a stop with another after it keeps the fixed 15")
multi.move({ map = 1, x = 0, y = 10, z = 0 })
multi.update(0.1)
assert(current == second, "the fixed reach still arrives at a stop with another after it")
multi.path.settle()
print("journey_arrival_spec: only the final destination uses the setting ok")

local pinned = arrivalDriver(30)
local pinnedMap = pinned.env.C_Map
-- The guide hands its bends to the arrow; the harness has no arrow, so this holds the callback that writes them.
local pinnedBend
pinned.ns.PointGuideArrow = function(_, callback)
	pinnedBend = callback or pinnedBend
end
pinned.move({ map = 1, x = 0, y = 100, z = 0 })
assert(pinnedMap.SetUserWaypoint(mapPin(pinned, 0, 0)))
assert(pinned.ns.StartJourney(camp))
pinned.path.settle()
assert(pinnedBend and pinnedBend(camp), "the guide writes the destination as its waypoint")
pinned.update(0.1)
pinned.move({ map = 1, x = 0, y = 30, z = 0 })
pinned.update(0.1)
assert(not pinned.ns.HasJourney(), "the journey to the pin's own place arrives")
assert(pinned.waypoint() == nil, "a pin at the journey's destination is cleared on arrival")

local elsewhere = arrivalDriver(30)
local elsewhereMap = elsewhere.env.C_Map
local elsewhereBend
elsewhere.ns.PointGuideArrow = function(_, callback)
	elsewhereBend = callback or elsewhereBend
end
local saved = mapPin(elsewhere, 1000, 0)
elsewhere.move({ map = 1, x = 0, y = 100, z = 0 })
assert(elsewhereMap.SetUserWaypoint(saved))
assert(elsewhere.ns.StartJourney(camp))
elsewhere.path.settle()
assert(elsewhereBend and elsewhereBend(camp), "the guide writes its own waypoint elsewhere")
elsewhere.update(0.1)
elsewhere.move({ map = 1, x = 0, y = 30, z = 0 })
elsewhere.update(0.1)
assert(not elsewhere.ns.HasJourney(), "the journey elsewhere arrives")
local restored = assert(elsewhere.waypoint(), "a pin somewhere else comes back after arrival")
assert(
	restored.uiMapID == saved.uiMapID
		and restored.position.x == saved.position.x
		and restored.position.y == saved.position.y,
	"the player's earlier pin is restored as it was"
)
print("journey_arrival_spec: arrival clears a pin at the destination and restores any other ok")

-- A transport can cross the exact destination. Landing there must be noticed even with no change in position.
for _, state in ipairs({ "UnitOnTaxi", "IsFlying", "UnitInVehicle" }) do
	local trip = arrivalDriver(15)
	local aboard = false
	trip.env[state] = function()
		return aboard
	end
	local bend
	trip.ns.PointGuideArrow = function(_, callback)
		bend = callback or bend
	end
	trip.begin({ map = 1, x = 0, y = 150 }, camp)
	assert(bend(camp) and trip.waypoint(), "the destination has a waypoint")
	aboard = true
	trip.move(camp)
	trip.update(0.1)
	assert(trip.ns.HasJourney() and trip.waypoint(), state .. " keeps the destination during a flyover")
	trip.move({ map = 1, x = 0, y = -150 })
	trip.update(0.1)
	aboard = false
	trip.update(0.1)
	assert(trip.ns.HasJourney() and trip.waypoint(), state .. " landing beyond the destination keeps it active")
	aboard = true
	trip.move(camp)
	trip.update(0.1)
	aboard = false
	trip.update(0.1)
	assert(not trip.ns.HasJourney() and not trip.waypoint(), state .. " permits arrival after landing")
end

-- Instance suspension: in a party, raid, pvp, arena or scenario instance, a goal on another map waits out the visit.
local function instanceRig(kind, mapID)
	local d = assert(loadfile("tests/journey_driver.lua"))()
	local ns, env = d.ns, d.env
	d.load("UI/Looks.lua")
	d.load("Core/APIInput.lua")
	d.load("Core/APIStops.lua")
	d.load("Core/API.lua")
	d.load("Journey/Itinerary.lua")
	local state = { kind = kind or "none", id = mapID or 0 }
	env.GetInstanceInfo = function()
		return "Test Instance", state.kind, 0, "", 5, 0, false, state.id
	end
	env.GetRealZoneText = function()
		return "Test Instance"
	end
	d.arrowPoints = nil
	ns.PointGuideArrow = function(points, placeBend)
		d.arrowPoints = points
		if points and placeBend then
			placeBend(points[#points], false)
		end
	end
	local after, plans = {}, 0
	ns.Path.after = function(fn)
		after[#after + 1] = fn
	end
	local plan = ns.Planner.Plan
	ns.Planner.Plan = function(...)
		plans = plans + 1
		return plan(...)
	end
	local api = env.ShortestPathForever.API
	return d,
		ns,
		api,
		state,
		{
			plans = function()
				return plans
			end,
			resetPlans = function()
				plans = 0
			end,
			arrow = function()
				return d.arrowPoints
			end,
			run = function(seconds, tick)
				for _ = 1, math.floor(seconds / 0.1 + 0.5) do
					local due = after
					after = {}
					for _, fn in ipairs(due) do
						fn()
					end
					if tick then
						tick()
					end
					d.update(0.1)
				end
			end,
		}
end

local function suspended(ns)
	return (ns.JourneySuspended and ns.JourneySuspended()) == true
end

for _, kind in ipairs({ "party", "raid", "pvp", "arena", "scenario" }) do
	local d, ns, _, state, t = instanceRig("none", 0)
	d.move({ map = 1, x = 0, y = 0, z = 0 })
	d.begin({ map = 1, x = 0, y = 0, z = 0 }, { map = 1, x = 1200, y = 0, z = 0 })
	local goal = assert(ns.JourneyGoal(), kind .. ": journey started")
	assert(ns.JourneyInfo() and ns.IsJourneyGuided() and d.shown(), kind .. ": outdoor journey guided and shown")
	state.kind, state.id = kind, 36
	d.move({ map = 36, x = 40, y = 50, z = 0 })
	d.fire("PLAYER_ENTERING_WORLD")
	d.fire("ZONE_CHANGED_NEW_AREA")
	t.resetPlans()
	t.run(60)
	assert(suspended(ns), kind .. ": outside goal is suspended inside")
	assert(ns.HasJourney() and ns.JourneyGoal() == goal, kind .. ": goal is kept")
	assert(ns.JourneyInfo() == nil, kind .. ": no tracker rows")
	assert(not ns.IsJourneyGuided() and not ns.JourneyReplanning(), kind .. ": no guidance or timed replan")
	assert(d.shown() == nil and t.arrow() == nil, kind .. ": map, minimap and arrow route cleared")
	assert(t.plans() == 0, kind .. ": zero planner calls over 60s inside, got " .. t.plans())

	state.kind, state.id = "none", 0
	d.move({ map = 1, x = 500, y = 200, z = 0 })
	d.fire("PLAYER_ENTERING_WORLD")
	d.fire("ZONE_CHANGED_NEW_AREA")
	d.update(0.1)
	d.path.settle()
	d.update(0.2)
	local plan = ns.JourneyPlan()
	local from = plan and plan.legs[1] and plan.legs[1].from
	assert(not suspended(ns), kind .. ": suspension lifts on leaving")
	assert(ns.JourneyGoal() == goal and ns.JourneyInfo() and d.shown(), kind .. ": route is back on leaving")
	assert(ns.IsJourneyGuided(), kind .. ": guided again on leaving as before")
	assert(
		from and from.map == 1 and math.abs(from.x - 500) < 60 and math.abs(from.y - 200) < 60,
		kind .. ": new origin"
	)
end
print("journey_arrival_spec: journeys suspend in each instance type and resume outside")

do
	local d, ns, _, state, t = instanceRig("none", 0)
	d.move({ map = 1, x = 0, y = 0, z = 0 })
	d.begin({ map = 1, x = 0, y = 0, z = 0 }, { map = 1, x = 1200, y = 0, z = 0 })
	ns.ToggleJourneyGuide()
	assert(not ns.IsJourneyGuided(), "guidance toggled off before entering")
	state.kind, state.id = "party", 36
	d.move({ map = 36, x = 40, y = 50, z = 0 })
	d.fire("PLAYER_ENTERING_WORLD")
	d.fire("ZONE_CHANGED_NEW_AREA")
	t.run(2)
	d.move({ map = 1, x = 800, y = -100, z = 0 })
	state.kind, state.id = "none", 0
	d.fire("PLAYER_ENTERING_WORLD")
	d.fire("ZONE_CHANGED_NEW_AREA")
	d.update(0.1)
	d.path.settle()
	d.update(0.2)
	assert(ns.HasJourney() and ns.JourneyInfo() and d.shown(), "unguided journey still resumes its route")
	assert(not ns.IsJourneyGuided(), "unguided journey is not re-guided on leaving")
end
print("journey_arrival_spec: unguided journeys stay unguided across suspension")

-- Instance types that are "none" (Deeprun Tram) and goals on the instance's own map keep today's behaviour.
do
	local tram, ns, _, _, t = instanceRig("none", 369)
	tram.move({ map = 369, x = 10, y = 10, z = 0 })
	t.resetPlans()
	assert(ns.StartJourney({ map = 1, x = 1200, y = 0, label = "Surface" }))
	tram.path.settle()
	assert(ns.JourneySuspended() == false and ns.JourneyInfo() ~= nil and t.plans() > 0, "Deeprun Tram plans normally")
	t.run(10)
	assert(ns.JourneySuspended() == false and ns.JourneyInfo() ~= nil, "Deeprun Tram's none type is not suspended")

	local own, n, _, _, ot = instanceRig("party", 36)
	own.move({ map = 36, x = 10, y = 10, z = 0 })
	ot.resetPlans()
	assert(n.StartJourney({ map = 36, x = 200, y = 200, label = "Inside goal" }))
	own.path.settle()
	assert(n.JourneySuspended() == false and n.JourneyInfo() ~= nil and ot.plans() > 0, "own-map goal plans normally")
	ot.run(10)
	assert(n.JourneySuspended() == false and n.JourneyInfo() ~= nil, "goal on the instance's own map stays active")
end
print("journey_arrival_spec: none instance types and own-map goals keep today's behaviour")

-- Entering through the door completes its stop; an outside next stop waits suspended, an inside one runs.
do
	local d, ns, api, state, t = instanceRig("none", 0)
	ns.Entrances = { [36] = { name = "Deadmines", map = 1, x = 3000, y = 0 } }
	d.move({ map = 1, x = 0, y = 0, z = 0 })
	assert(api.NavigateRoute("Guide", {
		{ map = 36, x = 0.5, y = 0.5, title = "Boss" },
		{ map = 1, x = 0.6, y = 0.5, title = "Outside next" },
	}))
	d.path.settle()
	d.update(0.2)
	assert(api.CurrentStop("Guide") == 1 and not suspended(ns), "door stop is the first stop outside")
	state.kind, state.id = "party", 36
	d.move({ map = 36, x = 100, y = 100, z = 0 })
	d.fire("PLAYER_ENTERING_WORLD")
	assert(api.CurrentStop("Guide") == 2, "going in completed the door stop")
	local goal = assert(ns.JourneyGoal())
	assert(goal.label == "Outside next" and suspended(ns) and ns.JourneyInfo() == nil, "outside next stop is suspended")
	t.resetPlans()
	t.run(60)
	assert(t.plans() == 0 and api.CurrentStop("Guide") == 2, "no planner or hop calls while next stop waits inside")
	state.kind, state.id = "none", 0
	d.move({ map = 1, x = 600, y = 100, z = 0 })
	d.fire("PLAYER_ENTERING_WORLD")
	d.fire("ZONE_CHANGED_NEW_AREA")
	d.update(0.1)
	d.path.settle()
	d.update(0.2)
	local plan = assert(ns.JourneyPlan())
	local target = ns.WorldPoint(1, 0.6, 0.5)
	assert(not suspended(ns) and goal == ns.JourneyGoal() and plan.legs[#plan.legs].to.x == target.x, "next resumes")

	local inside, n, iapi, istate = instanceRig("none", 0)
	n.Entrances = { [36] = { name = "Deadmines", map = 1, x = 3000, y = 0 } }
	inside.move({ map = 1, x = 0, y = 0, z = 0 })
	assert(iapi.NavigateRoute("Guide", {
		{ map = 36, x = 0.5, y = 0.5, title = "First boss" },
		{ map = 36, x = 0.55, y = 0.55, title = "Second boss" },
	}))
	inside.path.settle()
	istate.kind, istate.id = "party", 36
	inside.move({ map = 36, x = 100, y = 100, z = 0 })
	inside.fire("PLAYER_ENTERING_WORLD")
	inside.path.settle()
	assert(iapi.CurrentStop("Guide") == 2 and not suspended(n) and n.JourneyInfo() ~= nil, "inside next runs")
end
print("journey_arrival_spec: EnteredInstance completes door stop and suspends only an outside next stop")

-- A clear inside an instance is final for automatic sources, and new player picks wait suspended until leaving.
local function clearRig()
	local d, ns, api, state, t = instanceRig("party", 36)
	d.load("Journey/Resume.lua")
	d.load("Journey/StopOrder.lua")
	d.load("UI/JourneyStops.lua")
	local env = d.env
	env.GetQuestUiMapID = function()
		return 1
	end
	env.C_QuestLog = {
		GetNextWaypoint = function()
			return 1, 0.5, 0.5
		end,
		GetQuestsOnMap = function()
			return {}
		end,
		GetTitleForQuestID = function(id)
			return "Quest " .. id
		end,
		IsComplete = function()
			return false
		end,
	}
	ns.Planner.QuestDestination = function(id)
		return { uiMapID = 1, x = 0.8, y = 0.8, label = "Quest " .. id }
	end
	ns.db.focusedQuest = true
	d.fire("PLAYER_LOGIN")
	api.Estimate = function()
		return 10
	end
	return d, ns, api, state, t, env
end

for _, method in ipairs({ "player", "api", "clear" }) do
	local d, ns, api, state, t, env = clearRig()
	d.move({ map = 36, x = 50, y = 50, z = 0 })
	local c = ns.JourneyStopsEditor.new()
	c:Add({ map = 1, x = 0.502, y = 0.5 })
	c:Add({ map = 1, x = 0.503, y = 0.5 })
	assert(c:Start() and c.job, method .. ": stop ordering queued before clear")
	if method == "player" then
		ns.StartJourney({ map = 1, x = 1200, y = 0, label = "Outdoor" })
		ns.PlayerClear()
	elseif method == "api" then
		assert(api.NavigateRoute("RestedXP", { { map = 1, x = 0.55, y = 0.5, title = "Guide step" } }))
		assert(api.Cancel("RestedXP"))
	else
		ns.StartJourney({ map = 1, x = 1200, y = 0, label = "Outdoor" })
		ns.ClearJourney()
	end
	assert(not ns.HasJourney() and ns.JourneyGoal() == nil and ns.JourneyInfo() == nil, method .. ": clear hides now")

	local guideStop = { { map = 1, x = 0.56, y = 0.5, title = "Next guide step" } }
	local focused, guideCalls = 0, 0
	t.resetPlans()
	t.run(60, function()
		focused = focused + 1
		if focused % 5 == 0 then
			env.C_SuperTrack.SetSuperTrackedQuestID(focused % 10 == 0 and 101 or 0)
			ns.FocusedTrackingChanged("SUPER_TRACKING_CHANGED", false, true, false)
			api.NavigateRoute("RestedXP", guideStop)
			api.NavigateRoute("Guidelime", guideStop)
			api.NavigateRoute("Dugi", guideStop)
			guideCalls = guideCalls + 3
		end
		c:Step()
	end)
	assert(guideCalls > 0, method .. ": automatic sources did try")
	assert(not ns.HasJourney() and ns.JourneyGoal() == nil and ns.JourneyInfo() == nil, method .. ": no restart")
	assert(t.plans() == 0, method .. ": zero planner calls over 60s after clear, got " .. t.plans())

	state.kind, state.id = "none", 0
	d.move({ map = 1, x = 0, y = 0, z = 0 })
	d.fire("PLAYER_ENTERING_WORLD")
	d.fire("ZONE_CHANGED_NEW_AREA")
	d.fire("PLAYER_REGEN_ENABLED")
	t.run(30)
	assert(not ns.HasJourney() and ns.JourneyGoal() == nil and ns.JourneyInfo() == nil, method .. ": gone on leaving")
end
print("journey_arrival_spec: clears inside survive focus, guides and queued stops over 60s and on leaving")

do
	local d, ns, api, state, t = clearRig()
	d.move({ map = 36, x = 50, y = 50, z = 0 })
	ns.StartJourney({ map = 1, x = 1000, y = 0, label = "First" })
	ns.PlayerClear()
	api.NavigateRoute("RestedXP", { { map = 1, x = 0.56, y = 0.5, title = "Guide noise" } })
	assert(not ns.HasJourney(), "guide noise after clear starts nothing")

	assert(d.click({ map = 1, x = 2500, y = -500 }), "map click inside instance is accepted")
	local goal = assert(ns.JourneyGoal())
	assert(goal.map == 1 and suspended(ns) and ns.JourneyInfo() == nil, "pick waits suspended")
	assert(not ns.IsJourneyGuided(), "no guidance shown while waiting inside")
	t.resetPlans()
	t.run(60)
	assert(t.plans() == 0 and ns.JourneyGoal() == goal, "player pick makes zero planner calls for 60s inside")

	ns.PlayerClear()
	assert(ns.StartJourney({ map = 1, x = 1800, y = 200, label = "Second pick" }), "StartJourney accepted")
	local second = ns.JourneyGoal()
	assert(second and second.label == "Second pick" and suspended(ns), "direct pick waits suspended too")
	d.move({ map = 1, x = 700, y = 300, z = 0 })
	state.kind, state.id = "none", 0
	d.fire("PLAYER_ENTERING_WORLD")
	d.fire("ZONE_CHANGED_NEW_AREA")
	d.update(0.1)
	d.path.settle()
	d.update(0.2)
	assert(not suspended(ns) and ns.JourneyGoal() == second and ns.IsJourneyGuided(), "resumes on leaving, guided")
end
print("journey_arrival_spec: player picks inside wait suspended until leaving")

-- The client withholding instance values never throws or suspends.
do
	local d, ns = instanceRig("party", 36)
	ns.StartJourney({ map = 1, x = 1000, y = 0, label = "Outside" })
	d.fire("PLAYER_ENTERING_WORLD")
	local original = d.env.GetInstanceInfo
	d.env.GetInstanceInfo = function()
		return "Secret", d.secret, 0, "", 5, 0, false, d.secret
	end
	assert(ns.JourneySuspended() == false and not ns.JourneyClearHolds(), "secret instance values guarded")
	d.env.GetInstanceInfo = original
end
print("journey_arrival_spec: secret instance values are guarded")

-- Corpse runs and instance holds compose in either order; the corpse run itself works outside.
local function corpseRig()
	local d, ns, _, state, t = instanceRig("none", 0)
	local env, ghost = d.env, false
	local corpse = { 1, 0.5, 0.5 } -- world (0, 0) on map 1 in this harness
	env.CreateColor = function(r, g, b)
		return { r = r, g = g, b = b }
	end
	env.UnitIsGhost = function()
		return ghost
	end
	env.C_DeathInfo = {
		GetCorpseMapPosition = function(uiMap)
			return corpse and corpse[1] == uiMap and env.CreateVector2D(corpse[2], corpse[3]) or nil
		end,
	}
	local maps = {
		[1] = { mapType = 3, parentMapID = 10 },
		[10] = { mapType = 2, parentMapID = 0 },
		[36] = { mapType = 3, parentMapID = 1 },
	}
	env.C_Map.GetMapInfo = function(uiMap)
		return maps[uiMap]
	end
	ns.db.corpse = true
	d.load("Journey/Corpse.lua")
	return d, ns, state, t, function(value)
		if value ~= nil then
			ghost = value
		end
		return ghost
	end
end

do
	local d, ns, state, t, ghost = corpseRig()
	d.move({ map = 1, x = 0, y = 0, z = 0 })
	d.begin({ map = 1, x = 0, y = 0, z = 0 }, { map = 1, x = 1200, y = 0, z = 0 })
	local goal = assert(ns.JourneyGoal())
	ghost(true)
	d.move({ map = 1, x = 300, y = 400, z = 0 })
	d.fire("PLAYER_ALIVE")
	d.update(0.6)
	assert(ns.Corpse.Active() and ns.JourneyInfo() == "Return to your corpse", "corpse run outside")

	state.kind, state.id = "party", 36
	d.move({ map = 36, x = 100, y = 100, z = 0 })
	d.fire("PLAYER_ENTERING_WORLD")
	d.fire("ZONE_CHANGED_NEW_AREA")
	t.resetPlans()
	t.run(60)
	assert(suspended(ns) and ns.Corpse.Active() and ns.JourneyGoal() == goal, "run and goal both kept inside instance")
	assert(ns.JourneyInfo() == nil and not ns.IsJourneyGuided() and d.shown() == nil, "no guidance while inside")
	assert(t.plans() == 0, "corpse run inside instance makes zero planner calls over 60s")

	state.kind, state.id = "none", 0
	d.move({ map = 1, x = 350, y = 420, z = 0 })
	d.fire("PLAYER_ENTERING_WORLD")
	d.fire("ZONE_CHANGED_NEW_AREA")
	d.update(0.6)
	assert(ns.Corpse.Active() and ns.JourneyInfo() == "Return to your corpse", "corpse run back outside")
	assert(d.shown() and d.shown().legs[1].color ~= nil and ns.IsJourneyGuided(), "corpse line and arrow back outside")

	ghost(false)
	d.fire("PLAYER_UNGHOST")
	d.update(0.2)
	d.path.settle()
	assert(not ns.Corpse.Active() and ns.JourneyGoal() == goal and ns.IsJourneyGuided(), "alive: back guided")
end
print("journey_arrival_spec: corpse run then instance suspension compose")

do
	local d, ns, state, t, ghost = corpseRig()
	d.move({ map = 1, x = 0, y = 0, z = 0 })
	d.begin({ map = 1, x = 0, y = 0, z = 0 }, { map = 1, x = 1200, y = 0, z = 0 })
	ns.ToggleJourneyGuide()
	local goal = assert(ns.JourneyGoal())
	state.kind, state.id = "party", 36
	d.move({ map = 36, x = 100, y = 100, z = 0 })
	d.fire("PLAYER_ENTERING_WORLD")
	d.fire("ZONE_CHANGED_NEW_AREA")
	assert(suspended(ns) and ns.JourneyInfo() == nil, "unguided journey suspended inside")

	ghost(true)
	d.fire("PLAYER_ALIVE")
	d.fire("ZONE_CHANGED_NEW_AREA")
	d.update(0.6)
	assert(ns.Corpse.Active() and suspended(ns) and ns.JourneyInfo() == nil, "instance hold survives corpse run inside")

	ghost(false)
	d.fire("PLAYER_UNGHOST")
	t.resetPlans()
	t.run(20)
	assert(not ns.Corpse.Active() and suspended(ns) and ns.JourneyGoal() == goal, "corpse end keeps hold")
	assert(ns.JourneyInfo() == nil and t.plans() == 0, "still no rows or planner calls after resurrecting inside")

	d.move({ map = 1, x = 800, y = -100, z = 0 })
	state.kind, state.id = "none", 0
	d.fire("PLAYER_ENTERING_WORLD")
	d.fire("ZONE_CHANGED_NEW_AREA")
	d.update(0.2)
	d.path.settle()
	d.update(0.2)
	assert(ns.JourneyGoal() == goal and ns.JourneyInfo() ~= nil and d.shown(), "unguided journey resumes after leaving")
	assert(not ns.IsJourneyGuided(), "unguided state survived corpse and instance holds")
end

do
	local d, ns, state, _, ghost = corpseRig()
	d.move({ map = 1, x = 0, y = 0, z = 0 })
	d.begin({ map = 1, x = 0, y = 0, z = 0 }, { map = 1, x = 1200, y = 0, z = 0 })
	local goal = assert(ns.JourneyGoal())
	state.kind, state.id = "party", 36
	d.move({ map = 36, x = 100, y = 100, z = 0 })
	d.fire("PLAYER_ENTERING_WORLD")
	assert(suspended(ns) and ns.JourneyInfo() == nil, "instance hold before release")

	ghost(true)
	state.kind, state.id = "none", 0
	d.move({ map = 1, x = 300, y = 400, z = 0 })
	d.fire("PLAYER_ALIVE")
	d.fire("ZONE_CHANGED_NEW_AREA")
	d.update(0.6)
	assert(ns.Corpse.Active() and ns.JourneyInfo() == "Return to your corpse" and ns.IsJourneyGuided(), "ghost runs")
	assert(ns.JourneyGoal() == goal and not suspended(ns), "journey still waits behind the corpse run")

	ghost(false)
	d.fire("PLAYER_UNGHOST")
	d.update(0.2)
	d.path.settle()
	assert(not ns.Corpse.Active() and ns.JourneyGoal() == goal and ns.IsJourneyGuided(), "alive resumes guided")
end
print("journey_arrival_spec: instance hold then corpse run compose in both exits")

-- Real Tracker, Arrow, Compass and Route (minimap) modules stand down on the shared predicate and come back.
do
	local d, ns, _, state, t = instanceRig("none", 0)
	local env = d.env
	ns.db.compass, ns.db.arrow = true, true
	local function noop() end
	local function retFalse()
		return false
	end
	local function retNil()
		return nil
	end
	local function retZero()
		return 0
	end
	local function retOne()
		return 1
	end
	local function rgba()
		return 1, 1, 1, 1
	end
	local function wrap(_, s)
		return s
	end
	local function col()
		return { r = 1, g = 1, b = 1, GetRGBA = rgba, WrapTextInColorCode = wrap }
	end
	env.CreateColor = col
	for _, k in ipairs({ "NORMAL_FONT_COLOR", "GRAY_FONT_COLOR", "RED_FONT_COLOR", "HIGHLIGHT_FONT_COLOR" }) do
		env[k] = col()
	end
	env.OBJECTIVE_TRACKER_COLOR = { Normal = col(), NormalHighlight = col(), Header = col() }
	local function sets(key, value)
		return function(self)
			self[key] = value
		end
	end
	local function get(key, fallback)
		return function(self)
			local v = self[key]
			if v == nil then
				return fallback
			end
			return v
		end
	end
	local function isShown(self)
		return not self.hidden
	end
	local newRegion
	local methods = {
		Show = sets("hidden", false),
		Hide = sets("hidden", true),
		SetShown = function(self, v)
			self.hidden = not v
		end,
		IsShown = isShown,
		IsVisible = isShown,
		SetSize = function(self, w, h)
			self.width, self.height = w, h
		end,
		SetWidth = sets("width"),
		GetWidth = get("width", 200),
		GetHeight = get("height", 200),
		GetEffectiveScale = retOne,
		GetStringWidth = function()
			return 20
		end,
		SetText = sets("text"),
		SetScript = function(self, k, fn)
			self.scripts = self.scripts or {}
			self.scripts[k] = fn
		end,
		GetScript = function(self, k)
			return self.scripts and self.scripts[k]
		end,
		IsMouseEnabled = retFalse,
		CreateTexture = function()
			return newRegion()
		end,
		CreateFontString = function()
			return newRegion()
		end,
		CreateLine = function()
			return newRegion()
		end,
		CreateAnimationGroup = function()
			local anim
			anim = setmetatable({}, {
				__index = function(_, k)
					if k == "CreateAnimation" then
						return function()
							return anim
						end
					end
					return noop
				end,
			})
			return anim
		end,
	}
	newRegion = function()
		return setmetatable({}, {
			__index = function(_, k)
				if methods[k] then
					return methods[k]
				end
				if type(k) == "string" and k:sub(1, 1):match("%u") then
					return noop
				end
			end,
		})
	end
	local allFrames = {}
	local function newFrame()
		local f = newRegion()
		f.hidden = false
		allFrames[#allFrames + 1] = f
		return f
	end
	env.CreateFrame, env.UIParent, env.Minimap = newFrame, newFrame(), newFrame()
	local wmf = newFrame()
	wmf.hidden = true
	function wmf:IsVisible()
		return false
	end
	function wmf:GetMapID()
		return 1
	end
	env.WorldMapFrame = wmf
	env.CreateFromMixins = function(a, b)
		local copy = {}
		for k, v in pairs(a or {}) do
			copy[k] = v
		end
		for k, v in pairs(b or {}) do
			copy[k] = v
		end
		return copy
	end
	env.C_Navigation = { GetFrame = retNil, GetTargetState = retZero, HasValidScreenPosition = retFalse }
	env.Enum.NavigationState = { InRange = 1, Occluded = 2 }
	env.Enum.SuperTrackingType = { UserWaypoint = 3 }
	env.GetCVarBool, env.IsOutdoors = retFalse, retFalse

	ns.Art = {
		Icon = noop,
		Fit = noop,
		FlightAtlas = function()
			return "atlas"
		end,
		FileMarkup = function()
			return ""
		end,
		ModeMarkup = function()
			return ""
		end,
	}
	ns.CastButton = { Apply = noop, Show = noop, Shows = noop, Applied = retFalse, Refresh = noop }
	ns.CompanionMaps = { OpenWaypointMarksStop = retFalse }
	ns.GoalPinFile = function()
		return "pin"
	end
	ns.GoalPinActive = retFalse
	ns.PIN_FILE = "pin"
	ns.NumberFile = function()
		return "num"
	end
	ns.SetTransportIcon = noop
	ns.Mover = { Stock = noop, Attach = noop }
	ns.TurnAround = { Behind = retFalse }
	ns.BEHIND_ALPHA = 0.4
	ns.StopSize = 16
	ns.NearestDock = retNil
	ns.RefreshQuestPins = noop
	ns.QueueMapRefresh = noop
	ns.IsSquareMinimap = retFalse
	ns.MinimapRouteView = function()
		return 100, 0
	end
	ns.ProjectToMap = function()
		return 0.5, 0.5
	end
	ns.Strokes = {
		New = function()
			return { n = 0 }
		end,
		Minimap = retNil,
	}
	local pool = {
		ReleaseAll = noop,
		EnumerateActive = function()
			return retNil
		end,
		Acquire = noop,
	}
	ns.Canvas = {
		PinMixin = {},
		Pool = function()
			return pool
		end,
		Watch = noop,
	}
	ns.OpenMapAddon = setmetatable({
		Canvas = retNil,
		Wide = retFalse,
		Stitched = retFalse,
		WatchPinOwner = noop,
		ShowsFollowedPin = retFalse,
	}, { __index = ns.OpenMapAddon })
	ns.Corpse = { Active = retFalse, Point = retNil }
	local trackerModule
	env.ForeverCore.TrackerSection = {
		Create = function()
			local m = newFrame()
			m.Header = newFrame()
			m.Header.Text = newRegion()
			m.blocks = {}
			trackerModule = m
			return m
		end,
		UpdateText = noop,
	}
	env.ForeverCore.TrackerLine = { SetInteractive = noop }

	for _, file in ipairs({ "UI/Route.lua", "UI/Arrow.lua", "UI/Compass.lua", "UI/Tracker.lua" }) do
		d.load(file)
	end
	d.move({ map = 1, x = 0, y = 0, z = 0 })
	assert(ns.StartJourney({ map = 1, x = 1200, y = 0, label = "Goal" }))
	d.path.settle()
	d.update(0.5)
	ns.RefreshTracker()
	ns.RefreshCompass()
	local mini, comp
	for _, f in ipairs(allFrames) do
		if f.usesForeverMinimapView then
			mini = f
		end
		if f.Goal and f.Stop and f.Bend then
			comp = f
		end
	end
	assert(mini and comp, "minimap route and compass frames created")
	assert(
		#trackerModule.blocks == 1 and mini:IsShown() and comp:IsShown(),
		"outside tracker, minimap and compass show"
	)
	assert(ns.GuideState() ~= nil and ns.GuideTargets() ~= nil and ns.ArrowLeads(), "outside arrow guides")

	state.kind, state.id = "party", 36
	d.move({ map = 36, x = 50, y = 50, z = 0 })
	d.fire("PLAYER_ENTERING_WORLD")
	d.fire("ZONE_CHANGED_NEW_AREA")
	t.resetPlans()
	t.run(60)
	ns.RefreshTracker()
	ns.RefreshCompass()
	assert(#trackerModule.blocks == 0, "inside no tracker journey block")
	assert(not mini:IsShown(), "inside minimap route hidden")
	assert(ns.GuideState() == nil and ns.GuideTargets() == nil and not ns.ArrowLeads(), "inside arrow guidance nil")
	assert(not comp:IsShown(), "inside compass hidden")
	assert(t.plans() == 0, "zero planner calls over 60s inside with real UI loaded")

	state.kind, state.id = "none", 0
	d.move({ map = 1, x = 100, y = 0, z = 0 })
	d.fire("PLAYER_ENTERING_WORLD")
	d.fire("ZONE_CHANGED_NEW_AREA")
	d.path.settle()
	d.update(0.5)
	ns.RefreshTracker()
	ns.RefreshCompass()
	assert(#trackerModule.blocks == 1 and mini:IsShown() and comp:IsShown(), "leaving restores UI")
	assert(ns.GuideState() ~= nil and ns.ArrowLeads(), "on leaving arrow guides again")
end
print("journey_arrival_spec: real tracker, minimap, arrow and compass readers follow suspension")
