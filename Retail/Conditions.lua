---@type string, SPFNamespace
local _, ns = ...

local ALLOW, DENY, UNKNOWN = "allowed", "denied", "unknown"

local function Answer(value)
	if not canaccessvalue(value) or type(value) ~= "boolean" then
		return UNKNOWN
	end
	return value and ALLOW or DENY
end

local function Number(value)
	return canaccessvalue(value) and type(value) == "number" and value >= 0 and value < math.huge
end

ns.RetailNumber = Number

local function HasBit(word, index)
	return Answer(math.floor(word / 2 ^ index) % 2 == 1)
end

local function Predicate(op, id, high)
	if op == "race" or op == "raceMask" then
		local _, _, race = UnitRace("player")
		if not Number(race) or race == 0 then
			return UNKNOWN
		end
		if op == "race" then
			return Answer(race == id)
		end
		local index = ns.RetailRaceBits[race]
		if not index then
			return UNKNOWN
		end
		return HasBit(index < 32 and id or high, index % 32)
	elseif op == "class" or op == "classMask" then
		local _, _, class = UnitClass("player")
		if not Number(class) or class == 0 then
			return UNKNOWN
		end
		if op == "class" then
			return Answer(class == id)
		end
		return HasBit(id, class - 1)
	elseif op == "faction" then
		local tag = UnitFactionGroup("player")
		if canaccessvalue(tag) and (tag == "Alliance" or tag == "Horde") then
			return Answer(tag == id)
		end
	elseif op == "level" then
		local level = UnitLevel("player")
		if Number(level) and level > 0 then
			return Answer(level >= id and (high == 0 or level <= high))
		end
	elseif op == "expansion" then
		local expansion = GetExpansionLevel()
		if Number(expansion) then
			return Answer(expansion >= id)
		end
	elseif op == "quest" then
		return Answer(C_QuestLog.IsQuestFlaggedCompleted(id))
	elseif op == "accountQuest" then
		return Answer(C_QuestLog.IsQuestFlaggedCompletedOnAccount(id))
	elseif op == "onQuest" then
		return Answer(C_QuestLog.IsOnQuest(id))
	elseif op == "failed" then
		return Answer(C_QuestLog.IsFailed(id))
	elseif op == "complete" then
		return Answer(C_QuestLog.IsComplete(id))
	elseif op == "questLine" then
		return Answer(C_QuestLine.IsComplete(id))
	elseif op == "spell" then
		return Answer(C_SpellBook.IsSpellKnown(id))
	elseif op == "aura" then
		-- A restricted lookup cannot prove absence, especially under NOT.
		if Answer(C_Secrets.ShouldSpellAuraBeSecret(id)) ~= DENY then
			return UNKNOWN
		end
		local aura = C_UnitAuras.GetPlayerAuraBySpellID(id)
		if canaccessvalue(aura) then
			if aura == nil then
				return DENY
			elseif type(aura) == "table" then
				return ALLOW
			end
		end
	end
	return UNKNOWN
end

local function Evaluate(term, active)
	if not term then
		return UNKNOWN
	end
	local op, id = term[1], term[2]
	if op == "true" then
		return ALLOW
	elseif op == "pc" then
		if id == 0 then
			return ALLOW
		end
		if not id or active[id] or not ns.RetailConditions then
			return UNKNOWN
		end
		active[id] = true
		local result = Evaluate(ns.RetailConditions[id], active)
		active[id] = nil
		return result
	elseif op == "not" then
		local result = Evaluate(id, active)
		if result == UNKNOWN then
			return UNKNOWN
		end
		return result == ALLOW and DENY or ALLOW
	elseif op == "consensus" then
		local result = Evaluate(id, active)
		for i = 3, #term do
			if Evaluate(term[i], active) ~= result then
				return UNKNOWN
			end
		end
		return result
	elseif op == "and" or op == "or" or op == "atLeast" then
		local first = op == "atLeast" and 3 or 2
		local needed = op == "and" and #term - 1 or op == "or" and 1 or id
		local unknown = 0
		for i = first, #term do
			local result = Evaluate(term[i], active)
			if result == ALLOW then
				needed = needed - 1
			elseif result == UNKNOWN then
				unknown = unknown + 1
			end
			if needed <= 0 then
				return ALLOW
			elseif needed > unknown + #term - i then
				return DENY
			end
		end
		return UNKNOWN
	end
	local ok, result = pcall(Predicate, op, id, term[3])
	return ok and result or UNKNOWN
end

function ns.RetailCondition(id)
	return Evaluate({ "pc", id }, {})
end

local function SamePlace(a, b)
	return a.map == b.map and a.x == b.x and a.y == b.y and a.z == b.z
end

local function Doorway(portal)
	local from = portal.from
	return table.concat({ from.map, from.x, from.y, from.z }, ":")
end

local function PortalStatus(portal)
	local edge, source, target = portal.condition, portal.from.condition, portal.to.condition
	if edge == source and edge == target and not (portal.from.visibility or portal.to.visibility) then
		return ns.RetailCondition(edge)
	end
	return Evaluate({
		"and",
		{ "pc", edge },
		{ "pc", source },
		{ "pc", target },
		{ "pc", portal.from.visibility or 0 },
		{ "pc", portal.to.visibility or 0 },
	}, {})
end

-- One doorway can hold several portals, and only the server knows which one takes the player. When more than one
-- landing is still possible, none of them can be promised.
function ns.RetailPortalStatuses(portals)
	local statuses, doorways = {}, {}
	for _, portal in ipairs(portals) do
		if ns.Path then
			ns.Path.Checkpoint()
		end
		local status = PortalStatus(portal)
		statuses[portal] = status
		if status ~= DENY and not portal.choice then
			local key = Doorway(portal)
			doorways[key] = doorways[key] or {}
			table.insert(doorways[key], portal)
		end
	end
	for _, rivals in pairs(doorways) do
		for _, portal in ipairs(rivals) do
			if not SamePlace(portal.to, rivals[1].to) then
				for _, rival in ipairs(rivals) do
					statuses[rival] = UNKNOWN
				end
				break
			end
		end
	end
	return statuses
end

-- Check only doors the flight graph can use, including every rival at those doors. This keeps
-- unrelated quest, spell and aura lookups out of each plan.
local source, transitions, candidates, offered
function ns.RetailPortals()
	if source ~= ns.Portals then
		local all, selected = {}, {}
		for id, portal in ipairs(ns.Portals) do
			ns.Path.Checkpoint()
			all[id] = portal
		end
		for _, passage in ipairs(ns.RetailPassages) do
			all[#all + 1] = passage
		end
		local doors = {}
		for _, portal in ipairs(all) do
			ns.Path.Checkpoint()
			if portal.from.waypoint and portal.to.waypoint then
				doors[Doorway(portal)] = true
			end
		end
		for _, portal in ipairs(all) do
			ns.Path.Checkpoint()
			if doors[Doorway(portal)] then
				selected[#selected + 1] = portal
			end
		end
		source, transitions, candidates, offered = ns.Portals, all, selected, {}
	end
	-- Preserve planner IDs and replace the immutable snapshot only when eligibility changes.
	local statuses = ns.RetailPortalStatuses(candidates)
	local current, changed = {}, false
	for id, portal in ipairs(transitions) do
		ns.Path.Checkpoint()
		if statuses[portal] == ALLOW and portal.from.waypoint and portal.to.waypoint then
			current[id] = portal
		end
		changed = changed or current[id] ~= offered[id]
	end
	if changed then
		offered = current
	end
	return offered
end
