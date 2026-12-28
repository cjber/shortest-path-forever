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

local function Standing()
	return Read(IsPlayerMoving()) == false and Read(IsMounted()) == false
end

---@class SPFRetailRecall
---@field name string
---@field map? number
---@field x? number
---@field y? number
---@field resting? boolean
---@field loading? boolean

---@type SPFRetailRecall?
local pending

local function Recall()
	local name = BindName()
	if not name or not Standing() then
		return
	end
	---@type SPFRetailRecall
	local from = { name = name }
	local x, y, _, map = UnitPosition("player")
	if Read(x) and Read(y) and Read(map) then
		from.x, from.y, from.map, from.resting = x, y, map, Read(IsResting())
	elseif Read(IsInInstance()) ~= true then
		return
	end
	pending = from
	-- A missed transition expires. Once the player leaves the world, loading can take any length of time.
	C_Timer.After(5, function()
		if pending == from and not from.loading then
			pending = nil
		end
	end)
end

---@param from SPFRetailRecall
---@param point SPFPoint
local function Displaced(from, point)
	if not from.map then
		-- A dungeon can hide the origin. Only a confirmed exit proves displacement.
		return from.loading and Read(IsInInstance()) == false
	elseif from.map ~= point.map then
		return from.loading
	end
	return from.x ~= point.x or from.y ~= point.y
end

---@param from? SPFRetailRecall
local function Record(from)
	ShortestPathForeverCharDB = ShortestPathForeverCharDB or {}
	if not from then
		-- Even a same-name rebind invalidates the old inn.
		ShortestPathForeverCharDB.retailBind = nil
	end
	local name = BindName()
	if not name or from and (name ~= from.name or not Standing()) then
		return
	end
	local x, y, z, map = UnitPosition("player")
	local point = { name = name, x = x, y = y, z = z, map = map, uiMapID = C_Map.GetBestMapForUnit("player") }
	if ns.RetailFlightRegion(point) and point.z and (not from or Displaced(from, point)) then
		ShortestPathForeverCharDB.retailBind = point
	end
end

-- A recall finishes standing still. Only follow it through the next world transfer
-- or into a rest area before the player starts moving, even briefly.
local frame = CreateFrame("Frame")
frame:RegisterEvent("HEARTHSTONE_BOUND")
frame:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
frame:RegisterEvent("PLAYER_LEAVING_WORLD")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("PLAYER_UPDATE_RESTING")
frame:RegisterEvent("PLAYER_STARTED_MOVING")
frame:RegisterEvent("PLAYER_MOUNT_DISPLAY_CHANGED")
frame:RegisterEvent("PLAYER_CONTROL_LOST")
frame:RegisterEvent("PLAYER_DEAD")
frame:SetScript("OnEvent", function(_, event, first, second, spell)
	local from = pending
	pending = nil
	if event == "HEARTHSTONE_BOUND" then
		Record()
	elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
		if bindSpells[Read(spell)] then
			Recall()
		end
	elseif from and event == "PLAYER_LEAVING_WORLD" and not from.loading then
		from.loading = true
		pending = from
	elseif from and event == "PLAYER_ENTERING_WORLD" then
		local login, reload = Read(first), Read(second)
		if from.loading and login == false and reload == false then
			Record(from)
		end
	elseif from and event == "PLAYER_UPDATE_RESTING" then
		if from.loading then
			pending = from
		elseif from.resting == false and Read(IsResting()) == true then
			Record(from)
		end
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
		local to = entry.to or entry.bind and bind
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
