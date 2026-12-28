---@type string, SPFNamespace
local _, ns = ...

-- A waypoint's explicit volume wins at a crossing, where the two zone maps can overlap.
-- Other points need a zone identity as well as coordinates inside its reviewed footprint.
---@param point SPFPoint
---@return number?
function ns.RetailFlightRegion(point)
	if
		not canaccessvalue(point.map)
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
		for _, region in pairs(ns.RetailFlightRegions) do
			if region.volume == point.volume and region.map == point.map then
				return point.volume
			end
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
		return region.volume
	end
end

local function Read(value)
	if canaccessvalue(value) then
		return value
	end
end

-- A collected mount can still be unusable on this character. The style switch alone proves
-- neither that the player has a flying mount nor that they can take off here.
local function CanMount()
	if Read(C_MountJournal.IsDragonridingUnlocked()) ~= true then
		return false
	end
	local mounts = Read(C_MountJournal.GetCollectedDragonridingMounts())
	if type(mounts) == "table" then
		for i = 1, #mounts do
			local id = Read(mounts[i])
			if id then
				local _, _, _, _, usable, _, _, _, _, _, collected = C_MountJournal.GetMountInfoByID(id)
				if Read(usable) == true and Read(collected) == true then
					return true
				end
			end
		end
	end
	return false
end

local function Speed(value)
	if canaccessvalue(value) and type(value) == "number" and value > 0 and value < math.huge then
		return value
	end
end

-- Budget twice running speed until airborne. Area APIs describe takeoff here only.
-- Remote connectivity comes solely from RetailFlightRegion.
local ESTIMATE = 14

---@return number? yards per second, nil when personal flight is unavailable
function ns.RetailFlightSpeed()
	if
		Read(InCombatLockdown()) ~= false
		or Read(UnitIsDeadOrGhost("player")) ~= false
		or Read(UnitOnTaxi("player")) ~= false
		or Read(UnitInVehicle("player")) ~= false
		or Read(IsOutdoors()) ~= true
	then
		return nil
	end
	local advanced = Read(IsAdvancedFlyableArea()) == true
	local gliding, canGlide, forwardSpeed = C_PlayerInfo.GetGlidingInfo()
	if advanced and Read(gliding) == true then
		return Speed(forwardSpeed)
	end
	if advanced and Read(canGlide) == true then
		return ESTIMATE
	end
	local flying = Read(IsFlying("player"))
	if flying == true and Read(IsFlyableArea()) == true then
		local _, _, speed = GetUnitSpeed("player")
		return Speed(speed)
	end
	if flying == false and advanced and CanMount() then
		return ESTIMATE
	end
end
