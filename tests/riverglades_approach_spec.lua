-- A Riverglades report supplied a destination without a height. Its nearest approach lies beside a disconnected floor.
local ns = {}
assert(loadfile("tools/load_nav.lua"))(0, ".", nil, true)
for _, file in ipairs({ "PathGrid", "Path", "PathJobs" }) do
	assert(loadfile("Routing/" .. file .. ".lua"))("ShortestPathForever", ns)
end
local from = { x = -8159.2001953125, y = -5715.2001953125, z = 4 }
local goal = { x = -8163.84326171875, y = -5769.2412109375 }
local points = assert(ns.Path.FindSync(0, from, goal))
local follow = assert(loadfile("tests/walk_follow.lua"))().new(ns)
local failure = follow.check(0, points, from.z, goal.z)
assert(not failure, failure and ("the drawn approach crosses a " .. failure.kind))
local function distanceToGoal(point)
	return (point.x - goal.x) ^ 2 + (point.y - goal.y) ^ 2
end
assert(#points >= 2 and distanceToGoal(points[#points]) < distanceToGoal(from), "the approach must make progress")
print("riverglades_approach_spec: ok")
