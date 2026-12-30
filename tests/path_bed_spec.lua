-- No drop or walk enters the dry bed under Stormwind's Trade District (#639, #1650). The bake removes it.
-- Check the floor itself because a route from an off-map height snaps to nearby ground.
local ns = {}
for _, file in ipairs({ "PathGrid", "Path", "PathJobs" }) do
	assert(loadfile("Routing/" .. file .. ".lua"))("ShortestPathForever", ns)
end
assert(loadfile("tools/load_nav.lua"))(0)
local GATE = { x = -9068, y = 417 }
local BED, STREET = { x = -8876.2, y = 610.9, z = 74 }, { x = -8876.2, y = 610.9, z = 96 }
local route, yards = ns.Path.FindSync(0, STREET, GATE)
assert(route and yards > 305 and yards < 320, yards or "no route from the street to the gate")
local grid = ns.PathGrid
local state = grid.State(0)
local cluster, cell = grid.locate(state, BED.x, BED.y)
local _, gap = grid.standing(state, cluster, cell, BED.z)
assert(gap and gap > grid.ZTOL, "the sealed bed is still a walkable floor")
print("path bed: ok")
