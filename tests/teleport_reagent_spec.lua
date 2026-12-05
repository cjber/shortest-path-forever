-- #1501: the client decides whether a teleport can be cast. With reagent economy on a mage teleport needs no rune in
-- the bags, and the bag count says nothing about castability; with it off a missing rune makes the client refuse it.
local secret = {}
local items, usable, cooldowns = {}, true, {}
local insufficientPower = false
local registered, onEvent = {}, nil
local runtime = {
	db = { teleports = true, useHearthstone = true, engineeringTeleports = true },
	charDB = {},
	Teleports = {
		{ spell = 3561, to = { map = 0, x = 0, y = 0 }, cast = 10000, reagents = { [17031] = 1 } },
	},
}
runtime.Init = function(fn)
	fn()
end
runtime.JourneyPosition = function() end
runtime.OnTravelTick = function() end
runtime.WakeTravel = function() end
local env = setmetatable({
	C_Item = {
		GetItemCount = function(id)
			return items[id] or 0
		end,
		GetItemCooldown = function()
			return 0, 0, true
		end,
	},
	C_SpellBook = {
		IsSpellKnown = function()
			return true
		end,
	},
	C_Spell = {
		IsSpellUsable = function()
			return usable, insufficientPower
		end,
		GetSpellCooldown = function()
			return cooldowns
		end,
		GetSpellInfo = function()
			return { castTime = 10000 }
		end,
	},
	GetBindLocation = function() end,
	GetTime = function()
		return 100
	end,
	canaccessvalue = function(value)
		return value ~= secret
	end,
	CreateFrame = function()
		return {
			RegisterEvent = function(_, event)
				registered[event] = true
			end,
			RegisterUnitEvent = function(_, event)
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

local function changed(event)
	assert(registered[event], event .. " is watched")
	onEvent(nil, event)
end

-- No rune in the bags, and the client says the teleport is castable: reagent economy is on and it is offered.
items[17031] = 0
changed("SPELLS_CHANGED")
local places, ready = Usable(1000)
assert(#places == 1 and places[1].spell == 3561, "a known teleport is a place")
assert(ready[1] == 1000, "with no rune, the client's usable answer makes it ready")

-- A rune in the bags does not overrule the client: unusable is unusable.
items[17031] = 1
usable = false
changed("BAG_UPDATE_DELAYED")
assert(Usable(1000) == places, "the same place")
assert(select(2, Usable(1000))[1] == nil, "a stocked reagent cannot make an unusable spell ready")

-- Low mana alone does not rule out a teleport when reagent economy covers the rune.
items[17031] = 0
insufficientPower = true
changed("SPELL_UPDATE_USABLE")
assert(select(2, Usable(1000))[1] == 1000, "low mana alone leaves a teleport available")

-- The client's answer changing is watched, so a replan after it sees the new state.
usable, insufficientPower = true, false
changed("SPELL_UPDATE_USABLE")
assert(select(2, Usable(1000))[1] == 1000, "the client says usable again")

print("teleport_reagent_spec: ok")
