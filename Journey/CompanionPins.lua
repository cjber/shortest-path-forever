---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end
local L = ns.L

-- Shift-left-click routes to the markers that Dungeon Journal, NeedRoll and OpenMap draw on the world map.
-- JourneyInput.lua hands it the zone test and chat check it shares with the other click handlers.
---@class SPFCompanionPins
local Pins = {}
ns.CompanionPins = Pins

---@type fun(point: SPFPoint): boolean
local OnZone
---@type fun(): boolean
local ChatBoxOpen

-- Only near a known spawn: a wider radius can give an unlisted spawn a nearby spawn's floor. The centre of a
-- zoomed-out group of spawns may have no height, in which case the planner picks the cheapest surface.
Pins.SPAWN_REACH = 8

function Pins.ShiftRouteModifier()
	return IsShiftKeyDown() and not IsControlKeyDown() and not IsAltKeyDown()
end

-- The installed Dungeon Journal and NeedRoll draw ordinary buttons, outside Blizzard's pin registry.
---@param frame Frame
---@return string?
local function CompanionPinHandler(frame)
	local target = rawget(frame, "target")
	if rawget(frame, "_fdjKey") and type(target) == "table" and target.markerType == "dungeon" then
		return rawget(frame, "_fdjCanTarget") and "PostClick" or "OnClick"
	end
	local data = rawget(frame, "data")
	if type(data) == "table" and type(data.place) == "table" and (data.pickups or data.book or data.portal) then
		return "OnClick"
	end
	-- OpenMap replaces the entrance pin when it draws a stitched view, including with Dungeon Journal installed.
	local instances = rawget(frame, "instances")
	if type(rawget(frame, "u")) == "number" and type(rawget(frame, "v")) == "number" then
		if type(instances) == "table" and type(instances[1]) == "table" and type(instances[1][2]) == "string" then
			return "method"
		end
		if
			rawget(frame, "questMark")
			and type(data) == "table"
			and type(data.id) == "number"
			and type(data.map) == "number"
		then
			return "method"
		end
	end
end

-- The addon's marker already identifies the zone. A second lookup from the world point can return the continent
-- or another zone, particularly at a border, and is only needed if the marker does not supply its own zone.
local function CompanionMapPoint(mapID, x, y, useZoneBounds)
	if type(mapID) ~= "number" or type(x) ~= "number" or type(y) ~= "number" then
		return nil
	end
	if not (x >= 0 and x <= 1 and y >= 0 and y <= 1) then
		return nil
	end
	local zone = useZoneBounds and ns.Zones[mapID]
	local point = ns.WorldPoint(mapID, x, y)
	if not point and zone then
		-- The zone map runs west to east and north to south. In world yards those are decreasing Y and X.
		point =
			{ map = zone.map, x = zone.maxX - y * (zone.maxX - zone.minX), y = zone.maxY - x * (zone.maxY - zone.minY) }
	end
	local info = point and C_Map.GetMapInfo(mapID)
	if point and (zone or (info and info.mapType > Enum.UIMapType.Continent) or OnZone(ns.InstanceEntrance(point))) then
		return point
	end
end

---@param frame Frame
---@return SPFPoint?, string?
local function OpenMapPinDestination(frame)
	local instances = rawget(frame, "instances")
	local dungeon = type(instances) == "table" and instances[1]
	local data = not dungeon and rawget(frame, "data")
	local map, x, y = rawget(frame, "cont"), rawget(frame, "x"), rawget(frame, "y")
	if dungeon and type(map) == "number" and type(x) == "number" and type(y) == "number" then
		-- OpenMap's outdoor entrances already carry the planner's world coordinates.
		return { map = map, x = x, y = y }, dungeon[2]
	end
	local api = ns.OpenMapAddon.API()
	if not (api and api.MapAt and api.MapFromWorld) then
		return nil
	end
	local u, v = rawget(frame, "u"), rawget(frame, "v")
	local mapID = data and data.map or api.MapAt(u, v)
	if not mapID then
		return nil
	end
	local mapX, mapY = api.MapFromWorld(mapID, u, v)
	local point = CompanionMapPoint(mapID, mapX, mapY, type(data) == "table")
	if point and data then
		point.questID = data.id
		return point, C_QuestLog.GetTitleForQuestID(data.id)
	end
	return point, dungeon and dungeon[2] or nil
end

---@param frame Frame
---@param handler string
---@return SPFPoint?, string?
local function CompanionPinDestination(frame, handler)
	if handler == "method" then
		return OpenMapPinDestination(frame)
	end
	local target = rawget(frame, "target")
	if rawget(frame, "_fdjKey") and type(target) == "table" and target.markerType == "dungeon" then
		return CompanionMapPoint(target.mapID, target.x, target.y), target.label
	end
	local data = rawget(frame, "data")
	local first = data.pickups and data.pickups[1]
	local quest = first and first.toTake and first.toTake.quest
	local name = data.portal and data.name or data.book and data.book.name
	if quest then
		local id = first.questID
		if not id or id == quest.id then
			name = quest.name
		else
			name = C_QuestLog.GetTitleForQuestID(id) or (id == quest.chainStart and quest.chainStartName)
		end
	end
	local place = data.place
	local point = CompanionMapPoint(place.mapID, place.x, place.y, true)
	if point and first and point.z == nil then
		point.z = ns.SpawnHeight(point.map, point.x, point.y, Pins.SPAWN_REACH)
	end
	return point, name or nil
end

-- A hardware press picks the marker; its own release path still decides whether the gesture was a click
-- or a map drag. Change only the callback for that click, since a mouse overlay can lose to the marker.
---@param onZone fun(point: SPFPoint): boolean
---@param chatBoxOpen fun(): boolean
function Pins.Install(onZone, chatBoxOpen)
	OnZone, ChatBoxOpen = onZone, chatBoxOpen
	local map = WorldMapFrame
	local restoreClick

	local function ArmClick(frame, handler)
		local isMethod = handler == "method"
		local original = isMethod and rawget(frame, "OnClick") or not isMethod and frame:GetScript(handler)
		if type(original) ~= "function" then
			return false
		end

		local replacement
		local function Restore()
			if isMethod then
				if rawget(frame, "OnClick") == replacement then
					frame.OnClick = original
				end
			elseif frame:GetScript(handler) == replacement then
				frame:SetScript(handler, original)
			end
			if restoreClick == Restore then
				restoreClick = nil
			end
		end

		replacement = function(self, button, ...)
			if not isMethod and button ~= "LeftButton" then
				return original(self, button, ...)
			end
			Restore()
			if
				Pins.ShiftRouteModifier()
				and map:IsShown()
				and ns.db.journey
				and not ChatBoxOpen()
				and CompanionPinHandler(self) == handler
			then
				local point, name = CompanionPinDestination(self, handler)
				if point then
					point.label = name
					ns.PlayerPicked()
					ns.StartJourney(point)
				else
					ns.Notice(L["no journey can be planned to that spot."])
				end
				return
			end
			return original(self, button, ...)
		end
		if isMethod then
			-- OpenMap calls this method after clearing its native button-down state.
			frame.OnClick = replacement
		else
			frame:SetScript(handler, replacement)
		end
		restoreClick = Restore
		return true
	end

	local events = CreateFrame("Frame")

	local function StartListening()
		events:RegisterEvent("GLOBAL_MOUSE_DOWN")
		events:RegisterEvent("GLOBAL_MOUSE_UP")
	end

	local function StopListening()
		events:UnregisterEvent("GLOBAL_MOUSE_DOWN")
		events:UnregisterEvent("GLOBAL_MOUSE_UP")
		if restoreClick then
			restoreClick()
		end
	end

	-- Companion pins only live on the world map: listen for global clicks only while it is open.
	if map and map.HookScript then
		map:HookScript("OnShow", StartListening)
		map:HookScript("OnHide", StopListening)
		if map.IsShown and map:IsShown() then
			StartListening()
		end
	else
		StartListening()
	end
	events:SetScript("OnEvent", function(_, event, button)
		if button ~= "LeftButton" then
			return
		end
		if event == "GLOBAL_MOUSE_UP" then
			if restoreClick then
				-- The frame's release callback can run after the global mouse-up.
				C_Timer.After(0, restoreClick)
			end
			return
		end
		if restoreClick then
			restoreClick()
		end
		if not (Pins.ShiftRouteModifier() and map:IsShown() and ns.db.journey and not ChatBoxOpen()) then
			return
		end
		for _, focus in ipairs(GetMouseFoci()) do
			local frame = focus
			---@cast frame Frame
			if frame ~= map and not frame:IsForbidden() and not frame:IsProtected() then
				local handler = CompanionPinHandler(frame)
				if handler and ArmClick(frame, handler) then
					return
				end
			end
		end
	end)
end
