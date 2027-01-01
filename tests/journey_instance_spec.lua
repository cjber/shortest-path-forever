-- Instance suspension: in a party, raid, pvp, arena or scenario instance, every journey waits out the visit.
local instanceRig = assert(loadfile("tests/instance_rig.lua"))()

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
	assert(ns.JourneySuspended(), kind .. ": outside goal is suspended inside")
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
	assert(not ns.JourneySuspended(), kind .. ": suspension lifts on leaving")
	assert(ns.JourneyGoal() == goal and ns.JourneyInfo() and d.shown(), kind .. ": route is back on leaving")
	assert(ns.IsJourneyGuided(), kind .. ": guided again on leaving as before")
	assert(
		from and from.map == 1 and math.abs(from.x - 500) < 60 and math.abs(from.y - 200) < 60,
		kind .. ": new origin"
	)
end
print("journey_instance_spec: journeys suspend in each instance type and resume outside")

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
print("journey_instance_spec: unguided journeys stay unguided across suspension")

-- Instance types that are "none" (Deeprun Tram) plan normally; own-map goals wait suspended until exit.
do
	local tram, ns, _, _, t = instanceRig("none", 369)
	tram.move({ map = 369, x = 10, y = 10, z = 0 })
	t.resetPlans()
	assert(ns.StartJourney({ map = 1, x = 1200, y = 0, label = "Surface" }))
	tram.path.settle()
	assert(ns.JourneySuspended() == false and ns.JourneyInfo() ~= nil and t.plans() > 0, "Deeprun Tram plans normally")
	t.run(10)
	assert(ns.JourneySuspended() == false and ns.JourneyInfo() ~= nil, "Deeprun Tram's none type is not suspended")

	for _, kind in ipairs({ "party", "raid", "pvp", "arena", "scenario" }) do
		local own, n, api, state, ot = instanceRig(kind, 36)
		n.Entrances = { [36] = { name = "Deadmines", map = 1, x = 3000, y = 0 } }
		own.move({ map = 36, x = 10, y = 10, z = 0 })
		ot.resetPlans()
		local goal = { map = 36, x = 200, y = 200, label = "Inside goal" }
		assert(n.StartJourney(goal), kind .. ": own-map player pick accepted")
		own.path.settle()
		ot.run(60)
		assert(n.JourneySuspended(), kind .. ": own-map goal is suspended inside")
		assert(n.HasJourney() and n.JourneyGoal() == goal, kind .. ": own-map goal is kept")
		assert(n.JourneyInfo() == nil, kind .. ": own-map goal shows no tracker rows")
		assert(
			not n.IsJourneyGuided() and not n.JourneyReplanning(),
			kind .. ": own-map goal has no guidance or replan"
		)
		assert(own.shown() == nil and ot.arrow() == nil, kind .. ": own-map goal draws no route or arrow")
		assert(ot.plans() == 0, kind .. ": zero planner calls over 60s for own-map goal, got " .. ot.plans())

		-- A new own-map goal set inside by a guide waits suspended too, with no itinerary preview or hop plans.
		assert(
			api.NavigateRoute("Guide", {
				{ map = 36, x = 0.5, y = 0.5, title = "Inside boss" },
				{ map = 36, x = 0.55, y = 0.55, title = "Second boss" },
			}),
			kind .. ": guide own-map route accepted"
		)
		own.path.settle()
		ot.run(60)
		assert(n.JourneySuspended() and n.JourneyInfo() == nil, kind .. ": guide own-map goal suspended")
		assert(not n.IsJourneyGuided() and own.shown() == nil and ot.arrow() == nil, kind .. ": no route or arrow")
		assert(#n.JourneyPreview() == 0 and #n.StopsToMark() == 0, kind .. ": no itinerary preview or marks inside")
		assert(ot.plans() == 0, kind .. ": zero planner calls over 60s for guide own-map route, got " .. ot.plans())

		-- Leaving lifts suspension and routes the inside destination to its entrance door.
		state.kind, state.id = "none", 0
		own.move({ map = 1, x = 100, y = 0, z = 0 })
		own.fire("PLAYER_ENTERING_WORLD")
		own.fire("ZONE_CHANGED_NEW_AREA")
		own.update(0.1)
		own.path.settle()
		own.update(0.2)
		local plan = assert(n.JourneyPlan(), kind .. ": own-map goal plans on leaving")
		assert(
			not n.JourneySuspended() and n.JourneyInfo() ~= nil and own.shown() ~= nil,
			kind .. ": route back outside"
		)
		assert(n.IsJourneyGuided(), kind .. ": guided again on leaving")
		assert(n.JourneyGoal().entrance == 36, kind .. ": inside point becomes its entrance door on leaving")
		assert(plan.legs[#plan.legs].to.x == 3000, kind .. ": routes to the entrance door on leaving")
	end
end
print("journey_instance_spec: none instance types plan normally and own-map instance goals wait until leaving")

-- Entering through the door completes its stop; any next stop, outside or inside, waits suspended until leaving.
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
	assert(api.CurrentStop("Guide") == 1 and not ns.JourneySuspended(), "door stop is the first stop outside")
	state.kind, state.id = "party", 36
	d.move({ map = 36, x = 100, y = 100, z = 0 })
	d.fire("PLAYER_ENTERING_WORLD")
	assert(api.CurrentStop("Guide") == 2, "going in completed the door stop")
	local goal = assert(ns.JourneyGoal())
	assert(
		goal.label == "Outside next" and ns.JourneySuspended() and ns.JourneyInfo() == nil,
		"outside next stop is suspended"
	)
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
	assert(
		not ns.JourneySuspended() and goal == ns.JourneyGoal() and plan.legs[#plan.legs].to.x == target.x,
		"next resumes"
	)

	-- A stop finished by hand on the way in stays finished.
	local hand, hn, happi, hstate = instanceRig("none", 0)
	hand.move({ map = 1, x = 0, y = 0, z = 0 })
	assert(happi.NavigateRoute("Guide", {
		{ map = 1, x = 0.55, y = 0.5, title = "One" },
		{ map = 1, x = 0.6, y = 0.5, title = "Two" },
	}))
	hand.path.settle()
	while hn.JourneyGoal().label == "One" and hn.SkipJourneyStep() do
		hstate.skipped = true
	end
	hstate.kind, hstate.id = "party", 36
	hand.fire("PLAYER_ENTERING_WORLD")
	hstate.kind, hstate.id = "none", 0
	hand.fire("PLAYER_ENTERING_WORLD")
	hand.update(0.2)
	assert(hstate.skipped and hn.JourneyGoal().label == "Two", "the next stop leads on the way out")

	local inside, n, iapi, istate, it = instanceRig("none", 0)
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
	it.resetPlans()
	it.run(60)
	assert(iapi.CurrentStop("Guide") == 2, "entering still completes the door stop when next is inside")
	assert(n.JourneySuspended() and n.JourneyInfo() == nil and not n.IsJourneyGuided(), "inside next waits suspended")
	assert(inside.shown() == nil and it.arrow() == nil and it.plans() == 0, "no route, arrow or plans while inside")
	istate.kind, istate.id = "none", 0
	inside.move({ map = 1, x = 100, y = 0, z = 0 })
	inside.fire("PLAYER_ENTERING_WORLD")
	inside.fire("ZONE_CHANGED_NEW_AREA")
	inside.update(0.1)
	inside.path.settle()
	inside.update(0.2)
	local insidePlan = assert(n.JourneyPlan(), "inside next resumes on leaving")
	assert(not n.JourneySuspended() and n.JourneyInfo() ~= nil and n.IsJourneyGuided(), "resumed guided on leaving")
	assert(
		n.JourneyGoal().entrance == 36 and insidePlan.legs[#insidePlan.legs].to.x == 3000,
		"inside next routes to door outside"
	)
end
print("journey_instance_spec: entering completes a door stop and suspends any next stop until leaving")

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

for _, method in ipairs({ "player", "clear" }) do
	local d, ns, api, state, t, env = clearRig()
	d.move({ map = 36, x = 50, y = 50, z = 0 })
	ns.StartJourney({ map = 1, x = 1200, y = 0, label = "Outdoor" })
	local c = ns.JourneyStopsEditor.new()
	c:Add({ map = 1, x = 0.502, y = 0.5 })
	c:Add({ map = 1, x = 0.503, y = 0.5 })
	assert(c:Start() and c.job, method .. ": stop ordering queued before clear")
	if method == "player" then
		ns.PlayerClear()
	else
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
print("journey_instance_spec: clears inside survive focus, guides and queued stops over 60s and on leaving")

do
	local d, ns, api, state, t = clearRig()
	d.move({ map = 36, x = 50, y = 50, z = 0 })
	ns.StartJourney({ map = 1, x = 1000, y = 0, label = "First" })
	ns.PlayerClear()
	api.NavigateRoute("RestedXP", { { map = 1, x = 0.56, y = 0.5, title = "Guide noise" } })
	assert(not ns.HasJourney(), "guide noise after clear starts nothing")

	assert(d.click({ map = 1, x = 2500, y = -500 }), "map click inside instance is accepted")
	local goal = assert(ns.JourneyGoal())
	assert(goal.map == 1 and ns.JourneySuspended() and ns.JourneyInfo() == nil, "pick waits suspended")
	assert(not ns.IsJourneyGuided(), "no guidance shown while waiting inside")
	t.resetPlans()
	t.run(60)
	assert(t.plans() == 0 and ns.JourneyGoal() == goal, "player pick makes zero planner calls for 60s inside")

	ns.PlayerClear()
	assert(ns.StartJourney({ map = 1, x = 1800, y = 200, label = "Second pick" }), "StartJourney accepted")
	local second = ns.JourneyGoal()
	assert(second and second.label == "Second pick" and ns.JourneySuspended(), "direct pick waits suspended too")
	d.move({ map = 1, x = 700, y = 300, z = 0 })
	state.kind, state.id = "none", 0
	d.fire("PLAYER_ENTERING_WORLD")
	d.fire("ZONE_CHANGED_NEW_AREA")
	d.update(0.1)
	d.path.settle()
	d.update(0.2)
	assert(
		not ns.JourneySuspended() and ns.JourneyGoal() == second and ns.IsJourneyGuided(),
		"resumes on leaving, guided"
	)
end
print("journey_instance_spec: player picks inside wait suspended until leaving")

do
	local d, ns, api, state = instanceRig("none", 0)
	assert(api.Navigate("Guide", 1, 0.5, 0.48))
	d.path.settle()
	assert(ns.JourneyPlan())
	state.kind, state.id = "party", 36
	d.fire("PLAYER_ENTERING_WORLD")
	assert(api.Navigate("Guide", 1, 0.5, 0.46))
	local plan, index, departed = ns.JourneyPlan()
	assert(not plan and index == 1 and not departed, "retarget inside discards the old plan and progress")
	state.kind, state.id = "none", 0
	d.move({ map = 1, x = 1000, y = 0 })
	d.fire("PLAYER_ENTERING_WORLD")
	d.update(0.2)
	assert(api.CurrentStop("Guide") and ns.JourneyGoal().x > 1900, "the old destination cannot arrive")
end

do
	local d, ns, api, state, t = instanceRig("none", 0)
	ns.Entrances = { [36] = { name = "Deadmines", map = 1, x = 3000, y = 0 } }
	assert(api.Navigate("Guide", 1, 0.51, 0.5))
	d.path.settle()
	assert(api.Pause("Guide"))
	state.kind, state.id = "party", 36
	d.fire("ZONE_CHANGED_NEW_AREA")
	assert(not api.Resume("Guide"), "a waiting journey cannot resume guidance inside")
	assert(not api.SkipLeg("Guide"), "skipping cannot redraw or finish a waiting journey")
	d.move({ map = 36, x = 100, y = 0 })
	t.resetPlans()
	assert(api.Navigate("Guide", 36, 0.51, 0.5))
	d.path.settle()
	t.run(60)
	assert(ns.JourneySuspended() and not ns.IsJourneyGuided() and ns.JourneyInfo() == nil, "own-map replacement waits")
	assert(t.plans() == 0, "own-map replacement plans nothing inside")
	state.kind, state.id = "none", 0
	d.move({ map = 1, x = 100, y = 0 })
	d.fire("PLAYER_ENTERING_WORLD")
	d.path.settle()
	local batches = #d.path.batches
	d.update(0.2)
	assert(ns.IsJourneyGuided() and #d.path.batches == batches, "an own-map replacement starts guided once on leaving")
end

do
	local d, ns, api = clearRig()
	assert(api.Navigate("Guide", 1, 0.51, 0.5))
	assert(api.Cancel("Guide") and not ns.JourneyClearHolds(), "a guide can cancel its own step")
	assert(api.Navigate("Guide", 36, 0.51, 0.5), "the next guide step can start")
	ns.PlayerClear()
	local points, validated = ns.APIStops.Points, false
	ns.APIStops.Points = function(...)
		validated = true
		return points(...)
	end
	assert(api.NavigateRoute("Guide", {}) == false and not api.Navigate("Guide", "junk", 0, 0))
	assert(validated, "the hold is checked after the stop is validated")
	ns.APIStops.Points = points
	assert(api.Navigate("Guide", 1, 0.51, 0.5) == false and not ns.HasJourney(), "held submissions report refusal")
	assert(ns.StartJourney({ map = 1, x = 700, y = 0, questID = 101 }))
	d.fire("QUEST_TURNED_IN", 101)
	assert(not ns.HasJourney() and ns.JourneyClearHolds(), "quest completion preserves the player's clear")
	local fresh, other, _, state = instanceRig("party", 36)
	other.charDB = ns.charDB
	fresh.fire("PLAYER_ENTERING_WORLD")
	assert(other.JourneyClearHolds(), "the same visit stays cleared through a reload")
	state.id = 43
	fresh.fire("ZONE_CHANGED_NEW_AREA")
	assert(not other.JourneyClearHolds(), "a direct summon to another instance ends the clear")
end

do
	local _, ns = clearRig()
	local c = ns.JourneyStopsEditor.new()
	assert(c:Add({ map = 1, x = 0.502, y = 0.5 }))
	c.manual = true
	assert(c:Start() and ns.HasJourney())
	c:Stop()
	assert(ns.JourneyClearHolds() and not ns.HasJourney(), "Stop is a player clear")
end

for _, manual in ipairs({ true, false }) do
	local d, ns, api = clearRig()
	d.move({ map = 36, x = 50, y = 50 })
	ns.PlayerClear()
	local c = ns.JourneyStopsEditor.new()
	assert(c:Add({ map = 1, x = 0.502, y = 0.5 }))
	assert(c:Add({ map = 1, x = 0.503, y = 0.5 }))
	c.manual = manual
	assert(c:Start())
	for _ = 1, 20 do
		c:Step()
	end
	assert(c.owner and api.CurrentStop(c.owner) and c.state == "paused", "fresh stops wait without locking in loading")
	c:Stop()
	assert(c:Editable() and not ns.HasJourney(), "the player can stop and edit the list inside")
end

do
	local d, ns, _, state, t = instanceRig("party", 36)
	assert(ns.StartJourney({ map = 1, x = 1000, y = 0 }))
	local reads = state.reads
	t.run(1)
	assert(d.queued() == 0, "the suspended driver sleeps")
	assert(state.reads == reads and reads == 1, "only login reads the instance")
	ns.PlayerClear()
	state.kind = d.secret
	d.fire("PLAYER_ENTERING_WORLD")
	assert(ns.JourneyClearHolds(), "a secret kind keeps the clear")
	state.kind, state.id = "none", 0
	d.update(1)
	assert(not ns.JourneyClearHolds(), "the retry confirms exit without another zone event")
end

do
	local _, ns = clearRig()
	ns.Entrances = { [43] = { name = "Door", map = 1, x = 1000, y = 0 } }
	assert(ns.StartJourney({ map = 43, x = 0, y = 0 }))
	local fresh, other, _, state = clearRig()
	other.Entrances, other.charDB = ns.Entrances, ns.charDB
	fresh.fire("PLAYER_ENTERING_WORLD")
	fresh.update(3)
	assert(other.JourneyGoal().entrance == 43, "reloading inside keeps the door's instance")
	state.id = 43
	fresh.fire("PLAYER_ENTERING_WORLD")
	assert(not other.HasJourney(), "entering the saved door completes the stop")
end

do
	local d, ns, _, state, t = instanceRig("none", 0)
	d.begin({ map = 1, x = 0, y = 0 }, { map = 1, x = 1200, y = 0 })
	assert(d.waypoint())
	local combat, writes = true, 0
	d.env.InCombatLockdown = function()
		return combat
	end
	for _, api in ipairs({ d.env.C_Map, d.env.C_SuperTrack }) do
		for _, name in ipairs({
			"SetUserWaypoint",
			"ClearUserWaypoint",
			"SetSuperTrackedUserWaypoint",
			"SetSuperTrackedQuestID",
		}) do
			local write = api[name]
			if write then
				api[name] = function(...)
					writes = writes + 1
					return write(...)
				end
			end
		end
	end
	d.fire("PLAYER_REGEN_DISABLED")
	state.kind, state.id = "party", 36
	d.fire("PLAYER_ENTERING_WORLD")
	assert(not ns.IsJourneyGuided() and not d.waypoint(), "entering in combat puts the pin away")
	combat = false
	d.fire("PLAYER_REGEN_ENABLED")
	combat, writes = true, 0
	d.fire("PLAYER_REGEN_DISABLED")
	t.resetPlans()
	local batches = #d.path.batches
	state.kind, state.id = "none", 0
	d.fire("PLAYER_ENTERING_WORLD")
	d.update(0.5)
	assert(#d.path.batches == batches and t.plans() == 0 and writes == 0, "exit waits for combat to end")
	combat = false
	d.fire("PLAYER_REGEN_ENABLED")
	d.update(0.2)
	assert(ns.IsJourneyGuided() and d.waypoint() and writes > 0, "regen restores guidance outside")
end

do
	local d, ns, _, state, t = instanceRig("none", 0)
	d.env.CreateFromMixins = function()
		return {}
	end
	ns.Canvas.Pool = function()
		return { ReleaseAll = function() end }
	end
	ns.Canvas.Watch = function() end
	d.env.WorldMapFrame.IsVisible = function()
		return false
	end
	ns.IsObservingRide = function()
		return false
	end
	ns.Hearthstone = function()
		return {
			place = { map = 1, x = 1100, y = 0, item = 6948, spell = 8690, bind = true, cast = 10000 },
			readyAt = 0,
		}
	end
	d.load("Journey/FactionHint.lua")
	d.load("UI/HearthPin.lua")
	d.begin({ map = 1, x = 0, y = 0 }, { map = 1, x = 1200, y = 0 })
	ns.HearthSaving()
	ns.OtherFactionHint()
	local jobs = d.path.runs
	assert(#jobs == 2, "both comparisons queued before entry")
	state.kind, state.id = "party", 36
	d.fire("PLAYER_ENTERING_WORLD")
	assert(jobs[1].cancelled and jobs[2].cancelled, "entry cancels both comparisons")
	t.resetPlans()
	ns.HearthSaving()
	ns.OtherFactionHint()
	d.path.runAll()
	assert(t.plans() == 0, "hovering cannot plan for a suspended journey")
end

do
	local d, ns, _, state, t = instanceRig(nil, nil)
	ns.Entrances = { [36] = { name = "Door", map = 1, x = 1000, y = 0 } }
	d.move({ map = 36, x = 100, y = 0 })
	ns.PlayerClear()
	local point = { map = 36, x = 1000, y = 0 }
	assert(ns.StartJourney(point))
	assert(ns.JourneySuspended() and t.plans() == 0, "unknown login map waits for a readable answer")
	state.kind, state.id = "party", 36
	d.update(1)
	assert(
		ns.JourneyGoal() == point and ns.JourneySuspended() and not ns.IsJourneyGuided() and t.plans() == 0,
		"retry keeps the own-map destination suspended inside"
	)
	assert(ns.JourneyClearHolds(), "the player clear belongs to the first confirmed visit")
	state.kind, state.id = "none", 0
	d.move({ map = 1, x = 0, y = 0 })
	d.fire("PLAYER_ENTERING_WORLD")
	d.path.settle()
	assert(ns.JourneyGoal().entrance == 36 and ns.IsJourneyGuided(), "leaving resumes to the door")
end

-- A clear made before the login map is readable holds nothing once the player turns out to be outdoors.
do
	local d, ns, _, state = instanceRig(nil, nil)
	ns.PlayerClear()
	assert(ns.JourneyClearHolds(), "an unknown login map keeps the clear")
	state.kind, state.id = "none", 0
	d.update(1)
	assert(not ns.JourneyClearHolds(), "outdoors the clear is over")
end

-- A clear made while the client names no instance yet belongs to that visit, through a reload and a graveyard outside.
do
	local d, ns, _, state = instanceRig("none", 0)
	state.kind, state.id = "party", 0
	d.fire("PLAYER_ENTERING_WORLD")
	ns.PlayerClear()
	state.id = 36
	d.update(1)
	assert(ns.JourneyClearHolds(), "a clear before the instance is named holds inside")

	_, ns = instanceRig(nil, nil)
	ns.PlayerClear()
	local fresh, other, _, again = instanceRig(nil, nil)
	other.charDB = ns.charDB
	assert(other.JourneyClearHolds(), "an unnamed visit's clear survives a reload")
	fresh.env.UnitIsDeadOrGhost = function()
		return true
	end
	again.kind, again.id = "none", 0
	fresh.update(1)
	assert(other.JourneyClearHolds(), "a ghost outside keeps it")
	fresh.env.UnitIsDeadOrGhost = function()
		return false
	end
	again.kind, again.id = "party", 36
	fresh.fire("PLAYER_ENTERING_WORLD")
	assert(other.JourneyClearHolds(), "it holds back inside")
end

-- What the player settled on the way in still holds on the way out.
local function visit(d, state)
	state.kind, state.id = "party", 36
	d.fire("PLAYER_ENTERING_WORLD")
	d.update(0.2)
	state.kind, state.id = "none", 0
	d.fire("PLAYER_ENTERING_WORLD")
	d.update(0.2)
	d.path.settle()
end

do
	local d, ns, _, state = instanceRig("none", 0)
	d.begin({ map = 1, x = 0, y = 0 }, { map = 1, x = 1200, y = 0 })
	d.env.C_SuperTrack.SetSuperTrackedQuestID(101)
	d.update(0.2)
	assert(ns.JourneyGuide.Yielded(), "a picked quest takes native navigation over")
	visit(d, state)
	assert(ns.IsJourneyGuided() and ns.JourneyGuide.Yielded(), "the guide still leaves it to the player")
	assert(d.env.C_SuperTrack.GetSuperTrackedQuestID() == 101 and not d.waypoint(), "the quest is still tracked")
end

local function hearthRig()
	local d, ns, _, state = instanceRig("none", 0)
	ns.teleports = { { map = 1, x = 6930, y = 0, spell = 8690, item = 6948, bind = true, cast = 10000 } }
	ns.teleportReady = { 0 }
	d.begin({ map = 1, x = 0, y = 0 }, { map = 1, x = 7000, y = 0 })
	assert(d.shown().legs[1].teleport.item == 6948, "the journey first picks the Hearthstone")
	return d, ns, state
end

do
	local d, ns, state = hearthRig()
	assert(ns.SkipJourneyStep(1))
	visit(d, state)
	assert(ns.JourneyWithoutHearth() and not d.shown().legs[1].teleport, "a skipped Hearthstone stays skipped")

	d, ns, state = hearthRig()
	ns.teleports, ns.teleportReady = {}, {}
	visit(d, state)
	assert(not d.shown().legs[1].teleport, "a teleport lost inside is planned without")
end

do
	local d, ns, _, state = instanceRig("none", 0)
	d.begin({ map = 1, x = 0, y = 0 }, { map = 1, x = 1200, y = 0 })
	ns.ToggleJourneyGuide()
	state.kind, state.id = "party", 36
	d.fire("PLAYER_ENTERING_WORLD")
	local goal = ns.JourneyGoal()
	local renamed = { map = goal.map, x = goal.x, y = goal.y, z = goal.z, label = "Renamed" }
	assert(ns.RetargetJourney(renamed) and ns.JourneyGoal() == renamed, "a waiting stop takes its new name")
	state.kind, state.id = "none", 0
	d.fire("PLAYER_ENTERING_WORLD")
	d.update(0.2)
	assert(d.shown() and not ns.IsJourneyGuided(), "and stays unguided on the way out")
end

-- The client withholding instance values keeps the last readable answer.
do
	local d, ns = instanceRig("party", 36)
	ns.StartJourney({ map = 1, x = 1000, y = 0, label = "Outside" })
	d.fire("PLAYER_ENTERING_WORLD")
	local original = d.env.GetInstanceInfo
	d.env.GetInstanceInfo = function()
		return "Secret", d.secret, 0, "", 5, 0, false, d.secret
	end
	d.fire("ZONE_CHANGED_NEW_AREA")
	assert(ns.JourneySuspended() and not ns.JourneyInfo(), "secret instance values keep the pause")
	d.env.GetInstanceInfo = original
end
print("journey_instance_spec: secret instance values are guarded")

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
	wmf.IsVisible, wmf.GetMapID = retFalse, retOne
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
	ns.Mover = { Stock = noop, Attach = noop, LayoutKey = retNil, GetPlace = retNil }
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

	for _, file in ipairs({
		"UI/RoutePaint.lua",
		"UI/Route.lua",
		"UI/Arrow.lua",
		"UI/Compass.lua",
		"UI/Tracker.lua",
		"UI/DestinationPin.lua",
	}) do
		d.load(file)
	end
	ns.db.destinationPin = true
	ns.Entrances = { [36] = { name = "Deadmines", map = 1, x = 1200, y = 0 } }
	d.move({ map = 1, x = 0, y = 0, z = 0 })
	assert(ns.StartJourney({ map = 1, x = 1200, y = 0, label = "Goal" }))
	d.path.settle()
	d.update(0.5)
	ns.RefreshTracker()
	ns.RefreshCompass()
	ns.RefreshDestinationPin()
	local mini, comp
	for _, f in ipairs(allFrames) do
		if rawget(f, "usesForeverMinimapView") then
			mini = f
		end
		if rawget(f, "Goal") and rawget(f, "Stop") and rawget(f, "Bend") then
			comp = f
		end
	end
	assert(mini and comp, "minimap route and compass frames created")
	assert(
		#trackerModule.blocks == 1 and mini:IsShown() and comp:IsShown(),
		"outside tracker, minimap and compass show"
	)
	assert(ns.DestinationPinWanted(), "outside destination pin wanted")
	assert(ns.GuideState() ~= nil and ns.GuideTargets() ~= nil and ns.ArrowLeads(), "outside arrow guides")
	local reads = state.reads
	t.run(1)
	ns.RefreshTracker()
	ns.RefreshCompass()
	assert(state.reads == reads, "moving frames and UI readers share the cached instance")

	state.kind, state.id = "party", 36
	d.move({ map = 36, x = 50, y = 50, z = 0 })
	d.fire("PLAYER_ENTERING_WORLD")
	d.fire("ZONE_CHANGED_NEW_AREA")
	t.resetPlans()
	t.run(60)
	ns.RefreshTracker()
	ns.RefreshCompass()
	ns.RefreshDestinationPin()
	assert(#trackerModule.blocks == 0, "inside no tracker journey block")
	assert(not mini:IsShown(), "inside minimap route hidden")
	assert(ns.GuideState() == nil and ns.GuideTargets() == nil and not ns.ArrowLeads(), "inside arrow guidance nil")
	assert(not comp:IsShown(), "inside compass hidden")
	assert(not ns.DestinationPinWanted(), "inside destination pin unwanted")
	assert(t.plans() == 0, "zero planner calls over 60s inside with real UI loaded")

	-- An own-map goal set inside keeps every real UI surface hidden too.
	assert(ns.StartJourney({ map = 36, x = 200, y = 200, label = "Dungeon boss" }))
	t.run(60)
	ns.RefreshTracker()
	ns.RefreshCompass()
	ns.RefreshDestinationPin()
	assert(#trackerModule.blocks == 0, "own-map inside: no tracker journey block")
	assert(not mini:IsShown(), "own-map inside: minimap route hidden")
	assert(ns.GuideState() == nil and ns.GuideTargets() == nil and not ns.ArrowLeads(), "own-map inside: no arrow")
	assert(not comp:IsShown(), "own-map inside: compass hidden")
	assert(not ns.DestinationPinWanted(), "own-map inside: destination pin hidden")
	assert(t.plans() == 0, "own-map inside: zero planner calls over 60s with real UI loaded")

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
print("journey_instance_spec: real tracker, minimap, arrow, compass and destination pin follow suspension")

-- Inside an instance the client may withhold the player's position; API submissions still queue and plan on leaving.
do
	local d, ns, api, state, t = instanceRig("party", 36)
	d.move({})
	assert(ns.JourneyPosition() == nil, "player position withheld inside dungeon")
	t.resetPlans()
	assert(api.Navigate("Guide", 1, 0.55, 0.5, "After dungeon"), "Navigate accepted inside with nil position")
	assert(api.CurrentStop("Guide") == 1 and ns.JourneySuspended() and ns.JourneyInfo() == nil, "waits suspended")
	t.run(60)
	assert(t.plans() == 0 and api.CurrentStop("Guide") == 1, "zero planner calls while nil-position visit lasts")
	-- Retargeting while still inside with nil position updates the waiting stop instead of failing and clearing it.
	assert(api.Navigate("Guide", 1, 0.6, 0.5, "Updated step"), "updated step accepted inside with nil position")
	assert(ns.JourneyGoal().label == "Updated step" and ns.JourneySuspended(), "keeps updated waiting stop")
	state.kind, state.id = "none", 0
	d.move({ map = 1, x = 100, y = 0, z = 0 })
	d.fire("PLAYER_ENTERING_WORLD")
	d.fire("ZONE_CHANGED_NEW_AREA")
	d.update(0.1)
	d.path.settle()
	d.update(0.2)
	assert(not ns.JourneySuspended() and ns.JourneyPlan() ~= nil and ns.IsJourneyGuided(), "plans on leaving")
end
print("journey_instance_spec: nil position inside instance still accepts submissions and plans on leaving")
