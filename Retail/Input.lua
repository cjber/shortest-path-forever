---@type string, SPFNamespace
local _, ns = ...
if ns.broken then
	return
end
local L, Read, Number = ns.L, ns.RetailRead, ns.RetailNumber

local function Project(id, u, v)
	if not Number(id) or id == 0 or not Number(u) or u > 1 or not Number(v) or v > 1 then
		return
	end
	local info = Read(C_Map.GetMapInfo(id))
	if not info then
		return
	end
	local map, world = C_Map.GetWorldPosFromMapPos(id, CreateVector2D(u, v))
	if not Number(map) or not Read(world) then
		return
	end
	local x, y = world:GetXY()
	if not Read(x) or not Read(y) then
		return
	end
	local kind = Read(info.mapType)
	if kind and kind <= Enum.UIMapType.Continent then
		info = Read(C_Map.GetMapInfoAtPosition(id, u, v))
		if not info or not Number(info.mapID) then
			return
		end
		id = info.mapID
	end
	return { map = map, x = x, y = y, uiMapID = id, label = Read(info.name) or UNKNOWN }
end

function ns.JourneyToMapPoint(id, x, y, label, source)
	if not ns.db.journey then
		ns.Notice(L["Journeys are off. Turn on Enable journeys in settings."])
		return false
	end
	local point = Project(id, x, y)
	if not point then
		ns.Notice(L["This spot has no world coordinates. Choose another spot."])
		return false
	end
	point.label, point.source = Read(label) or point.label, source
	ns.StartJourney(point)
	return true
end

local function Pin()
	local pin = C_Map.GetUserWaypoint()
	if not canaccessvalue(pin) then
		return
	end
	if not pin then
		return false
	end
	local pos = Read(pin.position)
	if pos and Number(pin.uiMapID) and Number(pos.x) and Number(pos.y) then
		return { id = pin.uiMapID, x = pos.x, y = pos.y }
	end
end

function ns.JourneyToUserWaypoint()
	local pin = Pin()
	if pin then
		return ns.JourneyToMapPoint(pin.id, pin.x, pin.y, nil, "pin")
	end
	ns.Notice(L["no map pin is set."])
	return false
end

local function Quest(id)
	if not Number(id) or id == 0 then
		return false
	end
	-- Ignore intermediate travel markers when the quest has its own map POI.
	local map = Read(GetQuestUiMapID(id, true))
	local pois = map and map > 0 and Read(C_QuestLog.GetQuestsOnMap(map))
	local title = Read(C_QuestLog.GetTitleForQuestID(id))
	for _, poi in ipairs(pois or {}) do
		if Read(poi) and Read(poi.questID) == id and Read(poi.isQuestStart) == false then
			return ns.JourneyToMapPoint(map, poi.x, poi.y, title, "quest")
		end
	end
	local waypoint, x, y = C_QuestLog.GetNextWaypoint(id)
	return Number(waypoint) and ns.JourneyToMapPoint(waypoint, x, y, nil, "quest")
end

function ns.JourneyToTrackedQuest()
	if Read(C_SuperTrack.IsSuperTrackingUserWaypoint()) then
		return ns.JourneyToUserWaypoint()
	end
	if Read(C_SuperTrack.IsSuperTrackingMapPin()) or Read(C_SuperTrack.IsSuperTrackingContent()) then
		local map = Read(C_Map.GetBestMapForUnit("player"))
		if map then
			local x, y, text = C_Navigation.GetNextWaypointForMap(map)
			if Number(x) and Number(y) then
				return ns.JourneyToMapPoint(map, x, y, text)
			end
		end
	elseif Quest(ns.TrackedQuestID()) then
		return true
	end
	ns.Notice(L["No tracked destination is available."])
	return false
end

local function Cursor()
	local map = WorldMapFrame
	if not (map and map:IsVisible() and map.ScrollContainer:IsMouseMotionFocus()) then
		return
	end
	local x, y = map.ScrollContainer:GetCursorPosition()
	if Read(x) and Read(y) then
		return Read(map:GetMapID()), x, y
	end
end

function ns.RetailInput(chatOpen)
	local pressed, pin, quest
	local events = CreateFrame("Frame")
	for _, event in ipairs({
		"PLAYER_LOGIN",
		"GLOBAL_MOUSE_DOWN",
		"GLOBAL_MOUSE_UP",
		"USER_WAYPOINT_UPDATED",
		"SUPER_TRACKING_CHANGED",
	}) do
		events:RegisterEvent(event)
	end
	events:SetScript("OnEvent", function(self, event, button)
		if event == "PLAYER_LOGIN" then
			pin = Pin()
			quest = Read(C_SuperTrack.GetSuperTrackedQuestID())
			-- A saved journey can outlive its pin. Wait for the first world entry to confirm removal.
			local goal = ns.JourneyGoal()
			if goal and goal.source == "pin" then
				self:RegisterEvent("PLAYER_ENTERING_WORLD")
			end
		elseif event == "USER_WAYPOINT_UPDATED" or event == "PLAYER_ENTERING_WORLD" then
			if event == "PLAYER_ENTERING_WORLD" then
				self:UnregisterEvent(event)
			end
			local nextPin = Pin()
			if nextPin == nil then
				return
			end
			local previous = pin
			pin = nextPin
			if not pin then
				local goal = ns.JourneyGoal()
				if goal and goal.source == "pin" then
					ns.PlayerClear()
				end
			elseif
				event == "USER_WAYPOINT_UPDATED"
				and ns.db.journey
				and ns.db.mapPinRoutes
				and (not previous or previous.id ~= pin.id or previous.x ~= pin.x or previous.y ~= pin.y)
			then
				ns.JourneyToMapPoint(pin.id, pin.x, pin.y, nil, "pin")
			end
		elseif event == "SUPER_TRACKING_CHANGED" then
			local id = C_SuperTrack.GetSuperTrackedQuestID()
			if not canaccessvalue(id) or id == quest then
				return
			end
			quest = id
			if ns.db.journey and ns.db.focusedQuest then
				local goal = ns.JourneyGoal()
				if not Quest(id) and goal and goal.source == "quest" then
					ns.PlayerClear()
				end
			end
		elseif button == "LeftButton" then
			local down = pressed
			pressed = nil
			if ns.JourneyKeyDown() and not chatOpen() then
				local id, x, y = Cursor()
				if id and x and y then
					if event == "GLOBAL_MOUSE_DOWN" then
						pressed = { id = id, x = x, y = y }
					-- Blizzard's WouldCursorPositionBeClick uses 20 squared UI units.
					-- Its button state may already have been released at GLOBAL_MOUSE_UP.
					elseif down and id == down.id and (x - down.x) ^ 2 + (y - down.y) ^ 2 <= 20 then
						ns.JourneyToMapPoint(id, WorldMapFrame:GetNormalizedCursorPosition())
					end
				end
			end
		end
	end)
end

function ns.RetailDefaults()
	for _, key in ipairs({
		"journey",
		"journeyKey",
		"mapPinRoutes",
		"focusedQuest",
		"journeyTracker",
		"arrow",
		"arrowDim",
		"arrowScale",
		"metres",
		"mapLine",
		"useHearthstone",
		"teleports",
		"hearthMinimumSavings",
		"teleportMinimumSavings",
		"arrivalDistance",
	}) do
		if ns.db[key] == nil then
			ns.db[key] = ns.Defaults[key]
		end
	end
end

function ns.RetailSettings(rows, saving, distance)
	local check = rows.Checkbox
	rows.Section(L["Planning"])
	check("journey", L["Enable journeys"], L["Turn off to clear your journey and stop planning."], function()
		if not ns.db.journey then
			ns.PlayerClear()
		end
	end)
	local keys = {}
	for _, key in ipairs(ns.JourneyKeys) do
		keys[#keys + 1] = { key = key, label = ns.JourneyKeyName(key) }
	end
	rows.Dropdown("journeyKey", L["Key to plan a journey"], L["Hold this key and click the world map."], keys)
	check("mapPinRoutes", L["Route to your map pin"], L["Start a journey when you place a map pin."])
	check("focusedQuest", L["Route to the focused quest"], L["Start a journey when you super-track a quest."])
	check(
		"useHearthstone",
		L["Use Hearthstone"],
		L["Include your Hearthstone or Astral Recall."],
		ns.TravelPolicyChanged
	)
	saving(
		"hearthMinimumSavings",
		L["Minimum Hearthstone saving"],
		L["Only use the Hearthstone when it saves at least this much time."]
	)
	check(
		"teleports",
		L["Use class teleports"],
		L["Include known teleport spells and their cooldowns."],
		ns.TravelPolicyChanged
	)
	saving(
		"teleportMinimumSavings",
		L["Minimum teleport saving"],
		L["Only use a teleport when it saves at least this much time."]
	)
	rows.Section(L["Guidance"])
	distance(
		"arrivalDistance",
		L["Arrival distance"],
		L["How close you must get to a journey's destination for it to count as reached."],
		5,
		50
	)
	check(
		"journeyTracker",
		L["Show the journey tracker"],
		L["Show the remaining steps and travel time."],
		ns.RefreshTracker
	)
	check("mapLine", L["Show the route on the world map"], L["Draw straight lines for flights."], ns.RefreshRouteLines)
	check("arrow", L["Show direction arrow"], L["Point to the next step."], ns.RefreshRetailGuide)
	check(
		"arrowDim",
		L["Dim the arrow when facing away"],
		L["Fades the arrow while the way to go is behind you. Off, it stays at full brightness."],
		ns.ArrowDimChanged
	)
	rows.Scale("arrowScale", L["Arrow size"], L["Size of the direction arrow."], function(_, value)
		ns.SetArrowScale(value)
	end)
	check(
		"metres",
		L["Distances in metres"],
		L["Label distances in metres, as the game's metric-language clients do. The numbers stay the game's own."],
		ns.RefreshTracker
	)
end
