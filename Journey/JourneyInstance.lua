---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- Which dungeon, raid or battleground the player is in, and what that does to a journey: a stop inside becomes its
-- door from outside, every journey waits until the player leaves, and a clear inside holds until the visit ends.
local L = ns.L

-- A place inside a dungeon or raid has no walking map: from outside, a journey there goes to the instance's door
-- (Data/Portals.lua ns.Entrances) and arrives when you go in. The door keeps the stop it stands for (`stop`), its
-- name, quest and title; areas and holds drawn inside the instance stay behind. While inside that instance the stop
-- waits suspended, and on leaving it becomes its entrance door.
---
-- The door stop on its own, shared with the Nearby services list: the door's continent and position, the "Enter %s"
-- label (the client's name for the instance, else the data's), and `entrance`, which completes it on going in.
---@param instance integer the instance map ID
---@param point SPFPoint the goal inside the instance whose name, quests and title the door keeps
---@return SPFPoint?
function ns.EntranceStop(instance, point)
	local entrance = ns.Entrances and ns.Entrances[instance]
	if not entrance then
		return nil
	end
	local name = GetRealZoneText(instance)
	if not name or name == "" then
		name = entrance.name
	end
	return {
		map = entrance.map,
		x = entrance.x,
		y = entrance.y,
		z = entrance.z,
		label = point.label or L["Enter %s"]:format(name),
		questID = point.questID,
		questIDs = point.questIDs,
		preserveQuestFocus = point.preserveQuestFocus,
		routeTitle = point.routeTitle,
		details = point.details,
		entrance = instance,
		stop = point,
	}
end

local INSTANCE_KINDS = { party = true, raid = true, pvp = true, arena = true, scenario = true }
-- Where a clear happened while the client had not said which instance this is. Saved, so a reload keeps it.
local UNKNOWN = -1
local instanceMap, inside, retry
local released = {}

---@param point SPFPoint
---@return SPFPoint
function ns.InstanceEntrance(point)
	return instanceMap and instanceMap ~= point.map and ns.EntranceStop(point.map, point) or point
end

-- Whether journeys are paused here: inside a dungeon, raid, battleground, arena or scenario, or before the client has
-- reported which instance the player is in.
---@return boolean
function ns.InstanceSuspends()
	return instanceMap == nil or inside == true
end

---@return boolean
function ns.JourneySuspended()
	return ns.JourneyGoal() ~= nil and ns.InstanceSuspends()
end

---@return boolean
function ns.JourneyClearHolds()
	return ns.charDB.clearedInstance ~= nil
end

function ns.JourneyHoldClear()
	if not instanceMap or retry then
		ns.charDB.clearedInstance = UNKNOWN
	elseif inside then
		ns.charDB.clearedInstance = instanceMap
	end
end

---@param callback fun()
function ns.OnJourneyClearReleased(callback)
	released[#released + 1] = callback
end

-- Register before ns.Init creates the event readers, including Journey's driver and guide adapters.
local instanceEvents = CreateFrame("Frame")
-- The player's last request when the hold ended. A later pick or clear ends any wait for combat or a position.
local releasing
-- A place the player picked since the clear stands.
local function ReleaseGuides()
	if InCombatLockdown() then
		instanceEvents:RegisterEvent("PLAYER_REGEN_ENABLED")
		return
	end
	if releasing ~= ns.PlayerRequests() or not ns.db.journey or ns.JourneyClearHolds() or ns.JourneyGoal() then
		return
	end
	-- Outside an instance, every route request is refused until the client gives a position.
	if not (ns.JourneyPosition() or ns.InstanceSuspends()) then
		C_Timer.After(0.5, ReleaseGuides)
		return
	end
	for _, callback in ipairs(released) do
		callback()
		if ns.JourneyGoal() then
			break
		end
	end
end

local function RefreshInstance(frame, event)
	if event == "PLAYER_REGEN_ENABLED" then
		frame:UnregisterEvent(event)
		ReleaseGuides()
		return
	end
	local _, kind, _, _, _, _, _, map = GetInstanceInfo()
	local knownKind = canaccessvalue(kind) and type(kind) == "string" and kind ~= ""
	local knownMap = canaccessvalue(map) and type(map) == "number" and map >= 0
	if not knownKind or not knownMap or (map == 0 and INSTANCE_KINDS[kind]) then
		if not retry then
			retry = true
			C_Timer.After(0.5, function()
				if retry then
					retry = nil
					RefreshInstance()
				end
			end)
		end
		return
	end
	retry = nil
	instanceMap, inside = map, INSTANCE_KINDS[kind] == true
	if inside and ns.charDB.clearedInstance == UNKNOWN then
		ns.charDB.clearedInstance = map
	end
	local cleared = ns.charDB.clearedInstance
	-- A ghost at the graveyard outside is still on that visit until it comes back to life there.
	local held = inside and cleared == map
	if cleared and not held and (inside or not UnitIsDeadOrGhost("player")) then
		ns.charDB.clearedInstance = nil
		releasing = ns.PlayerRequests()
		ReleaseGuides()
	end
	if ns.JourneyGoal() then
		ns.JourneyInstanceChanged(map)
	end
end

instanceEvents:RegisterEvent("PLAYER_LOGIN")
instanceEvents:RegisterEvent("PLAYER_ENTERING_WORLD")
instanceEvents:RegisterEvent("ZONE_CHANGED_NEW_AREA")
instanceEvents:RegisterEvent("PLAYER_UNGHOST")
instanceEvents:SetScript("OnEvent", RefreshInstance)

ns.Init(function()
	if ns.ForeverCoreHostDeferred then
		RefreshInstance()
	end
end)
