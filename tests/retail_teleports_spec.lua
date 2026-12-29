local frame = {}
function frame:RegisterEvent(event)
	self[event] = true
end
function frame:RegisterUnitEvent(event, unit)
	self[event] = unit
end
function frame:Emit(event, ...)
	if self[event] and (self[event] == true or self[event] == (...)) then
		self:OnEvent(event, ...)
	end
end
function frame:SetScript(script, callback)
	self[script] = callback
end

local env = setmetatable({
	CreateFrame = function()
		return frame
	end,
}, { __index = _G })
local ns = { core = dofile("tests/forever_core.lua").load(env, "ForeverCore", { "Core/SafeCall.lua" }) }
for i, path in ipairs(dofile("tests/toc_fields.lua").load("ShortestPathForever.toc", "retail").files) do
	if i > 2 then
		setfenv(assert(loadfile(path)), env)("ShortestPathForever", ns)
	end
end

local secret = setmetatable({}, {
	__index = function()
		error("indexed a secret")
	end,
	__add = error,
	__mul = error,
	__lt = error,
})
local function value(v)
	return function()
		return v
	end
end
env.canaccessvalue = function(v)
	return not rawequal(v, secret)
end
local known, toys, usable = {}, {}, {}
local cooldown = { startTime = 0, duration = 0, modRate = 1, isEnabled = true, isActive = false }
env.GetTime = value(100)
env.UnitFactionGroup = value("Alliance")
env.C_SpellBook = {
	IsSpellKnown = function(id)
		return known[id]
	end,
}
env.C_Spell = {
	IsSpellUsable = function(id)
		return usable[id], usable[id] == false
	end,
	GetOverrideSpell = function(id)
		return id
	end,
	IsSpellDisabled = value(false),
	GetSpellCooldown = value(cooldown),
	GetSpellInfo = value({ castTime = 8000 }),
}
env.C_Item = {
	GetItemCount = value(0),
	IsUsableItem = function(item)
		return usable[item]
	end,
	GetItemNameByID = function(item)
		return item == 6948 and "Hearthstone" or "The Innkeeper's Daughter"
	end,
	GetItemCooldown = function()
		return 90, 60, true
	end,
}
env.PlayerHasToy = function(item)
	return toys[item]
end
env.C_ToyBox = {
	IsToyUsable = function(item)
		return usable[item]
	end,
}

local home = { map = 0, uiMapID = 84, x = -8800, y = 600 }
local away = { map = 1, uiMapID = 85, x = 1600, y = -4400 }
local position, resting, area = home, false, "Stormwind"
env.GetBindLocation = value("Stormwind")
env.GetSubZoneText = value("Trade District")
env.GetRealZoneText = function()
	return area
end
env.C_Map = {
	GetBestMapForUnit = function()
		return position.uiMapID
	end,
}
env.UnitPosition = function()
	return position.x, position.y, 0, position.map -- the client gives no height
end
env.IsResting = function()
	return resting
end
env.IsPlayerMoving = value(false)
ns.RetailFlightSpeed = value(30)
ns.Portals, ns.RetailPassages = {}, {}
local context, cache = ns.PlanContext, {}
local function options(from, to, policy)
	local opts = context.Options(from or away, to or home, policy)
	opts.cache = cache
	return opts
end
local function none(reason)
	assert(#options().teleports == 0, reason)
end
local function bind()
	assert(frame.HEARTHSTONE_BOUND)
	frame:OnEvent("HEARTHSTONE_BOUND")
end

local mage, dungeon = 224869, 159895
known[224871], usable[224871], usable[mage] = true, true, true
none("the Dalaran group portal does not teach the personal spell")
known[mage] = true
local dalaran = { map = 1220, uiMapID = 627, x = -830, y = 4380 }
local first = options(away, dalaran)
local plan = assert(ns.Planner.Plan(first), "fly onward from the Broken Isles mage landing")
assert(plan.legs[1].teleport.spell == mage and plan.legs[2].travel == "fly")
assert(context.Places(first.teleports)[1].id == mage)
assert(#context.Places(first.teleports, nil, "walking") == 0 and #options(nil, nil, "walking").teleports == 0)

known[mage] = nil
known[dungeon], usable[dungeon] = true, true
cooldown.startTime, cooldown.duration, cooldown.isActive = 99, 2, true
local frostfire = { map = 1116, uiMapID = 525, x = 7250, y = 4470 }
local path = options(away, frostfire)
local leg = assert(ns.Planner.Plan(path)).legs[1]
assert(leg.teleport.spell == dungeon and leg.wait == 1000 and leg.arrive == 114000, "wait, cast, load")
assert(path.teleportState[1] == 101 and path.teleportReady[1] == 101000)
cooldown.startTime, cooldown.duration, cooldown.isActive = 0, 0, false
local replan = options(away, frostfire)
assert(replan.teleports == path.teleports and ns.Planner.Plan(replan).legs[1].wait == 0)
assert(path.teleportReady[1] == 101000 and not ns.Planner.Plan(options(away, dalaran)), "no stale mage edge")
local close = options({ map = 1116, uiMapID = 525, x = 7850, y = 4470 }, frostfire)
close.teleportMinimumSavings = 10
assert(ns.Planner.Plan(close).legs[1].travel == "fly", "the spell must save the requested time")

cooldown.startTime, cooldown.duration, cooldown.isActive = 80, 10, true
none("active timer with a stale end")
cooldown.startTime, cooldown.duration, cooldown.isActive = 0, 0, false
cooldown.timeUntilEndOfStartRecovery = 2
assert(options().teleportReady[1] == 102000, "start recovery delays the cast")
cooldown.timeUntilEndOfStartRecovery = secret
none("secret recovery")
cooldown.timeUntilEndOfStartRecovery = nil
local override = env.C_Spell.GetOverrideSpell
env.C_Spell.GetOverrideSpell = value(224871)
none("a replacement spell has no proved destination")
env.C_Spell.GetOverrideSpell = override
env.C_Spell.IsSpellDisabled = value(true)
none("disabled spell")
env.C_Spell.IsSpellDisabled = value(false)
local region = ns.RetailFlightRegions[525]
ns.RetailFlightRegions[525] = nil
none("landing without a flight region")
ns.RetailFlightRegions[525] = region
env.C_Spell.GetSpellInfo = value(secret)
assert(options().teleports[1].cast == 10000, "use the pinned cast time when spell data is restricted")
env.C_Spell.GetSpellInfo = value({ castTime = 8000 })
known[dungeon] = secret
none("secret spellbook")
known[dungeon], usable[dungeon] = true, false
none("insufficient power")
usable[dungeon] = true
for field, bad in pairs({ isEnabled = false, startTime = secret, duration = secret, modRate = 2, isActive = true }) do
	local before = cooldown[field]
	cooldown[field] = bad
	none(field)
	cooldown[field] = before
end
env.C_Spell.GetSpellCooldown = value(secret)
none("secret cooldown structure")
env.C_Spell.GetSpellCooldown = value(nil)
none("cooldown unavailable")
env.C_Spell.GetSpellCooldown = value(cooldown)
env.GetTime = value(secret)
none("secret clock")
env.GetTime = value(100)
known[dungeon] = nil

local toy = 64488
toys[toy], usable[toy] = true, true
none("a name alone is not a bind")
bind()
local hearth = options()
local stone = assert(ns.Planner.Plan(hearth)).legs[1]
assert(stone.teleport.item == toy and stone.teleport.label == "The Innkeeper's Daughter" and stone.wait == 50000)
local toybox = env.C_ToyBox
env.C_ToyBox = nil
none("toy usability API unavailable")
env.C_ToyBox = toybox
toys[toy] = secret
none("secret collection")
toys[toy], usable[toy] = true, false
none("owned but unusable toy")
usable[toy] = true
local name = env.C_Item.GetItemNameByID
env.C_Item.GetItemNameByID = value(secret)
none("secret toy name")
env.C_Item.GetItemNameByID = name
toys[toy], usable[6948], env.C_Item.GetItemCount = nil, true, value(secret)
none("secret bag count")
env.C_Item.GetItemCount = value(1)
usable[6948] = false
none("owned but unusable stone")
usable[6948], toys[toy] = true, true
local both = options()
assert(#both.teleports == 1 and both.teleports[1].item == 6948, "one shared hearth cooldown")
env.C_Item.GetItemCooldown = function()
	return 0, 0, false
end
none("disabled item timer")
env.C_Item.GetItemCooldown = function()
	return secret, 60, true
end
none("secret item timer")
env.C_Item.GetItemCooldown = function()
	return 0, 0, true
end
local short = options({ map = 0, uiMapID = 84, x = -8200, y = 600 })
assert(ns.Planner.Plan(short).legs[1].travel == "fly", "hearth saves less than 20 seconds")
known[556], usable[556] = true, true
assert(#options().teleports == 2, "Astral Recall is independent")
local old = options().teleports
home.x = home.x + 10
bind()
assert(options().teleports[1].x == home.x and old[1].x ~= home.x, "a new bind replaces the cached landing")
local city = ns.RetailFlightRegions[84]
ns.RetailFlightRegions[84] = nil
none("a saved bind must still be flyable")
ns.RetailFlightRegions[84] = city
env.GetBindLocation = value(secret)
none("unreadable bind")
env.GetBindLocation = value("Stormwind")
env.GetBindLocation = value("Dalaran")
none("changed inn")
env.GetBindLocation = value("Stormwind")
none("returning to the old name does not restore obsolete coordinates")
local phased = { map = 0, uiMapID = 18, x = 1947, y = -98 }
position = phased
bind()
assert(not env.ShortestPathForeverCharDB.retailBind, "no bind in phased Tirisfal")

local db = env.ShortestPathForeverCharDB
local function cast(spell, origin, unit)
	frame:Emit("PLAYER_STARTED_MOVING") -- ends the case before
	db.retailBind = nil
	position, resting, area = origin or away, false, "Elsewhere"
	frame:Emit("UNIT_SPELLCAST_SUCCEEDED", unit or "player", "cast", spell)
end
local function arrive(event, point, zone, rested)
	position, resting, area = point or home, rested ~= false, zone or "Stormwind"
	frame:Emit(event or "PLAYER_ENTERING_WORLD")
end
local near = { map = home.map, uiMapID = home.uiMapID, x = home.x, y = home.y + 5 }

cast(8690)
none("a cast alone gives no landing")
arrive()
local landed = assert(ns.Planner.Plan(options()), "hearthing teaches the inn").legs[1].teleport
assert(landed.bind and landed.x == home.x and landed.y == home.y and not landed.z)
arrive(nil, near)
assert(options().teleports[1].y == home.y, "the first landing ends the wait")
for _, event in ipairs({ "PLAYER_UPDATE_RESTING", "ZONE_CHANGED", "ZONE_CHANGED_INDOORS", "ZONE_CHANGED_NEW_AREA" }) do
	cast(94719, near)
	arrive(event)
	assert(options().teleports[1].y == home.y, event)
end
cast(556, {})
arrive()
assert(options().teleports[1], "a dungeon hides where the recall was cast")
cast(8690)
frame:Emit("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 1459)
arrive()
assert(options().teleports[1], "another spell finishing does not lose the landing")
cast(8690)
arrive(nil, nil, "Elsewhere")
none("the area is not known yet")
arrive("ZONE_CHANGED_NEW_AREA")
assert(options().teleports[1], "a late area name still teaches the inn")

cast(8690)
arrive(nil, dalaran, "Dalaran")
none("a summons straight after the cast")
cast(8690)
arrive(nil, nil, nil, false)
none("not a rest area")
cast(8690, near)
arrive(nil, near)
none("still where the cast finished")
cast(8690)
frame:Emit("PLAYER_STARTED_MOVING")
arrive()
none("moving breaks the link to the cast")
cast(8690)
env.IsPlayerMoving = value(secret)
arrive()
env.IsPlayerMoving = value(false)
none("cannot prove the player is still")
cast(8690, nil, "party1")
arrive()
none("another player's cast")
cast(mage)
arrive()
none("a fixed teleport is not a recall")
cast(secret)
arrive()
none("an unreadable spell")
cast(8690)
arrive(nil, { map = secret, uiMapID = 84, x = secret, y = secret })
none("an unreadable landing")
cast(8690)
env.GetBindLocation = value("Dalaran")
arrive()
env.GetBindLocation = value("Stormwind")
none("the inn changed since the cast")
cast(8690)
arrive(nil, phased)
assert(not db.retailBind, "an unsupported landing is never stored")

local fixed = 0
for _, entry in ipairs(ns.Teleports) do
	if entry.to then
		assert(ns.RetailFlightRegion(entry.to), entry.spell)
		known[entry.spell], usable[entry.spell] = true, true
		fixed = fixed + 1
	end
end
assert(fixed == 17 and #options().teleports == fixed)
print("retail_teleports_spec: ok")
