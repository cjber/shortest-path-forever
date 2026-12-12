-- Doras to Uthel'nay (#1328). The street between the valleys has a measured raw navmesh walk of 279.2 yards.
local ns = {}
for _, file in ipairs({
	"Data/RoadCells.lua",
	"Data/RoadEdges.lua",
	"Routing/PathGrid.lua",
	"Routing/Path.lua",
	"Routing/PathJobs.lua",
}) do
	assert(loadfile(file))("ShortestPathForever", ns)
end
assert(loadfile("tools/load_nav.lua"))(1)
local from = { x = 1676.2, y = -4313.4, z = 61.7 }
local to = { x = 1466.9, y = -4229.9, z = 43 }
local points, cost = ns.Path.FindSync(1, from, to)
assert(points, "no walk from the Valley of Strength to the Valley of Spirits")
local follow = assert(loadfile("tests/walk_follow.lua"))().new(ns)
local state = ns.PathGrid.State(1)
local reference = 279.2
local slack = follow.offset(state, from.x, from.y) + follow.offset(state, to.x, to.y) + 5
assert(cost >= reference - slack, "the route cuts through a building: " .. cost)
assert(cost <= reference * follow.OCTILE + slack, "the route misses the street: " .. cost)
local failure = follow.check(1, points, from.z, to.z)
assert(not failure, failure and failure.kind)
print("orgrimmar_street_spec: ok")
