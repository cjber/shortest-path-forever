local driver = assert(loadfile("tests/journey_driver.lua"))()
local search, path = driver.ns.JourneySearch, driver.path
local plan
local function publish(route, news)
	if news == "route" then
		plan = route
	end
end

-- A new journey starts while position is unavailable. A speed change asks for a replan as soon as it comes back,
-- before the usual position poll can create the endpoint batches.
local goal = { map = 1, x = 1300, y = 0 }
driver.move({})
search.Start(goal, nil, { index = 1 }, publish)
assert(#path.batches == 0, "unreadable position defers the endpoint searches")

driver.move({ map = 1, x = 0, y = 0 })
search.Replan(nil, false, false, true)
path.settle()
assert(#path.batches == 2, "the first replan initializes both endpoints")
assert(path.batches[2].from == goal and path.batches[2].reverse)
assert(plan and #plan.legs == 1 and plan.legs[1].measured, "the recovered journey follows a measured walk")
