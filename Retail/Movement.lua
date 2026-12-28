---@type string, SPFNamespace
local _, ns = ...

-- The best map can still be the outdoor city at an indoor doorway. Only an exact match
-- can stand in for a reviewed waypoint. The client gives no player height, so a point
-- without one matches on its exact position. No two floors share one in the data.
local byX = {}
for _, portals in ipairs({ ns.Portals, ns.RetailPassages }) do
	for _, portal in ipairs(portals) do
		for _, point in ipairs({ portal.from, portal.to }) do
			local bucket = byX[point.x] or {}
			byX[point.x] = bucket
			bucket[#bucket + 1] = point
		end
	end
end

local function Waypoint(point)
	local bucket = byX[point.x]
	if bucket then
		for _, fixed in ipairs(bucket) do
			if
				fixed.map == point.map
				and fixed.y == point.y
				and (not point.z or fixed.z == point.z)
				and (not point.waypoint or point.waypoint == fixed.waypoint)
			then
				return fixed
			end
		end
	end
end

---@param point SPFPoint
---@return number? region, SPFPoint? transfer
function ns.RetailFlightRegion(point)
	if
		not canaccessvalue(point.map)
		or not canaccessvalue(point.waypoint)
		or not canaccessvalue(point.uiMapID)
		or not canaccessvalue(point.x)
		or not canaccessvalue(point.y)
		or not canaccessvalue(point.z)
		or type(point.x) ~= "number"
		or type(point.y) ~= "number"
		or (point.z ~= nil and type(point.z) ~= "number")
	then
		return nil
	end
	local fixed = Waypoint(point)
	if fixed then
		if not fixed.waypoint or fixed.visibility and ns.RetailCondition(fixed.visibility) ~= "allowed" then
			return nil
		end
		if not fixed.region then
			return nil, fixed
		end
		if point.waypoint and not point.uiMapID then
			return fixed.region
		end
	elseif point.waypoint then
		return nil
	end
	local region = ns.RetailFlightRegions[point.uiMapID]
	if
		region
		and point.map == region.map
		and (not fixed or fixed.region == region.region)
		and point.x >= region.minX
		and point.x <= region.maxX
		and point.y >= region.minY
		and point.y <= region.maxY
		-- The client shows the layer below on a map of its own, so only a point with a known height needs checking.
		and (not region.above or not point.z or point.z > region.above)
		and (not region.visibility or ns.RetailCondition(region.visibility) == "allowed")
	then
		return region.region
	end
end

local function Read(value)
	if canaccessvalue(value) then
		return value
	end
end

ns.RetailRead = Read

local function Known(spell)
	return Read(C_SpellBook.IsSpellKnown(spell)) == true
end

local function FactionAllowed(restricted, faction)
	if Read(restricted) == false then
		return true
	end
	local tag = Read(UnitFactionGroup("player"))
	return Read(restricted) == true and tag and Read(faction) ~= nil and Enum.PvPFaction[tag] == faction
end

-- GetMountInfoByID's isUsable includes current conditions. Check the character's
-- collection, faction and journal visibility. Only consult the full journal for
-- steady-only mounts, which are absent from GetCollectedDragonridingMounts.
local function HasFlyer(ids, steadyOnly)
	if not canaccessvalue(ids) or type(ids) ~= "table" then
		return false
	end
	for _, id in ipairs(ids) do
		ns.Path.Checkpoint()
		if canaccessvalue(id) and type(id) == "number" then
			local _, _, _, _, _, _, _, restricted, faction, hidden, collected, _, steady =
				C_MountJournal.GetMountInfoByID(id)
			if
				Read(collected) == true
				and Read(hidden) == false
				and FactionAllowed(restricted, faction)
				and (not steadyOnly or Read(steady) == true)
			then
				return true
			end
		end
	end
	return false
end

-- Blizzard's War Within pre-expansion notes (24119590): Expert and Master Riding
-- add 220% and 420% to PaperDollFrame's BASE_MOVEMENT_SPEED of 7 yd/s. Budget
-- Skyriding at the Expert rate until we have sustained journey measurements.
local EXPERT, MASTER = 7 * 3.2, 7 * 5.2

---@return number? yards per second, nil without a known way to fly
function ns.RetailFlightSpeed()
	local steady = Known(90265) and MASTER or Known(34090) and EXPERT
	if not steady and not Known(376777) then -- Skyriding Basics
		return nil
	end
	if
		Known(276029) -- Druid Flight Form passive, not the ground Travel Form
		or HasFlyer(C_MountJournal.GetCollectedDragonridingMounts(), false)
		or steady and HasFlyer(C_MountJournal.GetMountIDs(), true)
	then
		return steady or EXPERT
	end
end
