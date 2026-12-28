---@type string, SPFNamespace
local _, ns = ...

-- A player's best map can be a city or building. The generator follows its parents
-- on the same world. Allow for leaving the building before takeoff. Fixed waypoints
-- instead have reviewed approaches, including indoor doors with no flight at all.
---@param point SPFPoint
---@return number?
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
	if point.waypoint then
		local approach = ns.RetailWaypointRegions[point.waypoint]
		if
			approach
			and approach.map == point.map
			and approach.x == point.x
			and approach.y == point.y
			and approach.z == point.z
		then
			return approach.region
		end
		return nil
	end
	local region = ns.RetailFlightRegions[point.uiMapID]
	if
		region
		and point.map == region.map
		and point.x >= region.minX
		and point.x <= region.maxX
		and point.y >= region.minY
		and point.y <= region.maxY
		and (not region.above or point.z and point.z > region.above)
	then
		return region.region
	end
end

local function Read(value)
	if canaccessvalue(value) then
		return value
	end
end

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
-- summon spell and journal visibility instead. Only consult the full journal for
-- steady-only mounts, which are absent from GetCollectedDragonridingMounts.
local function HasFlyer(ids, steadyOnly)
	if not canaccessvalue(ids) or type(ids) ~= "table" then
		return false
	end
	for _, id in ipairs(ids) do
		if canaccessvalue(id) and type(id) == "number" then
			local _, spell, _, _, _, _, _, restricted, faction, hidden, collected, _, steady =
				C_MountJournal.GetMountInfoByID(id)
			if
				Read(collected) == true
				and Read(hidden) == false
				and FactionAllowed(restricted, faction)
				and (not steadyOnly or Read(steady) == true)
				and canaccessvalue(spell)
				and type(spell) == "number"
				and Known(spell)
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
