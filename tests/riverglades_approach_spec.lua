-- A Riverglades report supplied a destination without a height. Its nearest approach lies beside a disconnected floor.
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns = driver.ns
assert(loadfile("tools/load_nav.lua"))(0, ".", driver.env, true)
for _, file in ipairs({ "Routing/PathGrid.lua", "Routing/Path.lua", "Routing/PathJobs.lua" }) do
	driver.load(file)
end
local from = { map = 0, x = -8159.2001953125, y = -5715.2001953125, z = 4 }
local goal = { map = 0, x = -8163.84326171875, y = -5769.2412109375 }
driver.move(from)
local leg = { mode = "walk", from = from, to = goal, yards = 72 }
local frames = {}
ns.Path.after = function(fn)
	frames[#frames + 1] = fn
end
ns.JourneySearch.Walks.Prepare({ legs = { leg } }, nil, false, function() end)
while #frames > 0 do
	table.remove(frames, 1)()
end
assert(leg.measured and leg.walkDrawn, "the journey has measured the walk")
local points = leg.walkPoints
local follow = assert(loadfile("tests/walk_follow.lua"))().new(ns)
local failure = follow.check(0, points, from.z, goal.z)
assert(not failure, failure and ("the drawn approach crosses a " .. failure.kind))
local function distanceToGoal(point)
	return (point.x - goal.x) ^ 2 + (point.y - goal.y) ^ 2
end
assert(#points >= 2 and distanceToGoal(points[#points]) < distanceToGoal(from), "the approach must make progress")
print("riverglades_approach_spec: ok")
