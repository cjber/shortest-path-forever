local handler, destination, mouseEvent, ownClick, canvasClick, canvasPriority, minimapClick
local questTrackerMenu, questMapLogMenu
local alt, overMap, shown = false, true, true
-- The map's canvas, the shown map's rectangle: 1000 by 700 at 100, 50 in its own space, which is twice the screen's.
-- Past its edge Blizzard's cursor position is clamped onto that edge
-- (MapCanvasScrollControllerMixin:NormalizeUIPosition), so only the rectangle tells.
local ON_MAP, PAST_EDGE = { 700, 450 }, { 2300, 800 }
local pointer, covered = ON_MAP, false
local canvasRect = { 100, 50, 1000, 700 }
local canvas = {
	GetRect = function()
		return unpack(canvasRect)
	end,
	GetEffectiveScale = function()
		return 2
	end,
	-- The client's own test is frame-level: false under any frame drawn over the canvas (a tooltip, a menu), even
	-- while the cursor is on the map.
	IsMouseOver = function()
		local left, bottom, width, height = unpack(canvasRect)
		if not left or covered then
			return false
		end
		local x, y = pointer[1] / 2 - left, pointer[2] / 2 - bottom
		return x >= 0 and x <= width and y >= 0 and y <= height
	end,
}
local map = {
	GetMapID = function()
		return 1440
	end,
	-- Where ON_MAP is on the map.
	GetNormalizedCursorPosition = function()
		return 0.25, 0.75
	end,
	GetCanvas = function()
		return canvas
	end,
}
local pin = {
	pinTemplate = "FlightPointPinTemplate",
	GetMap = function()
		return map
	end,
	poiInfo = { nodeID = 26, name = "Astranaar" },
}
local shift = true
local chatBox
local function Record(tag, fn)
	if tag == "MENU_QUEST_OBJECTIVE_TRACKER" then
		questTrackerMenu = fn
	elseif tag == "MENU_QUEST_MAP_LOG_TITLE" then
		questMapLogMenu = fn
	end
end
local gamepad, tooltipShown, minimapTooltipPost = false, nil, nil
local noticed = {}
local ns = {
	-- The report menu itself is UI/MapReport.lua's; here it never finds a spot to report.
	OpenMapReportMenu = function()
		return false
	end,
	db = { journey = true },
	L = setmetatable({}, {
		__index = function(_, key)
			return key
		end,
	}),
	TaxiNodes = { [26] = { map = 1, x = 100, y = 200 } },
	StartJourney = function(point)
		destination = point
	end,
	Locate = function()
		return { uiMap = 1440, x = 0.5, y = 0.5 }
	end,
	MinimapPoint = function()
		return { map = 1, x = 1, y = 2 }
	end,
	SpawnHeight = function()
		return -10
	end,
	Init = function(fn)
		fn()
	end,
	GamepadUI = function()
		return gamepad
	end,
	Notice = function(message)
		noticed[#noticed + 1] = message
	end,
	-- UI/Canvas.lua: the addon's own pins hand their clicks to this filter.
	Canvas = {
		OnClick = function(fn)
			ownClick = fn
		end,
	},
	AdventureSuggestions = { AddQuestMenu = function() end },
	-- UI/MenuModifier.lua's entry point, which owns the registration; tests/quest_menu_spec.lua checks its gamepad
	-- handling. Here it only records the tag's description builder.
	ModifyMenu = function(tag, _, build)
		Record(tag, build)
	end,
}
local env = setmetatable({
	CreateFrame = function()
		local listensForRelease = false
		return {
			RegisterEvent = function(_, event)
				if event == "GLOBAL_MOUSE_UP" then
					listensForRelease = true
				end
			end,
			SetSize = function() end,
			Hide = function() end,
			SetScript = function(_, event, fn)
				if event == "OnEvent" and not listensForRelease then
					mouseEvent = fn
				end
			end,
		}
	end,
	InCombatLockdown = function()
		return false
	end,
	IsAltKeyDown = function()
		return alt
	end,
	IsControlKeyDown = function()
		return false
	end,
	WorldMapFrame = {
		IsShown = function()
			return shown
		end,
		ScrollContainer = {
			IsMouseOver = function()
				return overMap
			end,
		},
		GetMapID = function()
			return 1440
		end,
		GetNormalizedCursorPosition = function()
			return 0.25, 0.75
		end,
		AddCanvasClickHandler = function(_, fn, priority)
			canvasClick, canvasPriority = fn, priority
		end,
		AddGlobalPinMouseActionHandler = function(_, fn)
			handler = fn
		end,
	},
	Minimap = {
		HookScript = function(_, _, fn)
			minimapClick = fn
		end,
	},
	TooltipDataProcessor = {
		AddTooltipPostCall = function(kind, fn)
			assert(kind == 21, "only the minimap's tooltip data type")
			minimapTooltipPost = fn
		end,
	},
	GameTooltip = {
		HookScript = function(_, script, fn)
			assert(script == "OnShow")
			tooltipShown = fn
		end,
	},
	GameTooltip_AddInstructionLine = function(tooltip, text)
		tooltip.lines[#tooltip.lines + 1] = text
	end,
	Menu = { ModifyMenu = Record },
	MapCanvasMixin = { MouseAction = { Click = 3 } },
	C_Map = {
		GetWorldPosFromMapPos = function(uiMapID, pos)
			return 1, {
				GetXY = function()
					return pos.x + (uiMapID == 1442 and 2 or 0), pos.y
				end,
			}
		end,
		-- No map here is stacked under another, so no spot is over one.
		GetMapPosFromWorldPos = function() end,
		GetMapInfo = function()
			return { mapType = 3 }
		end,
	},
	Enum = { UIMapType = { Continent = 2 }, TooltipDataType = { MinimapMouseover = 21 } },
	CreateVector2D = function(x, y)
		return { x = x, y = y }
	end,
	IsShiftKeyDown = function()
		return shift
	end,
	ChatEdit_GetActiveWindow = function()
		return chatBox
	end,
	GetMouseFoci = function()
		return { pin }
	end,
	-- The cursor in screen pixels.
	GetCursorPosition = function()
		return pointer[1], pointer[2]
	end,
}, { __index = _G })
setfenv(assert(loadfile("UI/OpenMap.lua")), env)("ShortestPathForever", ns)
setfenv(assert(loadfile("Journey/CompanionPins.lua")), env)("ShortestPathForever", ns)
local chunk = assert(loadfile("Journey/JourneyInput.lua"))
setfenv(chunk, env)("ShortestPathForever", ns)
assert(handler(map, 3, "LeftButton"), "Shift-clicking a flight-master pin must start a journey")
assert(destination.map == 1 and destination.x == 100 and destination.y == 200)
assert(destination.label == "Astranaar")
assert(ns.TaxiNodes[26].label == nil, "do not mutate the shared taxi node")
destination, shift = nil, false
assert(not handler(map, 3, "LeftButton") and destination == nil)
shift = true
assert(not handler(map, 3, "RightButton") and destination == nil)
pin.GetMap = function()
	return {}
end
assert(not handler(map, 3, "LeftButton") and destination == nil)
pin.GetMap = function()
	return map
end
pin.pinTemplate, pin.poiInfo = "AreaPOIPinTemplate", { name = "Camp" }
pin.GetGlobalPosition = function()
	return 0.3, 0.4
end
assert(handler(map, 3, "LeftButton") and destination.x == 0.3 and destination.y == 0.4)
assert(destination.label == "Camp")
pin.GetGlobalPosition = function() end
destination = nil
assert(not handler(map, 3, "LeftButton") and destination == nil, "non-point pins cannot start journeys")

-- The addon's own pins (UI/Canvas.lua) are not the map's: their Shift-click comes through MapCanvas.OnClick.
local own = {
	marker = "flight",
	poiInfo = { nodeID = 26, name = "Astranaar" },
	GetMap = function()
		return map
	end,
	GetPosition = function()
		return 0.6, 0.7
	end,
}
destination = nil
assert(ownClick(own, "LeftButton") and destination.x == 100 and destination.label == "Astranaar", "own flight pin")
own.marker, own.poiInfo, destination = "dock", nil, nil
assert(ownClick(own, "LeftButton") and destination.x == 0.6 and destination.y == 0.7, "a dock by where it stands")
own.marker, destination = "stop", nil
assert(not ownClick(own, "LeftButton") and destination == nil, "clicking a route stop must preserve the itinerary")
own.marker, shift = "portal", false
assert(not ownClick(own, "LeftButton") and destination == nil, "a plain click is the pin's own")
shift, chatBox = true, {}
assert(not ownClick(own, "LeftButton") and destination == nil, "an open chat box takes the Shift-click")
chatBox = nil
assert(not ownClick(own, "RightButton") and destination == nil)
print("journey input ok")

-- Every map pin the journey key plans to ends its tooltip with how (#1078): one line from one producer, naming the
-- chosen key, and only where the click would plan.
do
	local function tooltipFor(owner)
		local tooltip = { lines = {}, shows = 0 }
		function tooltip.GetOwner()
			return owner
		end
		function tooltip.Show(self)
			self.shows = self.shows + 1
		end
		tooltipShown(tooltip)
		return tooltip
	end
	local function blizzardPin(fields)
		local mapPin = { owningMap = env.WorldMapFrame }
		for key, value in pairs(fields) do
			mapPin[key] = value
		end
		function mapPin.IsForbidden()
			return false
		end
		return mapPin
	end
	shown = true
	local hint = "Shift-click to plan a journey here"
	assert(ns.JourneyClickHint() == hint, "the line names the chosen key")
	ns.db.journeyKey = "alt"
	assert(ns.JourneyClickHint() == "Alt-click to plan a journey here", "and follows the setting")
	ns.db.journeyKey = nil
	local quest = tooltipFor(blizzardPin({ pinTemplate = "QuestPinTemplate", questID = 7 }))
	assert(quest.lines[1] == hint and quest.shows == 1, "a quest pin's tooltip gains the line")
	local poi = tooltipFor(blizzardPin({ pinTemplate = "AreaPOIPinTemplate", normalizedX = 0.3 }))
	assert(poi.lines[1] == hint, "an area pin's tooltip gains the line")
	assert(
		not tooltipFor(blizzardPin({ pinTemplate = "AreaPOIPinTemplate" })).lines[1],
		"a pin with no spot plans nothing"
	)
	assert(not tooltipFor(blizzardPin({ pinTemplate = "QuestPinTemplate" })).lines[1], "nor a quest pin with no quest")
	local other = blizzardPin({ pinTemplate = "AreaPOIPinTemplate", normalizedX = 0.3 })
	other.owningMap = {}
	assert(not tooltipFor(other).lines[1], "a pin on another map is not the world map's")
	assert(not tooltipFor({
		IsForbidden = function()
			return false
		end,
	}).lines[1], "a frame that is no pin")
	assert(not tooltipFor(nil).lines[1], "a tooltip with no owner")
	ns.db.journey = false
	assert(ns.JourneyClickHint() == nil and not tooltipFor(poi.GetOwner()).lines[1], "nothing while journeys are off")
	ns.db.journey, ns.db.journeyHint = true, false
	assert(
		ns.JourneyClickHint() == nil and not tooltipFor(poi.GetOwner()).lines[1],
		"nothing once the hint is off (#1142)"
	)
	ns.db.journeyHint, gamepad = nil, true
	assert(ns.JourneyClickHint() == nil, "nothing under the gamepad interface, which has no key to hold")
	gamepad = false
	-- Minimap_OnUpdate owns the minimap's tooltip by UIParent and fills it with SetMinimapMouseover (#1083 step 3).
	local parent = {
		IsForbidden = function()
			return false
		end,
	}
	assert(not tooltipFor(parent).lines[1], "a UIParent tooltip on its own is no map pin")
	local minimapTip = { lines = {}, shows = 0 }
	function minimapTip.Show(self)
		self.shows = self.shows + 1
	end
	function minimapTip.IsForbidden()
		return false
	end
	function minimapTip.NumLines(self)
		return #self.lines
	end
	env.GameTooltip.lines, env.GameTooltip.shows = {}, 0
	env.GameTooltip.Show, env.GameTooltip.IsForbidden = minimapTip.Show, minimapTip.IsForbidden
	env.GameTooltip.NumLines = minimapTip.NumLines
	assert(minimapTooltipPost, "the minimap's tooltip data must be hooked")
	-- Minimap_OnUpdate fills the tooltip on every hover; with nothing tracked under the pointer it has no lines and
	-- the client leaves it hidden (#1128).
	minimapTooltipPost(env.GameTooltip)
	assert(
		not env.GameTooltip.lines[1] and env.GameTooltip.shows == 0,
		"hovering bare minimap raises no tooltip of ours"
	)
	env.GameTooltip.lines = { "Copper Vein" }
	minimapTooltipPost(env.GameTooltip)
	assert(
		env.GameTooltip.lines[2] == hint and env.GameTooltip.shows == 1,
		"the minimap's tooltip over what it tracks: a click there plans"
	)
	minimapTooltipPost(minimapTip)
	assert(not minimapTip.lines[1], "another tooltip showing minimap data is not the one a click answers")
	ns.db.journey = false
	env.GameTooltip.lines = { "Copper Vein" }
	minimapTooltipPost(env.GameTooltip)
	assert(not env.GameTooltip.lines[2], "nothing on the minimap while journeys are off")
	ns.db.journey = true
	-- The minimap's line has its own switch (#1241): over every ore, herb and NPC it doubles the tooltip's height.
	ns.db.minimapHint = false
	env.GameTooltip.lines = { "Copper Vein" }
	minimapTooltipPost(env.GameTooltip)
	assert(not env.GameTooltip.lines[2], "nothing on the minimap once its own hint is off (#1241)")
	assert(ns.JourneyClickHint() == hint, "and the world map and flight point hints stay")
	assert(ns.MinimapClickHint() == nil, "the minimap's is gone")
	ns.db.minimapHint = true
	env.GameTooltip.lines = { "Copper Vein" }
	minimapTooltipPost(env.GameTooltip)
	assert(env.GameTooltip.lines[2] == hint, "back with its box ticked (#1241)")
	ns.db.journeyHint = false
	assert(ns.MinimapClickHint() == nil, "the shared hint still switches the minimap's off too")
	ns.db.journeyHint = true
	env.GameTooltip.lines = { "Copper Vein" }
	minimapTooltipPost(env.GameTooltip)
	assert(env.GameTooltip.lines[2] == hint, "and back on")
	shown = false
	assert(not tooltipFor(poi.GetOwner()).lines[1], "nothing while the world map is closed")
	shown = true
	print("journey input: pin hints ok")
end

-- With Shift chosen, Alt-click on the map is not a journey gesture: OpenMap's Alt-click deletes its markers, and
-- other icons keep their own Alt-click (#1050).
alt, shift, destination = true, false, nil
mouseEvent(nil, "GLOBAL_MOUSE_DOWN", "LeftButton")
assert(destination == nil, "with Shift chosen, Alt-click off a Questie icon is left to other addons")
-- The global mouse event still fires over a Questie-owned icon that swallowed canvas clicks.
local foci = env.GetMouseFoci
_G.Questie = {}
env.GetMouseFoci = function()
	return { { miniMapIcon = false, data = {}, UiMapID = 1440, x = 40, y = 60 } }
end
mouseEvent(nil, "GLOBAL_MOUSE_DOWN", "LeftButton")
-- The icon stands away from the map cursor (0.25, 0.75), so this is the icon's spot and not the cursor's.
assert(destination and destination.x == 0.4 and destination.y == 0.6, "Alt-click plans to the Questie icon's spot")
-- TomTom v4.3.13 CreateWorldMapClickHandler passes LeftButton through even while its modifier matches.
-- Its waypoint gesture is right-click, so active or stale saved options must not disable our left-click.
for _, options in ipairs({
	{ profiles = { Default = { worldmap = { clickcreate = true, create_modifier = "A" } } } },
	{ profile = { worldmap = { clickcreate = true, create_modifier = "C" } } },
	{ profiles = { Default = { worldmap = { clickcreate = false } } } },
	{},
}) do
	env.TomTomDB, destination = options, nil
	mouseEvent(nil, "GLOBAL_MOUSE_DOWN", "LeftButton")
	assert(destination and destination.x == 0.4, "TomTom options must not claim Alt-left-click on a Questie icon")
	destination = nil
	mouseEvent(nil, "GLOBAL_MOUSE_DOWN", "RightButton")
	assert(destination == nil, "TomTom keeps its right-click gesture")
end
env.TomTomDB = nil
shift, destination = true, nil
mouseEvent(nil, "GLOBAL_MOUSE_DOWN", "LeftButton")
assert(destination == nil, "Shift with Alt leaves journey handling to the existing Shift-click path")
shift = false
for _, state in ipairs({ { false, true, true }, { true, false, true }, { true, true, false } }) do
	alt, overMap, shown = unpack(state)
	destination = nil
	mouseEvent(nil, "GLOBAL_MOUSE_DOWN", "LeftButton")
	assert(destination == nil, "ordinary clicks and clicks outside the visible map remain untouched")
end
local minimapIcon = { miniMapIcon = true, data = {}, UiMapID = 1440, x = 70, y = 20 }
env.GetMouseFoci = function()
	return { minimapIcon }
end
shown, overMap, shift, alt, destination = false, false, false, true, nil
mouseEvent(nil, "GLOBAL_MOUSE_DOWN", "LeftButton")
assert(destination and destination.x == 0.7 and destination.y == 0.2, "Alt fallback plans to the Questie minimap icon")
shift, alt, destination = true, false, nil
mouseEvent(nil, "GLOBAL_MOUSE_DOWN", "LeftButton")
assert(destination == nil, "Questie keeps Shift-click on its minimap icon")
ns.db.journeyKey, shift, alt = "alt", false, true
mouseEvent(nil, "GLOBAL_MOUSE_DOWN", "LeftButton")
assert(destination and destination.x == 0.7 and destination.y == 0.2, "the configured Alt key works on the minimap")
ns.db.journeyKey, shown, overMap, alt = nil, true, true, false
_G.Questie, env.GetMouseFoci = nil, foci
chatBox = {}
destination = nil
assert(not handler(map, 3, "LeftButton") and destination == nil, "Shift+click must share to an open chat box")
chatBox = nil

-- The journey key is the player's choice. Shift is the default, and the one chosen key plans every map click: the
-- world map and its pins, our own icons, the minimap, and Questie's icons through the global mouse handler.
ns.db.journeyKey, shift, alt = nil, true, false
assert(ns.JourneyKeyDown() and ns.JourneyKeyName() == "Shift", "Shift plans a journey by default")
shift = false
assert(not ns.JourneyKeyDown() and ns.JourneyKeyName() == "Shift", "the default key is named Shift")
ns.db.journeyKey, shift = "meta", true
assert(ns.JourneyKeyDown() and ns.JourneyKeyName() == "Shift", "an unknown saved key plans with Shift")
ns.db.journeyKey, alt = "alt", true
assert(ns.JourneyKeyDown() and ns.JourneyKeyName() == "Alt", "Alt can be the journey key")

local reportClick
ns.OpenMapReportMenu = function(clickedMap, mapID, x, y)
	reportClick = { clickedMap, mapID, x, y }
	return true
end
shift, alt, destination = false, false, nil
assert(canvasClick(map, "RightButton") == false and not reportClick, "plain right-click still zooms out")
alt = true
assert(canvasClick(map, "RightButton"), "the journey-key right-click opens the map report menu")
assert(reportClick[1] == map and reportClick[2] == 1440 and reportClick[3] == 0.25 and reportClick[4] == 0.75)
assert(not destination, "report clicks never start a journey")
pointer, reportClick = PAST_EDGE, nil
assert(canvasClick(map, "RightButton") == false and not reportClick, "no report menu past the map's edge")
pointer = ON_MAP
local reportHint = { lines = {} }
ns.AddJourneyClickHint(reportHint)
assert(
	reportHint.lines[2] == "Alt-right-click the map to mark a road or wall for a report.",
	"the map hint explains the report gesture with the chosen key"
)

-- The journey key's right-click is the report gesture on every pin, not only on blank map: a map pin's own right-click
-- menu and a goal pin's clear must not swallow it.
local savedKey, savedShift, savedAlt = ns.db.journeyKey, shift, alt
ns.db.journeyKey, shift, alt, destination, reportClick = nil, true, false, nil, nil
pin.pinTemplate, pin.poiInfo, pin.GetGlobalPosition = "FlightPointPinTemplate", { nodeID = 26, name = "Astranaar" }, nil
assert(handler(map, 3, "RightButton"), "the journey key's right-click on a map pin opens the report menu")
assert(reportClick[1] == map and reportClick[2] == 1440 and reportClick[3] == 0.25 and reportClick[4] == 0.75)
assert(not destination, "and plans no journey")
reportClick = nil
own.marker = "stop"
assert(ownClick(own, "RightButton"), "the journey key's right-click on our own pin opens the report menu")
assert(reportClick and reportClick[2] == 1440, "with the spot under the pointer")
shift, reportClick = false, nil
assert(not handler(map, 3, "RightButton") and not reportClick, "a map pin keeps its own right-click without the key")
assert(not ownClick(own, "RightButton") and not reportClick, "our own pin keeps its own right-click without the key")
-- Journeys off: the report is not a journey, so the gesture still opens its menu.
ns.db.journey, ns.db.journeyKey, shift, alt = false, nil, true, false
reportClick = nil
assert(canvasClick(map, "RightButton"), "with journeys off the journey-key right-click still opens the report menu")
assert(reportClick and reportClick[2] == 1440, "and names the clicked map")
ns.db.journey = true
-- Alt chosen: Shift-right-click is not the gesture; Alt-right-click is.
ns.db.journeyKey, shift, alt = "alt", true, false
reportClick = nil
assert(not canvasClick(map, "RightButton") and not reportClick, "with Alt chosen, Shift-right-click is not the gesture")
alt = true
assert(canvasClick(map, "RightButton") and reportClick, "Alt-right-click opens the report menu")
ns.db.journeyKey, shift, alt = savedKey, savedShift, savedAlt
ns.OpenMapReportMenu = function()
	return false
end

-- The world map: a pin, the canvas, and our own icons all follow the chosen key.
pin.pinTemplate, pin.poiInfo = "FlightPointPinTemplate", { nodeID = 26, name = "Astranaar" }
pin.GetGlobalPosition = nil
shift, destination = false, nil
assert(handler(map, 3, "LeftButton"), "Alt-clicking a flight-master pin with Alt chosen plans a journey")
assert(destination and destination.map == 1, "the pin's own journey is planned")
destination = nil
assert(canvasClick(map, "LeftButton") and destination, "Alt-clicking the map with Alt chosen plans a journey")
assert(destination.x == 0.25 and destination.y == 0.75, "the map click keeps its spot")
-- OpenMap's handler zooms in on every Alt-click at priority 1000, so ours must ask first (#1076).
assert(canvasPriority and canvasPriority > 1000, "the journey key's canvas click runs before OpenMap's")
-- A tooltip, menu or dropdown drawn over the map hides the canvas from IsMouseOver, but the cursor is still on the
-- map: the click is the map's, as it was before the edge check.
covered, destination = true, nil
assert(canvasClick(map, "LeftButton") and destination, "a click on the map under a frame drawn over it still plans")
assert(destination.x == 0.25 and destination.y == 0.75, "that click keeps its spot")
covered = false
-- With no canvas, or one not laid out yet, nothing says the cursor is off the map: Blizzard's own spot stands.
local getCanvas = map.GetCanvas
map.GetCanvas, destination = function() end, nil
assert(
	canvasClick(map, "LeftButton") and destination.x == 0.25 and destination.y == 0.75,
	"a map with no canvas keeps Blizzard's spot"
)
map.GetCanvas, canvasRect, destination = getCanvas, {}, nil
assert(
	canvasClick(map, "LeftButton") and destination.x == 0.25 and destination.y == 0.75,
	"a canvas not laid out yet keeps Blizzard's spot"
)
canvasRect = { 100, 50, 1000, 700 }
-- A map addon that draws the neighbouring zones can scroll the view past the shown map's edge. There Blizzard's
-- cursor is clamped onto that edge and the canvas is not under it: without OpenMap's own cursor, the spot is unknown.
local cursor = map.GetNormalizedCursorPosition
map.GetNormalizedCursorPosition = function()
	return 1, 0.5
end
pointer, destination = PAST_EDGE, nil
assert(
	not canvasClick(map, "LeftButton") and destination == nil,
	"a click past the map's edge plans nothing there: it is left to the addon that scrolled the view"
)
-- When OpenMap leaves its host map on the old zone, Blizzard clamps its cursor to that map's edge.
-- The stitched point and its destination zone stay the same when OpenMap then switches the host map.
local host, neighboringMap = map.GetMapID, 1442
env.OpenMapAPI = {
	major = 1,
	version = 3,
	IsStitched = function()
		return true
	end,
	CursorPosition = function()
		return 0.7, 0.6
	end,
	MapAt = function(u, v)
		assert(u == 0.7 and v == 0.6)
		return neighboringMap
	end,
	MapFromWorld = function(id, u, v)
		assert(id == neighboringMap and u == 0.7 and v == 0.6)
		return 0.3, 0.4
	end,
}
-- The cursor is still off the old host's canvas, but OpenMap's own cursor places it.
assert(canvasClick(map, "LeftButton"), "the stitched click plans a journey with the old host")
assert(
	destination.map == 1 and destination.x == 2.3 and destination.y == 0.4,
	"the plan ends at the point in view instead of the old host map's clamped edge"
)
map.GetMapID = function()
	return neighboringMap
end
map.GetNormalizedCursorPosition = function()
	return 0.3, 0.4
end
pointer, destination = ON_MAP, nil
assert(
	canvasClick(map, "LeftButton") and destination.map == 1 and destination.x == 2.3 and destination.y == 0.4,
	"loading the zone in view does not change the route's destination"
)
env.OpenMapAPI, map.GetMapID, map.GetNormalizedCursorPosition = nil, host, cursor
own.marker, destination = "dock", nil
assert(ownClick(own, "LeftButton") and destination, "Alt-clicking our own icon with Alt chosen plans a journey")
destination = nil
minimapClick(nil, "LeftButton")
assert(destination and destination.x == 1 and destination.y == 2, "Alt-clicking the minimap with Alt chosen plans")

-- Shift no longer plans a journey once Alt is chosen.
shift, alt, destination = true, false, nil
assert(not handler(map, 3, "LeftButton") and not canvasClick(map, "LeftButton"), "Shift leaves pins and the map alone")
assert(not ownClick(own, "LeftButton"), "Shift leaves our own icons alone")
minimapClick(nil, "LeftButton")
assert(destination == nil, "Shift leaves the minimap alone")

-- Questie keeps Shift-click on its icons. With Alt chosen, that key plans there instead; with Shift chosen,
-- Alt-click still plans the journey, as it always has.
shown, overMap, shift, alt = true, true, false, false
_G.Questie = {}
env.GetMouseFoci = function()
	return { { miniMapIcon = false, data = {}, UiMapID = 1440, x = 50, y = 50 } }
end
mouseEvent(nil, "GLOBAL_MOUSE_DOWN", "LeftButton")
assert(destination == nil, "Shift does not plan over a Questie icon with Alt chosen")
alt = true
mouseEvent(nil, "GLOBAL_MOUSE_DOWN", "LeftButton")
assert(
	destination and destination.map == 1 and destination.x == 0.5 and destination.y == 0.5,
	"Alt plans over a Questie icon with Alt chosen"
)
ns.db.journeyKey, shift, alt, destination = "shift", false, true, nil
mouseEvent(nil, "GLOBAL_MOUSE_DOWN", "LeftButton")
assert(destination and destination.x == 0.5, "with Shift chosen, Alt-click still plans over a Questie icon")
_G.Questie = nil
ns.db.journeyKey, shift, alt = nil, true, false
env.GetMouseFoci = function()
	return { pin }
end

-- With journeys off, every journey-key click says so on screen and leaves the click to the game (#1076): the map,
-- its pins, our own icons, the minimap, a Questie icon, and the waypoint and tracked quest keys. A click without
-- the key says nothing.
do
	local off = "Journeys are off. Turn on Enable journeys in settings."
	local function Off(what, click)
		noticed, destination = {}, nil
		local taken = click()
		assert(
			not taken and destination == nil and noticed[1] == off and #noticed == 1,
			what .. " says journeys are off"
		)
	end
	ns.db.journey, ns.db.journeyKey, shift, alt = false, nil, true, false
	Off("a map pin", function()
		return handler(map, 3, "LeftButton")
	end)
	Off("the map", function()
		return canvasClick(map, "LeftButton")
	end)
	own.marker = "dock"
	Off("our own icon", function()
		return ownClick(own, "LeftButton")
	end)
	Off("the minimap", function()
		return minimapClick(nil, "LeftButton")
	end)
	_G.Questie = {}
	local pinFoci = env.GetMouseFoci
	env.GetMouseFoci = function()
		return { { miniMapIcon = false, data = {}, UiMapID = 1440, x = 50, y = 50 } }
	end
	shift, alt = false, true
	Off("a Questie icon", function()
		return mouseEvent(nil, "GLOBAL_MOUSE_DOWN", "LeftButton")
	end)
	_G.Questie, env.GetMouseFoci = nil, pinFoci
	Off("the waypoint key", ns.JourneyToUserWaypoint)
	local superTrack = env.C_SuperTrack
	env.C_SuperTrack = {
		GetSuperTrackedQuestID = function()
			return 42
		end,
	}
	Off("the tracked quest key", ns.JourneyToTrackedQuest)
	env.C_SuperTrack = superTrack
	shift, alt, noticed = false, false, {}
	assert(not canvasClick(map, "LeftButton") and not noticed[1], "a plain click says nothing")
	ns.db.journey, shift = true, true
	print("journey input: journeys off says so on screen ok")

	-- Mid-fight each of those clicks says the destination waits for the fight to end (#1413).
	local combat = env.InCombatLockdown
	env.InCombatLockdown = function()
		return true
	end
	local function Queued(what, click)
		noticed, destination = {}, nil
		click()
		assert(
			destination and #noticed == 1 and noticed[1] == "Destination queued until combat ends.",
			what .. " says the destination is queued"
		)
	end
	Queued("a map pin", function()
		handler(map, 3, "LeftButton")
	end)
	Queued("the map", function()
		canvasClick(map, "LeftButton")
	end)
	Queued("our own icon", function()
		ownClick(own, "LeftButton")
	end)
	Queued("the minimap", function()
		shift, alt, ns.db.journeyKey = false, true, "alt"
		minimapClick(nil, "LeftButton")
	end)
	_G.Questie = {}
	env.GetMouseFoci = function()
		return { { miniMapIcon = false, data = {}, UiMapID = 1440, x = 50, y = 50 } }
	end
	Queued("a Questie icon", function()
		ns.db.journeyKey = nil
		mouseEvent(nil, "GLOBAL_MOUSE_DOWN", "LeftButton")
	end)
	_G.Questie, env.GetMouseFoci, env.InCombatLockdown = nil, pinFoci, combat
	shift, alt = true, false
end

-- A spot inside a dungeon has no walking map: from outside, the journey goes to its door, named in the game's
-- language, and a label the caller gave stands. Inside that dungeon the spot is left as it is.
setmetatable(ns.L, {
	__index = function(_, phrase)
		return phrase
	end,
})
ns.Entrances = { [36] = { name = "Deadmines", map = 0, x = -11207.8, y = 1681.15 } }
local instance, zoneText = 0, "Les Mortemines"
env.GetInstanceInfo = function()
	return "", "none", 0, "", 0, 0, false, instance
end
env.GetRealZoneText = function(id)
	return id == 36 and zoneText or ""
end
env.C_Map.GetWorldPosFromMapPos = function(uiMap, pos)
	return uiMap == 1581 and 36 or 1, {
		GetXY = function()
			return pos.x, pos.y
		end,
	}
end
destination = nil
assert(ns.JourneyToMapPoint(1581, 0.5, 0.5), "a spot in a dungeon plans a journey")
assert(destination.map == 36, "the journey keeps the spot itself; StartJourney sends it to the door")
local stop = { map = 36, x = 1, y = 2, questID = 7, questIDs = { 7 }, hold = true, radius = 20, shapes = {} }
local door = ns.InstanceEntrance(stop)
assert(door.map == 0 and door.x == -11207.8 and door.y == 1681.15, "it goes to the door")
assert(door.label == "Enter Les Mortemines", "the door is named in the game's language")
assert(door.entrance == 36 and door.stop == stop and door.questID == 7, "the door remembers the stop it stands for")
assert(door.questIDs == stop.questIDs, "and the quests whose objectives the arrow shows on the way")
assert(not door.hold and not door.radius and not door.shapes, "areas and holds inside the dungeon stay behind")
zoneText = ""
assert(ns.InstanceEntrance(stop).label == "Enter Deadmines", "the shipped name stands in")
stop.label = "Van Cleef"
assert(ns.InstanceEntrance(stop).label == "Van Cleef", "a caller's label stands")
assert(ns.Entrances[36].label == nil and ns.Entrances[36].stop == nil, "the shipped entrance is never changed")
assert(ns.InstanceEntrance(door) == door, "a door is already outside")
instance = 36
assert(ns.InstanceEntrance(stop) == stop, "inside the dungeon the spot is left as it is")
assert(ns.WorldPoint(1440, 0.5, 0.5).map == 1, "a spot outside any dungeon is unchanged")
print("journey input: instance entrances ok")

-- The quest log menus: wherever the right-clicked tracker block or map-log title carries a quest id, the entry appears.
local function QuestMenuRoot()
	local root = {}
	function root:CreateButton(label, onClick)
		self.label, self.onClick = label, onClick
	end
	return root
end

local locatable = 4242
ns.Planner = {
	QuestDestination = function(questID)
		return questID == locatable and { uiMapID = 1440, x = 0.5, y = 0.5, label = "Objective" } or nil
	end,
}
env.GetQuestUiMapID = function()
	return 1440
end
env.C_QuestLog = {
	GetNextWaypoint = function()
		return 1440, 0.5, 0.5
	end,
	GetQuestsOnMap = function()
		return {}
	end,
	GetTitleForQuestID = function()
		return "Quest"
	end,
	IsComplete = function()
		return false
	end,
}

local trackerOwner = {}
local trackerModule = {
	GetContextMenuParent = function()
		return trackerOwner
	end,
}
local function Focus(header, block)
	env.GetMouseFoci = function()
		return { header }
	end
	header.GetParent = function()
		return block
	end
	block.HeaderButton = header
end

-- A normal tracker block: parentModule names the same menu owner.
local header, block = {}, { id = locatable, parentModule = trackerModule }
Focus(header, block)
local root = QuestMenuRoot()
assert(questTrackerMenu, "the objective tracker menu must be registered")
questTrackerMenu(trackerOwner, root)
assert(root.label == "Plan journey" and root.onClick, "a located quest offers Plan journey")
destination = nil
root.onClick()
assert(destination and destination.questID == locatable, "the entry plans the right-clicked quest")
do
	local combat = env.InCombatLockdown
	env.InCombatLockdown = function()
		return true
	end
	noticed = {}
	root.onClick()
	assert(noticed[1] == "Destination queued until combat ends.", "a quest picked mid-fight says it is queued")
	env.InCombatLockdown = combat
end
assert(destination.questIDs[1] == locatable, "the goal names its quest for the live objectives")

-- No quest id anywhere on the header or block: no entry.
header, block = {}, { parentModule = trackerModule }
Focus(header, block)
root = QuestMenuRoot()
questTrackerMenu(trackerOwner, root)
assert(root.onClick == nil, "a block with no quest id adds no entry")

-- EQOT-style replacement: no parentModule, but the block still sits under ObjectiveTrackerFrame.
local trackerFrame = {
	IsCollapsed = function()
		return false
	end,
	GetParent = function()
		return nil
	end,
}
env.ObjectiveTrackerFrame = trackerFrame
local middle = {
	GetParent = function()
		return trackerFrame
	end,
}
header, block = {}, {
	id = locatable,
	GetParent = function()
		return middle
	end,
}
Focus(header, block)
root = QuestMenuRoot()
questTrackerMenu({}, root)
assert(root.onClick, "a block under ObjectiveTrackerFrame still gets the entry")
destination = nil
root.onClick()
assert(destination and destination.questID == locatable, "the replacement tracker's quest is planned")

-- A replacement tracker of its own (EQOT's frame) is not under ObjectiveTrackerFrame: the menu owner is the ancestry
-- that identifies its block.
local eqotFrame = {
	GetParent = function()
		return nil
	end,
}
local eqotBlock = {
	id = locatable,
	GetParent = function()
		return eqotFrame
	end,
}
header = {}
Focus(header, eqotBlock)
root = QuestMenuRoot()
questTrackerMenu(eqotFrame, root)
assert(root.onClick, "a replacement tracker's own owner still gets the entry")
destination = nil
root.onClick()
assert(destination and destination.questID == locatable, "the replacement owner's quest is planned")

-- A block under some other frame is never taken for the right-clicked one.
local otherFrame = {
	GetParent = function()
		return nil
	end,
}
middle = {
	GetParent = function()
		return otherFrame
	end,
}
header, block = {}, {
	id = locatable,
	GetParent = function()
		return middle
	end,
}
Focus(header, block)
root = QuestMenuRoot()
questTrackerMenu({}, root)
assert(root.onClick == nil, "a block from another frame adds no entry")

-- The header's own questID and the block's questID are accepted too.
header, block = { questID = locatable }, { parentModule = trackerModule }
Focus(header, block)
root = QuestMenuRoot()
questTrackerMenu(trackerOwner, root)
assert(root.onClick, "a header's own quest id is accepted")
header, block = {}, { questID = locatable, parentModule = trackerModule }
Focus(header, block)
root = QuestMenuRoot()
questTrackerMenu(trackerOwner, root)
assert(root.onClick, "a block's questID is accepted")

-- Replacement trackers that pass the clicked quest row itself as the menu owner carry questID or questId directly.
env.GetMouseFoci = function()
	return {}
end
local row = {
	questID = locatable,
	IsForbidden = function()
		return false
	end,
}
root = QuestMenuRoot()
questTrackerMenu(row, root)
assert(root.label == "Plan journey" and root.onClick, "a tracker menu owner's questID offers Plan journey")
destination = nil
root.onClick()
assert(destination and destination.questID == locatable, "the tracker menu owner's quest is planned")

row = {
	questId = locatable,
	IsForbidden = function()
		return false
	end,
}
root = QuestMenuRoot()
questTrackerMenu(row, root)
assert(root.onClick, "a tracker menu owner's questId offers Plan journey")

row = {
	questID = locatable,
	IsForbidden = function()
		return true
	end,
}
root = QuestMenuRoot()
questTrackerMenu(row, root)
assert(root.onClick == nil, "a forbidden tracker menu owner adds no entry")

root = QuestMenuRoot()
questTrackerMenu({ id = locatable }, root)
assert(root.onClick == nil, "a tracker menu owner with only id adds no entry")

-- Focus match still takes precedence over an owner field when both are present.
local otherQuest = 9999
header, block = {}, { id = locatable, parentModule = trackerModule }
Focus(header, block)
trackerOwner.questID = otherQuest
root = QuestMenuRoot()
questTrackerMenu(trackerOwner, root)
trackerOwner.questID = nil
assert(root.onClick, "focus block wins over owner fallback")
destination = nil
root.onClick()
assert(destination and destination.questID == locatable, "focus block's quest is planned ahead of owner fallback")

-- Map-log titles: questID and questId both work; neither means no entry.
root = QuestMenuRoot()
questMapLogMenu({ questID = locatable }, root)
assert(root.onClick, "the map log's questID offers the entry")
root = QuestMenuRoot()
questMapLogMenu({ questId = locatable }, root)
assert(root.onClick, "the map log's questId offers the entry")
root = QuestMenuRoot()
questMapLogMenu({}, root)
assert(root.onClick == nil, "a map-log owner with no quest id adds no entry")

-- Spawn heights are filed by walking-mesh tile (row * 100 + col, tools/gen_heights.py): the spot is rounded to whole
-- yards, the nearest row within the radius wins, and a radius reaching over a tile border reads the next tile's rows.
ns.MeshTile = { TILE = 1600 / 3 }
ns.SpawnHeights = {
	[0] = {
		[4831] = "-8611 365 12 -8600 365 40 -8611 525 7",
		[4830] = "-8611 536 30",
	},
}
assert(ns.SpawnHeight(0, -8610.6, 365.4, 8) == 12, "the nearest row, at the rounded spot")
assert(ns.SpawnHeight(0, -8603, 365, 8) == 40, "another row nearer")
assert(ns.SpawnHeight(0, -8611, 533, 8) == 30, "the row across the tile border is nearer")
assert(ns.SpawnHeight(0, -8611, 200, 8) == nil, "none within the radius")
assert(ns.SpawnHeight(1, -8611, 365, 8) == nil, "a map with no rows")

print("journey input: quest menus, spawn heights by mesh tile ok")
