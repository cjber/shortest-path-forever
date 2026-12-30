---@type string, SPFNamespace
local _, ns = ...

if ns.broken then
	return
end

local Read = ns.RetailRead

local bindSpells = {}
for _, entry in ipairs(ns.Teleports) do
	if entry.bind then
		bindSpells[entry.spell] = true
	end
end

local function BindName()
	local name = Read(GetBindLocation())
	return type(name) == "string" and name ~= "" and name or nil
end

-- UnitPosition's height is a placeholder 0, so a place never carries one.
---@param name string
local function Save(name)
	local x, y, _, map = UnitPosition("player")
	local point = { name = name, x = x, y = y, map = map, uiMapID = C_Map.GetBestMapForUnit("player") }
	if ns.RetailFlightRegion(point) then
		ShortestPathForeverCharDB.retailBind = point
		return true
	end
end

local function InBindArea(name)
	return Read(GetSubZoneText()) == name or Read(GetRealZoneText()) == name
end

-- Where a finished recall was cast. It ends when the player moves, so until then only a teleport changes
-- the position, and the inn's own name and rest area tell its landing from a summon's.
---@type {name: string, x?: number, y?: number, map?: number}?
local pending

local function Land()
	local x, y, _, map = UnitPosition("player")
	x, y, map = Read(x), Read(y), Read(map)
	if
		x
		and y
		and map
		and (x ~= pending.x or y ~= pending.y or map ~= pending.map)
		and BindName() == pending.name
		and InBindArea(pending.name)
		and Read(IsResting()) == true
		and Read(IsPlayerMoving()) == false
		and Save(pending.name)
	then
		pending = nil
	end
end

-- These can fire in any order after a landing, so each looks again.
local LANDED = {
	PLAYER_ENTERING_WORLD = true,
	PLAYER_UPDATE_RESTING = true,
	ZONE_CHANGED = true,
	ZONE_CHANGED_INDOORS = true,
	ZONE_CHANGED_NEW_AREA = true,
}

local frame = CreateFrame("Frame")
for event in pairs(LANDED) do
	frame:RegisterEvent(event)
end
frame:RegisterEvent("HEARTHSTONE_BOUND")
frame:RegisterEvent("PLAYER_STARTED_MOVING")
frame:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
frame:SetScript("OnEvent", function(_, event, _, _, spell)
	if LANDED[event] then
		if pending then
			Land()
		end
	elseif event == "PLAYER_STARTED_MOVING" then
		pending = nil
	elseif event == "HEARTHSTONE_BOUND" then
		pending = nil
		ShortestPathForeverCharDB = ShortestPathForeverCharDB or {}
		-- Even a same-name rebind invalidates the old inn.
		ShortestPathForeverCharDB.retailBind = nil
		local name = BindName()
		if name then
			Save(name)
		end
	elseif bindSpells[Read(spell)] then
		ShortestPathForeverCharDB = ShortestPathForeverCharDB or {}
		local name = BindName()
		local x, y, _, map = UnitPosition("player")
		-- A dungeon hides the origin. Any readable place after it is elsewhere.
		pending = name and { name = name, x = Read(x), y = Read(y), map = Read(map) }
	end
end)

local function Bind()
	local point = ShortestPathForeverCharDB and ShortestPathForeverCharDB.retailBind
	if point then
		local name = Read(GetBindLocation())
		if name and name ~= point.name then
			ShortestPathForeverCharDB.retailBind = nil
		elseif name and ns.RetailFlightRegion(point) then
			return point
		end
	end
end

-- Both APIs use GetTime seconds. Zero/zero means ready. A timer on hold,
-- a partial reading or an unsupported rate gives no usable deadline.
local function Deadline(now, start, duration, enabled)
	if Read(enabled) ~= true or not ns.RetailNumber(start) or not ns.RetailNumber(duration) then
		return nil
	end
	if start == 0 and duration == 0 then
		return 0
	elseif start > 0 and start <= now and start + duration > now and start + duration < math.huge then
		return start + duration
	end
end

local function Hearth(item, now)
	if item == 6948 then
		local count = C_Item.GetItemCount(item)
		if not ns.RetailNumber(count) or count == 0 or Read(C_Item.IsUsableItem(item)) ~= true then
			return nil
		end
	elseif
		not PlayerHasToy
		or not C_ToyBox
		or not C_ToyBox.IsToyUsable
		or Read(PlayerHasToy(item)) ~= true
		or Read(C_ToyBox.IsToyUsable(item)) ~= true
	then
		return nil
	end
	local name = Read(C_Item.GetItemNameByID(item))
	if name and name ~= "" then
		return Deadline(now, C_Item.GetItemCooldown(item)), name
	end
end

local function Spell(id, now)
	if
		Read(C_SpellBook.IsSpellKnown(id)) ~= true
		or Read(C_Spell.GetOverrideSpell(id)) ~= id
		or Read(C_Spell.IsSpellDisabled(id)) ~= false
		or Read(C_Spell.IsSpellUsable(id)) ~= true
	then
		return nil
	end
	local info = Read(C_Spell.GetSpellCooldown(id))
	if type(info) ~= "table" or Read(info.modRate) ~= 1 then
		return nil
	end
	local deadline = Deadline(now, info.startTime, info.duration, info.isEnabled)
	if not deadline or Read(info.isActive) ~= (deadline > 0) then
		return nil
	end
	local recovery = info.timeUntilEndOfStartRecovery
	if not canaccessvalue(recovery) then
		return nil
	elseif recovery ~= nil then
		return ns.RetailNumber(recovery) and math.max(deadline, now + recovery) or nil
	end
	return deadline
end

-- Cooldowns change the start edges only. Retain the immutable destinations
-- (and thus the cached flight graph) while the cast list and bind are unchanged.
local places, lastBind = {}, nil

---@param now number GetTime in milliseconds
---@return SPFTeleportPlace[], table<number, number>, table<number, number>
function ns.UsableTeleports(now)
	local bind, hearth, seconds = Bind(), false, now / 1000
	local current, ready, state = {}, {}, {}
	local changed = false
	for _, entry in ipairs(ns.Teleports) do
		ns.Path.Checkpoint()
		local enabled = not ns.db or (entry.bind and ns.db.useHearthstone or not entry.bind and ns.db.teleports)
		local to = enabled and (entry.to or entry.bind and bind)
		if to and (entry.bind or ns.RetailFlightRegion(to)) and not (entry.item and hearth) then
			local deadline, label
			if entry.item then
				deadline, label = Hearth(entry.item, seconds)
				hearth = deadline ~= nil
			else
				deadline = Spell(entry.spell, seconds)
			end
			if deadline then
				local info = Read(C_Spell.GetSpellInfo(entry.spell))
				local cast = info and Read(info.castTime)
				cast = ns.RetailNumber(cast) and cast > 0 and cast or entry.cast
				local i = #current + 1
				local previous = places[i]
				if
					previous
					and previous.spell == entry.spell
					and previous.item == entry.item
					and previous.cast == cast
					and previous.label == label
					and (not entry.bind or lastBind == bind)
				then
					current[i] = previous
				else
					changed = true
					current[i] = {
						map = to.map,
						uiMapID = to.uiMapID,
						x = to.x,
						y = to.y,
						z = to.z,
						label = label,
						bind = entry.bind,
						spell = entry.spell,
						item = entry.item,
						cast = cast,
					}
				end
				ready[i] = math.max(now, deadline * 1000)
				state[i] = ready[i] > now and deadline or 0
			end
		end
	end
	if changed or #current ~= #places then
		places = current
	end
	lastBind = bind
	return places, ready, state
end
