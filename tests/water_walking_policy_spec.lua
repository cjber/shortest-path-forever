-- Exercise the shared capability producer through the real journey modules.
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns, env = driver.ns, driver.env
local aura, known, queries = false, true, 0
env.C_UnitAuras.GetPlayerAuraBySpellID = function(id)
	queries = queries + 1
	return (aura == true or aura == id) and aura or nil
end
local rides = {}
env.C_SpellBook.IsSpellKnown = function(id)
	if id ~= 546 and id ~= 1706 then
		return rides[id] or false
	end
	queries = queries + 1
	return known
end
ns.MountSkills, ns.TravelForms = { [33388] = 60, [33391] = 100 }, { [2645] = 40 }
ns.MountTypes = { [470] = 100 }
env.C_MountJournal = {
	GetMountIDs = function()
		return { 52 }
	end,
	GetMountInfoByID = function()
		return "Palomino", 1, 0, false, false, 0, false, false, nil, false, true, 52
	end,
	GetMountInfoExtraByID = function()
		return 1, "", "", false, 470
	end,
}
local onFoot = 7 / 4.722222
env.C_Spell = {
	GetSpellName = function()
		return "Water Walking"
	end,
}
local wetLeg = { mode = "walk", wet = 1000, to = { map = 1, x = 700, y = 0, name = "Goal" } }
assert(ns.JourneyWaterCost() == 1, "unset preference preserves known water-walking spells")
assert(ns.StepText(wetLeg):find("cast Water Walking", 1, true), "enabled known spell has a cast hint")
ns.db.useWaterWalking = false
queries = 0
assert(ns.JourneyWaterCost() == onFoot, "disabled preference ignores a known water-walking spell")
assert(queries == 0, "disabled preference does not query auras or spells")
assert(not ns.StepText(wetLeg):find("cast Water Walking", 1, true), "disabled preference has no cast hint")
aura = true
assert(ns.JourneyWaterCost() == onFoot, "disabled preference also ignores an active aura")
ns.db.useWaterWalking = true
local water, spell = ns.JourneyWaterCost()
assert(water == 1 and not spell, "enabled active aura needs no cast")
aura = false
assert(select(2, ns.JourneyWaterCost()), "enabled known spell is offered")
known = false
assert(ns.JourneyWaterCost() == onFoot, "enabled preference cannot invent a capability")
-- What the character knows sets the swim's cost, whatever it can use where it stands or moves at now.
env.C_Spell.IsSpellUsable, ns.speed = function()
	return false
end, 3
for _, ride in ipairs({ { 2645, 1.4 }, { 33388, 1.6 }, { 33391, 2 } }) do
	rides[ride[1]] = true
	driver.update(1)
	assert(math.abs(ns.JourneyWaterCost() - onFoot * ride[2]) < 1e-9, "the best known ride makes a swim dearer")
end
-- Mounting ends Water Walking and Levitate, so a rider crosses on foot what it would ride on land. The elixir holds.
aura = 1706
assert(ns.JourneyWaterCost() == 2, "a rider levitates at a run")
aura, known = false, true
water, spell = ns.JourneyWaterCost()
assert(water == 2 and spell == 546, "and so does one yet to cast")
aura = 11319
assert(ns.JourneyWaterCost() == 1, "the elixir carries the mount too")
aura, rides, ns.speed = false, {}, nil
driver.update(1)
local from, goal = { map = 1, x = 0, y = 0 }, wetLeg.to
driver.begin(from, goal)
assert(driver.path.finds[#driver.path.finds].water == 1, "enabled journey searches with water walking")
local before = #driver.path.finds
ns.db.useWaterWalking = false
local invalidated, woke = false, false
ns.ItineraryChanged = function(changed)
	invalidated = changed
end
ns.WakeTravel = function()
	woke = true
end
-- The same route is kept, so only its walk can move: around the water it no longer crosses for free.
driver.path.draw = function(a, b)
	return { a, { map = 1, x = 350, y = 90 }, b }
end
ns.TravelPolicyChanged()
assert(invalidated and woke, "toggle invalidates the itinerary and wakes travel")
driver.update(5.1)
assert(#driver.path.finds > before, "toggle replans an active journey")
assert(driver.path.finds[#driver.path.finds].water == onFoot, "replan uses ordinary swim costs")
assert(#driver.shown().legs[1].walkPoints == 3, "the line on show moves with the walk")
driver.path.draw = nil
-- Estimates obtain the same policy at the planner boundary and invalidate their cached answer.
driver.load("UI/Looks.lua")
driver.load("Core/APIInput.lua")
driver.load("Core/APIStops.lua")
driver.load("Core/API.lua")
local plan, modes = ns.Planner.Plan, {}
ns.Planner.Plan = function(options)
	modes[#modes + 1] = options.waterCost
	return plan(options)
end
local API = env.ShortestPathForever.API
assert(API.Estimate(1, 0.5, 0.5, 1, 0.5014, 0.5))
assert(modes[#modes] == onFoot, "estimator uses ordinary swimming when disabled")
local calls = #modes
ns.db.useWaterWalking = true
assert(API.Estimate(1, 0.5, 0.5, 1, 0.5014, 0.5))
assert(#modes > calls and modes[#modes] == 1, "toggle invalidates the estimate cache and enables water walking")
print("water walking policy: ok")
