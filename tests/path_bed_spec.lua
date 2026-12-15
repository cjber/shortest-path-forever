-- The dry bed under Stormwind's Trade District (#639, #1650) is a pocket no walk leaves or enters: the bake keeps it
-- as a sealed floor, so a start or goal at its height is unreachable rather than snapped to the street above, which
-- would plan a route the player cannot walk. The street above keeps its own route out.
local ns = {}
for _, file in ipairs({ "PathGrid", "Path", "PathJobs" }) do
	assert(loadfile("Routing/" .. file .. ".lua"))("ShortestPathForever", ns)
end
assert(loadfile("tools/load_nav.lua"))(0)
local GATE = { x = -9068, y = 417 }
local BED, STREET = { x = -8876.2, y = 610.9, z = 74 }, { x = -8876.2, y = 610.9, z = 96 }
local route, yards = ns.Path.FindSync(0, STREET, GATE)
assert(route and yards > 305 and yards < 320, yards or "no route from the street to the gate")
assert(not ns.Path.FindSync(0, BED, GATE), "a route leaves the sealed bed")
assert(not ns.Path.FindSync(0, GATE, BED), "a route enters the sealed bed")
print("path bed: ok")
