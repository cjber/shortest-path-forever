local addonName = ...
---@class SPFNamespace
---@field Credits ForeverCreditsData the player credits Data/Credits.lua generates for the shared Thanks page
local ns = select(2, ...)
if ns.broken then
	return
end
local L = ns.L
if L then
	ns.ReportTitle = L["Shortest Path report"]
end

-- The addon's own ForeverCore services: the error journal, the debug log, the report window and the map canvas. The
-- callbacks resolve the report and journey when requested, after their modules have loaded.
ns.core = ForeverCore.Register(addonName, {
	title = ns.ReportTitle,
	lines = function()
		return ns.ReportLines()
	end,
	open = function(where)
		if where == "journey" then
			where = ns.JourneyMapID()
		elseif where ~= nil and (type(where) ~= "number" or where < 1 or where % 1 ~= 0) then
			return false
		end
		return ns.TryOpenWorldMap(where)
	end,
	openSecure = true,
})

-- Hands the generated player credits to the shared Thanks page (WFA-31). An older core has no Credits module, and the
-- addon loads as before.
if type(ForeverCore.Credits) == "table" then
	ns.core.SafeCall("credits", ForeverCore.Credits.Register, "Shortest Path Forever", ns.Credits)
end

local Model = ns.Model
-- The settings panel registers these same defaults, so a checkbox's reset matches a fresh install.
local DEFAULTS = {
	pins = true,
	transit = true,
	portals = true,
	minimapPins = true,
	mapFlightMasters = true,
	-- The Nearby services tab in the shared quest log column. On by default; off, another addon may take that space
	-- and /spfnear and the tracking menu still open the services.
	nearbyTab = true,
	-- The Nearby services button on the world map: left-click opens the panel, right-click toggles map services.
	nearbyMapButton = true,
	worldMapMarks = true,
	mapRoutes = true,
	-- The town services' level of detail: "capitals", "important", "all" or "off" (UI/TownServices.lua). Off by
	-- default: the pins are something a player asks for from the map filter menu or Settings > Map marks.
	townServices = "off",
	-- Legacy grouped choices remain the fallback until a service has its own townServiceKinds override.
	-- Repair and the vendors start hidden: a player looks a town up for its services and trainers, and an anvil or a
	-- vendor at every door buries them (#978). Each vendor kind is a checkbox under Town services in the map's filter.
	townServiceInnkeeper = true,
	townServiceStable = true,
	townServiceRepair = false,
	townServiceBank = true,
	townServiceMailbox = true,
	townServiceCooking = false,
	townServiceAuction = true,
	townServiceTransmog = true,
	townServiceBattlemaster = true,
	townServiceClass = true,
	townServiceWeapon = true,
	townServiceProfessions = true,
	townServiceFood = false,
	townServiceAmmunition = false,
	townServiceBags = false,
	townServiceReagents = false,
	townServiceBooks = false,
	townServiceGear = false,
	-- Show only the profession trainers and profession supply vendors of professions this character has learned.
	onlyMyProfessions = false,
	mapPinScale = 100,
	flightPinScale = 100,
	minimapPinScale = 100,
	-- The walking route line's preset: gold, the client's own marker colour.
	routeColor = "gold",
	-- Dotted breadcrumbs stay the default; solid connects the walking route on both map surfaces.
	routeStyle = "dotted",
	-- The walking line on each surface can be turned off without touching the journey's other guidance.
	mapLine = true,
	minimapLine = true,
	minimapRouteScale = 100,
	-- The faded legs after the stop being guided to stay on by default; a fresh route shows the whole journey.
	laterLegs = true,
	-- On, the game's own quest markers give way to a journey's stop pins (UI/QuestPins.lua); off, every marker stays.
	hideQuestPins = true,
	keepOriginalMapIcons = false,
	otherFaction = false,
	tracker = true,
	alerts = true,
	alertSound = true,
	flightPathReminder = true,
	arrivalSound = false,
	journey = true,
	-- The key held while clicking a map to plan a journey: "shift", the long-standing gesture, or "alt".
	journeyKey = "shift",
	-- The "Shift-click to plan a journey here" line on map and flight point tooltips (#1142).
	journeyHint = true,
	-- The same line on the minimap's tooltip, which every ore, herb and NPC hover shows, so it can be turned off
	-- on its own (#1241). On: the minimap hint follows journeyHint.
	minimapHint = true,
	-- Off by default: a journey starts when the player super-tracks a quest or a flight point, so a controller
	-- needs no map click.
	focusedQuest = false,
	-- A map pin the player places starts a journey (#1336). Off leaves pins to the player (#1391).
	mapPinRoutes = true,
	-- An on-screen marker over the destination, like the client's own waypoint pin. Off by default: it is
	-- new screen furniture, and a player asks for it from Settings > Guidance.
	destinationPin = false,
	-- The world map's journey goal pin, as a share of its stock size. 100 keeps the pin exactly as it was.
	destinationPinSize = 100,
	-- Bouncing arrows beside the nameplate of the NPC a Nearby services journey walks to.
	npcArrows = true,
	tomtom = true,
	tomtomFollow = false,
	tomtomArrow = false,
	restedxp = true,
	-- Adventure Guide's integrated RestedXP display may use our arrow.
	restedxpArrow = "restedxp",
	restedxpHideArrow = true,
	guidelime = true,
	-- OpenXP publishes its step through OpenXP.API, so following it needs no bridge.
	openxp = true,
	-- Dugi Guides is read through an undocumented surface of a viewer it does not publish an API for, so following
	-- it is opt-in. It never changes Dugi's tables or hides Dugi's arrow.
	dugi = false,
	-- Zygor publishes no API either: its pointer's waypoint is read and its step changes are hooked, so following it
	-- without a TomTom bridge is opt-in too. It never changes Zygor's tables or hides Zygor's arrow.
	zygor = false,
	-- FojjiCore's /way also starts a journey here; it keeps its own arrow and waypoint list.
	fojjicore = true,
	mountbound = true,
	taxiRoute = true,
	-- Opt-in: at a flight master, take the journey's next flight (Shift skips it). Transport/Taxi.lua.
	autoTaxi = false,
	teleports = true,
	-- An engineering device for Gadgetzan or Everlook is offered
	-- like a class teleport (Transport/Teleports.lua).
	engineeringTeleports = true,
	useWaterWalking = true,
	townServiceKinds = {},
	-- The Hearthstone alone can be kept out of journeys, with class teleports still offered (Transport/Teleports.lua).
	useHearthstone = true,
	-- Another player's spellbook is not queryable, so a party mage's portals are declared. Off by default; when on,
	-- every capital portal of the player's faction is offered until the player unticks one.
	partyMagePortals = false,
	partyMageStormwind = true,
	partyMageIronforge = true,
	partyMageDarnassus = true,
	partyMageUndercity = true,
	partyMageThunderBluff = true,
	partyMageOrgrimmar = true,
	hearthMinimumSavings = 0,
	teleportMinimumSavings = 0,
	-- Existing saved false choices remain off; missing settings join the travel journal.
	stats = true,
	guideStops = true,
	journeyTracker = true,
	-- The Journey section's scroll viewport, applied by ForeverCore when its setter is available.
	trackerHeight = 200,
	arrow = true,
	-- The cast prompt for a teleport step (UI/Arrow.lua). Off hides only the prompt: journeys still plan the Hearthstone
	-- and class teleports, and the tracker step still names them.
	castPrompt = true,
	-- Under the arrow: "distance", the journey's "time" left, or "both".
	arrowLabel = "distance",
	arrowDirect = false,
	-- Fade the arrow while the way to go is behind you; the compass always does.
	arrowDim = true,
	-- The stop's live objectives under the arrow while it leads; the arrival pin keeps its own lines either way.
	arrowObjectives = true,
	-- On reaching a held stop's area, the arrow turns into a pin with the stop's objectives rather than hiding.
	arrivalPin = true,
	-- How close counts as arrived at a journey's final destination, in yards; the stops before the last on a
	-- multi-stop route keep the fixed 15 yards.
	arrivalDistance = 15,
	offPathTolerance = 15,
	metres = false,
	-- Off by default: the compass is screen furniture a player turns on from Settings > Guidance.
	compass = false,
	compassWithoutJourney = false,
	compassTime = false,
	compassScale = 100,
	arrowScale = 100,
	compassBackground = 0,
	-- Off by default: lights on the ground along the walking route ahead (UI/GroundTrail.lua).
	groundTrail = false,
	corpse = true,
	avoidHighZones = true,
	followRoads = true,
	roadDetour = 50,
	flightAllowance = 0,
	whatsNew = true,
}
ns.Defaults = DEFAULTS
local CHARACTER_DEFAULTS = { avoided = {}, mapReportMarks = {} }
-- The vendor kinds' grouped town service switches, on by default until #978 (UI/TownServices.lua).
local VENDOR_SWITCHES = {
	"townServiceFood",
	"townServiceAmmunition",
	"townServiceBags",
	"townServiceReagents",
	"townServiceBooks",
	"townServiceGear",
}

-- Whether the game's gamepad interface is up. Under it, Forever's FrameControlsManager takes every menu and UI panel
-- that shows into its focus, in the same call: it pushes a binding set, and the gamepad action bar's
-- UpdateInteractIcons calls the protected SetPreferredGamepadInteractTarget from there. A menu, panel or map change
-- this addon's code starts makes that whole call tainted and the client blocks it (#158), so under the gamepad
-- interface the addon leaves opening Blizzard windows, turning the map and taking the keyboard to the game. Its own
-- menus and panels draw in ForeverCore's frames, which that manager never focuses, and stay open to a controller.
---@return boolean
function ns.GamepadUI()
	-- Enum.InputDeviceInterfaceType is the Forever UI's own name (Blizzard_EditMode/Shared/EditModeManager.lua).
	local styles, api = Enum.InputDeviceInterfaceType, C_InputInterfaceStyle
	return styles ~= nil and api ~= nil and api.GetCurrentStyle ~= nil and api.GetCurrentStyle() == styles.Gamepad
end

-- Shows the world map on uiMap (or where you are) and returns whether it is up there. Under the gamepad interface
-- the addon neither opens nor turns it (#158): the map's own handler runs the map's pins and the gamepad focus in
-- this addon's call. In combat the call is protected (#444), so it is left to the player the same way. Otherwise the
-- shared secure opener (ForeverCore.OpenMap) runs the client's own C_Map.OpenWorldMap, which refuses a direct call
-- from addon code (cjber/forever-core#333). A map the player already has on uiMap (or any map, with no uiMap) is used
-- as it is; otherwise return false and the localized hint for the caller to report.
---@param uiMap? number
---@param hint? string
---@return boolean, string?
function ns.TryOpenWorldMap(uiMap, hint)
	if not ns.GamepadUI() and not InCombatLockdown() and ForeverCore.OpenMap(uiMap) then
		return true
	end
	local map = WorldMapFrame
	if map and map:IsShown() then
		if not uiMap or map:GetMapID() == uiMap then
			return true
		end
		local info = C_Map.GetMapInfo(uiMap)
		if info and info.name then
			return false, ns.L["Turn the world map to %s to see it."]:format(info.name)
		end
	end
	return false, hint or ns.L["Open the world map to see it."]
end

---@param uiMap? number
---@param hint? string
---@return boolean
function ns.OpenWorldMap(uiMap, hint)
	local accepted, reason = ns.TryOpenWorldMap(uiMap, hint)
	if reason then
		ns.Notice(reason)
	end
	return accepted
end

---@param message string
function ns.Print(message)
	print(NORMAL_FONT_COLOR:WrapTextInColorCode("Shortest Path Forever:") .. " " .. message)
end

-- Show player notices in the game's yellow on-screen message area.
---@param message string
function ns.Notice(message)
	UIErrorsFrame:AddMessage(message, YELLOW_FONT_COLOR:GetRGB())
end

-- Each module starts on its own, so one that fails (reported as usual, and kept for /path report) does not stop
-- the rest.
local function Start(fn)
	ns.core.SafeCall("module start", fn)
end

local pending, ready = {}, false
---@param fn fun()
function ns.Init(fn)
	if ready then
		Start(fn)
	else
		pending[#pending + 1] = fn
	end
end

-- Server time in ms. GetServerTime has whole seconds; it floors the true time, so its largest lead over
-- GetTime is the offset between the two clocks (reset if the clocks jump).
local offset
---@return number
function ns.NowMs()
	local lead = GetServerTime() - GetTime()
	if not offset or lead > offset or offset - lead > 2 then
		offset = lead
	end
	return (GetTime() + offset) * 1000
end

-- Maps on which the client's own projection of a point matched the one worked out from the corners.
---@type table<number, boolean>
local agreed = {}

-- Each map's world corners: { continent, x and y at the top left, x and y at the bottom right }.
local corners = {}

local function Corners(mapID)
	if corners[mapID] == nil then
		local continent, topLeft = C_Map.GetWorldPosFromMapPos(mapID, CreateVector2D(0, 0))
		local other, bottomRight = C_Map.GetWorldPosFromMapPos(mapID, CreateVector2D(1, 1))
		corners[mapID] = false
		if continent and continent == other and topLeft and bottomRight then
			local x0, y0 = topLeft:GetXY()
			local x1, y1 = bottomRight:GetXY()
			if x0 ~= x1 and y0 ~= y1 then
				corners[mapID] = { continent, x0, y0, x1, y1 }
			end
		end
	end
	return corners[mapID]
end

-- How far apart, in map fractions, two projections of one point may be and still agree: well under a pixel.
local SAME_PLACE = 0.0001

-- A world point in this map's fractions, past 0..1 when it is off the map's edge: the client projects only points it
-- places on the map, and the rest follow from the map's corners. Asking the client for each of a map's pins and a
-- journey's points takes several milliseconds, so once it has agreed with the corners on a map they answer for every
-- point there.
---@param point SPFPoint
---@param mapID number
---@return number? x, number? y
function ns.ProjectToMap(point, mapID)
	local map = Corners(mapID)
	---@type number?, number?
	local x, y
	if map and map[1] == point.map then
		-- World x runs north and y west, so the map's x follows world y and its y follows world x.
		x, y = (point.y - map[3]) / (map[5] - map[3]), (point.x - map[2]) / (map[4] - map[2])
		if agreed[mapID] then
			return x, y
		end
	end
	local uiMap, position = C_Map.GetMapPosFromWorldPos(point.map, CreateVector2D(point.x, point.y), mapID)
	if uiMap == mapID and position then
		local clientX, clientY = position:GetXY()
		if x and math.abs(clientX - x) < SAME_PLACE and math.abs(clientY - y) < SAME_PLACE then
			agreed[mapID] = true
		end
		return clientX, clientY
	end
	return x, y
end

-- The zone map a world point sits on, with the point's position there and the map's info. GetMapPosFromWorldPos
-- may answer with the continent, so descend to the zone under the point when it does. The client's highlight areas
-- leave gaps between zones, where it names only the continent: there the map the point was named on (`source`) stands,
-- when it is below a continent and the client places the point on it (#1881).
---@param map number
---@param x number
---@param y number
---@param source? integer the point's own uiMapID
---@return number? uiMap, Vector2DMixin? position, UiMapDetails? info
function ns.ZoneMap(map, x, y, source)
	local world = CreateVector2D(x, y)
	local uiMap, position = C_Map.GetMapPosFromWorldPos(map, world)
	if not uiMap then
		return nil
	end
	local info = C_Map.GetMapInfo(uiMap)
	if info and info.mapType ~= Enum.UIMapType.Zone then
		local zone = C_Map.GetMapInfoAtPosition(uiMap, position:GetXY())
		if zone and zone.mapType == Enum.UIMapType.Zone then
			local zoneMap, zonePosition = C_Map.GetMapPosFromWorldPos(map, world, zone.mapID)
			if zoneMap then
				uiMap, position, info = zoneMap, zonePosition, zone
			end
		end
	end
	if source and info and info.mapType <= Enum.UIMapType.Continent then
		local sourceInfo = C_Map.GetMapInfo(source)
		if sourceInfo and sourceInfo.mapType > Enum.UIMapType.Continent then
			local sourceMap, sourcePosition = C_Map.GetMapPosFromWorldPos(map, world, source)
			if sourceMap == source and sourcePosition then
				local sourceX, sourceY = sourcePosition:GetXY()
				if sourceX >= 0 and sourceX <= 1 and sourceY >= 0 and sourceY <= 1 then
					return source, sourcePosition, sourceInfo
				end
			end
		end
	end
	return uiMap, position, info
end

local function Resolve(point)
	local uiMap, position, info = ns.ZoneMap(point.map, point.x, point.y, point.uiMapID)
	if not uiMap or not position then
		return nil
	end
	local x, y = position:GetXY()
	local location = { uiMap = uiMap, x = x, y = y, zone = info and info.name or UNKNOWN }
	-- A capital map is a sibling of the zone it stands in, not its child (UiMap gives each capital its continent as
	-- the parent), so a point in the capital's coarse region never reaches the zone. Keep both: the capital for its
	-- name, and the zone map and position for a dock pin, which stands outdoors at the capital's gates.
	local capital = ns.Zones and ns.Zones[uiMap]
	if capital and capital.zone then
		local zoneMap, zonePosition =
			C_Map.GetMapPosFromWorldPos(point.map, CreateVector2D(point.x, point.y), capital.zone)
		if zoneMap == capital.zone and zonePosition then
			local zoneX, zoneY = zonePosition:GetXY()
			if zoneX >= 0 and zoneX <= 1 and zoneY >= 0 and zoneY <= 1 then
				location.capitalUiMap = uiMap
				location.zoneUiMap = zoneMap
				location.zoneX, location.zoneY = zoneX, zoneY
			end
		end
	end
	return location
end

local locations = setmetatable({}, { __mode = "k" })
---@param point SPFPoint
---@return SPFLocation?
function ns.Locate(point)
	if locations[point] == nil then
		locations[point] = Resolve(point) or false
	end
	return locations[point] or nil
end

-- Boat boarding points stand on the pier. A tram station on an internal map uses its city-entrance pin for display.
---@param dockID number
---@return SPFPoint
function ns.DockPoint(dockID)
	local dock = ns.Docks[dockID]
	return dock.pin or dock.walk or dock
end

---@param dockID number
---@return SPFLocation?
function ns.DockLocation(dockID)
	local dock = ns.Docks[dockID]
	local location = ns.Locate(ns.DockPoint(dockID))
	-- A lift or tram stop stands inside the capital's own map, so only a boat or zeppelin dock (no site) moves out
	-- to the zone. The capital's name stays on the stop either way.
	if not (location and location.zoneUiMap) or dock.site then
		return location
	end
	return {
		uiMap = location.zoneUiMap,
		x = location.zoneX,
		y = location.zoneY,
		zone = location.zone,
		capitalUiMap = location.capitalUiMap,
	}
end

---@param dockID number
---@return string
function ns.DockZone(dockID)
	local location = ns.DockLocation(dockID)
	return location and location.zone or UNKNOWN
end

-- A lift or tram site or stop, which the shipped data spells in English, in the player's language. Each is a phrase
-- too (tools/phrases.py reads them from Data/Transports.lua), so a translation names it.
---@param name string
---@return string
local function PlaceName(name)
	return L and L[name] or name
end

-- A dock as a destination: a lift's landing or a tram station by name, a pier by its zone.
---@param dockID number
---@return string
function ns.DockLabel(dockID)
	local name = ns.Docks[dockID].name
	return name and PlaceName(name) or ns.DockZone(dockID)
end

-- A specific stop for walking directions and tracker headings; boat destinations still use DockLabel.
---@param dockID number
---@return string
function ns.DockTitle(dockID)
	local dock = ns.Docks[dockID]
	if not dock.site then
		return ns.DockPierName(dockID)
	end
	return string.format(L and L["%s, %s"] or "%s, %s", PlaceName(dock.site), PlaceName(dock.name))
end

-- Which of the landings stacked at the nearest dock you are at. The client gives no player height (UnitPosition's is a
-- placeholder 0), so it comes from your followed floor (Floor.lua). At a landing, where the floor is not followed, the
-- range checks' height band (Band.lua) names it, and a band that holds more than one landing leaves the floor you
-- walked onto it on (Floor.Landing) to choose among those. Band is measured only there: away from a landing it is
-- not needed to follow the floor. With none of them known, the lowest dock ID stands.
---@param nearest number
---@param map number
---@param x number
---@param y number
---@return number dockID
local function Landing(nearest, map, x, y)
	local stack = ns.Model.LiftStops(nearest)
	local Floor, Band = ns.Floor, ns.Band
	if not stack or not Floor then
		return nearest
	end
	local held = stack
	local z = Floor.Height(map, x, y)
	if not z then
		local at, walked = Floor.Landing(map)
		if not at then
			return nearest
		end
		local band = Band and Band.Measure(map, x, y)
		if band then
			held = {}
			for _, id in ipairs(stack) do
				if Band.Holds(band, ns.Docks[id].z) then
					held[#held + 1] = id
				end
			end
			if #held == 1 then
				return held[1]
			end
		end
		z = walked
	end
	local best, gap = nearest, nil
	for _, id in ipairs(z and held or {}) do
		local d = math.abs(ns.Docks[id].z - z)
		if not gap or d < gap or (d == gap and id < best) then
			best, gap = id, d
		end
	end
	return best
end

local dockX, dockY, dockMap, nearestDock, nearestYards
-- The nearest dock spot by map distance, a lift's stacked landings tied at the lowest ID: enough to tell you are
-- beside a lift (Floor.lua), without weighing which landing.
---@return number? dockID, number? yards, number? x, number? y, number? map
function ns.NearestDockSpot()
	local x, y, _, map = ns.JourneyPosition()
	if not x then
		return nil
	end
	if x ~= dockX or y ~= dockY or map ~= dockMap then
		local nearest, yards
		for dockID, dock in pairs(ns.Docks) do
			if dock.map == map then
				local distance = math.sqrt((dock.x - x) ^ 2 + (dock.y - y) ^ 2)
				if not yards or distance < yards or (distance == yards and dockID < nearest) then
					nearest, yards = dockID, distance
				end
			end
		end
		dockX, dockY, dockMap = x, y, map
		nearestDock, nearestYards = nearest, yards
	end
	return nearestDock, nearestYards, x, y, map
end

---@return number? dockID, number? yards
function ns.NearestDock()
	local nearest, yards, x, y, map = ns.NearestDockSpot()
	if not (nearest and x and y and map) then
		return nil
	end
	-- The landing is weighed again each time: a lift moves you between landings without moving you on the map.
	return Landing(nearest, map, x, y), yards
end

-- Opposing-faction landings can be hostile; showing and using those routes is opt-in.
---@param route SPFRoute
---@return boolean
function ns.RouteShown(route)
	return ns.db.otherFaction or not route.faction or route.faction == UnitFactionGroup("player")
end

-- Which map filter each kind of route answers to.
local FILTER = { boat = "pins", zeppelin = "pins", lift = "transit", tram = "transit" }
---@param kind SPFMode
---@return boolean?
function ns.KindShown(kind)
	return ns.db[FILTER[kind] or error("unknown route kind " .. tostring(kind))]
end

ns.FormatCountdown = Model.FormatCountdown

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:SetScript("OnEvent", function(self, _, name)
	if name ~= addonName then
		return
	end
	self:UnregisterEvent("ADDON_LOADED")
	ShortestPathForeverDB = ShortestPathForeverDB or {}
	ns.db = ShortestPathForeverDB
	ShortestPathForeverCharDB = ShortestPathForeverCharDB or {}
	for key, value in pairs(CHARACTER_DEFAULTS) do
		if ShortestPathForeverCharDB[key] == nil then
			ShortestPathForeverCharDB[key] = value
		end
	end
	ns.charDB = ShortestPathForeverCharDB
	-- Older test builds saved portal indexes, which can point at a different entrance after a data refresh.
	-- CHARACTER_DEFAULTS has just filled `avoided`.
	local avoided = ns.charDB.avoided --[[@as SPFAvoidedTransport[] ]]
	for index = #avoided, 1, -1 do
		local entry = avoided[index]
		if (entry.kind == "portal" or entry.kind == "passage") and type(entry.ids[1]) == "number" then
			table.remove(avoided, index)
		end
	end
	-- `teleports` once covered the Hearthstone too, so a save that turned it off gets the Hearthstone off once.
	-- `teleportSplit` records that this move ran: whatever the player sets afterwards stands, and a save from
	-- before the split has no `teleports` key to move.
	if ns.db.teleportSplit == nil then
		if ns.db.teleports == false then
			ns.db.useHearthstone = false
		end
		ns.db.teleportSplit = 1
	end
	-- Keep journeys after a reload is no longer a setting: your own journey always comes back (#1216).
	rawset(ns.db, "resumeJourney", nil)
	-- Town services, the vendor kinds and the compass were on by default and are off now (#978, #982). The fill below
	-- writes every missing default into the save, so a save from before holds the old default whether or not the player
	-- chose it; a value that differs from the old default is the only one the save proves was chosen, and it stands.
	-- `quietDefaults` records that this ran once: whatever the player sets afterwards stands, and a new save has nothing
	-- to clear.
	if ns.db.quietDefaults == nil then
		if ns.db.townServices == "capitals" then
			ns.db.townServices = nil
		end
		if ns.db.compass == true then
			ns.db.compass = nil
		end
		-- No settings page ever wrote the vendor switches, so a save's `true` is the fill's old default; a vendor
		-- kind turned on in the map's filter lives in townServiceKinds and stands.
		for _, key in ipairs(VENDOR_SWITCHES) do
			if ns.db[key] == true then
				ns.db[key] = nil
			end
		end
		ns.db.quietDefaults = 1
	end
	-- Cooking fires shipped on by default in 1.56.0 and are off now; the fill wrote that `true` into every save, so it
	-- clears once. `cookingQuiet` records that this ran: whatever the player sets afterwards stands.
	if ns.db.cookingQuiet == nil then
		if ns.db.townServiceCooking == true then
			ns.db.townServiceCooking = nil
		end
		ns.db.cookingQuiet = 1
	end
	-- Before `restedxpArrow`, "Hide RestedXP's arrow" decided who drew the arrow for a standalone RestedXP guide: ours
	-- led and RestedXP's hid, or both stayed when the box was off. The fill below wrote "restedxp" into every save
	-- since, so a save holding it never chose it. `restedxpHideArrow` exists in every older save and in no new one
	-- before the fill, so it marks them; `restedxpArrowMoved` records that this ran once (#1349).
	if ns.db.restedxpArrowMoved == nil then
		if ns.db.restedxpHideArrow ~= nil and (ns.db.restedxpArrow == nil or ns.db.restedxpArrow == "restedxp") then
			ns.db.restedxpArrow = ns.db.restedxpHideArrow == false and "both" or "shortestPath"
		end
		ns.db.restedxpArrowMoved = 1
	end
	for key, value in pairs(DEFAULTS) do
		if ns.db[key] == nil then
			ns.db[key] = value
		end
	end
	-- Departure-time sharing is retired, and no other player's sighting can reach this save now. Clear the switch
	-- once so an old save carries no dead setting.
	rawset(ns.db, "share", nil)
	-- ForeverCore keeps the shared error journal under `errors` and the debug log under `log` in this saved table, so
	-- the report lists earlier sessions' errors and the lines that led to them after a /reload. Attach also merges
	-- what the shared files saw before the saved variables arrived.
	ns.core.Attach(ns.db)
	ready = true
	for _, fn in ipairs(pending) do
		Start(fn)
	end
	pending = nil
end)

-- Passive boat/lift motion need not fire player movement events. Keep sampling near a landing and
-- through a ride; elsewhere movement/world events wake one shared clock rather than an idle ticker per listener.
local travelListeners, travelTicker = {}, nil
local moving, probes = false, 0
---@param fn fun(dockID: number?, yards: number?)
function ns.OnTravelTick(fn)
	travelListeners[#travelListeners + 1] = fn
end

local function TravelTick()
	local dockID, yards = ns.NearestDock()
	for _, fn in ipairs(travelListeners) do
		fn(dockID, yards)
	end
	local near = yards and yards <= 200
	local observing = ns.IsObservingRide()
	-- A taxi takes control without movement events, so its own flag keeps the clock sampling.
	local taxi = UnitOnTaxi("player")
	local journey = ns.HasJourney()
	probes = math.max(0, probes - 1)
	local active = near or observing or taxi or journey or ns.db.debug or moving or probes > 0
	if not active and travelTicker then
		travelTicker:Cancel()
		travelTicker = nil
	end
end

function ns.WakeTravel()
	-- Two position samples also detect a reload/zone change in the middle of a crossing.
	probes = 2
	if not travelTicker then
		travelTicker = C_Timer.NewTicker(1, TravelTick)
	end
end

ns.Init(function()
	local travel = CreateFrame("Frame")
	for _, event in ipairs({
		"PLAYER_ENTERING_WORLD",
		"PLAYER_CONTROL_GAINED",
		"ZONE_CHANGED",
		"ZONE_CHANGED_INDOORS",
		"ZONE_CHANGED_NEW_AREA",
		"PLAYER_STARTED_MOVING",
		"PLAYER_STOPPED_MOVING",
		"PLAYER_CONTROL_LOST",
		"PLAYER_REGEN_ENABLED",
	}) do
		travel:RegisterEvent(event)
	end
	travel:RegisterUnitEvent("UNIT_EXITED_VEHICLE", "player")
	travel:SetScript("OnEvent", function(_, event)
		if event == "PLAYER_STARTED_MOVING" then
			moving = true
		elseif event == "PLAYER_STOPPED_MOVING" then
			moving = false
		elseif event == "PLAYER_ENTERING_WORLD" then
			moving = IsPlayerMoving()
			if ns.db.compass and ns.db.compassWithoutJourney then
				ns.RefreshCompass()
			end
			-- A loading screen or a portal: the floor followed before it is not yours after (Routing/Floor.lua). The
			-- first one after load is the login or reload itself, which keeps the floor saved at logout.
			if ns.Floor then
				ns.Floor.EnterWorld()
			end
		end
		ns.WakeTravel()
	end)
end)
