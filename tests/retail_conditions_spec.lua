local secret = {}
local env = setmetatable({
	canaccessvalue = function(value)
		return not rawequal(value, secret)
	end,
}, { __index = _G })
local ns = { core = dofile("tests/forever_core.lua").load(env, "ForeverCore", { "Core/SafeCall.lua" }) }
for _, path in ipairs({ "Data/Retail/Conditions.lua", "Data/Retail/Portals.lua", "Retail/Conditions.lua" }) do
	setfenv(assert(loadfile(path)), env)("ShortestPathForever", ns)
end

local allowed, denied, unknown = "allowed", "denied", "unknown"
local yes, no, missing = { "true" }, { "not", { "true" } }, { "pc", 999999 }
local function check(expr, expected)
	ns.RetailConditions[-1] = expr
	local result = ns.RetailCondition(-1)
	assert(result == expected, expr[1] .. " expected " .. expected .. ", got " .. result)
end

assert(ns.RetailCondition(0) == allowed)
assert(ns.RetailCondition(nil) == unknown)
check(missing, unknown)
check({ "pc", -1 }, unknown)
check({ "not", missing }, unknown)
check({ "not", no }, allowed)
check({ "and", missing, no }, denied)
check({ "and", yes, missing }, unknown)
check({ "or", missing, yes }, allowed)
check({ "or", no, missing }, unknown)
check({ "not", { "or", no, { "and", yes, missing } } }, unknown)
check({ "atLeast", 2, yes, missing, no }, unknown)
check({ "atLeast", 2, yes, missing, yes }, allowed)
check({ "atLeast", 2, no, missing, no }, denied)
check({ "consensus", yes, no }, unknown)
check({ "consensus", yes, yes }, allowed)
check({ "unsupported" }, unknown)

local function value(x)
	return function()
		return x
	end
end

local function identity(id)
	return function()
		return nil, nil, id
	end
end

env.UnitRace = identity(34)
check({ "raceMask", 2048, 0 }, allowed)
env.UnitRace = identity(32)
check({ "raceMask", 2147483648, 0 }, allowed)
env.UnitRace = identity(95)
check({ "raceMask", 4294967295, 0 }, denied)
check({ "raceMask", 0, 1 }, allowed)
env.UnitRace = identity(999)
check({ "raceMask", 1, 0 }, unknown)
env.UnitClass = identity(7)
check({ "classMask", 64 }, allowed)
check({ "class", 5 }, denied)
env.UnitFactionGroup = value("Alliance")
check({ "faction", "Horde" }, denied)
assert(ns.RetailCondition(120899) == denied)
env.UnitLevel = value(90)
check({ "level", 90, 0 }, allowed)
check({ "level", 10, 89 }, denied)
env.C_QuestLog = {
	IsQuestFlaggedCompleted = value(false),
	IsQuestFlaggedCompletedOnAccount = value(true),
	IsOnQuest = value(true),
	IsComplete = value(false),
	IsFailed = value(false),
}
check({ "quest", 80321 }, denied)
check({ "accountQuest", 80321 }, allowed)
check({ "onQuest", 80321 }, allowed)
check({ "complete", 80321 }, denied)
check({ "spell", 3561 }, unknown)
env.C_SpellBook = {
	IsSpellKnown = function(id)
		return id == 3561
	end,
}
check({ "spell", 3561 }, allowed)
check({ "spell", 10059 }, denied)

env.UnitRace = identity(1)
env.C_QuestLine = { IsComplete = value(true) }
check({ "questLine", 1295 }, allowed)
env.C_QuestLine = nil
env.C_Secrets = { ShouldSpellAuraBeSecret = value(false) }
env.C_UnitAuras = { GetPlayerAuraBySpellID = value(nil) }
assert(ns.RetailCondition(123820) == allowed)
assert(ns.RetailCondition(123821) == denied)
assert(ns.RetailCondition(120900) == allowed)
for _, aura in ipairs({ 424143, 1213439 }) do
	env.C_UnitAuras.GetPlayerAuraBySpellID = function(id)
		if id == aura then
			return {}
		end
	end
	assert(ns.RetailCondition(123820) == denied)
end
env.C_UnitAuras.GetPlayerAuraBySpellID = value(nil)
env.C_Secrets.ShouldSpellAuraBeSecret = value(secret)
assert(ns.RetailCondition(123820) == unknown)
env.C_Secrets.ShouldSpellAuraBeSecret = value(true)
assert(ns.RetailCondition(123820) == unknown)
assert(ns.RetailCondition(123821) == denied)
env.C_Secrets.ShouldSpellAuraBeSecret = value(false)
env.C_UnitAuras.GetPlayerAuraBySpellID = value(secret)
assert(ns.RetailCondition(123820) == unknown)
env.C_UnitAuras.GetPlayerAuraBySpellID = error
assert(ns.RetailCondition(123820) == unknown)
env.UnitRace = identity(secret)
env.UnitLevel = value(secret)
env.UnitFactionGroup = value(secret)
env.C_QuestLog.IsQuestFlaggedCompleted = value(secret)
env.C_SpellBook.IsSpellKnown = value(secret)
check({ "raceMask", 1, 0 }, unknown)
check({ "level", 70, 0 }, unknown)
check({ "faction", "Horde" }, unknown)
check({ "not", { "quest", 1 } }, unknown)
check({ "spell", 1 }, unknown)
ns.RetailConditions[-1] = nil
env.UnitFactionGroup = value("Alliance")
local function place(x, condition)
	return { map = 0, x = x, y = 0, z = 0, condition = condition or 0 }
end
local function doorway(x, condition, choice)
	return { condition = 0, from = place(0, condition), to = place(x), choice = choice }
end
local function statuses(...)
	local result, list = ns.RetailPortalStatuses({ ... }), {}
	for i, portal in ipairs({ ... }) do
		list[i] = result[portal]
	end
	return table.concat(list, " ")
end
local gated = { condition = 0, from = place(0), to = place(1, 999999) }
assert(statuses(gated) == "unknown")
gated.from.condition = 120899
assert(statuses(gated) == "denied")
assert(statuses(doorway(1), doorway(1)) == "allowed allowed", "the same landing is no conflict")
assert(statuses(doorway(1), doorway(2)) == "unknown unknown", "two possible landings promise neither")
assert(statuses(doorway(1), doorway(2, 999999)) == "unknown unknown", "an unread rival still counts")
assert(statuses(doorway(1), doorway(2, 120899)) == "allowed denied", "a denied rival does not")
assert(statuses(doorway(1, 0, true), doorway(2, 0, true)) == "allowed allowed", "the player picks at a console")

-- CampaignXQuestLine -> QuestLineXQuest for campaigns 312 and 270. Other completion history is unavailable.
local done = {}
for _, id in ipairs({ 78713, 78716, 78529, 80321, 81930, 84022, 86549, 86510, 86899, 86897, 86898, 91084 }) do
	done[id] = true
end
local function completed(id)
	return done[id]
end
env.C_QuestLog = {
	IsQuestFlaggedCompleted = completed,
	IsQuestFlaggedCompletedOnAccount = completed,
	IsOnQuest = value(false),
	IsFailed = value(false),
	IsComplete = value(false),
}
env.UnitClass = identity(nil)
env.UnitLevel = value(90)
env.GetExpansionLevel = value(11)
env.C_UnitAuras.GetPlayerAuraBySpellID = value(nil)

local function profile(faction, race, expectedAllowed, expectedDenied, expectedUnknown)
	env.UnitFactionGroup = value(faction)
	env.UnitRace = identity(race)
	local counts = { allowed = 0, denied = 0, unknown = 0 }
	local read, byEdge, seen = ns.RetailPortalStatuses(ns.Portals), {}, {}
	for _, edge in ipairs(ns.Portals) do
		local way = edge.edge .. ":" .. edge.from.map .. ":" .. edge.from.x
		assert(not seen[way])
		seen[way] = true
		local status = read[edge]
		counts[status] = counts[status] + 1
		byEdge[edge.edge] = byEdge[edge.edge] or status
		if status == unknown and arg and arg[1] == "--report" then
			print(faction, edge.edge, edge.from.condition, edge.condition, edge.to.condition)
		end
	end
	print(faction, "allowed", counts.allowed, "denied", counts.denied, "unknown", counts.unknown)
	assert(counts.allowed == expectedAllowed and counts.denied == expectedDenied and counts.unknown == expectedUnknown)
	return byEdge
end

local alliance = profile("Alliance", 1, 79, 75, 68)
local horde = profile("Horde", 2, 68, 78, 76)
for _, id in ipairs({ 265, 267 }) do
	assert(alliance[id] == allowed and horde[id] == denied)
end
for _, id in ipairs({ 264, 266 }) do
	assert(horde[id] == allowed and alliance[id] == denied)
end
for _, id in ipairs({ 350, 351 }) do
	assert(horde[id] == allowed and alliance[id] == denied)
end
for _, id in ipairs({ 353, 354 }) do
	assert(alliance[id] == allowed and horde[id] == denied)
end
assert(alliance[362] == nil, "the Demon Hunter hall has no class gate in the data")
assert(alliance[367] == denied and alliance[378] == allowed)
env.C_QuestLog.IsQuestFlaggedCompleted = function(id)
	return id ~= 86510 and completed(id)
end
local function rivals(first, second, message)
	env.UnitFactionGroup = value("Alliance")
	env.UnitRace = identity(1)
	local read, count = ns.RetailPortalStatuses(ns.Portals), 0
	for _, edge in ipairs(ns.Portals) do
		if edge.edge == first or edge.edge == second then
			count = count + 1
			assert(read[edge] == unknown, message)
		end
	end
	assert(count == 2)
end
rivals(367, 378, "finished on the account but not on this character, either landing is possible")
done[35884], done[34586] = true, true
rivals(57, 59, "the Dark Portal can lead to Ashran or Shadowmoon Valley")
print("retail_conditions_spec: ok")
