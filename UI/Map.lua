---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end
local L = ns.L

local MapCanvas = ns.Canvas
local PIN_TEMPLATE = "ShortestPathForeverDockPinTemplate"
local PORTAL_TEMPLATE = "ShortestPathForeverPortalPinTemplate"
-- The ping's own expanding glow ring (Blizzard_PingUI's Ping_SpotGlw_<kit>_Out), a 53 by 53 atlas fitted into
-- the 50 by 50 ring box.
local PING_ATLAS = "Ping_SpotGlw_Assist_Out"
local PIN_SIZE = 20
local ARROW_SIZE = 15
-- Half a pin, as a fraction of a zoomed-out map.
local EDGE = 0.015

-- The pins' pools on the world map (UI/Canvas.lua), made at load.
---@type SPFCanvasPool, SPFCanvasPool
local dockPins, portalPins
local Docks

-- Boats use the stock ferry atlas and zeppelins their own file. Lifts and the tram take the stock map's floor-change
-- arrows; portals the map legend's teleport icon. The art itself is chosen once, in UI/Art.lua, so the tracker's rows
-- look the same.
---@param texture Texture
---@param kind SPFMode
---@param size number?
function ns.SetTransportIcon(texture, kind, size)
	-- The floor arrows fill their box where the ferry has a margin, so they draw smaller to match.
	size = (size or PIN_SIZE) * ((kind == "lift" or kind == "tram") and ARROW_SIZE / PIN_SIZE or 1)
	if kind == "zeppelin" then
		ns.Art.Icon(texture, ns.Art.ZEPPELIN_FILE, size)
	else
		local atlas = ns.Art.ModeAtlas(kind)
		if not atlas then
			error("unknown route kind " .. tostring(kind))
		end
		ns.Art.Fit(texture, atlas, size, size)
	end
end

local dockKinds
---@param dockID number
---@return SPFMode
function ns.DockKind(dockID)
	if not dockKinds then
		dockKinds = {}
		for _, route in pairs(ns.Routes) do
			for _, stop in ipairs(route.stops) do
				dockKinds[stop.dock] = route.kind
			end
		end
	end
	return dockKinds[dockID]
end

local TO = {
	boat = L["Boat to %s"],
	zeppelin = L["Zeppelin to %s"],
	lift = L["Lift to %s"],
	tram = L["Tram to %s"],
	portal = L["Portal to %s"],
}
local KINDS = { boat = L["Boats"], zeppelin = L["Zeppelins"], lift = L["Lifts"], tram = L["Deeprun Tram"] }
local ORDER = { "boat", "zeppelin", "lift", "tram" }
-- A landing named by the way it lies from the others ("north pier"), or by itself when it is the only one.
local LANDING = { boat = L["%s pier"], zeppelin = L["%s tower"], lift = L["%s landing"], tram = L["%s station"] }
local LANDING_ALONE = { boat = L["dock"], zeppelin = L["tower"], lift = L["landing"], tram = L["station"] }
local COMPASS = {
	L["east"],
	L["northeast"],
	L["north"],
	L["northwest"],
	L["west"],
	L["southwest"],
	L["south"],
	L["southeast"],
}

local function StatusColor(departure)
	return departure.known and HIGHLIGHT_FONT_COLOR or GRAY_FONT_COLOR
end

-- The click hint, only when a click has somewhere to go.
local function AddEndsLine(ends)
	if #ends == 1 then
		GameTooltip_AddInstructionLine(GameTooltip, string.format(L["Click to show %s"], ends[1].zone))
	elseif #ends > 1 then
		GameTooltip_AddInstructionLine(GameTooltip, L["Click to show where they go"])
	end
end

local function AddDepartureLines(departures)
	for _, departure in ipairs(departures) do
		GameTooltip_AddColoredDoubleLine(
			GameTooltip,
			string.format(L["to %s"], ns.Timetable.Destination(departure)),
			ns.Timetable.Status(departure),
			NORMAL_FONT_COLOR,
			StatusColor(departure)
		)
	end
end

---@class SPFDockPin : SPFCanvasPin
---@field Texture Texture
---@field HighlightTexture Texture
---@field cluster? table
---@field tooltipElapsed number
local DockPin = CreateFromMixins(MapCanvas.PinMixin)

function DockPin:OnLoad()
	-- Above town, flight point and dungeon icons, so a dock beside one still takes the hover.
	self:UseFrameLevelType("PIN_FRAME_LEVEL_GOSSIP")
	self:SetScalingLimits(1, 1, 1.2)
	self:SetSize(PIN_SIZE, PIN_SIZE)
	self.takesMouse = true
	self.pressRegions = { self.Texture, self.HighlightTexture }
end

-- cluster = { docks = { { id, x, y }... }, x, y, kind, kinds = { [kind] = true }, key = the dock ids joined by
-- commas }: one dock, or several too close to tell apart.
function DockPin:OnAcquired(cluster)
	self.cluster = cluster
	local scale = (ns.db.mapPinScale or 100) / 100
	self:SetScalingLimits(1, scale, scale * 1.2)
	ns.SetTransportIcon(self.Texture, cluster.kind)
	ns.SetTransportIcon(self.HighlightTexture, cluster.kind)
	self:SetPosition(cluster.x, cluster.y)
end

local function PierName(x, y, cx, cy, kind)
	local angle = math.atan2(cy - y, x - cx)
	local direction = COMPASS[math.floor(angle / (2 * math.pi) * 8 + 0.5) % 8 + 1]
	return string.format(LANDING[kind], direction)
end

-- Which of a cluster's docks this is: a lift's landing or tram station by name (with its site where sites
-- differ), otherwise its zone where the zones differ, and which way it lies from the pin where they do not.
local function LandingName(cluster, dock, kind)
	local site = ns.Docks[dock.id].site
	if site then
		for _, other in ipairs(cluster.docks) do
			if ns.Docks[other.id].site ~= site then
				return ns.DockTitle(dock.id)
			end
		end
		return ns.DockLabel(dock.id)
	end
	local zone, sharedZone = ns.DockZone(dock.id), false
	for _, other in ipairs(cluster.docks) do
		sharedZone = sharedZone or (other ~= dock and ns.DockZone(other.id) == zone)
	end
	if not sharedZone then
		return zone
	end
	local name = PierName(dock.x, dock.y, cluster.x, cluster.y, kind)
	return #cluster.docks > 2 and zone .. ", " .. name or (name:gsub("^%l", string.upper))
end

-- The town in a flight point's name, by the name the flight map last gave one of its flight masters (in the player's
-- language) or else the shipped English one. A neutral harbour has one for each faction, and a flight map names only
-- its own. Every client names the town first, then the zone: "Booty Bay, Stranglethorn", in brackets in
-- Korean ("무법항 (가시덤불 골짜기)") and after a full-width comma in Chinese ("藏宝海湾，荆棘谷").
---@param ids number[] the town's flight masters
local function TaxiTown(ids)
	local names = ns.charDB and ns.charDB.taxiNames or {}
	local name = ns.TaxiNodes[ids[1]].name
	for _, id in ipairs(ids) do
		name = names[id] or name
	end
	return name:match("^(.-)%s*%(.*%)$") or name:match("^(.-)%s*，") or name:match("^[^,]+")
end

local dockNames = {}
---@param dockID number
---@return string
function ns.DockPierName(dockID)
	local cached = dockNames[dockID]
	if not cached then
		local dock, kind = ns.Docks[dockID], ns.DockKind(dockID)
		local town, nearest = nil, 1000 ^ 2
		---@type number[]?
		local masters
		-- Flight points already name the harbour or town; use the zone only when no nearby town is known.
		for _, taxi in pairs(ns.TaxiNodes) do
			local distance = (taxi.x - dock.x) ^ 2 + (taxi.y - dock.y) ^ 2
			if taxi.map == dock.map and distance < nearest then
				town, nearest = taxi.name, distance
			end
		end
		if town then
			masters = {}
			for id, taxi in pairs(ns.TaxiNodes) do
				if taxi.name == town then
					masters[#masters + 1] = id
				end
			end
		end
		local x, y, count = 0, 0, 0
		for id, other in pairs(ns.Docks) do
			if
				other.map == dock.map
				and ns.DockKind(id) == kind
				and (other.x - dock.x) ^ 2 + (other.y - dock.y) ^ 2 < 800 ^ 2
			then
				x, y, count = x - other.y, y - other.x, count + 1
			end
		end
		local landing = count > 1 and PierName(-dock.y, -dock.x, x / count, y / count, kind) or LANDING_ALONE[kind]
		cached = { masters = masters, zone = not masters and ns.DockZone(dockID) or nil, landing = landing }
		dockNames[dockID] = cached
	end
	-- The town is read each time: the flight map may give its name after the pier was first named.
	return (cached.masters and TaxiTown(cached.masters) or cached.zone) .. " " .. cached.landing
end

-- Titled by what the pin is, not where: the map already names the zone. Shared with the minimap's pins, whose
-- clusters carry the same fields.
function ns.AddDockTooltip(cluster)
	local all = {}
	local groups = {}
	for _, dock in ipairs(cluster.docks) do
		local departures = ns.Timetable.ByDestination(dock.id)
		-- A dock whose shown route a filter has since hidden has no departures; a stale cluster must not index one.
		if #departures > 0 then
			groups[#groups + 1] = { dock = dock, departures = departures }
			for _, departure in ipairs(departures) do
				all[#all + 1] = departure
			end
		end
	end
	if #all == 1 then
		local departure = all[1]
		GameTooltip_SetTitle(GameTooltip, string.format(TO[departure.kind], ns.Timetable.Destination(departure)))
		local status = ns.Timetable.Status(departure):gsub("^%l", string.upper)
		GameTooltip_AddColoredLine(GameTooltip, status, StatusColor(departure))
	else
		local titles = {}
		for _, kind in ipairs(ORDER) do
			if cluster.kinds[kind] then
				titles[#titles + 1] = KINDS[kind]
			end
		end
		GameTooltip_SetTitle(GameTooltip, table.concat(titles, " & "))
		for _, group in ipairs(groups) do
			if #groups > 1 then
				local kind = group.departures[1].kind
				GameTooltip_AddColoredLine(GameTooltip, LandingName(cluster, group.dock, kind), HIGHLIGHT_FONT_COLOR)
			end
			AddDepartureLines(group.departures)
		end
	end
	local freshest
	for _, departure in ipairs(all) do
		if departure.known and (not freshest or departure.seen < freshest.seen) then
			freshest = departure
		end
	end
	if freshest then
		local ago = SecondsToTime(math.max(freshest.seen, 60), true, false, 1)
		local text = string.format(L["Last seen %s ago"], ago)
		GameTooltip_AddNormalLine(GameTooltip, GRAY_FONT_COLOR:WrapTextInColorCode(text))
	end
end

function DockPin:RefreshTooltip()
	ns.AddDockTooltip(self.cluster)
	AddEndsLine(self:GetEnds())
	ns.AddJourneyClickHint(GameTooltip)
	GameTooltip:Show()
end

function DockPin:OnMouseEnter()
	local routes = {}
	for _, dock in ipairs(self.cluster.docks) do
		for _, departure in ipairs(ns.Timetable.Departures(dock.id)) do
			routes[departure.route] = true
		end
	end
	ns.HoverTransportRoutes(self, routes)
	GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
	self:RefreshTooltip()
	self.tooltipElapsed = 0
	self:SetScript("OnUpdate", function(pin, elapsed)
		if not (GameTooltip:IsOwned(pin) and GameTooltip:IsShown()) then
			pin:SetScript("OnUpdate", nil)
			return
		end
		pin.tooltipElapsed = pin.tooltipElapsed + elapsed
		if pin.tooltipElapsed >= 1 then
			pin.tooltipElapsed = pin.tooltipElapsed % 1
			pin:RefreshTooltip()
		end
	end)
end

function DockPin:OnMouseLeave()
	ns.HoverTransportRoutes(self, nil)
	self:SetScript("OnUpdate", nil)
	if GameTooltip:IsOwned(self) then
		GameTooltip:Hide()
	end
end

function DockPin:OnReleased()
	self:OnMouseLeave()
	self.cluster = nil
end

-- The docks' layer on the world map: their pins, and the ping that marks a crossing's far end.
---@class SPFDockLayer
---@field pins? table<string, SPFDockPin> by the key of the cluster's docks
---@field pinOf? table<number, SPFDockPin> by dock id
---@field mapID? number
---@field pad? boolean
---@field ping? SPFPingPin
---@field pingMap? number
Docks = {}

function Docks:RemoveAllData()
	dockPins:ReleaseAll()
	-- [dockID] = the pin showing it; [key of the cluster's docks] = that pin.
	self.pinOf, self.pins = {}, {}
end

-- The stock map ping (MapPinPingTemplate, SharedMapPoiTemplates.xml): its ring flashes twice while it grows, at
-- a point rather than a pin, as a portal's far end has none and a dock's may be filtered out.
local PING_LOOPS, PING_GROW = 2, 0.575
---@param ping SPFPingPin
local function PingArt(ping)
	ping:SetSize(70, 70)
	local ring = ping:CreateTexture(nil, "BACKGROUND")
	ring:SetPoint("CENTER")
	ns.Art.Fit(ring, PING_ATLAS, 50, 50)
	ring:SetAlpha(0)
	local flash = ping:CreateAnimationGroup()
	for loop = 0, PING_LOOPS - 1 do
		for step, delay in ipairs({ 0, 0.45, 0.575, 0.95 }) do
			local alpha = flash:CreateAnimation("Alpha")
			alpha:SetTarget(ring)
			alpha:SetFromAlpha(step % 2 == 1 and 0 or 1)
			alpha:SetToAlpha(step % 2 == 1 and 1 or 0)
			alpha:SetStartDelay(loop * 1.15 + delay)
			alpha:SetDuration(0.2)
			alpha:SetOrder(1)
		end
	end
	local grow = flash:CreateAnimation("Scale")
	grow:SetTarget(ring)
	grow:SetScaleFrom(0.5, 0.5)
	grow:SetScaleTo(1.2, 1.2)
	grow:SetDuration(PING_GROW)
	grow:SetOrder(1)
	flash:SetScript("OnFinished", function()
		ping:Hide()
	end)
	ping.animation = flash
end

---@class SPFPingPin : SPFCanvasPin
---@field animation AnimationGroup
local PingPin = CreateFromMixins(MapCanvas.PinMixin)

function PingPin:OnLoad()
	self:UseFrameLevelType("PIN_FRAME_LEVEL_QUEST_PING")
	self:SetScalingLimits(1, 0.65, 0.65)
	PingArt(self)
end

---@param mapID? number the map the point is on, which the map is being turned to
---@param x number
---@param y number
function Docks:Ping(mapID, x, y)
	if InCombatLockdown() then
		ns.QueueMapRefresh()
		return
	end
	if not self.ping then
		self.ping = MapCanvas.Pool(WorldMapFrame, "ping", PingPin):Acquire() --[[@as SPFPingPin]]
	end
	self.pingMap = mapID
	self.ping:Show()
	self.ping:SetPosition(x, y)
	self.ping.animation:Stop()
	self.ping.animation:Play()
end

-- A dock shows on its zone and every map above it (continent, Azeroth), where both ends of a crossing fit.
local function IsDockMap(location, mapID)
	---@type UiMapDetails?
	local info = C_Map.GetMapInfo(location.uiMap)
	while info do
		if info.mapID == mapID then
			return true
		end
		info = info.parentMapID ~= 0 and C_Map.GetMapInfo(info.parentMapID) or nil
	end
	return false
end

-- Whether a dock has any route the filters still show.
function ns.DockShown(dockID)
	for _, visit in ipairs(ns.Timetable.Visits(dockID)) do
		local route = ns.Routes[visit.route]
		if ns.RouteShown(route) and ns.KindShown(route.kind) then
			return true
		end
	end
	return false
end

-- A world point's position on this map, in map fractions, or nil when it is off the map. OpenMap's controller
-- view is the whole stitched world: the point lands on its canvas rather than the map underneath.
local function MapPosition(point, mapID)
	if ns.OpenMapAddon.PadActive() then
		local x, y = ns.OpenMapAddon.Canvas(point)
		if x and y then
			return Clamp(x, EDGE, 1 - EDGE), Clamp(y, EDGE, 1 - EDGE)
		end
		return nil
	end
	local x, y = ns.ProjectToMap(point, mapID)
	if x and y and x >= 0 and x <= 1 and y >= 0 and y <= 1 then
		-- Piers at the map's edge (Menethil) would be half cut off; keep the whole pin on the map.
		return Clamp(x, EDGE, 1 - EDGE), Clamp(y, EDGE, 1 - EDGE)
	end
end
-- FlightPins.lua places its pins the same way.
ns.MapPinPosition, ns.IsDockMap = MapPosition, IsDockMap

-- Where a pin's routes end, one per map other than this one: candidates = { { kind, location }... } or
-- { { kind, point }... }, in the tooltip's order. A lift's landings share one spot, so a lift has an end only
-- from a map other than its own.
local function Ends(mapID, candidates)
	local ends, seen = {}, { [mapID] = true }
	for _, candidate in ipairs(candidates) do
		local location = candidate.location or ns.Locate(candidate.point)
		if location and not seen[location.uiMap] then
			seen[location.uiMap] = true
			candidate.uiMap, candidate.zone = location.uiMap, location.zone
			ends[#ends + 1] = candidate
		end
	end
	return ends
end

-- The pins live only on the world map, and the game's own handler for this request retargets it.
local function ShowEnd(target)
	if not ns.OpenWorldMap(target.uiMap) then
		return
	end
	local x, y = MapPosition(target.point, target.uiMap)
	if x and y then
		Docks:Ping(target.uiMap, x, y)
	end
end

-- One end opens straight away. A hub's ends are a menu, as the map is gone once one opens, so there is no
-- cycling through them. A hub can have many ends, so the menu scrolls past 20 rows of 20 px (Blizzard_Menu
-- SetScrollMode) rather than running off the screen.
local ENDS_EXTENT = 20 * 20
local function OpenEnds(pin, button)
	if button ~= "LeftButton" or IsModifierKeyDown() then
		return
	end
	local ends = pin:GetEnds()
	if #ends == 1 then
		ShowEnd(ends[1])
	elseif #ends > 1 then
		ForeverCore.ContextMenu(pin, function(_, root)
			root:SetScrollMode(ENDS_EXTENT)
			for _, target in ipairs(ends) do
				root:CreateButton(string.format(TO[target.kind], target.zone), function()
					ShowEnd(target)
				end)
			end
		end)
	end
end

function DockPin:GetEnds()
	local candidates = {}
	for _, dock in ipairs(self.cluster.docks) do
		for _, departure in ipairs(ns.Timetable.Departures(dock.id)) do
			for _, dockID in ipairs(departure.to) do
				candidates[#candidates + 1] = {
					kind = departure.kind,
					point = ns.DockPoint(dockID),
					location = ns.DockLocation(dockID),
				}
			end
		end
	end
	return Ends(self:GetMap():GetMapID(), candidates)
end

DockPin.OnMouseClickAction = OpenEnds

-- The docks on this map with any route still shown, as { id, x, y } in map fractions. A lift or tram
-- landing also shows on any neighbouring zone it falls inside: the Great Lift joins the Barrens to Thousand
-- Needles, so it belongs on both. A dock at a capital's gates shows on its zone, and on the capital only where
-- its point projects inside the capital's bounds.
local function MapDocks(mapID)
	local ids, docks, pad = {}, {}, ns.OpenMapAddon.PadActive()
	for dockID in pairs(ns.Docks) do
		ids[#ids + 1] = dockID
	end
	table.sort(ids)
	for _, dockID in ipairs(ids) do
		-- Naming a point's zone asks the client several times, so only the points on this map get that far.
		local x, y = MapPosition(ns.DockPoint(dockID), mapID)
		local location = x and ns.DockLocation(dockID)
		if
			x
			and y
			and location
			and (pad or ns.Docks[dockID].site or IsDockMap(location, mapID) or location.capitalUiMap == mapID)
			and ns.DockShown(dockID)
			and not ns.CompanionMaps.Suppresses(ns.DockKind(dockID), x, y, "dock", dockID)
		then
			docks[#docks + 1] = { id = dockID, x = x, y = y }
		end
	end
	return docks
end

-- Docks whose pins would overlap at this zoom share one pin, at their middle.
local function Clusters(map, docks)
	local surface = ns.OpenMapAddon.Surface(map)
	local size = PIN_SIZE * map:GetGlobalPinScale() * Lerp(1, 1.2, Saturate(surface:GetCanvasZoomPercent()))
	local clusters = {}
	for i, group in ipairs(ns.core.MapCanvas.OverlapGroups(surface, docks, size)) do
		clusters[i] = { docks = group }
	end
	for _, cluster in ipairs(clusters) do
		local x, y, ids = 0, 0, {}
		for _, dock in ipairs(cluster.docks) do
			x, y = x + dock.x, y + dock.y
			ids[#ids + 1] = dock.id
			local kind = ns.DockKind(dock.id)
			cluster.kinds = cluster.kinds or {}
			cluster.kinds[kind] = true
			cluster.kind = cluster.kind or kind
		end
		cluster.x, cluster.y = x / #cluster.docks, y / #cluster.docks
		cluster.key = table.concat(ids, ",")
	end
	return clusters
end

function Docks:RefreshAllData()
	if InCombatLockdown() then
		ns.QueueMapRefresh()
		return
	end
	ns.JourneyGuide.RefreshWaypointPins()
	local map, pad = WorldMapFrame, ns.OpenMapAddon.PadActive()
	local mapID = map:GetMapID()
	-- A map never opened has no zoom levels yet; opening it redraws every layer anyway.
	if not (mapID and map:IsVisible()) then
		self:RemoveAllData()
		return
	end
	local clusters = Clusters(map, MapDocks(mapID))
	local wanted = {}
	for _, cluster in ipairs(clusters) do
		wanted[cluster.key] = cluster
	end
	-- Rebuild only when the set of pins changed (a new map, a zoom that merged or split docks, a filter), so a
	-- hovered pin keeps its tooltip through repeated canvas refreshes.
	local previousMapID = self.mapID
	local same = self.pins ~= nil and mapID == self.mapID and pad == self.pad
	for key, pin in pairs(self.pins or {}) do
		same = same and pin.cluster ~= nil and wanted[key] ~= nil
	end
	for key in pairs(wanted) do
		same = same and self.pins[key] ~= nil
	end
	self.mapID, self.pad = mapID, pad
	if same then
		for _, pin in pairs(self.pins) do
			if GameTooltip:IsOwned(pin) and GameTooltip:IsShown() then
				pin:RefreshTooltip()
			end
		end
		return
	end
	-- A zoom or filter re-clusters the pins on this map. Releasing the hovered pin clears its tooltip and route,
	-- and the pointer does not enter the pin that replaces it, so carry the hover to the new pin for its first
	-- dock. A new map closes the tooltip as before.
	local hoveredDocks
	if mapID == previousMapID then
		for _, pin in pairs(self.pins or {}) do
			if pin.cluster and GameTooltip:IsOwned(pin) and GameTooltip:IsShown() then
				hoveredDocks = {}
				for _, dock in ipairs(pin.cluster.docks) do
					hoveredDocks[#hoveredDocks + 1] = dock.id
				end
			end
		end
	end
	self:RemoveAllData()
	for _, cluster in ipairs(clusters) do
		local pin = dockPins:Acquire(cluster) --[[@as SPFDockPin]]
		self.pins[cluster.key] = pin
		for _, dock in ipairs(cluster.docks) do
			self.pinOf[dock.id] = pin
		end
	end
	if hoveredDocks then
		for _, dockID in ipairs(hoveredDocks) do
			local pin = self.pinOf[dockID]
			if pin then
				pin:OnMouseEnter()
				break
			end
		end
	end
end

---@class SPFPortalPin : SPFCanvasPin
---@field Texture Texture
---@field HighlightTexture Texture
---@field portal table
local PortalPin = CreateFromMixins(MapCanvas.PinMixin)

function PortalPin:OnLoad()
	self:UseFrameLevelType("PIN_FRAME_LEVEL_GOSSIP")
	self:SetScalingLimits(1, 1, 1.2)
	self:SetSize(PIN_SIZE, PIN_SIZE)
	self.takesMouse = true
	self.pressRegions = { self.Texture, self.HighlightTexture }
end

function PortalPin:OnAcquired(portal, x, y)
	self.portal = portal
	local scale = (ns.db.mapPinScale or 100) / 100
	self:SetScalingLimits(1, scale, scale * 1.2)
	ns.SetTransportIcon(self.Texture, "portal")
	ns.SetTransportIcon(self.HighlightTexture, "portal")
	self:SetPosition(x, y)
end

function ns.AddPortalTooltip(portal)
	local destination = ns.Locate(portal.to)
	GameTooltip_SetTitle(GameTooltip, L[portal.name])
	GameTooltip_AddNormalLine(
		GameTooltip,
		string.format(L["to %s"], destination and destination.zone or L[ns.Planner.PortalDestination(portal)])
	)
end

function PortalPin:OnMouseEnter()
	GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
	ns.AddPortalTooltip(self.portal)
	AddEndsLine(self:GetEnds())
	ns.AddJourneyClickHint(GameTooltip)
	GameTooltip:Show()
end

function PortalPin:GetEnds()
	return Ends(self:GetMap():GetMapID(), { { kind = "portal", point = self.portal.to } })
end

PortalPin.OnMouseClickAction = OpenEnds

function PortalPin:OnMouseLeave()
	if GameTooltip:IsOwned(self) then
		GameTooltip:Hide()
	end
end

-- Portals are faction-locked, unlike boats; the tram's entrances already show as tram pins.
function ns.PortalShown(portal)
	return portal.kind == "portal"
		and (not portal.faction or portal.faction == UnitFactionGroup("player"))
		and (not portal.raceID or portal.raceID == select(3, UnitRace("player")))
end

---@class SPFPortalLayer
---@field signature? string
local Portals = {}

function Portals:RemoveAllData()
	portalPins:ReleaseAll()
	self.signature = nil
end

function Portals:RefreshAllData()
	if InCombatLockdown() then
		ns.QueueMapRefresh()
		return
	end
	local mapID = WorldMapFrame:GetMapID()
	if not (mapID and ns.db.portals and WorldMapFrame:IsVisible()) then
		self:RemoveAllData()
		return
	end
	local pad = ns.OpenMapAddon.PadActive()
	local signature = ns.CompanionMaps.Scan(WorldMapFrame)
		.. ":"
		.. mapID
		.. ":"
		.. tostring(pad)
		.. ":"
		.. tostring(ns.db.portals)
		.. ":"
		.. tostring(ns.db.otherFaction)
		.. ":"
		.. tostring(ns.db.mapPinScale)
	if self.signature == signature then
		return
	end
	self:RemoveAllData()
	self.signature = signature
	for portalID, portal in ipairs(ns.Portals) do
		if ns.PortalShown(portal) then
			local x, y = MapPosition(portal.from, mapID)
			local location = x and ns.Locate(portal.from)
			if
				x
				and y
				and location
				and (pad or IsDockMap(location, mapID))
				and not ns.CompanionMaps.Suppresses("portal", x, y, "portal", portalID * 2 - 1)
			then
				portalPins:Acquire(portal, x, y)
			end
		end
	end
end

function ns.ShowMapPins()
	MapCanvas.SetShown(WorldMapFrame, ns.db.worldMapMarks ~= false)
end

function ns.RefreshMap()
	if InCombatLockdown() then
		ns.QueueMapRefresh()
		return
	end
	if dockPins then
		Docks:RemoveAllData()
		Docks:RefreshAllData()
		Portals:RefreshAllData()
		ns.RefreshFlightPins(true)
		ns.RefreshTransportRoutes()
		if ns.RefreshTownServices then
			ns.RefreshTownServices()
		end
		-- The layers that redraw only on the map's own show and turn, which combat may have queued.
		if ns.RefreshHearthPin then
			ns.RefreshHearthPin()
		end
		if ns.RefreshMapReport then
			ns.RefreshMapReport()
		end
	end
	ns.RefreshMinimapPins()
end

-- The world map's Map Filter ("Show:") menu gets the same switches as the settings panel.
local function AddFilters(_, rootDescription)
	rootDescription:CreateDivider()
	local function AddFilter(key, label)
		rootDescription:CreateCheckbox(label, function()
			return ns.db[key]
		end, function()
			ns.SetOption(key, not ns.db[key])
		end)
	end
	AddFilter("worldMapMarks", L["Show Shortest Path marks"])
	AddFilter("mapFlightMasters", L["Flight Masters"])
	AddFilter("mapRoutes", L["Boat and Zeppelin Routes"])
	AddFilter("pins", L["Boats & Zeppelins"])
	AddFilter("transit", L["Lifts & Tram"])
	AddFilter("portals", L["Portals"])
	AddFilter("otherFaction", L["Other Faction's Routes"])
	AddFilter("hideQuestPins", L["Hide game quest markers"])
	rootDescription:CreateDivider()
	rootDescription:CreateButton(L["Journey stops"], function()
		ns.ShowJourneyStops()
	end)
	rootDescription:CreateButton(L["Farming tour"], function()
		ns.OpenFarming()
	end)
end

ns.Init(function()
	local combat = CreateFrame("Frame")
	combat:RegisterEvent("PLAYER_REGEN_ENABLED")
	combat:RegisterEvent("PLAYER_REGEN_DISABLED")
	-- The event, not InCombatLockdown(): lockdown starts only after PLAYER_REGEN_DISABLED is delivered (#1151).
	-- The world map keeps its pins as last drawn through combat (#1302): their refreshes only queue (Canvas.SetFrozen)
	-- and leaving combat redraws them once; the journey's line alone is redrawn meanwhile (UI/Route.lua). The
	-- minimap's nearby-service pins sit where they were around the player, which goes stale as soon as the player
	-- moves, so they hide until then.
	combat:SetScript("OnEvent", function(_, event)
		if event == "PLAYER_REGEN_DISABLED" then
			ns.mapRefreshPending = true
			MapCanvas.SetFrozen(WorldMapFrame, true)
			ns.HideMinimapPins()
		else
			MapCanvas.SetFrozen(WorldMapFrame, false)
			if ns.mapRefreshPending then
				ns.mapRefreshPending = nil
				ns.RefreshMap()
			end
		end
	end)
	function ns.QueueMapRefresh()
		ns.mapRefreshPending = true
	end
	dockPins = MapCanvas.Pool(WorldMapFrame, PIN_TEMPLATE, DockPin, { template = PIN_TEMPLATE, marker = "dock" })
	portalPins =
		MapCanvas.Pool(WorldMapFrame, PORTAL_TEMPLATE, PortalPin, { template = PORTAL_TEMPLATE, marker = "portal" })
	ns.ShowMapPins()
	-- The map opening, turning to another map or zooming: what the stock map asked its data providers to redraw.
	MapCanvas.Watch(WorldMapFrame, function(_, what)
		if what == "show" or what == "map" then
			Docks:RefreshAllData()
			Portals:RefreshAllData()
			ns.RefreshFlightPins()
		elseif what == "scale" then
			-- Docks merge or split as the zoom changes.
			Docks:RefreshAllData()
		end
		if ns.OpenMapAddon.Wide() and (what == "scale" or what == "size" or what == "moved") then
			ns.RefreshFlightPins()
		end
		-- A ping marks a place on the map it was set for: turning to another map or closing it leaves it.
		local ping = Docks.ping
		if ping and (what == "hide" or (what == "map" and WorldMapFrame:GetMapID() ~= Docks.pingMap)) then
			ping:Hide()
		end
	end)
	ns.ModifyMenu("MENU_WORLD_MAP_TRACKING", "map", AddFilters)
	ns.Timetable.OnChange(function()
		-- Sightings change countdowns, never the set of docks, portals, flights or route geometry.
		for _, pin in pairs(Docks.pins or {}) do
			if GameTooltip:IsOwned(pin) and GameTooltip:IsShown() then
				pin:RefreshTooltip()
			end
		end
	end)
	ns.RefreshMap()
end)
