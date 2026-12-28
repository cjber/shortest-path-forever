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
local hiddenSpell
env.canaccessvalue = function(v)
	return not rawequal(v, secret) and (not hiddenSpell or v ~= hiddenSpell)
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

local home = { map = 0, uiMapID = 84, x = -8800, y = 600, z = 30 }
local away = { map = 1, uiMapID = 85, x = 1600, y = -4400, z = 50 }
local position, resting, expire = home, false, nil
env.GetBindLocation, env.GetMinimapZoneText = value("Stormwind"), value("Stormwind")
env.C_Map = {
	GetBestMapForUnit = function()
		return position.uiMapID
	end,
}
env.UnitPosition = function()
	return position.x, position.y, position.z, position.map
end
env.IsResting = function()
	return resting
end
env.IsMounted, env.IsPlayerMoving, env.IsInInstance = value(false), value(false), value(false)
env.C_Timer = {
	After = function(_, callback)
		expire = callback
	end,
}
env.IsOutdoors = value(true)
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
local short = options({ map = 0, uiMapID = 84, x = -8200, y = 600, z = 30 })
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
home.z = secret
bind()
none("a same-name rebind with a restricted floor clears the old landing")
home.z = nil
bind()
none("missing inn floor")
home.z, env.GetMinimapZoneText = 30, value("Trade District")
bind()
assert(options().teleports[1], "the inn name need not match the minimap subzone")
env.GetMinimapZoneText, env.IsOutdoors = value("Stormwind"), value(false)
home.y = home.y + 1
bind()
local indoor = options().teleports[1]
assert(indoor and indoor.y == home.y, "the innkeeper can be indoors")
env.GetBindLocation = value("Dalaran")
none("changed inn")
env.GetBindLocation = value("Stormwind")
none("returning to the old name does not restore obsolete coordinates")
local phased = { map = 0, uiMapID = 18, x = 1947, y = -98, z = 30 }
position = phased
bind()
assert(not env.ShortestPathForeverCharDB.retailBind, "no bind in phased Tirisfal")

local function cast(spell, origin, unit)
	position, resting = origin or away, false
	frame:Emit("UNIT_SPELLCAST_SUCCEEDED", unit or "player", "cast", spell, 42)
end
local function arrive(point)
	position, resting = point or home, true
	frame:Emit("PLAYER_UPDATE_RESTING")
end
local function zone(login, reload)
	frame:Emit("PLAYER_LEAVING_WORLD")
	position = home
	frame:Emit("PLAYER_ENTERING_WORLD", login, reload)
end
local nearby = { map = home.map, uiMapID = home.uiMapID, x = home.x, y = home.y + 5, z = home.z }

cast(8690)
none("cast success alone gives no landing")
frame:Emit("PLAYER_LEAVING_WORLD")
assert(expire, "the Hearthstone starts a bounded wait")
expire()
arrive()
none("a rest change while loading is not a landing")
frame:Emit("PLAYER_ENTERING_WORLD", false, false)
local landed = assert(ns.Planner.Plan(options()), "the recall survives a long load").legs[1].teleport
assert(landed.bind and landed.x == home.x and landed.z == home.z, "first hearth across worlds teaches the planner")
env.ShortestPathForeverCharDB.retailBind = nil
cast(94719, nearby)
arrive()
local toyLanding = assert(options().teleports[1], "a hearth toy can land nearby without a loading screen")
assert(toyLanding.y == home.y)
arrive({ map = home.map, uiMapID = home.uiMapID, x = home.x, y = home.y - 5, z = home.z })
assert(options().teleports[1].y == home.y, "the first landing consumes the cast")
env.ShortestPathForeverCharDB.retailBind = nil
env.IsInInstance = value(true)
cast(556, {})
env.IsInInstance = value(false)
zone(false, false)
local recall = assert(options().teleports[1], "Astral Recall from a dungeon with no position")
assert(recall.x == home.x)
env.ShortestPathForeverCharDB.retailBind = nil

cast(8690, away, "party1")
zone(false, false)
none("another player's cast")
cast(mage)
zone(false, false)
none("a fixed teleport is not a recall")
hiddenSpell = 8690
cast(8690)
hiddenSpell = nil
zone(false, false)
none("an unreadable spell")
cast(8690)
zone(true, false)
none("login")
cast(8690)
zone(false, true)
none("reload")
cast(8690)
position = home
frame:Emit("PLAYER_ENTERING_WORLD", false, false)
none("world entry without leaving")
cast(8690, home)
zone(false, false)
none("world entry at the cast position")
cast(8690, {})
zone(false, false)
none("a missing origin outside an instance")
env.IsInInstance = value(true)
cast(8690, {})
zone(false, false)
none("a hidden origin without a confirmed dungeon exit")
env.IsInInstance = value(false)
cast(8690)
expire()
zone(false, false)
none("a later loading screen cannot revive a missed landing")
cast(8690)
arrive()
none("a rest change cannot establish a world transfer")
position, resting = nearby, true
frame:Emit("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", 8690)
arrive()
none("already resting when the cast finished")
cast(8690, nearby)
arrive(nearby)
arrive()
none("a rest change in place is not a teleport")
cast(8690, nearby)
position = home
frame:Emit("PLAYER_UPDATE_RESTING")
none("a rest notification without entering a rest area")
local interruptions = { "PLAYER_STARTED_MOVING", "PLAYER_MOUNT_DISPLAY_CHANGED", "PLAYER_CONTROL_LOST", "PLAYER_DEAD" }
for _, event in ipairs(interruptions) do
	cast(8690, nearby)
	frame:Emit(event)
	arrive()
	none(event .. " breaks the link to the cast")
end
env.IsMounted = value(true)
cast(8690)
env.IsMounted = value(false)
zone(false, false)
none("a mounted cast")
cast(8690, nearby)
env.IsPlayerMoving = value(secret)
arrive()
env.IsPlayerMoving = value(false)
none("cannot prove the player is still")
cast(8690)
cast(mage)
zone(false, false)
none("a succeeding teleport supersedes the recall")
cast(8690)
env.GetBindLocation = value("Dalaran")
zone(false, false)
none("changed bind during recall")
env.GetBindLocation = value("Stormwind")
cast(8690, nearby)
arrive(phased)
assert(not env.ShortestPathForeverCharDB.retailBind, "an unsupported arrival is never stored")
zone(false, false)
none("an unsupported arrival cannot be replaced by later travel")
cast(8690)
home.z = secret
zone(false, false)
home.z = 30
frame:Emit("PLAYER_ENTERING_WORLD", false, false)
none("an unreadable landing is discarded")
cast(8690)
position = nearby
bind()
zone(false, false)
assert(options().teleports[1].y == nearby.y, "a same-name rebind wins over a pending cast")
env.ShortestPathForeverCharDB.retailBind = nil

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
