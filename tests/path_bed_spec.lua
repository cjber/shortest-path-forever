-- The dry bed under Stormwind's Trade District (#639, #828): every climb the router draws out of it must be one the
-- player can walk. tests/fixtures/bed_climbs.lua records what the raw navmesh and original collision say of each, from
-- tools/climb_truth.py; a climb it does not hold has not been judged, and fails too.
local ns = {}
for _, file in ipairs({ "PathGrid", "Path", "PathJobs" }) do
	assert(loadfile("Routing/" .. file .. ".lua"))("ShortestPathForever", ns)
end
assert(loadfile("tools/load_nav.lua"))(0)
local function key(...)
	return string.format("(%.2f, %.2f, %.2f) to (%.2f, %.2f, %.2f)", ...)
end
local judged = {}
for _, climb in ipairs(assert(loadfile("tests/fixtures/bed_climbs.lua"))()) do
	judged[key(unpack(climb, 1, 6))] = climb[7] or "walks"
end
local points = assert(ns.Path.FindSync(0, { x = -8876.2, y = 610.9, z = 74 }, { x = -9068, y = 417 }))
local bad = {}
-- The goal has no height of its own, so the last segment is no climb.
for i = 2, #points - 1 do
	local p, q = points[i - 1], points[i]
	if not p.jump and q.z > p.z then
		local climb = key(p.x, p.y, p.z, q.x, q.y, q.z)
		local verdict = judged[climb] or "not judged: run tools/climb_truth.py"
		if verdict ~= "walks" then
			bad[#bad + 1] = climb .. " " .. verdict
		end
	end
end
assert(#bad == 0, "climbs out of the bed no player can walk:\n" .. table.concat(bad, "\n"))
print("path bed: ok")
