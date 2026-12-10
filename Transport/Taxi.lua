---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- The flight points this character knows, for the journey planner and the map's flight master pins. Only the
-- classic flight-master list says which nodes a character can fly to: slots 1 to NumTaxiNodes(), each with
-- TaxiNodeGetType and TaxiNodeName, are the entries the stock TaxiFrame draws. That list holds a slot for every
-- point on the continent, not only the ones the character has: SlotKnown is the one rule for which slots count.
-- The new node query reports every node on the continent as reachable here, so its presence is not a source.

---@type SPFLeg[]?
local journeyLegs
---@type TaxiNodeInfo[]
local mapNodes = {}
---@type Texture[]
local lines = {}
---@type Button?
local highlighted, hovered
local ownsMap = false
-- Set by TAXIMAP_OPENED and cleared by TAXIMAP_CLOSED (and the map hiding): the only window in which the classic
-- list describes a flight master's map, so the only window in which a scan may learn a node.
local taxiMapOpen = false
local hookedFrame
local hookedButtons = {}

-- The next leg the journey takes: the first, or the one after a leading walk leg.
---@param legs SPFLeg[]?
---@return SPFLeg?
local function NextLeg(legs)
	if not legs then
		return nil
	end
	local leg = legs[1]
	if leg and leg.mode == "walk" then
		leg = legs[2]
	end
	return leg
end

-- The displayed legs already start at the journey's progress. Only the flight being taken, or the one
-- immediately after its approach walk, belongs on this flight master's map.
---@param legs SPFLeg[]?
---@param origin number
---@return number?
function ns.TaxiDestination(legs, origin)
	local leg = NextLeg(legs)
	if not leg or leg.mode ~= "flight" or leg.to.id == origin then
		return nil
	end
	if leg.from.id == origin then
		return leg.to.id
	end
	for _, hop in ipairs(leg.hops or {}) do
		if hop.from == origin then
			return leg.to.id
		end
	end
	return nil
end

local function HideLines()
	for _, line in ipairs(lines) do
		line:Hide()
	end
end

local function ClearRoute(restore)
	HideLines()
	if highlighted then
		highlighted:UnlockHighlight()
		highlighted = nil
	end
	if ownsMap and not hovered then
		ownsMap = false
		if restore and TaxiFrame:IsShown() then
			DrawOneHopLines()
		end
	end
end

local function DestinationSlot()
	local origin
	for _, node in ipairs(mapNodes) do
		if node.state == Enum.FlightPathState.Current then
			if origin or not node.slotIndex or TaxiNodeGetType(node.slotIndex) ~= "CURRENT" then
				return nil
			end
			origin = node.nodeID
		end
	end
	local destination = origin and ns.TaxiDestination(journeyLegs, origin)
	for _, node in ipairs(mapNodes) do
		if node.nodeID == destination and node.state == Enum.FlightPathState.Reachable then
			-- World-map positions and TaxiNodePosition have no verified shared coordinate provenance here.
			-- Without the current flight master's slotIndex, neither names nor proximity identify a button.
			local slot = node.slotIndex
			if
				slot
				and slot >= 1
				and slot <= NumTaxiNodes()
				and slot % 1 == 0
				and TaxiNodeGetType(slot) == "REACHABLE"
			then
				return slot
			end
		end
	end
	return nil
end

---@param slot number
---@return Button?, number?, number?
local function ButtonPosition(slot)
	-- A DISTANT slot still exists and can be part of the route drawn through it: the stock frame only hides its
	-- button until a route uses it. NONE means no node at all, not a point the character has not discovered.
	if not slot or slot < 1 or slot > NumTaxiNodes() or TaxiNodeGetType(slot) == "NONE" then
		return nil
	end
	local button = _G["TaxiButton" .. slot]
	if not button then
		return nil
	end
	-- TaxiFrame_OnShow displaces overlapping nodes, then anchors their centres here. Its private
	-- taxiNodePositions table is inaccessible; these anchors keep lines on the displayed buttons.
	local point, _, relativePoint, x, y = button:GetPoint(1)
	if point == "CENTER" and relativePoint == "BOTTOMLEFT" then
		return button, x, y
	end
	return nil
end

function ns.RefreshTaxiRoute()
	if not TaxiFrame or not TaxiFrame:IsShown() then
		return
	end
	local slot = ns.db.taxiRoute and DestinationSlot()
	if not slot then
		ClearRoute(true)
		return
	end
	local button = _G["TaxiButton" .. slot]
	if not button or not button:IsShown() or GetNumRoutes(slot) == 0 then
		ClearRoute(true)
		return
	end
	-- TaxiNodeOnButtonEnter also opens GameTooltip. Use its hop query, DrawLine and line art alone,
	-- in our own texture pool so the stock route globals and click handler remain untouched.
	local segments = {}
	local previous
	for hop = 1, GetNumRoutes(slot) do
		local from, to = TaxiGetNodeSlot(slot, hop, true), TaxiGetNodeSlot(slot, hop, false)
		local source, sx, sy = ButtonPosition(from)
		local target, dx, dy = ButtonPosition(to)
		if
			not source
			or not target
			or (previous and from ~= previous)
			or (not previous and TaxiNodeGetType(from) ~= "CURRENT")
		then
			ClearRoute(true)
			return
		end
		segments[#segments + 1] = { sx = sx, sy = sy, dx = dx, dy = dy, slot = to, button = target }
		previous = to
	end
	if previous ~= slot then
		ClearRoute(true)
		return
	end
	if highlighted ~= button then
		ClearRoute(true)
		highlighted = button
		button:LockHighlight()
	end
	if hovered then
		return
	end
	HideLines()
	DrawOneHopLines()
	for index = 1, NUM_TAXI_ROUTES do
		_G["TaxiRoute" .. index]:Hide()
	end
	for index, segment in ipairs(segments) do
		local line = lines[index]
		if not line then
			line = TaxiRouteMap:CreateTexture(nil, "BACKGROUND")
			-- art-ok: the flight map's own route line, a segment DrawLine lays between two nodes
			line:SetTexture("Interface\\TaxiFrame\\UI-Taxi-Line")
			lines[index] = line
		end
		DrawLine(line, "TaxiRouteMap", segment.sx, segment.sy, segment.dx, segment.dy, 32, TAXIROUTE_LINEFACTOR)
		line:Show()
		if TaxiNodeGetType(segment.slot) == "DISTANT" then
			segment.button:Show()
		end
	end
	ownsMap = true
end

-- `/path debug`: what the game's taxi queries return, to check how this client reports known flight points.
local function Log(key, uiMap, nodes)
	if not ns.db.debug then
		return
	end
	local rows = {}
	for _, node in ipairs(nodes) do
		rows[#rows + 1] = string.format(
			"%d %s type=%s undiscovered=%s state=%s",
			node.nodeID,
			node.name,
			tostring(node.slotIndex and TaxiNodeGetType(node.slotIndex)),
			tostring(node.isUndiscovered),
			tostring(node.state)
		)
	end
	local count = NumTaxiNodes()
	local slots = {}
	for index = 1, count do
		slots[#slots + 1] =
			string.format("%d %s type=%s", index, tostring(TaxiNodeName(index)), tostring(TaxiNodeGetType(index)))
	end
	ns.db.taxiLog = ns.db.taxiLog or {}
	ns.db.taxiLog[key .. uiMap] = {
		seen = GetServerTime(),
		showsNodes = C_TaxiMap.ShouldMapShowTaxiNodes(uiMap),
		numTaxiNodes = count,
		nodes = rows,
		slots = slots,
	}
end

-- A flight-master slot is a point the character has only when its type is CURRENT or REACHABLE: the stock
-- TaxiFrame shows those buttons and hides DISTANT ones, which mean undiscovered on this client. Recorded on WoW
-- Forever build 70862 at Stormwind's flight master: 5 known points were those types and all 13 others DISTANT.
---@param slot number
---@return boolean
local function SlotKnown(slot)
	local kind = TaxiNodeGetType(slot)
	return kind == "CURRENT" or kind == "REACHABLE"
end

-- The flight paths leaving each node, built once from ns.TaxiPaths.
local pathsFrom
---@return table<number, number[]>
local function PathsFrom()
	if not pathsFrom then
		pathsFrom = {}
		for _, path in ipairs(ns.TaxiPaths or {}) do
			local list = pathsFrom[path.from]
			if not list then
				list = {}
				pathsFrom[path.from] = list
			end
			list[#list + 1] = path.to
		end
	end
	return pathsFrom
end

-- At a flight master, only the classic list's slots the character knows are nodes it really has. Walk slots 1
-- to NumTaxiNodes(), learn those SlotKnown accepts, and use the new query only to resolve each slot to its
-- nodeID. A known point is REACHABLE only when known points link it to this flight master, so a point the
-- character has on a separate network (Undercity's, seen from Booty Bay) is DISTANT like an undiscovered one.
-- The scan can therefore rule out only a point one flight path from a listed one: had the character known it,
-- the client would list it too. Forget those, keep every other saved point, and change nothing when the scan
-- lists nothing.
local function ScanFlightMaster()
	local uiMap = GetTaxiMapID and GetTaxiMapID()
	local nodes = uiMap and C_TaxiMap.GetAllTaxiNodes(uiMap) or {}
	mapNodes = nodes
	if uiMap then
		Log("master", uiMap, nodes)
	end
	local bySlot = {}
	for _, node in ipairs(nodes) do
		if node.slotIndex and ns.TaxiNodes[node.nodeID] then
			bySlot[node.slotIndex] = node
		end
	end
	local listed, continent, changed = {}, nil, false
	for slot = 1, NumTaxiNodes() do
		local node = bySlot[slot]
		if node and SlotKnown(slot) then
			if not ns.charDB.taxi[node.nodeID] then
				changed = true
			end
			ns.charDB.taxi[node.nodeID] = true
			listed[node.nodeID] = true
			continent = continent or ns.TaxiNodes[node.nodeID].map
			local name = TaxiNodeName(slot)
			if not name or name == "" then
				name = node.name
			end
			if name and name ~= "" then
				ns.charDB.taxiNames[node.nodeID] = name
			end
		end
	end
	if continent ~= nil then
		local linked = {}
		for nodeID in pairs(listed) do
			for _, to in ipairs(PathsFrom()[nodeID] or {}) do
				linked[to] = true
			end
		end
		for nodeID in pairs(ns.charDB.taxi) do
			local node = ns.TaxiNodes[nodeID]
			-- The list holds only this continent's slots, so it says nothing about a point elsewhere.
			if linked[nodeID] and not listed[nodeID] and node and node.map == continent then
				ns.charDB.taxi[nodeID] = nil
				ns.charDB.taxiNames[nodeID] = nil
				changed = true
			end
		end
	end
	if changed and ns.TravelPolicyChanged then
		ns.TravelPolicyChanged()
	end
end

-- Empty until the character opens a flight master: the planner then walks rather than guessing at flights.
---@return table<number, boolean>
function ns.KnownTaxiNodes()
	return ns.charDB.taxi
end

---@param nodeID number
---@param known boolean
---@return boolean
function ns.SetTaxiKnown(nodeID, known)
	local node = ns.TaxiNodes[nodeID]
	-- A class flight master is always known to its class and to no one else, so it has no discovery to set.
	if not node or node.class or type(known) ~= "boolean" then
		return false
	end
	local faction = UnitFactionGroup("player")
	if node.faction and node.faction ~= faction then
		return false
	end
	ns.charDB.taxi[nodeID] = known or nil
	if not known then
		ns.charDB.taxiNames[nodeID] = nil
	end
	if ns.TravelPolicyChanged then
		ns.TravelPolicyChanged()
	end
	return true
end

-- Opt-in (autoTaxi): take the journey's next flight once the flight map shows it. Set when it was taken, so the
-- OnShow hook and TAXIMAP_OPENED, which both reach Shown, take it once per opening. Shift leaves the choice to the
-- player. The destination is DestinationSlot's, so only a slot the route lines would light is ever flown to.
local autoTaken = false

local function AutoTakeFlight()
	if autoTaken or not ns.db.autoTaxi or IsShiftKeyDown() then
		return
	end
	local slot = DestinationSlot()
	if slot then
		autoTaken = true
		TakeTaxiNode(slot)
	end
end

local function NextLegIsFlight()
	local leg = NextLeg(journeyLegs)
	return leg ~= nil and leg.mode == "flight"
end

-- The flight master's gossip lists "Show me where I can fly" with the taxi icon; pick it when the journey flies next.
local TAXI_GOSSIP_ICON = 132057

local function AutoGossip()
	if not ns.db.autoTaxi or IsShiftKeyDown() or not NextLegIsFlight() then
		return
	end
	for _, option in ipairs(C_GossipInfo.GetOptions() or {}) do
		if option.icon == TAXI_GOSSIP_ICON and option.gossipOptionID then
			C_GossipInfo.SelectOption(option.gossipOptionID)
			return
		end
	end
end

local function Closed()
	taxiMapOpen = false
	autoTaken = false
	hovered, mapNodes = nil, {}
	ClearRoute(false)
end

local function Shown()
	ScanFlightMaster()
	for slot = 1, NumTaxiNodes() do
		local button = _G["TaxiButton" .. slot]
		if button and not hookedButtons[button] then
			hookedButtons[button] = true
			button:HookScript("OnEnter", function(self)
				hovered = self
				-- Stock hover leaves the previous route in place for a distant, non-clickable node.
				if TaxiNodeGetType(self:GetID()) ~= "DISTANT" then
					HideLines()
					ownsMap = false
				end
			end)
			button:HookScript("OnLeave", function(self)
				if hovered == self then
					hovered = nil
				end
				ns.RefreshTaxiRoute()
			end)
		end
	end
	ns.RefreshTaxiRoute()
	AutoTakeFlight()
end

local function HookTaxiFrame()
	if TaxiFrame and hookedFrame ~= TaxiFrame then
		hookedFrame = TaxiFrame
		TaxiFrame:HookScript("OnShow", Shown)
		TaxiFrame:HookScript("OnHide", Closed)
	end
end

ns.Init(function()
	ShortestPathForeverCharDB = ShortestPathForeverCharDB or {}
	ns.charDB = ShortestPathForeverCharDB
	ns.charDB.taxi = ns.charDB.taxi or {}
	ns.charDB.taxiNames = ns.charDB.taxiNames or {}
	local frame = CreateFrame("Frame")
	frame:RegisterEvent("TAXIMAP_OPENED")
	-- Learning a node fires this while the flight master's map is open.
	frame:RegisterEvent("TAXI_NODE_STATUS_CHANGED")
	frame:RegisterEvent("TAXIMAP_CLOSED")
	frame:RegisterEvent("GOSSIP_SHOW")
	frame:SetScript("OnEvent", function(_, event)
		if event == "GOSSIP_SHOW" then
			AutoGossip()
			return
		end
		if event == "TAXIMAP_CLOSED" then
			Closed()
			return
		end
		if event == "TAXIMAP_OPENED" then
			taxiMapOpen = true
		elseif not taxiMapOpen then
			-- A status change away from a flight master (a zone change, a /reload) describes no flight map.
			return
		end
		HookTaxiFrame()
		if TaxiFrame and TaxiFrame:IsShown() then
			Shown()
		else
			ScanFlightMaster()
		end
	end)
	HookTaxiFrame()
	hooksecurefunc(ns, "SetJourneyRoute", function(destination, route)
		journeyLegs = destination and not destination.corpse and route and not route.preview and route.legs or nil
		ns.RefreshTaxiRoute()
	end)
	hooksecurefunc(ns, "JourneyChanged", function()
		journeyLegs = nil
		ClearRoute(true)
	end)
end)
