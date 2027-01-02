local root, instanceInfo = ...
root = root or "."
local ns = { db = { journey = true, offPathTolerance = 15, mapPinRoutes = true }, charDB = {} }
-- The harness is a mouse client: no gamepad interface, so UI/MenuModifier.lua keeps its entries in place.
function ns.GamepadUI()
	return false
end
assert(loadfile(root .. "/Locales/enUS.lua"))("ShortestPathForever", ns)
local now, here, target, shown, click, minimapClick = 0, { map = 1, x = 0, y = 0, z = 0 }
local function noop() end
local frames, events, waypoint, tracked, quest, trackingType = {}, {}, nil, false, 0, nil
local timers = {}
local secret = setmetatable({}, {
	__sub = function()
		error("secret position used")
	end,
})
local function frame()
	local registered, units = {}, {}
	local f = setmetatable({}, {
		__index = function(_, key)
			if key:match("^%u") then
				return noop
			end
		end,
	})
	function f.RegisterEvent(_, event)
		registered[event] = true
		units[event] = nil
	end
	function f.RegisterUnitEvent(_, event, unit)
		registered[event] = true
		units[event] = unit
	end
	function f.UnregisterEvent(_, event)
		registered[event] = nil
		units[event] = nil
	end
	function f.UnregisterAllEvents()
		registered, units = {}, {}
	end
	function f.IsEventRegistered(_, event)
		return registered[event] == true
	end
	function f.RegisteredUnit(_, event)
		return units[event]
	end
	function f:SetScript(name, fn)
		self[name] = fn
	end
	function f:Show()
		self.hidden = false
	end
	function f:Hide()
		self.hidden = true
	end
	function f:IsShown()
		return not self.hidden
	end
	function f:SetAlpha(value)
		self.alpha = value
	end
	-- Unscaled, as UIParent is at the default UI scale, and laid out at its default 1366 by 768 until sized.
	f.GetEffectiveScale = function()
		return 1
	end
	function f:SetSize(width, height)
		self.width, self.height = width, height
	end
	function f:GetWidth()
		return self.width or 1366
	end
	function f:GetHeight()
		return self.height or 768
	end
	function f:CreateTexture()
		return setmetatable({}, getmetatable(self))
	end
	f.CreateFontString = f.CreateTexture
	frames[#frames + 1] = f
	return f
end
local function fire(event, ...)
	local unit = ...
	for _, f in ipairs(frames) do
		local filter = f:RegisteredUnit(event)
		if f:IsEventRegistered(event) and (not filter or filter == unit) and rawget(f, "OnEvent") then
			f:OnEvent(event, ...)
		end
	end
end
local function defer(event)
	events[#events + 1] = event
end
local function vector(x, y)
	return {
		x = x,
		y = y,
		GetXY = function(self)
			return self.x, self.y
		end,
	}
end
local env = setmetatable({
	CreateFrame = frame,
	UIParent = frame(),
	SlashCmdList = {},
	GetRealmName = function()
		return "Test"
	end,
	RED_FONT_COLOR = {
		WrapTextInColorCode = function(_, text)
			return "|cffff2020" .. text .. "|r"
		end,
	},
	-- ns.serverTime: the server clock a sighting is saved with.
	GetServerTime = function()
		return ns.serverTime or 0
	end,
	-- A search that throws fails the spec with its own message.
	geterrorhandler = function()
		return function(message)
			error(message, 0)
		end
	end,
	UnitPosition = function()
		return here.x, here.y, here.z, here.map
	end,
	GetInstanceInfo = instanceInfo or function()
		return "", "none", 0, "", 0, 0, false, 0
	end,
	GetTime = function()
		return now / 1000
	end,
	GetUnitSpeed = function()
		return 0, ns.speed or 7
	end,
	canaccessvalue = function(value)
		return value ~= secret
	end,
	-- The client's string trim, which SafeCall.lua uses on stack lines.
	strtrim = function(text)
		return (text:gsub("^%s+", ""):gsub("%s+$", ""))
	end,
	GetPlayerFacing = function()
		return 0
	end,
	C_Navigation = { GetFrame = noop },
	UnitOnTaxi = noop,
	IsFlying = noop,
	UnitInVehicle = noop,
	InCombatLockdown = noop,
	IsSwimming = noop,
	-- A slow client, whose frames give a first route's search the most (Routing/PathJobs.lua).
	GetFramerate = function()
		return ns.framerate or 25
	end,
	UnitFactionGroup = function()
		return ns.faction or "Alliance"
	end,
	UnitClass = function()
		return ns.className or "Hunter", ns.class or "HUNTER"
	end,
	UnitRace = function()
		return "Human", "Human", ns.raceID or 1
	end,
	UnitLevel = function()
		return ns.level or 60
	end,
	IsShiftKeyDown = function()
		return true
	end,
	C_UnitAuras = { GetPlayerAuraBySpellID = noop },
	C_SpellBook = {
		IsSpellKnown = function()
			return ns.water
		end,
	},
	C_Map = {
		GetWorldPosFromMapPos = function(map, point)
			return map, vector((0.5 - point.y) * 50000, (0.5 - point.x) * 50000)
		end,
		-- Map 1 is a zone and map 10 its continent.
		GetMapInfo = function(uiMap)
			return { mapType = uiMap == 10 and 2 or 3 }
		end,
		GetBestMapForUnit = function()
			return here.map
		end,
		CanSetUserWaypointOnMap = function()
			return true
		end,
		GetMapPosFromWorldPos = function(map, point)
			return map, vector(0.5 - point.y / 50000, 0.5 - point.x / 50000)
		end,
		HasUserWaypoint = function()
			return waypoint ~= nil
		end,
		GetUserWaypoint = function()
			return waypoint
		end,
		GetUserWaypointPositionForMap = function(map)
			if waypoint and waypoint.uiMapID == map then
				return waypoint.position
			end
		end,
		SetUserWaypoint = function(point)
			waypoint = point
			fire("USER_WAYPOINT_UPDATED")
			return true
		end,
		ClearUserWaypoint = function()
			waypoint = nil
			fire("USER_WAYPOINT_UPDATED")
		end,
	},
	CreateVector2D = vector,
	Enum = { UIMapType = { Continent = 2 } },
	UiMapPoint = {
		CreateFromVector2D = function(map, point)
			return { uiMapID = map, position = point }
		end,
		CreateFromCoordinates = function(map, x, y, z)
			return { uiMapID = map, position = vector(x, y), z = z }
		end,
	},
	C_SuperTrack = {
		GetSuperTrackedQuestID = function()
			return quest
		end,
		IsSuperTrackingUserWaypoint = function()
			return tracked
		end,
		GetHighestPrioritySuperTrackingType = function()
			return trackingType or (tracked and "waypoint" or quest)
		end,
		-- The client reports which destination it currently draws. A guide that selects a quest on top of our waypoint
		-- can transiently leave the waypoint super-tracked with another type in front (#535, #693).
		SetSuperTrackedUserWaypoint = function(value)
			tracked = value
			trackingType = nil
			defer("SUPER_TRACKING_CHANGED")
		end,
		SetSuperTrackedQuestID = function(value)
			quest, tracked = value, false
			trackingType = nil
			defer("SUPER_TRACKING_CHANGED")
		end,
	},
	C_Timer = {
		After = function(seconds, callback)
			timers[#timers + 1] = { at = now + seconds * 1000, callback = callback }
		end,
	},
	WorldMapFrame = {
		dataProviders = {},
		AddCanvasClickHandler = function(_, fn)
			click = fn
		end,
		AddGlobalPinMouseActionHandler = noop,
	},
	GameTooltip = { HookScript = noop },
	Minimap = {
		HookScript = function(_, _, fn)
			minimapClick = fn
		end,
	},
	Menu = { ModifyMenu = noop },
	hooksecurefunc = function(owner, key, hook)
		local original = owner[key]
		owner[key] = function(...)
			original(...)
			hook(...)
		end
	end,
	-- The client's own event queue, which runs a callback once its events have fired; here they already have.
	EventUtil = {
		ContinueAfterAllEvents = function(fn)
			fn()
		end,
	},
}, { __index = _G })
-- A spec with a ghost sets UnitIsGhost; dead or ghost follows it.
env.UnitIsDeadOrGhost = function()
	return env.UnitIsGhost ~= nil and env.UnitIsGhost()
end
-- ForeverCore's error capture, the API kit behind Subscribe and the step markers UI/Art.lua and UI/Arrow.lua draw: the
-- shared services these files read at run time, without the tracker and leaderboards a full core load would start in
-- this small client.
local ForeverCore = dofile(root .. "/tests/forever_core.lua")
local coreNs = ForeverCore.load(env, "ForeverCore", {
	"Core/SafeCall.lua",
	"Core/Text.lua",
	"Core/APIKit.lua",
	"UI/Art.lua",
	"UI/MapCanvas.lua",
})
env.ForeverCore = { Text = coreNs.Text, APIKit = coreNs.APIKit, Art = coreNs.Art }
local safe = coreNs.SafeCallFor("ShortestPathForever")
ns.core = {
	SafeCall = function(label, fn, ...)
		return safe:SafeCall(label, fn, ...)
	end,
	RecordError = function(label, message, stack)
		safe:RecordError(label, message, stack)
	end,
	CaughtErrors = function()
		return safe:CaughtErrors()
	end,
	MapCanvas = coreNs.MapCanvasFor("ShortestPathForever"),
}
local function load(file)
	setfenv(assert(loadfile(root .. "/" .. file)), env)("ShortestPathForever", ns)
end
ns.Init = function(fn)
	fn()
end
-- UI/MenuModifier.lua's entry point; this small client does not check the game's menus.
ns.ModifyMenu = function(tag, _, build)
	env.Menu.ModifyMenu(tag, build)
end
-- UI/Canvas.lua is not loaded here: the addon's own map pins hand Shift-clicks to JourneyInput.lua through it.
ns.Canvas = { OnClick = noop }
ns.ItineraryChanged, ns.RefreshJourneyPin = noop, noop
ns.WakeTravel = noop
ns.OnTravelTick = noop
ns.NowMs = function()
	return now
end
ns.CurrentRide, ns.RefreshTracker, ns.PointGuideArrow, ns.PointCastPrompt, ns.Print = noop, noop, noop, noop, noop
ns.Notice = noop
-- UI/Arrow.lua is not loaded here: its arrow leads whenever the setting is on, with no search to wait for.
ns.ArrowLeadChanged = noop
ns.ArrowLeads = function()
	return ns.db.arrow ~= false
end
ns.KnownTaxiNodes = function()
	return ns.known or {}
end
-- ns.located: where a spec puts the next points; a zone's map by default.
ns.Locate = function()
	return ns.located or { uiMap = 1, x = 0.5, y = 0.5, zone = "Test" }
end
-- ns.zoneAt(map, x, y): the zone map under a world point, for Hazards.lua; none by default. A spec that loads
-- Data/Zones.lua or Data/Taxi.lua replaces these empty tables.
ns.ZoneMap = function(map, x, y)
	return ns.zoneAt and ns.zoneAt(map, x, y)
end
ns.Zones, ns.TaxiNodes = ns.Zones or {}, ns.TaxiNodes or {}
-- ns.teleports: the usable places; ns.teleportReady: [index] = when each can be cast.
ns.UsableTeleports = function()
	return ns.teleports, ns.teleportReady
end
ns.FormatCountdown = tostring
ns.SetJourneyRoute = function(_, route)
	shown = route
end
-- Until a spec says otherwise the walking search answers at once, with the straight line.
local path = assert(loadfile(root .. "/tests/path_fake.lua"))()()
ns.Path = path.Path
load("Core/Objectives.lua")
load("UI/OpenMap.lua")
load("Transport/Model.lua")
load("Core/Distance.lua")
-- The real timetable, with no sightings until a spec records one.
load("Transport/Timetable.lua")
load("Transport/TaxiTimes.lua")
load("Core/PortalProviders.lua")
load("Core/PlanContext.lua")
load("Routing/Savings.lua")
load("Routing/PlanBounds.lua")
load("Routing/Planner.lua")
load("Routing/LegPoints.lua")
load("Routing/QuestDestination.lua")
load("Journey/JourneySteps.lua")
load("Journey/Hazards.lua")
load("Journey/JourneySearch.lua")
load("Journey/JourneyWalks.lua")
load("Journey/JourneyGuide.lua")
load("Journey/JourneyGuidance.lua")
load("Journey/FlightSync.lua")
load("Journey/JourneyStopArea.lua")
load("Journey/JourneyBearing.lua")
load("Journey/Journey.lua")
load("Journey/AvoidTransport.lua")
load("Journey/CompanionPins.lua")
-- Core/RestedXP.lua needs the public API; no guide runs in these journeys.
ns.RestedXPStepQuest = function()
	return false
end
load("Journey/MapPoint.lua")
load("Journey/JourneyInstance.lua")
load("Journey/JourneyInput.lua")
load("Journey/Follow.lua")
fire("PLAYER_LOGIN")

local map = {
	GetMapID = function()
		return target.map
	end,
	GetNormalizedCursorPosition = function()
		return 0.5 - target.y / 50000, 0.5 - target.x / 50000
	end,
	-- The canvas is the map's rectangle, 1000 square at the screen's origin; the cursor is over the clicked spot.
	GetCanvas = function()
		return {
			GetRect = function()
				return 0, 0, 1000, 1000
			end,
			GetEffectiveScale = function()
				return 1
			end,
		}
	end,
}
env.GetCursorPosition = function()
	local x, y = map.GetNormalizedCursorPosition()
	return x * 1000, (1 - y) * 1000
end
ns.DockTitle = function()
	return "Dock"
end
ns.DockLabel = ns.DockTitle
ns.DockPoint = function(id)
	return ns.Docks[id]
end
return {
	ns = ns,
	path = path,
	env = env,
	secret = secret,
	fire = fire,
	waypoint = function()
		return waypoint, tracked
	end,
	-- The priority the client reports while the waypoint stays super-tracked (a guide's quest selection on top).
	setTrackingType = function(value)
		trackingType = value
		defer("SUPER_TRACKING_CHANGED")
	end,
	load = load,
	begin = function(from, to)
		here, target = from, to
		assert(click(map, "LeftButton"))
		path.settle()
	end,
	-- A shift-click on the world map at a world point, with no search settled.
	click = function(to)
		target = to
		return click(map, "LeftButton")
	end,
	-- A shift-click on the minimap, as its mouse-up hook sees it.
	minimap = function()
		minimapClick(env.Minimap, "LeftButton")
	end,
	move = function(point)
		here = point
	end,
	update = function(seconds)
		now = now + seconds * 1000
		local pendingEvents, pendingTimers = events, timers
		events, timers = {}, {}
		for _, event in ipairs(pendingEvents) do
			fire(event)
		end
		for _, timer in ipairs(pendingTimers) do
			if timer.at <= now then
				timer.callback()
			else
				timers[#timers + 1] = timer
			end
		end
		for _, f in ipairs(frames) do
			if not f.hidden and rawget(f, "OnUpdate") then
				f:OnUpdate(seconds)
			end
		end
		path.settle()
	end,
	-- One rendered frame: the client's cached GetTime moves on and every shown frame runs its OnUpdate, as
	-- ForeverCore's APIKit hub waits for before it calls a subscriber. No event, timer or search runs.
	frame = function()
		now = now + 16
		for _, f in ipairs(frames) do
			if not f.hidden and rawget(f, "OnUpdate") then
				f:OnUpdate(0.016)
			end
		end
	end,
	-- How many shown frames wait on a later frame: one per subscriber while a burst is queued, none otherwise.
	queued = function()
		local count = 0
		for _, f in ipairs(frames) do
			if not f.hidden and rawget(f, "OnUpdate") then
				count = count + 1
			end
		end
		return count
	end,
	shown = function()
		return shown
	end,
}
