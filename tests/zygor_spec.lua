local FakeTomTom = assert(loadfile("tests/tomtom_fake.lua"))()

local function Boot(tomtom)
	local driver = assert(loadfile("tests/journey_driver.lua"))()
	local ns, env = driver.ns, driver.env
	driver.load("UI/Looks.lua")
	driver.load("Core/APIInput.lua")
	driver.load("Core/APIStops.lua")
	driver.load("Core/API.lua")
	driver.load("Journey/Itinerary.lua")
	local API = env.ShortestPathForever.API
	local client =
		{ ns = ns, env = env, driver = driver, API = API, calls = {}, combat = false, secret = driver.secret }
	local savedTimers, frames = {}, {}
	env.C_Timer = {
		After = function(_, fn)
			savedTimers[#savedTimers + 1] = fn
		end,
	}
	local create = env.CreateFrame
	env.CreateFrame = function(...)
		local frame = create(...)
		local events = {}
		function frame.RegisterEvent(_, event)
			events[event] = true
		end
		function frame.UnregisterEvent(_, event)
			events[event] = nil
		end
		frames[frame] = events
		return frame
	end
	env.InCombatLockdown = function()
		return client.combat
	end
	env.hooksecurefunc = function(target, name, hook)
		local original = target[name]
		target[name] = function(...)
			local result = original(...)
			hook(...)
			return result
		end
	end
	env.C_AddOns = {
		DoesAddOnExist = function(name)
			return name == "TomTom" and tomtom ~= nil
		end,
		IsAddOnLoaded = function(name)
			return name == "TomTom" and tomtom ~= nil
		end,
	}
	local navigate = API.NavigateRoute
	function API.NavigateRoute(owner, stops)
		client.calls[#client.calls + 1] = owner
		return navigate(owner, stops)
	end

	local pointer = { ArrowFrame = {} }
	function pointer:ShowArrow(waypoint)
		if waypoint then
			self.ArrowFrame.waypoint = waypoint
		else
			self:HideArrow()
		end
	end
	function pointer.HideArrow() end
	local zgv = { Pointer = pointer }
	function zgv:SetCurrentStep(step)
		self.CurrentStep = step
	end
	-- Zygor's guide window: shows and hides itself, and runs the frame scripts it was given.
	local window = { shown = true, scripts = {} }
	function window:IsShown()
		return self.shown
	end
	function window:HookScript(name, fn)
		self.scripts[name] = fn
	end
	function window:SetShown(shown)
		if self.shown == shown then
			return
		end
		self.shown = shown
		local script = self.scripts[shown and "OnShow" or "OnHide"]
		if script then
			script(self)
		end
	end
	function window:Show()
		self:SetShown(true)
	end
	function window:Hide()
		self:SetShown(false)
	end
	-- Zygor's visibility setter changes the frame without running its scripts, so its own hook is what resyncs.
	function zgv:SetVisible(shown)
		self.Frame.shown = shown and true or false
	end
	zgv.Frame = window
	client.zgv, client.pointer = zgv, pointer
	env.ZGV, env.TomTom = zgv, tomtom
	ns.db.zygor, ns.db.tomtom, ns.db.tomtomFollow = false, true, tomtom ~= nil
	driver.load("Core/Zygor.lua")
	driver.load("Core/TomTom.lua")

	function client.fire(event, ...)
		driver.fire(event, ...)
		for frame, events in pairs(frames) do
			if events[event] then
				frame:OnEvent(event, ...)
			end
		end
	end
	function client.frame()
		local due = savedTimers
		savedTimers = {}
		for _, fn in ipairs(due) do
			fn()
		end
		driver.path.settle()
	end
	function client.enable()
		ns.db.zygor = true
		if ns.RefreshZygor then
			ns.RefreshZygor()
		end
		client.frame()
	end
	client.fire("PLAYER_ENTERING_WORLD")
	client.frame()
	return client
end

do
	local c = Boot()
	c.enable()
	c.pointer:ShowArrow({ m = 1, x = 0.6, y = 0.5 })
	c.frame()
	local outside = c.env.GetInstanceInfo
	c.env.GetInstanceInfo = function()
		return "", "party", nil, nil, nil, nil, nil, 36
	end
	c.fire("ZONE_CHANGED_NEW_AREA")
	c.ns.PlayerClear()
	local count = #c.calls
	c.pointer:ShowArrow({ m = 1, x = 0.7, y = 0.5 })
	c.frame()
	assert(#c.calls == count and not c.ns.HasJourney(), "Zygor waits without submitting")
	c.env.GetInstanceInfo = outside
	c.fire("ZONE_CHANGED_NEW_AREA")
	c.frame()
	assert(c.API.CurrentStop("Zygor") and c.ns.JourneyGoal().submitted.x == 0.7, "Zygor resumes the latest step")
end

-- Clearing again outside, while the held step still waits for combat or a position, keeps the guide's step off.
for _, wait in ipairs({ "combat", "position" }) do
	for _, again in ipairs({ false, true }) do
		local c = Boot()
		c.enable()
		c.pointer:ShowArrow({ m = 1, x = 0.6, y = 0.5 })
		c.frame()
		local outside = c.env.GetInstanceInfo
		c.env.GetInstanceInfo = function()
			return "", "party", nil, nil, nil, nil, nil, 36
		end
		c.fire("ZONE_CHANGED_NEW_AREA")
		c.ns.PlayerClear()
		c.env.GetInstanceInfo = outside
		c.combat = wait == "combat"
		if wait == "position" then
			c.driver.move({})
		end
		c.fire("ZONE_CHANGED_NEW_AREA")
		c.frame()
		assert(not c.ns.HasJourney(), wait .. ": the step waits")
		if again then
			c.ns.PlayerClear()
		end
		c.combat = false
		c.driver.move({ map = 1, x = 0, y = 0 })
		c.fire("PLAYER_REGEN_ENABLED")
		c.frame()
		c.frame()
		assert(c.ns.HasJourney() == not again, wait .. ": what leads outside")
	end
end

do
	local c = Boot()
	local waypoint = { m = 1, x = 0.6, y = 0.5, title = "Goldshire" }
	c.pointer:ShowArrow(waypoint)
	c.frame()
	assert(not c.ns.HasJourney(), "Zygor is idle before the setting is turned on")
	c.enable()
	assert(c.API.CurrentStop("Zygor") == 1, "enabling Zygor follows its current pointer without TomTom")
	assert(c.ns.JourneyInfo() == "Journey to Goldshire", "the journey uses Zygor's waypoint title")
	assert(c.ns.JourneyGoal().submitted.x == 0.6, "the journey uses normalized pointer coordinates")
	assert(c.ns.JourneyGoal().hold, "Zygor decides when the step advances")

	waypoint.x, waypoint.title = 0.7, "Eastvale"
	c.pointer:ShowArrow(waypoint)
	c.pointer:ShowArrow(waypoint)
	c.frame()
	assert(#c.calls == 2, "recycled waypoints replan once when their point changes")
	assert(c.ns.JourneyGoal().submitted.x == 0.7, "the route moves to the changed waypoint")

	waypoint.GetArrowTitle = function()
		return "Turn in the quest"
	end
	c.zgv:SetCurrentStep({ goals = { { questid = 100 } } })
	c.frame()
	assert(#c.calls == 2, "changes at the same point keep its route")
	assert(c.ns.JourneyInfo() == "Journey to Turn in the quest", "step changes refresh the arrow's title")
	assert(c.ns.JourneyGoal().questIDs[1] == 100, "step changes refresh the stop's quests")

	c.combat = true
	c.pointer:ShowArrow({ m = 1, x = 0.8, y = 0.5, title = "After combat" })
	c.frame()
	assert(#c.calls == 2, "combat defers the new route")
	c.combat = false
	c.fire("PLAYER_REGEN_ENABLED")
	c.frame()
	assert(#c.calls == 3 and c.API.CurrentStop("Zygor") == 1, "the latest waypoint is followed after combat")
	c.pointer:HideArrow()
	c.frame()
	assert(not c.ns.HasJourney(), "hiding the arrow drops its route even when the frame retains the waypoint")
end

-- Another route replaces Zygor's while its arrow stays put; Zygor's step comes back once that route ends.
do
	local c = Boot()
	c.pointer:ShowArrow({ m = 1, x = 0.6, y = 0.5, title = "Goldshire" })
	c.enable()
	assert(c.API.NavigateRoute("Other", { { map = 1, x = 0.3, y = 0.5, title = "Elsewhere" } }), "another route starts")
	c.frame()
	assert(c.API.CurrentStop("Other") == 1 and not c.API.CurrentStop("Zygor"), "the other route replaces Zygor's")
	c.API.Cancel("Other")
	c.frame()
	assert(c.API.CurrentStop("Zygor") == 1, "Zygor's unchanged step resumes when the other route ends")
end

do
	local c = Boot()
	c.pointer.ArrowFrame = "unexpected"
	c.enable()
	assert(not c.ns.HasJourney(), "an unexpected pointer shape starts nothing")
	c.pointer.ArrowFrame = {}
	for _, x in ipairs({ "0.6", 60, 0 / 0, c.secret }) do
		c.pointer:ShowArrow({ m = 1, x = x, y = 0.5 })
		c.frame()
		assert(#c.calls == 0, "an invalid coordinate never reaches the journey API")
	end
end

-- A TomTom waypoint already accepted from Zygor wins the same point, whether the shim or TomTom follows it.
for _, installed in ipairs({ false, true }) do
	local c = Boot(installed and FakeTomTom.New() or nil)
	local waypointer = {}
	c.zgv.WaypointFunctions = { tomtom = waypointer }
	c.zgv.ConnectedWaypointer = waypointer
	c.zgv.CurrentStep = { goals = { { questid = 100 } } }
	local point = { m = 1, x = 0.65, y = 0.5, title = "One guide point" }
	c.pointer:ShowArrow(point)
	c.env.TomTom:AddWaypoint(point.m, point.x, point.y, { title = point.title })
	c.enable()
	assert(#c.calls == 1 and c.API.CurrentStop("TomTom") == 1, "a forwarded Zygor point plans once")
	assert(c.ns.JourneyGoal().questIDs[1] == 100, "TomTom keeps Zygor's step quests")
end

-- A bridge can publish after the direct route has started, and tag its waypoint with Zygor's name.
for _, installed in ipairs({ false, true }) do
	local c = Boot(installed and FakeTomTom.New() or nil)
	local point = { m = 1, x = 0.65, y = 0.5, title = "Direct guide point" }
	c.pointer:ShowArrow(point)
	c.enable()
	local uid = c.env.TomTom:AddWaypoint(point.m, point.x, point.y, { title = point.title, from = "Zygor" })
	c.frame()
	assert(type(uid) == "table", "the bridge gets a TomTom waypoint it can remove")
	assert(#c.calls == 1 and c.API.CurrentStop("Zygor") == 1, "a late mirror of the same point keeps one route")
	c.env.TomTom:RemoveWaypoint(uid)
	assert(c.API.CurrentStop("Zygor") == 1, "removing the mirror leaves the pointer's route alone")
end

-- A Journey stops route is the player's own: the guide's pointer does not replace it.
do
	local c = Boot()
	assert(c.API.NavigateRoute("SPF:Stops:1:1", { { map = 1, x = 0.55, y = 0.5 } }))
	c.pointer:ShowArrow({ m = 1, x = 0.65, y = 0.5, title = "Guide point" })
	c.enable()
	assert(c.API.CurrentStop("SPF:Stops:1:1") == 1 and not c.API.CurrentStop("Zygor"), "the stops route stays")
end

-- #1598: Zygor keeps its pointer running while its guide window is closed, and follows nothing then.
do
	local c = Boot()
	c.zgv.Frame:Hide()
	c.pointer:ShowArrow({ m = 1, x = 0.6, y = 0.5, title = "Guide step" })
	c.enable()
	assert(not c.ns.HasJourney(), "a closed guide window follows nothing")
	assert(c.API.Navigate("SkillUpForever", 1, 0.3, 0.4, "Vendor"), "another addon starts its journey")
	c.frame()
	assert(c.API.CurrentStop("SkillUpForever") == 1, "a closed guide leaves that journey alone")

	c.zgv:SetCurrentStep({ goals = { { questid = 100 } } })
	c.pointer:ShowArrow({ m = 1, x = 0.62, y = 0.5, title = "Guide step moved" })
	c.frame()
	assert(c.API.CurrentStop("SkillUpForever") == 1 and #c.calls == 0, "the pointer's journey does not replace it")
	c.pointer:HideArrow()
	c.frame()
	assert(c.API.CurrentStop("SkillUpForever") == 1, "hiding the arrow cancels no journey the guide does not own")

	c.pointer:ShowArrow({ m = 1, x = 0.62, y = 0.5, title = "Guide step moved" })
	c.zgv.Frame:Show()
	c.frame()
	assert(c.API.CurrentStop("Zygor") == 1 and c.ns.JourneyOwner() == "Zygor", "showing the window follows its step")
	assert(c.ns.JourneyGoal().submitted.x == 0.62, "the shown window follows the arrow's point")
	c.zgv.Frame:Hide()
	c.frame()
	assert(not c.ns.HasJourney(), "closing the window drops the guide's own journey")

	c.zgv:SetVisible(true)
	c.frame()
	assert(c.API.CurrentStop("Zygor") == 1, "Zygor's own visibility setter starts the journey")
	c.zgv:SetVisible(false)
	c.frame()
	assert(not c.ns.HasJourney(), "and drops it when the guide closes")
end

-- A viewer that publishes no readable frame is followed as before, since the window's state is unknown.
do
	local c = Boot()
	c.zgv.Frame = nil
	c.pointer:ShowArrow({ m = 1, x = 0.6, y = 0.5, title = "Goldshire" })
	c.enable()
	assert(c.API.CurrentStop("Zygor") == 1, "a viewer with no frame keeps following its pointer")
	c.zgv.Frame = "unexpected"
	c.pointer:ShowArrow({ m = 1, x = 0.61, y = 0.5 })
	c.frame()
	assert(c.ns.JourneyGoal().submitted.x == 0.61, "an unreadable frame still follows")
end

-- #1599: Zygor's travel system moves the arrow along its own route; the journey goes to the step's goal instead.
do
	local c = Boot()
	c.pointer.DestinationWaypoint = { m = 1, x = 0.7, y = 0.4, title = "Turn in the quest" }
	c.pointer:ShowArrow({ m = 1, x = 0.2, y = 0.8, title = "Flight master", type = "route" })
	c.enable()
	assert(c.API.CurrentStop("Zygor") == 1, "a route hop follows the step's goal")
	assert(c.ns.JourneyGoal().submitted.x == 0.7 and c.ns.JourneyGoal().submitted.y == 0.4, "not the route's first hop")
	assert(c.ns.JourneyInfo() == "Journey to Turn in the quest", "the journey uses the step's goal title")
	c.pointer:ShowArrow({ m = 1, x = 0.25, y = 0.75, title = "Next hop", type = "route" })
	c.frame()
	assert(#c.calls == 1, "the next route hop keeps the planned journey")
	assert(c.ns.JourneyGoal().submitted.x == 0.7, "and its goal is still the step's")
end

-- A route hop with no destination to prefer is still followed, and a destination on another map is the goal's map.
do
	local c = Boot()
	c.pointer:ShowArrow({ m = 1, x = 0.2, y = 0.8, title = "Hop alone", type = "route" })
	c.enable()
	assert(c.ns.JourneyGoal().submitted.x == 0.2 and c.ns.JourneyGoal().submitted.y == 0.8, "a bare hop is the goal")
end

do
	local c = Boot()
	c.pointer.DestinationWaypoint = { m = 10, x = 0.3, y = 0.6, title = "Across the sea" }
	c.pointer:ShowArrow({ m = 1, x = 0.2, y = 0.8, title = "Boat", type = "route" })
	c.enable()
	assert(c.ns.JourneyGoal().submitted.map == 10, "a destination on another map is the goal's map")
end

-- #1599 with TomTom: Zygor forwards each route hop to TomTom, which must not replace the journey to the step's goal.
do
	local c = Boot(FakeTomTom.New())
	local waypointer = {}
	c.zgv.WaypointFunctions = { tomtom = waypointer }
	c.zgv.ConnectedWaypointer = waypointer
	c.pointer.DestinationWaypoint = { m = 1, x = 0.7, y = 0.4, title = "Turn in the quest" }
	local hop = { m = 1, x = 0.2, y = 0.8, title = "Flight master", type = "route" }
	c.pointer:ShowArrow(hop)
	c.enable()
	assert(c.API.CurrentStop("Zygor") == 1 and #c.calls == 1, "the journey goes to the step's goal")
	c.env.TomTom:AddWaypoint(hop.m, hop.x, hop.y, { title = hop.title })
	c.frame()
	assert(c.ns.JourneyOwner() == "Zygor" and #c.calls == 1, "TomTom's route hop does not replace it")
	local nextHop = { m = 1, x = 0.25, y = 0.78, title = "Next hop", type = "route" }
	c.pointer:ShowArrow(nextHop)
	c.frame()
	c.env.TomTom:AddWaypoint(nextHop.m, nextHop.x, nextHop.y, { title = nextHop.title })
	c.frame()
	assert(c.ns.JourneyOwner() == "Zygor" and #c.calls == 1, "the following hop leaves it alone too")
	assert(c.ns.JourneyGoal().submitted.x == 0.7, "and the goal is still the step's")
end

print("zygor: ok")
