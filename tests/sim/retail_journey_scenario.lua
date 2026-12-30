-- luacheck: read globals scenario ADDON
local ForeverCore = dofile("tests/forever_core.lua")

scenario("Retail journey from Stormwind via the Mount Hyjal portal", {
	flavor = "retail",
	addons = ForeverCore.addons(),
}, function(sim)
	local player, impl = sim.world.player, sim.impl
	player.faction, player.race, player.raceFile = "Alliance", "Human", "Human"
	player.map, player.instance, player.level = 84, 0, 90
	impl.UnitRace = function()
		return "Human", "Human", 1
	end
	impl.GetExpansionLevel = function()
		return 11
	end
	sim.world.maps[84] = { name = "Stormwind City" }
	sim.world.maps[198] = { name = "Mount Hyjal" }
	sim.world.maps[85] = { name = "Orgrimmar" }
	local x, y, flying = -8800, 600, false
	impl.UnitPosition = function()
		return x, y, 0, player.instance -- the client gives no height
	end
	impl.GetPlayerFacing = function()
		return 0
	end
	impl.IsFlying = function()
		return flying
	end
	for _, name in ipairs({ "IsFalling", "UnitOnTaxi", "UnitInVehicle", "C_PlayerInfo.GetGlidingInfo" }) do
		impl[name] = function()
			return false, false, 0
		end
	end
	impl.IsOutdoors = function()
		return true
	end
	impl.IsFlyableArea = impl.IsOutdoors
	impl["C_SpellBook.IsSpellKnown"] = function(id)
		return id == 90265 or id == 276029
	end
	impl["C_Map.GetWorldPosFromMapPos"] = function(id, pos)
		if id == 84 then
			return 0, sim.G.CreateVector2D(-8000 - pos.y * 1200, 1200 - pos.x * 1500)
		elseif id == 85 then
			return 1, sim.G.CreateVector2D(2100 - pos.y * 1000, -3900 - pos.x * 1000)
		end
	end
	impl["C_Map.GetMapPosFromWorldPos"] = function(map, pos, id)
		if id == 85 and map == 1 then
			return id, sim.G.CreateVector2D((-3900 - pos.y) / 1000, (2100 - pos.x) / 1000)
		elseif id == 84 and map == 0 then
			return id, sim.G.CreateVector2D((1200 - pos.y) / 1500, (-8000 - pos.x) / 1200)
		end
	end
	local pin
	impl["C_Map.SetUserWaypoint"] = function()
		error("unexpected waypoint write")
	end
	impl["C_Map.ClearUserWaypoint"] = function()
		error("unexpected waypoint clear")
	end
	impl["C_SuperTrack.SetSuperTrackedUserWaypoint"] = function()
		error("unexpected change to tracking")
	end
	impl["C_Map.GetUserWaypoint"] = function()
		return pin
	end
	impl["C_SettingsUtil.OpenSettingsPanel"] = function(id, element)
		return sim.G.SettingsPanel:OpenToCategory(id, element)
	end
	sim:login()
	local ns = sim.loader.addons[ADDON].ns
	assert(ns.db and ns.HasJourney and not ns.HasJourney(), "journey driver loaded and idle")
	local deadline, start, longest = ns.Path.Deadline, nil, 0
	ns.Path.Deadline = function(limit)
		if limit == math.huge then
			longest = math.max(longest, ns.Path.clock() - start)
		else
			start = ns.Path.clock()
		end
		deadline(limit)
	end
	sim:slash("/path")
	assert(
		sim.G.SettingsPanel:IsShown() and sim.G.Settings.GetSetting("ShortestPathForever_journey"),
		"Retail settings"
	)
	assert(not sim.G.Settings.GetSetting("ShortestPathForever_offPathTolerance"), "no walking settings")
	sim:input(sim.G.HideUIPanel, sim.G.SettingsPanel)
	local map = sim:openWorldMap(85)
	sim:hover(map.ScrollContainer)
	sim.modifiers.shift = true
	sim:event("GLOBAL_MOUSE_DOWN", "LeftButton")
	sim:event("GLOBAL_MOUSE_UP", "LeftButton")
	sim.modifiers.shift = nil
	assert(ns.JourneyGoal() and ns.JourneyGoal().uiMapID == 85, "Shift-click on the map")
	sim:slash("/path clear")
	assert(not ns.HasJourney() and not ns.charDB.retailGoal, "slash command clears the saved destination")
	sim:closeWorldMap()
	impl["C_SuperTrack.IsSuperTrackingMapPin"] = impl.IsOutdoors
	impl["C_SuperTrack.IsSuperTrackingUserWaypoint"] = impl.IsFalling
	impl["C_Navigation.GetNextWaypointForMap"] = function(id)
		assert(id == 84)
		return 0.35, 0.5, "Tracked place"
	end
	sim.G.ShortestPathForeverTravelToTrackedQuestButton:Click()
	assert(ns.JourneyGoal() and ns.JourneyGoal().label == "Tracked place", "binding follows a tracked map pin")
	pin = { uiMapID = 85, position = sim.G.CreateVector2D(0.5, 0.5) }
	sim:event("USER_WAYPOINT_UPDATED")
	sim:advance(1)
	local title, rows, plan, index = ns.JourneyInfo()
	assert(title and plan and index == 1 and #plan.legs == 3, "fly, portal, fly")
	assert(rows[1].mode == "fly" and rows[2].mode == "portal" and rows[3].mode == "fly")
	local tracker = sim.G.ShortestPathForeverObjectiveTracker
	assert(tracker and tracker.blocks[1].rows[1].text:find("Fly to"), "shared tracker shows flight")
	local leg = plan.legs[2]
	assert(ns.GuideState() == plan.legs[1].to and ns.ArrowLeads(), "arrow leads to the entrance")
	map = sim:openWorldMap(84)
	sim:advance(0.3)
	local view = ns.Canvas.Watch(map)
	local route
	for _, child in ipairs({ view.layer:GetChildren() }) do
		if child.lines then
			route = child
		end
	end
	assert(
		route and route:IsVisible() and route.used > 0 and route.lines[1]:IsShown(),
		"flight painted on the addon canvas"
	)
	ns.SetOption("mapLine", false)
	assert(route.used == 0, "hiding the route removes its strokes")
	ns.SetOption("mapLine", true)
	sim:closeWorldMap()
	local function move(point)
		x, y = point.x, point.y
		player.instance = point.map
		sim:advance(0.5)
	end
	move(leg.from)
	assert(select(4, ns.JourneyInfo()) == 2, "the entrance is not the exit")
	sim:enterCombat()
	player.map = 198
	move(leg.to)
	assert(select(4, ns.JourneyInfo()) == 2, "combat holds the tracker")
	sim:leaveCombat()
	sim:advance(1)
	assert(ns.GuideState() == ns.JourneyGoal() and ns.ArrowLeads(), "flight after the portal")
	flying = true
	player.map = 85
	move({ map = 1, x = 1600, y = -4400 })
	assert(ns.HasJourney(), "overflight")
	flying = false
	sim:advance(0.5)
	assert(not ns.HasJourney() and not ns.ArrowLeads() and #tracker.blocks == 0, "landing clears guidance")
	assert(pin == sim.G.C_Map.GetUserWaypoint(), "the player's pin stays put")
	assert(longest > 0 and longest <= 2.5, ("longest planning slice %.3f ms"):format(longest))
	sim:expectNoErrors()
	assert(not next(ns.db.errors or {}), "no errors in the addon journal")
end)
