-- The dry bed under Stormwind's Trade District has no way out (#639, #1650): its apparent exit rises 3.482 to 7.658 yd
-- across the original collision seam, and the player steps 2 yd.
-- https://github.com/cjber/shortest-path-forever/issues/1634#issuecomment-7663834800
-- https://github.com/cjber/shortest-path-forever/pull/1643#issuecomment-7664295917
local ns = {}
for _, file in ipairs({ "PathGrid", "Path", "PathJobs" }) do
	assert(loadfile("Routing/" .. file .. ".lua"))("ShortestPathForever", ns)
end
assert(loadfile("tools/load_nav.lua"))(0)
local BED = { x = -8876.2, y = 610.9, z = 74 }
assert(ns.Path.FindSync(0, BED, { x = -9068, y = 417 }) == nil, "the dry bed has no exit to the gate")
assert(ns.Path.FindSync(0, BED, { x = -9459, y = 43 }) == nil, "the dry bed has no exit to Goldshire")
print("path bed: ok")
