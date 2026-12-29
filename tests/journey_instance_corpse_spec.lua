-- Dying around an instance visit: the corpse run and the journey waiting for the visit to end.
local instanceRig = assert(loadfile("tests/instance_rig.lua"))()

-- Corpse runs and instance holds compose in either order; the corpse run itself works outside.
local function corpseRig(corpseMap)
	local d, ns, _, state, t = instanceRig("none", 0)
	local env, ghost = d.env, false
	local corpse = { corpseMap or 1, 0.5, 0.5 }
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
	local d, ns, state, t, ghost = corpseRig(36)
	state.kind, state.id = "pvp", 36
	d.move({ map = 36, x = 100, y = 100 })
	d.fire("PLAYER_ENTERING_WORLD")
	ghost(true)
	d.fire("PLAYER_ALIVE")
	assert(ns.StartJourney({ map = 1, x = 1000, y = 0 }))
	d.update(0.6)
	assert(ns.JourneyInfo() == "Return to your corpse" and d.shown() and t.arrow(), "the corpse owns guidance")
	ns.PlayerClear()
	d.update(0.6)
	assert(ns.IsJourneyGuided() and d.shown() and t.arrow(), "clearing the waiting goal leaves corpse guidance")
	assert(ns.StartJourney({ map = 1, x = 1500, y = 0 }))
	ghost(false)
	d.fire("PLAYER_UNGHOST")
	assert(ns.JourneySuspended() and not ns.IsJourneyGuided() and not d.shown(), "the new goal still waits")
	state.kind, state.id = "none", 0
	d.move({ map = 1, x = 20, y = 0 })
	d.fire("PLAYER_ENTERING_WORLD")
	d.update(0.2)
	assert(ns.JourneyPlan() and ns.IsJourneyGuided(), "a pick while dead resumes after resurrection and exit")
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
	assert(
		ns.JourneySuspended() and ns.Corpse.Active() and ns.JourneyGoal() == goal,
		"run and goal both kept inside instance"
	)
	assert(ns.JourneyInfo() == "Return to your corpse" and ns.IsJourneyGuided(), "corpse guidance stays active")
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
print("journey_instance_corpse_spec: corpse run then instance suspension compose")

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
	assert(ns.JourneySuspended() and ns.JourneyInfo() == nil, "unguided journey suspended inside")

	ghost(true)
	d.fire("PLAYER_ALIVE")
	d.fire("ZONE_CHANGED_NEW_AREA")
	d.update(0.6)
	assert(
		ns.Corpse.Active() and ns.JourneySuspended() and ns.JourneyInfo() == "Return to your corpse",
		"only the corpse run shows inside"
	)

	ghost(false)
	d.fire("PLAYER_UNGHOST")
	t.resetPlans()
	t.run(20)
	assert(not ns.Corpse.Active() and ns.JourneySuspended() and ns.JourneyGoal() == goal, "corpse end keeps hold")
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
	assert(ns.JourneySuspended() and ns.JourneyInfo() == nil, "instance hold before release")

	ghost(true)
	state.kind, state.id = "none", 0
	d.move({ map = 1, x = 300, y = 400, z = 0 })
	d.fire("PLAYER_ALIVE")
	d.fire("ZONE_CHANGED_NEW_AREA")
	d.update(0.6)
	assert(ns.Corpse.Active() and ns.JourneyInfo() == "Return to your corpse" and ns.IsJourneyGuided(), "ghost runs")
	assert(ns.JourneyGoal() == goal and not ns.JourneySuspended(), "journey still waits behind the corpse run")

	ghost(false)
	d.fire("PLAYER_UNGHOST")
	d.update(0.2)
	d.path.settle()
	assert(not ns.Corpse.Active() and ns.JourneyGoal() == goal and ns.IsJourneyGuided(), "alive resumes guided")
end

-- Water Walking lost to a death changes every walk: the Hearthstone plan made with it is not weighed any more.
do
	local d, ns, _, _, ghost = corpseRig(1)
	ns.db.hearthMinimumSavings = 90
	local elixir = true
	d.env.C_UnitAuras.GetPlayerAuraBySpellID = function(id)
		return id == 11319 and elixir or nil
	end
	ns.teleports = { { map = 1, x = 930, y = 0, spell = 8690, item = 6948, bind = true, cast = 10000 } }
	ns.teleportReady = { 0 }
	d.begin({ map = 1, x = 0, y = 0 }, { map = 1, x = 1000, y = 0 })
	assert(d.shown().legs[1].teleport, "the journey first picks the Hearthstone")
	local function die(dead)
		ghost(dead)
		d.env.UnitIsDeadOrGhost = function()
			return dead
		end
		d.move({ map = 1, x = 500, y = 0 })
		d.fire(dead and "PLAYER_ALIVE" or "PLAYER_UNGHOST")
		d.update(0.6)
	end
	elixir = false
	die(true)
	assert(ns.Corpse.Active(), "the corpse run leads")
	die(false)
	d.path.settle()
	assert(not d.shown().legs[1].teleport, "the short walk left beats the Hearthstone")
end

-- Dying inside and releasing to a graveyard outside is still the same visit.
do
	local d, ns, state, _, ghost = corpseRig(36)
	local api, released = d.env.ShortestPathForever.API, 0
	local step = { { map = 1, x = 0.9, y = 0.9 } }
	ns.OnJourneyClearReleased(function()
		released = released + 1
	end)
	local function zone(kind, map)
		state.kind, state.id = kind, map
		d.move({ map = map == 0 and 1 or map, x = 20, y = 0, z = 0 })
		d.fire("PLAYER_ENTERING_WORLD")
	end
	zone("party", 36)
	assert(ns.StartJourney({ map = 1, x = 1200, y = 0 }))
	ns.PlayerClear()
	ghost(true)
	zone("none", 0)
	assert(released == 0 and not api.NavigateRoute("Guide", step), "a ghost outside keeps the clear")
	ghost(false)
	zone("party", 36)
	d.fire("PLAYER_UNGHOST")
	assert(released == 0 and not api.NavigateRoute("Guide", step), "the clear holds after running back")
	ghost(true)
	zone("none", 0)
	ghost(false)
	d.fire("PLAYER_UNGHOST")
	assert(released == 1 and api.NavigateRoute("Guide", step), "coming back to life outside ends the visit")
end
print("journey_instance_corpse_spec: instance hold then corpse run compose in both exits")
