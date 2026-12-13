-- The bake leaves out the dry bed under Stormwind's Trade District (#639, #1650): it found no way in or out of it. A
-- start at its height snaps to the street above and takes the street's own route out.
local ns = {}
for _, file in ipairs({ "PathGrid", "Path", "PathJobs" }) do
	assert(loadfile("Routing/" .. file .. ".lua"))("ShortestPathForever", ns)
end
assert(loadfile("tools/load_nav.lua"))(0)
local GATE = { x = -9068, y = 417 }
local function walk(z)
	local route, yards = ns.Path.FindSync(0, { x = -8876.2, y = 610.9, z = z }, GATE)
	assert(route and yards > 305 and yards < 320, yards or "no route to the gate")
	return route
end
local bed, street = walk(74), walk(96)
assert(#bed == #street, "the bed start leaves the street's route")
for i = 2, #bed do
	local a, b = bed[i], street[i]
	assert(a.x == b.x and a.y == b.y and a.z == b.z, "the bed start leaves the street's route at point " .. i)
	assert(i == #bed or a.z > 85, "walks the dry bed")
end
print("path bed: ok")
