local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns = driver.ns
local origin, destination = { map = 1, x = 0, y = 0 }, { map = 1, x = 7000, y = 0 }
local bag = { map = 1, x = 6930, y = 0, spell = 23442, item = 260820, equip = true, cast = 10000 }
local equipped = { map = 1, x = 6930, y = 0, spell = 23442, item = 260820, cast = 10000 }
local places, equipAt, itemDeadline = { bag }, nil, nil
ns.UsableTeleports = function(now)
	return places, { itemDeadline or (equipAt and equipAt + 30000) or now + 30000 }
end
driver.begin(origin, destination)
local first = driver.shown().legs[1]
assert(first.teleport == bag and first.wait == 30000, "the equip wait is part of the planned journey")
driver.update(5)
driver.path.settle()
first = driver.shown().legs[1]
assert(first.teleport == bag and first.wait == 30000, "waiting with the item in the bags does not cool it down")

equipAt = ns.NowMs()
places = { equipped }
driver.update(5)
driver.path.settle()
first = driver.shown().legs[1]
assert(first.teleport == equipped and first.wait == 25000, "equipping the item replaces the action and starts the wait")
itemDeadline = equipAt + 40000
driver.update(5)
driver.path.settle()
assert(driver.shown().legs[1].wait == 30000, "the current item cooldown replaces the stale departure time")
driver.ns.ClearJourney()
print("engineering_journey_spec: ok")
