-- With TomTom installed and "Follow TomTom's arrow" on, a journey follows the waypoint TomTom's arrow takes. TomTom
-- here is tests/tomtom_fake.lua, which behaves as TomTom v4.3.12 does: the login order, the waypoint's shape, the
-- arrow re-pointing itself, "Remove all waypoints" clearing without RemoveWaypoint, and its corpse arrow.
local Fake = assert(loadfile("tests/tomtom_fake.lua"))()
local checks = 0

local function equal(actual, expected, label)
	checks = checks + 1
	assert(actual == expected, label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
end

-- A fresh client with Shortest Path loaded first, as the AddOns folder orders it, and TomTom installed and enabled.
---@param follow boolean the setting
local function Boot(follow)
	local driver = assert(loadfile("tests/journey_driver.lua"))()
	local ns, env = driver.ns, driver.env
	driver.load("UI/Looks.lua")
	driver.load("Core/APIInput.lua")
	driver.load("Core/APIStops.lua")
	driver.load("Core/API.lua")
	driver.load("Journey/Itinerary.lua")
	local client = { combat = false, timers = {} }
	local arrow = { alpha = 0.7, mouse = true }
	function arrow:SetAlpha(value)
		self.alpha = value
	end
	function arrow:EnableMouse(value)
		self.mouse = value
	end
	function arrow:Show()
		self.hidden = false
	end
	function arrow:Hide()
		self.hidden = true
	end
	function arrow.SetScript() end
	env.TomTomCrazyArrow = arrow
	client.arrow = arrow
	env.C_AddOns = {
		DoesAddOnExist = function(name)
			return name == "TomTom"
		end,
		IsAddOnLoaded = function(name)
			return name == "TomTom" and env.TomTom ~= nil
		end,
		GetAddOnEnableState = function(name)
			return name == "TomTom" and 2 or 0
		end,
	}
	env.UnitName = function()
		return "Tester"
	end
	env.UnitGUID = function()
		return "Player-1-TESTER"
	end
	-- The real hooksecurefunc runs the hook after the function it hooks, with the same arguments.
	env.hooksecurefunc = function(target, key, hook)
		local original = target[key]
		target[key] = function(...)
			local result = original(...)
			hook(...)
			return result
		end
	end
	env.C_Timer = {
		After = function(_, fn)
			client.timers[#client.timers + 1] = fn
		end,
	}
	env.InCombatLockdown = function()
		return client.combat
	end
	ns.db.tomtom, ns.db.tomtomFollow = true, follow
	local created = {}
	local baseFrame = env.CreateFrame
	env.CreateFrame = function(...)
		local frame = baseFrame(...)
		created[#created + 1] = frame
		return frame
	end
	driver.load("Core/Zygor.lua")
	driver.load("Core/TomTom.lua")
	client.driver, client.ns, client.env, client.watcher = driver, ns, env, created[#created]
	client.API = env.ShortestPathForever.API
	equal(env.TomTom, nil, "an installed TomTom keeps the shim away")
	-- One frame later, as the client runs C_Timer.After(0, ...).
	function client.frame()
		local due = client.timers
		client.timers = {}
		for _, fn in ipairs(due) do
			fn()
		end
		driver.path.settle()
	end
	-- TomTom's files load (its table becomes the global), then its ADDON_LOADED, then PLAYER_LOGIN runs its Enable.
	function client.login(saved)
		local tomtom = Fake.New(saved, arrow)
		function tomtom:ShowHideCrazyArrow()
			arrow:Show()
			arrow:SetAlpha(self.arrowAlpha or 0.7)
			arrow:EnableMouse(self.arrowMouse ~= false)
		end
		env.TomTom = tomtom
		client.watcher:OnEvent("ADDON_LOADED", "TomTom")
		tomtom:Enable()
		client.tomtom = tomtom
		return tomtom
	end
	function client.world()
		client.watcher:OnEvent("PLAYER_ENTERING_WORLD")
	end
	function client.title()
		return ns.JourneyInfo()
	end
	return client
end

for _, case in ipairs({ "plain", "corpse", "picked", "guide" }) do
	local corpse, picked = case == "corpse", case == "picked" or case == "guide"
	local c = Boot(true)
	local tomtom = c.login()
	c.world()
	c.frame()
	tomtom:Way(1, 60, 52, "Before")
	local outside = c.env.GetInstanceInfo
	c.env.GetInstanceInfo = function()
		return "Dungeon", "party", nil, nil, nil, nil, nil, 36
	end
	c.driver.fire("ZONE_CHANGED_NEW_AREA")
	c.ns.PlayerClear()
	tomtom:Way(1, 65, 52, "Next")
	if picked then
		c.ns.PlayerPicked()
		c.ns.StartJourney({ map = 1, x = 900, y = 0, label = "Picked" })
	end
	tomtom:AddWaypoint(1, 0.7, 0.52, { title = "Latest", source = case == "guide" and "RXPGuides" or nil })
	equal(c.ns.HasJourney(), picked, "TomTom arrow changes wait out a dungeon clear")
	-- Alive again outside, the corpse run may end a moment after the visit does.
	c.ns.Corpse = {
		Active = function()
			return corpse
		end,
	}
	c.env.GetInstanceInfo = outside
	c.driver.move({})
	c.driver.fire("ZONE_CHANGED_NEW_AREA")
	c.driver.move({ map = 1, x = 0, y = 0 })
	c.frame()
	local goal = c.ns.JourneyGoal()
	equal(goal and goal.label, picked and "Picked" or "Latest", case .. ": what leads on exit")
end

do
	local c = Boot(true)
	local tomtom = c.login()
	c.world()
	c.frame()
	tomtom:Way(1, 60, 52, "One arrow")
	c.driver.path.settle()
	equal(c.arrow.alpha, 0, "SPF guidance suppresses TomTom's duplicate arrow")
	equal(c.arrow.hidden, false, "the muted frame stays shown for waypoint processing")
	equal(c.arrow.mouse, false, "the invisible TomTom arrow cannot intercept clicks")
	tomtom:HijackCrazyArrow(function() end)
	equal(c.arrow.alpha, 0.7, "hijacking immediately restores the third-party arrow")
	equal(c.arrow.mouse, true, "hijacking restores its input")
	tomtom:ShowHideCrazyArrow()
	tomtom:ReleaseCrazyArrow()
	equal(c.arrow.alpha, 0, "releasing the arrow immediately resumes SPF suppression")
	equal(c.arrow.mouse, false, "the released duplicate cannot intercept clicks")
	c.ns.PointGuideArrow(nil)
	equal(c.arrow.alpha, 0.7, "pausing walking guidance restores TomTom's arrow")
	c.ns.PointGuideArrow({ { map = 1, x = 1, y = 1 } })
	equal(c.arrow.alpha, 0, "resuming walking guidance suppresses the duplicate")
	tomtom.arrowAlpha, tomtom.arrowMouse = 0.4, false
	tomtom:ShowHideCrazyArrow()
	equal(c.arrow.alpha, 0, "TomTom settings updates preserve suppression")
	c.ns.db.arrow = false
	c.ns.PointGuideArrow({ { map = 1, x = 1, y = 1 } })
	equal(c.arrow.alpha, 0.4, "turning SPF's arrow off hands the screen back to TomTom's arrow")
	equal(c.arrow.mouse, false, "TomTom's current input setting is retained")
	c.ns.db.arrow = true
	c.ns.PointGuideArrow({ { map = 1, x = 1, y = 1 } })
	equal(c.arrow.alpha, 0, "turning SPF's arrow on resumes suppression")
	c.env.UnitIsDeadOrGhost = function()
		return true
	end
	c.ns.PointGuideArrow({ { map = 1, x = 1, y = 1 } })
	equal(c.arrow.alpha, 0.4, "death restores TomTom even when it keeps its previous waypoint")
	tomtom:Die(1, 0.3, 0.3)
	equal(c.arrow.alpha, 0.4, "TomTom's corpse guidance remains visible")
	tomtom:Revive()
	c.env.UnitIsDeadOrGhost = function()
		return false
	end
	tomtom:Way(1, 65, 52, "Resume")
	c.driver.path.settle()
	equal(c.arrow.alpha, 0, "normal guidance resumes suppression after corpse removal")
	c.ns.ClearJourney()
	equal(c.arrow.alpha, 0.4, "ending SPF guidance restores TomTom's alpha")
	equal(c.arrow.mouse, false, "ending SPF guidance restores TomTom's input")
	tomtom:Way(1, 70, 52, "Opt out")
	c.driver.path.settle()
	c.ns.db.tomtomFollow = false
	c.ns.RefreshTomTomFollow()
	equal(c.arrow.alpha, 0.4, "turning follow off restores TomTom guidance")
end

-- Show direction arrow hides only Shortest Path's own arrow: TomTom's stays on the waypoint a journey follows (#1390).
do
	local c = Boot(true)
	c.ns.db.arrow = false
	local tomtom = c.login()
	c.world()
	c.frame()
	tomtom:Way(1, 60, 52, "TomTom only")
	c.driver.path.settle()
	equal(c.API.CurrentStop("TomTom"), 1, "the off arrow still follows the journey's waypoint")
	equal(c.arrow.alpha, 0.7, "TomTom's arrow stays visible with our arrow off")
	equal(c.arrow.mouse, true, "and takes the mouse as usual")
	c.ns.PointGuideArrow({ { map = 1, x = 1, y = 1 } })
	equal(c.arrow.alpha, 0.7, "new directions leave it visible")

	c.ns.db.arrow = true
	c.ns.PointGuideArrow({ { map = 1, x = 1, y = 1 } })
	equal(c.arrow.alpha, 0, "turning our arrow on mutes TomTom's duplicate")
	c.ns.db.arrow = false
	c.ns.JourneyGuide.ArrowChanged()
	c.ns.SyncTomTomArrow()
	equal(c.arrow.alpha, 0.7, "turning it off again restores TomTom's arrow")
	equal(c.arrow.mouse, true, "and its input")
end

do
	local c = Boot(true)
	local tomtom = c.login()
	c.world()
	c.frame()
	tomtom:Way(1, 60, 52, "Clear arrow")
	c.driver.path.settle()
	tomtom:ClearCrazyArrowPoint(false)
	c.ns.PointGuideArrow(nil)
	tomtom:ArrowUpdate()
	equal(c.arrow.hidden, true, "TomTom hides its empty arrow on update after restoring settings")
	tomtom:ShowHideCrazyArrow()
	tomtom:ArrowUpdate()
	equal(c.arrow.hidden, true, "TomTom hides its empty arrow on update after a settings refresh")
	equal(c.API.CurrentStop("TomTom"), 1, "clearing only the arrow retains the followed journey")
	tomtom:Way(1, 65, 52, "Next arrow")
	c.driver.path.settle()
	equal(c.arrow.alpha, 0, "a new TomTom target can hand guidance over again")
	c.ns.ClearJourney()
	equal(c.arrow.hidden, false, "a nonempty TomTom arrow is restored normally")
	local closest = tomtom:AddWaypoint(1, 0.7, 0.52, { title = "Closest", crazy = false })
	tomtom.closest = closest
	tomtom:ClearCrazyArrowPoint(false)
	equal(tomtom.Arrow(), closest, "clearing can synchronously select the closest remaining waypoint")
	equal(c.title(), "Journey to Closest", "the replacement is followed before the clear hook finishes")
	c.driver.path.settle()
	equal(c.arrow.alpha, 0, "the replacement arrow stays suppressed while SPF guides")
	equal(c.arrow.hidden, false, "replacement keeps TomTom's queue frame shown")
end

-- TomTom permits another addon to own its arrow without an active waypoint.
do
	local c = Boot(false)
	local tomtom = c.login()
	c.world()
	c.frame()
	tomtom:HijackCrazyArrow(function() end)
	c.ns.PointGuideArrow(nil)
	equal(c.arrow.hidden, false, "an empty arrow owned by another addon stays visible")
	tomtom:ShowHideCrazyArrow()
	equal(c.arrow.hidden, false, "settings refresh preserves another addon's arrow")
end

-- A reload: TomTom restores its saved waypoints at PLAYER_LOGIN, pointing the arrow at each in turn. Nothing is
-- planned before the world is up; then the waypoint the arrow was left on becomes the journey.
do
	local c = Boot(true)
	local tomtom = c.login({ { 1, 0.4, 0.4, title = "Saved A" }, { 1, 0.45, 0.4, title = "Saved B" } })
	equal(type(tomtom.Arrow()), "table", "TomTom's arrow takes a restored waypoint")
	equal(c.ns.HasJourney(), false, "nothing is planned while TomTom restores its waypoints")
	c.world()
	equal(c.ns.HasJourney(), false, "nor in the frame the world comes up")
	c.frame()
	equal(c.API.CurrentStop("TomTom"), 1, "the arrow's waypoint is followed once the world is up")
	equal(c.title(), "Journey to " .. tomtom.Arrow().title, "the journey goes where the arrow points")

	-- /way, a guide's waypoint or the player's pick: each waypoint the arrow takes replaces the journey.
	local way = tomtom:Way(1, 60, 50, "Goldshire")
	c.driver.path.settle()
	equal(c.title(), "Journey to Goldshire", "TomTom's /way is followed, with its title")
	equal(tomtom:Way(1, 60, 50, "Goldshire"), way, "the same /way is TomTom's same waypoint")
	tomtom:SetCrazyArrow(way, 15, way.title)
	equal(c.API.CurrentStop("TomTom"), 1, "the arrow re-pointed at the same waypoint keeps the journey")
	local inn = tomtom:Way(1, 70, 50)
	c.driver.path.settle()
	equal(c.title(), "Journey to TomTom waypoint", "an untitled /way has TomTom's own title")

	-- Removing a waypoint not followed keeps the journey; removing the followed one ends it, and the arrow then
	-- takes the closest one left, which is followed in turn.
	tomtom:RemoveWaypoint(way)
	equal(c.title(), "Journey to TomTom waypoint", "removing another waypoint keeps the journey")
	tomtom:RemoveWaypoint(inn)
	equal(c.ns.HasJourney(), false, "removing the followed waypoint ends the journey")
	local closest = tomtom.waypoints[1][next(tomtom.waypoints[1])]
	tomtom:ArrowUpdate(closest)
	c.driver.path.settle()
	equal(c.title(), "Journey to " .. closest.title, "the closest waypoint the arrow takes next is followed")

	-- "Remove all waypoints" and /way reset all clear through ClearWaypoint and ReloadWaypoints, never RemoveWaypoint.
	tomtom:RemoveAll()
	equal(next(tomtom.waypoints), nil, "TomTom keeps no waypoints")
	equal(c.ns.HasJourney(), false, "removing all of TomTom's waypoints ends the followed journey")

	-- Clearing the arrow alone leaves the waypoint set in TomTom, and the journey with it.
	tomtom:Way(1, 55, 50, "Kept")
	c.driver.path.settle()
	tomtom:ClearCrazyArrowPoint(false)
	equal(c.title(), "Journey to Kept", "clearing only the arrow keeps the journey to a waypoint TomTom still has")
	tomtom:ClearCrazyArrowPoint(true)

	-- Dying: TomTom's corpse arrow is not followed. The corpse run is Shortest Path's own, and the journey you were on
	-- waits for it; coming back to life removes TomTom's corpse waypoint and leaves that journey alone.
	c.API.Navigate("Guide", 1, 0.6, 0.55, "Guide stop")
	c.driver.path.settle()
	local corpse = tomtom:Die(1, 0.3, 0.3)
	equal(tomtom.Arrow(), corpse, "TomTom's arrow points at the corpse")
	c.driver.path.settle()
	equal(c.API.CurrentStop("Guide"), 1, "the corpse arrow does not replace the journey you were on")
	tomtom:Revive()
	tomtom:ArrowUpdate(nil)
	equal(c.title(), "Journey to Guide stop", "nor does its removal end it")
	c.ns.ClearJourney()

	-- In combat the waypoint waits for combat to end; one removed meanwhile is dropped.
	c.combat = true
	tomtom:Way(1, 60, 52, "After the fight")
	equal(c.ns.HasJourney(), false, "nothing is planned in combat")
	c.combat = false
	c.watcher:OnEvent("PLAYER_REGEN_ENABLED")
	c.driver.path.settle()
	equal(c.title(), "Journey to After the fight", "the waiting waypoint is followed after combat")
	c.ns.ClearJourney()
	c.combat = true
	local gone = tomtom:Way(1, 61, 52, "Gone")
	tomtom:RemoveAll()
	c.combat = false
	c.watcher:OnEvent("PLAYER_REGEN_ENABLED")
	equal(c.ns.HasJourney(), false, "a waypoint removed during combat is not followed after it")
	equal(tomtom:IsValidWaypoint(gone), false, "and TomTom no longer has it")

	-- A journey of the player's own replaces the followed one; the arrow's next change is followed again.
	local again = tomtom:Way(1, 60, 52, "After the fight")
	c.driver.path.settle()
	c.ns.ClearJourney()
	tomtom:SetCrazyArrow(again, 15, again.title)
	c.driver.path.settle()
	equal(c.API.CurrentStop("TomTom"), 1, "the arrow is followed again after another journey")

	-- Bad waypoints are refused as the API refuses them.
	c.ns.ClearJourney()
	tomtom:SetCrazyArrow({ 1, 2, 0.5 })
	tomtom:SetCrazyArrow("uid")
	equal(c.ns.HasJourney(), false, "bad points start nothing")
	tomtom:SetCrazyArrow({ 1, 0.55, 0.5, title = 7 })
	c.driver.path.settle()
	equal(c.title(), "Journey to Test", "a bad title is dropped, the point kept")

	-- Turning the setting off ends the followed journey and follows nothing more.
	c.ns.db.tomtomFollow = false
	c.ns.RefreshTomTomFollow()
	equal(c.ns.HasJourney(), false, "the setting ends the followed journey")
	tomtom:Way(1, 62, 50, "Off")
	equal(c.ns.HasJourney(), false, "and follows nothing more")

	-- The hooks are added once, however often the setting changes.
	c.ns.db.tomtomFollow = true
	c.ns.RefreshTomTomFollow()
	c.ns.RefreshTomTomFollow()
	local seen, navigate = 0, c.API.NavigateRoute
	c.API.NavigateRoute = function(...)
		seen = seen + 1
		return navigate(...)
	end
	tomtom:Way(1, 65, 50, "Once")
	c.API.NavigateRoute = navigate
	equal(seen, 1, "one hook per TomTom call")
end

-- Following TomTom's arrow carries the quests the waypoint stands for, exactly as the shim's own waypoints do.
do
	local c = Boot(true)
	local tomtom = c.login()
	c.world()
	c.frame()
	c.env.C_QuestLog = {
		GetTitleForQuestID = function(questID)
			return questID == 100 and "The Escape" or nil
		end,
	}
	-- Questie names its quest inside the tracker call that sets the waypoint.
	local questieTitle = "Turn in 'The Escape'"
	local trackerUtils = {
		SetQuestTomTomTarget = function()
			tomtom:AddWaypoint(1, 0.6, 0.5, { title = questieTitle, crazy = true, from = "Questie" })
			return true
		end,
	}
	c.env.Questie = {}
	c.env.QuestieLoader = {
		ImportModule = function(_, name)
			return name == "TrackerUtils" and trackerUtils or nil
		end,
	}
	c.watcher:OnEvent("ADDON_LOADED", "Questie")
	trackerUtils.SetQuestTomTomTarget(4242)
	c.driver.path.settle()
	equal(c.API.CurrentStop("TomTom"), 1, "Questie's waypoint is followed")
	equal(c.ns.JourneyGoal().questID, 4242, "Questie's quest reaches the followed journey")
	equal(c.title(), "Journey to " .. questieTitle, "the waypoint keeps Questie's own title")

	-- Zygor's current step names its goals' quests on a waypoint that names no other author.
	c.env.ZGV = {
		WaypointFunctions = { tomtom = {} },
		CurrentStep = { goals = { { action = "turnin", questid = 100 } } },
	}
	c.env.ZGV.ConnectedWaypointer = c.env.ZGV.WaypointFunctions.tomtom
	tomtom:AddWaypoint(1, 0.55, 0.45, { title = "Turn in 'The Escape'", crazy = true })
	c.driver.path.settle()
	equal(c.ns.JourneyGoal().questIDs[1], 100, "Zygor's step reaches the followed journey")
	equal(c.ns.JourneyGoal().details[1], "The Escape (turn in)", "with its turn-in action")
	c.env.ZGV = nil

	-- A titled caller's waypoint is never given Zygor's step.
	c.env.ZGV = {
		WaypointFunctions = { tomtom = {} },
		CurrentStep = { goals = { { action = "turnin", questid = 100 } } },
	}
	c.env.ZGV.ConnectedWaypointer = c.env.ZGV.WaypointFunctions.tomtom
	tomtom:Way(1, 50, 40, "Somewhere else")
	c.driver.path.settle()
	equal(c.ns.JourneyGoal().questIDs, nil, "another author's waypoint keeps its own quests")
	c.env.ZGV = nil
end

-- A journey already under way when the world comes up is not replaced by a waypoint TomTom restored.
do
	local c = Boot(true)
	c.login({ { 1, 0.4, 0.4, title = "Saved" } })
	c.world()
	c.API.Navigate("Guide", 1, 0.6, 0.55, "Guide stop")
	c.frame()
	equal(c.title(), "Journey to Guide stop", "the journey under way is kept")
end

-- A restored waypoint TomTom drops before the world is up is not followed.
do
	local c = Boot(true)
	local tomtom = c.login({ { 1, 0.4, 0.4, title = "Saved" } })
	tomtom:RemoveAll()
	c.world()
	c.frame()
	equal(c.ns.HasJourney(), false, "a waypoint removed during login plans nothing")
end

-- Cancelling the journey that follows TomTom's arrow turns its waypoint down: TomTom saves it and restores it at
-- the next login, so without the record the journey would come back every time with nothing left to follow (#1547).
do
	local c = Boot(true)
	local tomtom = c.login({ { 1, 0.4, 0.4, title = "Saved" } })
	c.world()
	c.frame()
	local followed = tomtom.Arrow()
	equal(c.API.CurrentStop("TomTom"), 1, "the saved waypoint is followed at login")
	c.ns.ClearJourney()
	equal(tomtom:IsValidWaypoint(followed), true, "clearing the journey leaves TomTom's own waypoint alone")
	equal(type(c.ns.charDB.tomtomDismissed), "table", "the followed waypoint is turned down for later logins")

	local later = Boot(true)
	later.ns.charDB.tomtomDismissed = c.ns.charDB.tomtomDismissed
	local again = later.login(tomtom:SavedWaypoints())
	later.world()
	later.frame()
	equal(later.ns.HasJourney(), false, "the next login creates no journey for the waypoint the player ended")
	-- The setting's own checkbox picks the arrow's waypoint up, and selecting it in TomTom follows it again.
	later.ns.db.tomtomFollow = true
	later.ns.RefreshTomTomFollow(true)
	later.driver.path.settle()
	equal(later.ns.HasJourney(), false, "turning the setting on does not revive a waypoint the player ended")
	local restored = again.waypoints[1][next(again.waypoints[1])]
	again:SetCrazyArrow(restored, 15, "Saved")
	later.driver.path.settle()
	equal(later.ns.JourneyInfo(), "Journey to Saved", "selecting the waypoint again is the player asking for it")
end

-- Turning the setting on follows the waypoint the arrow already points to, never over a journey under way.
do
	local c = Boot(false)
	local tomtom = c.login()
	c.world()
	c.frame()
	local function turnOn()
		c.ns.db.tomtomFollow = true
		c.ns.RefreshTomTomFollow(true)
		c.driver.path.settle()
	end
	local function turnOff()
		c.ns.db.tomtomFollow = false
		c.ns.RefreshTomTomFollow(true)
	end
	tomtom:Way(1, 60, 50, "Standing")
	turnOn()
	equal(c.title(), "Journey to Standing", "the selected waypoint is followed")
	turnOff()
	turnOn()
	equal(c.title(), "Journey to Standing", "and followed again after off and on")

	-- Other callers (TomTom loading, "Use TomTom's arrow") restart no journey the player ended.
	c.ns.ClearJourney()
	c.ns.RefreshTomTomFollow()
	equal(c.ns.HasJourney(), false, "only turning the setting on picks the arrow's waypoint up")

	turnOff()
	c.API.Navigate("Guide", 1, 0.6, 0.55, "Guide stop")
	turnOn()
	equal(c.title(), "Journey to Guide stop", "a journey under way is kept")
	c.ns.ClearJourney()

	for _, mark in ipairs({ { corpse = true }, { from = "Polestar" } }) do
		turnOff()
		mark.title = "Not ours to follow"
		tomtom:AddWaypoint(1, 0.3, mark.corpse and 0.3 or 0.31, mark)
		turnOn()
		equal(c.ns.HasJourney(), false, "corpse and Polestar waypoints are never picked up")
	end

	turnOff()
	local gone = tomtom:Way(1, 61, 50, "Gone")
	tomtom:RemoveWaypoint(gone)
	turnOn()
	equal(c.ns.HasJourney(), false, "a removed waypoint still on the arrow is not picked up")

	-- In combat the pick-up waits, and a journey planned meanwhile is kept.
	turnOff()
	tomtom:Way(1, 62, 50, "In combat")
	c.combat = true
	turnOn()
	equal(c.ns.HasJourney(), false, "nothing is planned in combat")
	c.combat = false
	c.watcher:OnEvent("PLAYER_REGEN_ENABLED")
	c.driver.path.settle()
	equal(c.title(), "Journey to In combat", "the selected waypoint is followed after combat")
	turnOff()
	c.combat = true
	turnOn()
	c.ns.PickInCombat({ map = 1, x = 0.6, y = 0.55, title = "Picked" })
	c.combat = false
	c.watcher:OnEvent("PLAYER_REGEN_ENABLED")
	c.driver.path.settle()
	equal(c.title(), "Journey to Picked", "a journey picked in combat is kept")
end

-- What happens later in a fight wins over a waypoint still waiting for its end.
do
	local c = Boot(true)
	local tomtom = c.login()
	c.world()
	c.frame()
	c.ns.IsOwnTomTomWaypoint = function(uid)
		return uid.title == "Ours"
	end
	local count = 0
	local function fight(during)
		count = count + 1
		c.ns.ClearJourney()
		c.combat = true
		tomtom:Way(1, 40 + count, 50, "Waiting")
		during()
		c.combat = false
		c.watcher:OnEvent("PLAYER_REGEN_ENABLED")
		c.driver.path.settle()
		return c.title()
	end
	local picked = fight(function()
		c.ns.PickInCombat({ map = 1, x = 0.6, y = 0.55, title = "Picked" })
	end)
	equal(picked, "Journey to Picked", "a destination picked in combat is kept")
	equal(fight(c.ns.PlayerClear), nil, "a route cleared in combat stays cleared")
	local corpse = fight(function()
		tomtom:AddWaypoint(1, 0.3, 0.3, { title = "My Corpse", corpse = true })
	end)
	equal(corpse, nil, "an arrow moved to the corpse drops the waiting waypoint")
	local polestar = fight(function()
		tomtom:AddWaypoint(1, 0.3, 0.31, { title = "Theirs", from = "Polestar" })
	end)
	equal(polestar, nil, "an arrow moved to Polestar's waypoint drops the waiting one")
	local ours = fight(function()
		tomtom:AddWaypoint(1, 0.3, 0.32, { title = "Ours" })
	end)
	equal(ours, "Journey to Waiting", "our own waypoint on the arrow drops nothing")

	c.ns.db.tomtomFollow = false
	c.ns.RefreshTomTomFollow(true)
	local cleared = fight(function()
		c.ns.db.tomtomFollow = true
		c.ns.RefreshTomTomFollow(true)
		c.ns.PlayerClear()
	end)
	equal(cleared, nil, "a route cleared after turning Follow on in combat stays cleared")
end

-- With the setting off, TomTom's own waypoints plan nothing, at login or after it.
do
	local c = Boot(false)
	local tomtom = c.login({ { 1, 0.4, 0.4, title = "Saved" } })
	c.world()
	c.frame()
	equal(c.ns.HasJourney(), false, "a restored waypoint is not followed while the setting is off")
	tomtom:Way(1, 60, 50, "Goldshire")
	equal(c.ns.HasJourney(), false, "nor a new one")
	equal(tomtom.Arrow().title, "Goldshire", "TomTom's arrow is its own")
end

print("tomtom_follow: ok, " .. checks .. " checks")
