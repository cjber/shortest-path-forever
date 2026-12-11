-- The client has no height at a lift. These starts use positions on the landing approaches, on the world mesh pack.
package.path = "tests/?.lua;" .. package.path
local meshEnv = require("mesh_env")
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns, env = driver.ns, driver.env
ns.faction, ns.Docks, ns.Routes = "Horde", {}, {}
env.ForeverCore.Register = function()
	return ns.core
end
local locate, zoneMap = ns.Locate, ns.ZoneMap
driver.load("Core/Core.lua")
ns.Locate, ns.ZoneMap = locate, zoneMap
ns.WakeTravel = function() end
for _, file in ipairs({
	"Data/Transports.lua",
	"Data/Walks.lua",
	"Routing/MeshPhase.lua",
	"Routing/MeshTile.lua",
	"Routing/MeshGeometry.lua",
	"Routing/MeshPoly.lua",
	"Routing/MeshPortalDecode.lua",
	"Routing/MeshGates.lua",
	"Routing/MeshGraph.lua",
	"Routing/MeshFalls.lua",
	"Routing/MeshRecords.lua",
	"Routing/MeshEdges.lua",
	"Routing/Mesh.lua",
	"Routing/MeshQueue.lua",
	"Routing/MeshCorridor.lua",
	"Routing/MeshWalk.lua",
	"Routing/MeshSight.lua",
	"Routing/MeshEnds.lua",
	"Routing/MeshPath.lua",
	"Routing/MeshBatch.lua",
	"Routing/MeshCoarse.lua",
	"Routing/Path.lua",
	"Routing/Band.lua",
	"Routing/MeshFloor.lua",
}) do
	driver.load(file)
end
-- the world pack (Data/MeshIndex.lua and its Mesh/ blocks), with tiles decoded on demand
meshEnv.unpack(".")
ns.MeshTile.inflate = meshEnv.inflate

local queue = {}
ns.Path.after = function(fn, delay)
	if not delay then
		queue[#queue + 1] = fn
	end
end
-- The walks run on the mesh queue's own frames.
ns.Mesh.after = function(fn)
	queue[#queue + 1] = fn
end
local function drain()
	local frames = 0
	while #queue > 0 do
		driver.tick()
		table.remove(queue, 1)()
		frames = frames + 1
		assert(frames < 10000, "the route search settles")
	end
end

-- Walks the mesh's own walk from `start` (a point on one floor) to (x, y, z), sampling every two yards, as a player
-- walking onto a landing is followed.
local function walkOnto(start, x, y, z)
	local w = assert(ns.Mesh.Walk(start.map, start, { x = x, y = y, z = z }))
	local px, py
	local function at(qx, qy)
		for _ = 1, 2 do
			driver.move({ map = start.map, x = qx, y = qy, z = 0 })
			ns.JourneySearch.Here()
			drain()
		end
		px, py = qx, qy
	end
	for _, p in ipairs(w.points) do
		local n = px and math.ceil(math.sqrt((p.x - px) ^ 2 + (p.y - py) ^ 2) / 2) or 1
		local ox, oy = px or p.x, py or p.y
		for k = 1, n do
			at(ox + (p.x - ox) * k / n, oy + (p.y - oy) * k / n)
		end
	end
end

-- From dock fromID plus (dx, dy), the journey to dock toID rides the lift once. With `start` the player walks there
-- from it; without, they appear there with no floor followed and the walk from the lift's stops weighs the floors.
local function check(fromID, toID, dx, dy, start)
	local from, to = ns.Docks[fromID], ns.Docks[toID]
	ns.Floor.Forget()
	local name = ns.DockTitle(fromID)
	if start then
		walkOnto(start, from.x + dx, from.y + dy, from.z)
	else
		driver.move({ map = from.map, x = from.x + dx, y = from.y + dy, z = 0 })
	end
	local goal = { map = to.map, x = to.x, y = to.y, z = to.z }
	local plan
	ns.JourneySearch.Start(goal, nil, { index = 1 }, function(route, news)
		if news == "route" then
			plan = route
		end
	end)
	for _ = 1, 3 do
		drain()
		driver.update(1.1)
		ns.JourneySearch.Poll()
	end
	drain()
	assert(plan, name .. ": no route")
	local count = 0
	for _, leg in ipairs(plan.legs) do
		if leg.mode == "lift" then
			count = count + 1
			assert(leg.from.id == fromID and leg.to.id == toID, name .. ": wrong landing")
			assert(
				ns.LegStep(leg) == "Lift to " .. to.site .. ", " .. to.name,
				name .. ": the tracker names the other floor"
			)
		end
	end
	assert(count == 1, name .. ": expected one lift leg, got " .. count)
	assert(ns.NearestDock() == fromID, name .. ": the nearest dock is on the player's floor")
	ns.JourneySearch.Clear()
end

-- Each Thunder Bluff car stands in its own shaft. Its top platform overhangs ground at the bottom floor's level, so
-- there the player is followed walking on from the mesa top; beside the car at the bottom only that floor lies.
local mesa = ns.Docks[1005]
mesa = { map = mesa.map, x = mesa.x, y = mesa.y - 20, z = mesa.z }
check(1005, 1006, 0, -6, mesa)
check(1006, 1005, 6, 6)
check(1027, 1028, 0, -6, mesa)
check(1028, 1027, -6, -6)
-- With no frame limit the search from both floors finishes on a fresh map before the floor settles; the replan from
-- the settled floor must search again rather than reuse its costs (#1530).
do
	local limit = ns.Mesh.limit
	ns.Mesh.limit = math.huge
	check(1009, 1010, 0, -9)
	ns.Mesh.limit = limit
end
check(1010, 1009, 3, 3)

local function sample(map, x, y)
	driver.move({ map = map, x = x, y = y, z = 0 })
	return ns.JourneySearch.Here()
end

local function settle(map, x, y)
	for _ = 1, 2 do
		sample(map, x, y)
		drain()
	end
	return sample(map, x, y)
end

local cases = {
	{
		"ride",
		function()
			local dock = ns.Docks[1010]
			local x, y = dock.x + 3, dock.y + 3
			assert(settle(dock.map, x, y).z, "the floor was resolved before the ride")
			ns.IsObservingRide = function()
				return true
			end
			assert(sample(dock.map, x, y).z == nil, "a ride drops the last landing's floor")
			ns.IsObservingRide = nil
			assert(settle(dock.map, x, y).z == nil, "stopping the ride at the same position leaves the floor unknown")
		end,
	},
	{
		"Freewind Post",
		function()
			local x, y = -5397.845, -2491.02
			local start = settle(1, x, y)
			assert(
				start.z and not ns.Floor.Split(1, x, y),
				"a landing over an empty cell resolves on a neighbouring surface"
			)
		end,
	},
	{
		"route membership",
		function()
			local dock, lower = ns.Docks[1017], ns.Docks[1019]
			local height = ns.Floor.Height
			ns.Floor.Height = function()
				return 194
			end
			sample(dock.map, dock.x, dock.y)
			ns.Floor.Height = height
			assert(ns.NearestDockSpot() == 1017)
			local from = sample(lower.map, lower.x, lower.y - 1)
			assert(ns.NearestDockSpot() == 1019)
			assert(from.z == 194, "a different stop on the same lift keeps the walked-in floor")
		end,
	},
}

local failures = {}
for _, case in ipairs(cases) do
	ns.Floor.Forget()
	local ok, why = pcall(case[2])
	if not ok then
		failures[#failures + 1] = case[1] .. ": " .. tostring(why)
	end
end
assert(#failures == 0, table.concat(failures, "\n"))
print("lift floors: one lift leg and destination floor guidance in both directions")
