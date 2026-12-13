-- The dry bed under Stormwind's Trade District has no way out (#639, #1650): tools/nav_reference.py finds no walk on
-- the raw navmesh from it to the gate or to Goldshire, with the bake's one-way drops included.
local ns = {}
for _, file in ipairs({ "PathGrid", "Path", "PathJobs" }) do
	assert(loadfile("Routing/" .. file .. ".lua"))("ShortestPathForever", ns)
end
assert(loadfile("tools/load_nav.lua"))(0)
local BED = { x = -8876.2, y = 610.9, z = 74 }
assert(ns.Path.FindSync(0, BED, { x = -9068, y = 417 }) == nil, "the dry bed has no exit to the gate")
assert(ns.Path.FindSync(0, BED, { x = -9459, y = 43 }) == nil, "the dry bed has no exit to Goldshire")
print("path bed: ok")
