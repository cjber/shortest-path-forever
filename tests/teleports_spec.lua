local ns = {}
assert(loadfile("Data/Teleports.lua"))("ShortestPathForever", ns)

local bySpell, byItem, seen = {}, {}, {}
for _, teleport in ipairs(ns.Teleports) do
	local key = teleport.spell .. ":" .. (teleport.item or "")
	assert(not seen[key], "one entry per spell and item")
	assert(teleport.cast > 0, "every teleport has a cast time")
	assert((teleport.bind == true) ~= (teleport.to ~= nil), "a teleport lands at the bind point or a sourced place")
	seen[key] = true
	if teleport.item then
		byItem[teleport.item] = teleport
	else
		bySpell[teleport.spell] = teleport
	end
end

-- UiMapAssignment 1450 (Moonglade) and 1453 (Stormwind City) bounds at build 1.60.1.69913.
local function within(point, map, minX, maxX, minY, maxY)
	return point.map == map and point.x >= minX and point.x <= maxX and point.y >= minY and point.y <= maxY
end
assert(within(bySpell[18960].to, 1, 6952.08, 8491.67, -3689.58, -1381.25), "Teleport: Moonglade lands in Moonglade")
assert(not bySpell[18960].reagents, "Teleport: Moonglade needs no reagent")
assert(within(bySpell[3561].to, 0, -9154.17, -7995.83, -14.58, 1722.92), "Teleport: Stormwind lands in Stormwind")
assert(bySpell[3561].reagents[17031] == 1, "mage teleports use a Rune of Teleportation")
assert(byItem[6948].spell == 8690 and byItem[6948].bind, "the Hearthstone returns you to your bind point")
assert(bySpell[556].bind and not bySpell[556].item, "Astral Recall is a shaman spell to the bind point")
assert(not bySpell[1297659], "Teleport: Dalaran has no sourced destination")
-- Engineering devices at their documented landings. Forever gives the newer variants a trinket slot.
local everlook = assert(byItem[18984], "Dimensional Ripper - Everlook is a teleport item")
assert(everlook.spell == 23442 and within(everlook.to, 1, 3800, 8533, -7417, -317), "it lands in Winterspring")
local gadgetzan = assert(byItem[18986], "Ultrasafe Transporter: Gadgetzan is a teleport item")
assert(gadgetzan.spell == 23453 and within(gadgetzan.to, 1, -10475, -5875, -7119, -219), "it lands in Tanaris")
assert(within(byItem[260820].to, 1, 6755, 6756, -4659, -4658), "the SAF-T ripper reuses the Everlook landing")
assert(within(byItem[260819].to, 1, -7110, -7109, -3826, -3825), "the EZ-Thro transporter reuses the Gadgetzan landing")
assert(not everlook.requiresEquip and not gadgetzan.requiresEquip, "the original devices work from the bags")
assert(byItem[260820].requiresEquip and byItem[260819].requiresEquip, "the new variants occupy a trinket slot")
assert(not byItem[260821] and not byItem[260823], "both Mount Hyjal devices lack a sourced landing")

-- The planner: a teleport is an edge from where you stand, its remaining cooldown a wait.
assert(loadfile("Transport/Model.lua"))("ShortestPathForever", ns)
assert(loadfile("Routing/Savings.lua"))("ShortestPathForever", ns)
assert(loadfile("Routing/PlanBounds.lua"))("ShortestPathForever", ns)
assert(loadfile("Routing/LabelHeap.lua"))("ShortestPathForever", ns)
assert(loadfile("Routing/PlannerWalks.lua"))("ShortestPathForever", ns)
assert(loadfile("Routing/Planner.lua"))("ShortestPathForever", ns)
assert(loadfile("Routing/LegPoints.lua"))("ShortestPathForever", ns)
local Plan = ns.Planner.Plan

-- 7000 yards on foot is 1000 s; the hearth lands 70 yards short of the goal (10 s) after a 10 s cast and a loading
-- screen.
local hearths =
	{ { map = 1, x = 6930, y = 0, spell = 8690, item = 6948, bind = true, cast = 10000, label = "Goldshire" } }
local function trip(ready, cache, minimum)
	return Plan({
		cache = cache,
		from = { map = 1, x = 0, y = 0 },
		to = { map = 1, x = 7000, y = 0 },
		now = 1000,
		walkSpeed = 7,
		teleports = hearths,
		teleportReady = ready and { ready } or nil,
		hearthMinimumSavings = minimum,
	})
end

local hearthed = trip(1000)
assert(#hearthed.legs == 2 and hearthed.legs[1].mode == "teleport", "the hearth beats a long walk")
local cast = hearthed.legs[1]
assert(cast.teleport.item == 6948 and cast.wait == 0 and cast.arrive == 16000 and cast.ready == 1000)
assert(cast.to.kind == "teleport" and cast.to.label == "Goldshire")
assert(hearthed.legs[2].mode == "walk" and hearthed.legs[2].from == cast.to, "walk on from where it lands")
assert(ns.Planner.LegPoints(cast, {})[1].jump, "no line is drawn across the world")

local waited = trip(1000 + 300000)
assert(waited.legs[1].mode == "teleport" and waited.legs[1].wait == 300000, "a cooldown shorter than the walk waits")
assert(trip(1000 + 2000000).legs[1].mode == "walk", "a cooldown longer than the walk is ignored")
assert(trip(nil).legs[1].mode == "walk", "a teleport that cannot be cast is ignored")

-- The same topology serves a new cooldown: readiness is per plan, never a rebuild.
local cache = {}
assert(trip(1000, cache).legs[1].mode == "teleport")
local topology = cache.topology
assert(trip(1000 + 2000000, cache).legs[1].mode == "walk" and cache.topology == topology)
assert(trip(1000, cache).legs[1].mode == "teleport" and cache.topology == topology)
assert(trip(1000, cache, 975).legs[1].mode == "teleport", "saving exactly the threshold allows Hearthstone")
assert(trip(1000, cache, 976).legs[1].mode == "walk", "a smaller saving preserves Hearthstone")
assert(cache.topology == topology, "the non-hearth comparison reuses topology")
assert(trip(301000, cache, 675).legs[1].mode == "teleport", "the threshold includes cooldown waiting")
assert(trip(301000, cache, 676).legs[1].mode == "walk", "cooldown can push savings below the threshold")
local alternatives = Plan({
	from = { map = 1, x = 0, y = 0 },
	to = { map = 1, x = 7000, y = 0 },
	now = 0,
	walkSpeed = 7,
	teleports = { hearths[1], { map = 1, x = 7000, y = 0, spell = 3566, cast = 30000 } },
	teleportReady = { 0, 0 },
	hearthMinimumSavings = 11,
})
assert(alternatives.legs[1].teleport.spell == 3566, "class teleports remain an alternative to Hearthstone")
assert(alternatives.arrive == 35000, "no invented savings penalty enters the ETA")
local function rune(minimum)
	return Plan({
		from = { map = 1, x = 0, y = 0 },
		to = { map = 1, x = 7000, y = 0 },
		now = 0,
		walkSpeed = 7,
		teleports = { { map = 1, x = 6930, y = 0, spell = 3561, cast = 10000 } },
		teleportReady = { 0 },
		teleportMinimumSavings = minimum,
	})
end
assert(rune(975).legs[1].mode == "teleport", "saving exactly the teleport threshold allows it")
assert(rune(976).legs[1].mode == "walk", "a smaller saving keeps the rune")
assert(rune(0).legs[1].mode == "teleport", "no minimum by default")
local function runeOrHearth(teleportMinimum, hearthMinimum)
	return Plan({
		from = { map = 1, x = 0, y = 0 },
		to = { map = 1, x = 7000, y = 0 },
		now = 0,
		walkSpeed = 7,
		teleports = {
			{ map = 1, x = 6930, y = 0, spell = 8690, item = 6948, bind = true, cast = 10000 },
			{ map = 1, x = 7000, y = 0, spell = 3566, cast = 10000 },
		},
		teleportReady = { 0, 0 },
		teleportMinimumSavings = teleportMinimum,
		hearthMinimumSavings = hearthMinimum,
	})
end
assert(runeOrHearth(11).legs[1].teleport.spell == 8690, "a teleport saving too little over the hearth gives way to it")
assert(runeOrHearth(11, 980).legs[1].mode == "walk", "the hearth it gives way to still meets its own minimum")
-- Astral Recall is a bind teleport with no Hearthstone item, so it follows the Hearthstone's minimum and switch.
local function recall(minimum, withoutHearth)
	return Plan({
		from = { map = 1, x = 0, y = 0 },
		to = { map = 1, x = 7000, y = 0 },
		now = 1000,
		walkSpeed = 7,
		teleports = { { map = 1, x = 6930, y = 0, spell = 556, bind = true, cast = 10000 } },
		teleportReady = { 1000 },
		hearthMinimumSavings = minimum,
		withoutHearth = withoutHearth,
	})
end
assert(recall(975).legs[1].teleport.spell == 556, "Astral Recall is held to the Hearthstone minimum")
assert(recall(976).legs[1].mode == "walk", "Astral Recall saving less than the Hearthstone minimum is dropped")
assert(recall(0, true).legs[1].mode == "walk", "the Hearthstone switch keeps Astral Recall out too")
-- A teleport landing 7000 yards past the goal arrives just after the 1000 s walk, inside the margin a ride gets
-- over a long walk; it saves nothing, so with a minimum it never stands in for the ride.
local function overshoot(minimum)
	return Plan({
		from = { map = 1, x = 0, y = 0 },
		to = { map = 1, x = 7000, y = 0 },
		now = 0,
		walkSpeed = 7,
		teleports = { { map = 1, x = 14000, y = 0, spell = 3561, cast = 10000 } },
		teleportReady = { 0 },
		teleportMinimumSavings = minimum,
	})
end
local slower = overshoot(60)
assert(#slower.legs == 1 and slower.legs[1].mode == "walk", "a slower teleport never replaces a long walk")
-- A new set of destinations (a new bind point) is a new topology.
hearths = { { map = 1, x = -700, y = 0, spell = 8690, item = 6948, bind = true, cast = 10000 } }
assert(trip(1000, cache).legs[1].mode == "walk" and cache.topology ~= topology)

-- A teleport adds the loading screen, whatever the continent.
local far = Plan({
	from = { map = 0, x = 0, y = 0 },
	to = { map = 1, x = 7000, y = 0 },
	now = 0,
	teleports = { { map = 1, x = 7000, y = 0, spell = 3566, cast = 10000 } },
	teleportReady = { 0 },
})
assert(#far.legs == 1 and far.legs[1].arrive == 15000)
local onlyHearth = Plan({
	from = { map = 0, x = 0, y = 0 },
	to = { map = 1, x = 7000, y = 0 },
	now = 0,
	teleports = { { map = 1, x = 7000, y = 0, spell = 8690, item = 6948, bind = true, cast = 10000 } },
	teleportReady = { 0 },
	hearthMinimumSavings = 600,
})
assert(onlyHearth and onlyHearth.arrive == 15000, "retain Hearthstone when no alternative reaches the destination")

-- What this character can cast, read from the client.
do
	local secret = {}
	local items, spells, cooldowns, itemCooldowns, casts, usable = {}, {}, {}, {}, {}, {}
	local equipped, itemUsable = {}, {}
	local bindName, position, onEvent = "Goldshire", { 10, 20, 30, 0 }, nil
	local registered, clock, travelTick, wakes, reads = {}, 100, nil, 0, 0
	-- One second on the travel clock, as Core's ticker samples it.
	local function tick()
		clock = clock + 1
		travelTick()
	end
	local runtime = { db = { teleports = true, useHearthstone = true }, charDB = {}, Teleports = ns.Teleports }
	runtime.Init = function(fn)
		fn()
	end
	-- Journey.lua's own: no height.
	runtime.JourneyPosition = function()
		return position[1], position[2], nil, position[4]
	end
	runtime.OnTravelTick = function(fn)
		travelTick = fn
	end
	runtime.WakeTravel = function()
		wakes = wakes + 1
	end
	local env = setmetatable({
		C_Item = {
			GetItemCount = function(id)
				reads = reads + 1
				return items[id] or 0
			end,
			IsUsableItem = function(id)
				return itemUsable[id] ~= false
			end,
			IsEquippedItem = function(id)
				return equipped[id] or false
			end,
			GetItemCooldown = function(id)
				reads = reads + 1
				return unpack(itemCooldowns[id] or { 0, 0, true })
			end,
		},
		C_SpellBook = {
			IsSpellKnown = function(id)
				reads = reads + 1
				return spells[id] or false
			end,
		},
		C_Spell = {
			-- A known spell is castable unless the test says the client refuses it; a teleport's reagent is the
			-- client's own requirement, so no count here can change the answer.
			IsSpellUsable = function(id)
				reads = reads + 1
				return usable[id] ~= false
			end,
			GetSpellInfo = function(id)
				return casts[id] and { castTime = casts[id] }
			end,
			GetSpellCooldown = function(id)
				reads = reads + 1
				return cooldowns[id] or { startTime = 0, duration = 0 }
			end,
		},
		GetBindLocation = function()
			return bindName
		end,
		GetTime = function()
			return clock
		end,
		canaccessvalue = function(value)
			return value ~= secret
		end,
		CreateFrame = function()
			return {
				RegisterEvent = function(_, event)
					registered[event] = true
				end,
				RegisterUnitEvent = function(_, event, unit)
					assert(unit == "player")
					registered[event] = true
				end,
				SetScript = function(_, _, fn)
					onEvent = fn
				end,
			}
		end,
	}, { __index = _G })
	setfenv(assert(loadfile("Transport/Teleports.lua")), env)("ShortestPathForever", runtime)
	local Usable = runtime.UsableTeleports
	-- The client changed what the teleports read: the event it fires for that.
	local function changed(event)
		assert(registered[event], event .. " is watched")
		onEvent(nil, event)
	end

	local places, ready = Usable(5000)
	assert(#places == 0 and next(ready) == nil, "nothing known, nothing usable")

	spells[3561] = true
	reads = 0
	assert(#Usable(5000) == 0 and reads == 0, "a replan between events asks the client nothing")
	usable[3561] = false
	changed("SPELLS_CHANGED")
	places, ready = Usable(5000)
	assert(#places == 1 and places[1].spell == 3561 and places[1].map == 0, "a known teleport is a place")
	assert(not ready[1], "the client says it cannot be cast")
	-- Reagent economy on (#1501): no rune in the bags, and the client still says the teleport is castable.
	usable[3561] = true
	changed("SPELL_UPDATE_USABLE")
	local same
	same, ready = Usable(5000)
	assert(items[17031] == nil, "no rune is in the bags")
	assert(same == places and ready[1] == 5000, "the client's answer, not a reagent count, makes it ready")
	cooldowns[3561] = { startTime = 90, duration = 60 }
	changed("SPELL_UPDATE_COOLDOWN")
	assert(select(2, Usable(5000))[1] == 55000, "the cooldown left delays it")
	-- The cooldown it read ends at 150: then it reads again, with no event.
	clock, cooldowns[3561] = 150, { startTime = 150, duration = 30 }
	assert(select(2, Usable(5000))[1] == 35000, "a cooldown that ran out is read again")
	clock = 100
	cooldowns[3561] = { startTime = secret, duration = secret }
	changed("SPELL_UPDATE_COOLDOWN")
	assert(not select(2, Usable(5000))[1], "a secret cooldown is never guessed")
	cooldowns[3561] = { startTime = 0, duration = 0 }
	assert(select(2, Usable(5000))[1] == 5000, "nor kept: the next read asks again")
	cooldowns[3561], spells[3561] = nil, nil
	-- The cast time is the client's own where it reports one, and the shipped one where it does not.
	assert(places[1].cast == 10000, "the shipped cast time")
	casts[3562], spells[3562] = 8500, true
	changed("SPELLS_CHANGED")
	assert(Usable(5000)[1].cast == 8500, "the client's cast time")
	casts[3562] = secret
	spells[3561] = true
	changed("SPELLS_CHANGED")
	places = Usable(5000)
	assert(places[2].spell == 3562 and places[2].cast == 10000, "a secret cast time is never used")
	casts[3562], spells[3561], spells[3562] = nil, nil, nil

	items[6948] = 1
	changed("SPELLS_CHANGED")
	changed("BAG_UPDATE_DELAYED")
	assert(#Usable(5000) == 0, "no hearth before a bind point is recorded")
	onEvent(nil, "HEARTHSTONE_BOUND")
	local bind = runtime.charDB.bind
	assert(bind.name == "Goldshire" and bind.map == 0 and bind.x == 10 and bind.y == 20 and bind.z == nil)
	places, ready = Usable(5000)
	assert(#places == 1 and places[1].item == 6948 and places[1].x == 10 and places[1].label == "Goldshire")
	assert(ready[1] == 5000)
	runtime.db.teleports, runtime.db.useHearthstone, runtime.db.engineeringTeleports = false, false, false
	assert(#Usable(5000) == 0 and next((select(2, Usable(5000)))) == nil, "every switch off hides every teleport")
	runtime.db.teleports, runtime.db.useHearthstone, runtime.db.engineeringTeleports = true, true, true
	assert(Usable(5000) == places, "and on again, the same places")
	-- The two switches are independent, and Astral Recall follows the Hearthstone's.
	runtime.db.teleports = false
	local kept = Usable(5000)
	assert(#kept == 1 and kept[1].item == 6948, "class teleports off leaves the Hearthstone")
	spells[3561], spells[556], items[17031] = true, true, 1
	changed("SPELLS_CHANGED")
	runtime.db.useHearthstone = false
	kept = Usable(5000)
	assert(#kept == 0, "both switches off hide every teleport")
	runtime.db.useHearthstone = true
	kept = Usable(5000)
	assert(
		#kept == 2 and kept[1].spell == 556 and kept[2].item == 6948,
		"Astral Recall and the Hearthstone follow the Hearthstone switch with class teleports off"
	)
	runtime.db.teleports = true
	assert(#Usable(5000) == 3, "class teleports stay on")
	spells[3561], spells[556], items[17031] = nil, nil, nil
	-- The original Everlook device works from the bags in Forever.
	items[18984] = 1
	changed("BAG_UPDATE_DELAYED")
	local engineering, originalReady = Usable(5000)
	assert(#engineering == 2 and engineering[2].spell == 23442 and engineering[2].item == 18984)
	assert(engineering[2].x == 6755.33 and engineering[2].y == -4658.09, "the Everlook landing")
	assert(originalReady[2] == 5000 and not engineering[2].equip, "use the original ripper from the bags")
	-- The item requirement is the client's call, even while the item is owned.
	itemUsable[18984] = false
	changed("SKILL_LINES_CHANGED")
	assert(select(2, Usable(5000))[2] == nil, "a refused item has no departure")
	itemUsable[18984] = true
	-- Both devices cast the same spell. The SAF-T ripper must be equipped and each has its own cooldown.
	items[260820] = 1
	changed("BAG_UPDATE_DELAYED")
	local both, bagReady = Usable(5000)
	assert(#both == 3 and both[2].item == 18984 and both[3].item == 260820, "both rippers stand")
	assert(both[3].equip and bagReady[3] == 35000, "equipping the SAF-T ripper costs 30 seconds")
	assert(loadfile("Locales/enUS.lua"))("ShortestPathForever", runtime)
	env.C_Item.GetItemNameByID = function()
		return "SAF-T Emergency Ripper"
	end
	env.C_Item.GetItemIconByID = function()
		return 134400
	end
	setfenv(assert(loadfile("Journey/JourneySteps.lua")), env)("ShortestPathForever", runtime)
	assert(runtime.TeleportAction(both[3]) == "Equip SAF-T Emergency Ripper, then use it when ready")
	itemCooldowns[18984], itemCooldowns[260820] = { 50, 600, true }, { 85, 35, true }
	changed("BAG_UPDATE_COOLDOWN")
	local _, bothReady = Usable(5000)
	assert(bothReady[2] == 555000 and bothReady[3] == 35000, "the equip and item cooldowns overlap")
	itemCooldowns[260820] = { 85, 60, true }
	changed("BAG_UPDATE_COOLDOWN")
	assert(select(2, Usable(5000))[3] == 50000, "a longer item cooldown still sets the wait")
	equipped[260820], itemCooldowns[260820] = true, nil
	changed("PLAYER_EQUIPMENT_CHANGED")
	local worn, wornReady = Usable(5000)
	assert(not worn[3].equip and wornReady[3] == 5000, "an equipped ripper can be used once its cooldown ends")
	assert(runtime.TeleportAction(worn[3]) == "Use SAF-T Emergency Ripper")
	itemUsable[260820] = false
	changed("SKILL_LINES_CHANGED")
	assert(select(2, Usable(5000))[3] == nil, "equipped items must still pass the client's usability check")
	itemUsable[260820] = true
	spells[3561] = true
	changed("SPELLS_CHANGED")
	runtime.db.engineeringTeleports = false
	local withoutEngineering = Usable(5000)
	assert(#withoutEngineering == 2 and withoutEngineering[1].spell == 3561, "keep class teleports and Hearthstone")
	runtime.db.engineeringTeleports = true
	assert(#Usable(5000) == 4, "turning the setting back on restores both items")
	itemCooldowns[18984], items[18984], items[260820], spells[3561] = nil, nil, nil, nil
	changed("BAG_UPDATE_DELAYED")
	assert(#Usable(5000) == 1, "items no longer owned are not offered")
	itemCooldowns[6948] = { 50, 3600, true }
	changed("SPELLS_CHANGED")
	changed("BAG_UPDATE_COOLDOWN")
	assert(select(2, Usable(5000))[1] == 5000 + 3550000, "the hearth's own cooldown")
	-- A cooldown that ended, and the global cooldown a cast leaves, are not this teleport's cooldown.
	local function cooldownReads()
		changed("BAG_UPDATE_COOLDOWN")
		local _, readyNow, state = Usable(5000)
		return readyNow, state
	end
	itemCooldowns[6948] = { 50, 600, true }
	local itemReady, itemState = cooldownReads()
	assert(itemReady[1] == 5000 + 550000, "a real cooldown reports the seconds left")
	assert(itemState[1] == 650, "a real cooldown reports its deadline")
	itemCooldowns[6948] = { 99, 1.5, true }
	itemReady, itemState = cooldownReads()
	assert(itemReady[1] == 5000 and itemState[1] == 0, "a global-cooldown-length cooldown is no cooldown")
	itemCooldowns[6948] = { 50, 40, true }
	itemReady, itemState = cooldownReads()
	assert(itemReady[1] == 5000 and itemState[1] == 0, "a cooldown that ended is no cooldown")
	itemCooldowns[6948] = { secret, secret, true }
	local _, readyNow = cooldownReads()
	assert(readyNow[1] == nil, "a secret cooldown reports nothing")
	bindName = "Razor Hill"
	assert(#Usable(5000) == 0, "bound elsewhere since: no bind teleport")
	position = {}
	onEvent(nil, "HEARTHSTONE_BOUND")
	assert(runtime.charDB.bind == nil, "no position, no bind point")

	-- A new install never saw the rebind: the Hearthstone's landing is the bind point.
	assert(registered.UNIT_SPELLCAST_SUCCEEDED and registered.PLAYER_ENTERING_WORLD and registered.HEARTHSTONE_BOUND)
	local function castBind(spell)
		onEvent(nil, "UNIT_SPELLCAST_SUCCEEDED", "player", "cast", spell)
	end
	bindName, position = "Razor Hill", { 100, 100, nil, 1 }
	castBind(8690)
	assert(wakes == 1, "the cast wakes the travel clock")
	assert(runtime.charDB.bind == nil, "not landed yet")
	tick()
	assert(runtime.charDB.bind == nil, "still where it was cast")
	position = { 3000, 900, nil, 1 }
	tick()
	bind = runtime.charDB.bind
	assert(bind and bind.name == "Razor Hill" and bind.map == 1 and bind.x == 3000 and bind.y == 900)
	assert(#Usable(5000) == 1 and Usable(5000)[1].x == 3000, "the hearth goes where it landed")
	position = { 3000, 1500, nil, 1 }
	tick()
	assert(runtime.charDB.bind.y == 900, "landed: later moves are not landings")

	-- Hearthing home again keeps the inn already known; a few yards off is the same place.
	castBind(8690)
	position = { 3010, 905, nil, 1 }
	onEvent(nil, "PLAYER_ENTERING_WORLD")
	assert(runtime.charDB.bind == bind, "the same inn stands")

	-- Walking or riding away is no landing, however far it goes in the minute.
	runtime.charDB.bind = nil
	position = { 0, 0, nil, 1 }
	castBind(8690)
	for step = 1, 70 do
		position = { step * 14, 0, nil, 1 }
		tick()
	end
	assert(runtime.charDB.bind == nil, "a mount's pace is never a jump")

	-- Another continent: the loading screen's end finds the landing, however long it took.
	position = { 300, 900, nil, 1 }
	castBind(556)
	clock = clock + 300
	position = { 300, 900, nil, 0 }
	onEvent(nil, "PLAYER_ENTERING_WORLD")
	assert(runtime.charDB.bind and runtime.charDB.bind.map == 0, "Astral Recall to another continent")

	-- Out of an instance, which has no position: the first position outside.
	runtime.charDB.bind = nil
	position = {}
	castBind(8690)
	tick()
	position = { 500, 500, nil, 0 }
	onEvent(nil, "PLAYER_ENTERING_WORLD")
	assert(runtime.charDB.bind and runtime.charDB.bind.x == 500, "hearthing out of a dungeon")

	-- A secret bind name waits for the next look rather than giving up.
	runtime.charDB.bind = nil
	position = { 500, 500, nil, 0 }
	castBind(8690)
	bindName, position = secret, { 4000, 500, nil, 0 }
	tick()
	assert(runtime.charDB.bind == nil, "a secret name is never guessed")
	bindName = "Razor Hill"
	tick()
	assert(runtime.charDB.bind and runtime.charDB.bind.x == 4000, "and the next look finds it")

	-- Other spells, a bind point renamed meanwhile and a landing that never comes record nothing.
	runtime.charDB.bind = nil
	local wakesBefore = wakes
	castBind(3561)
	castBind(secret)
	assert(wakes == wakesBefore, "not a bind teleport, or a secret spell: not even a look")
	position = { 0, 0, nil, 0 }
	castBind(8690)
	bindName, position = "Goldshire", { 5000, 5000, nil, 0 }
	tick()
	assert(runtime.charDB.bind == nil, "bound elsewhere since the cast")
	bindName, position = "Razor Hill", { 0, 0, nil, 0 }
	castBind(8690)
	clock = clock + 61
	position = { 9000, 9000, nil, 0 }
	tick()
	assert(runtime.charDB.bind == nil, "the wait ends a minute after the cast")
	onEvent(nil, "PLAYER_ENTERING_WORLD")
	assert(runtime.charDB.bind == nil, "a later loading screen is not a landing")

	-- A real rebind while a landing is awaited wins.
	position = { 300, 900, nil, 0 }
	castBind(8690)
	onEvent(nil, "HEARTHSTONE_BOUND")
	position = { 9000, 9000, nil, 0 }
	tick()
	assert(runtime.charDB.bind.x == 300, "the rebind stands")
	items[6948] = 0
end

print("teleports_spec: ok")
