-- The client has no height at a lift. These starts use positions on the landing approaches in the shipped maps.
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns, env = driver.ns, driver.env
ns.faction, ns.Docks, ns.Routes = "Horde", {}, {}
for _, map in ipairs({ 0, 1 }) do
	assert(loadfile("tools/load_nav.lua"))(map)
end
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
	"Routing/PathGrid.lua",
	"Routing/Path.lua",
	"Routing/PathJobs.lua",
	"Routing/Band.lua",
	"Routing/Floor.lua",
}) do
	driver.load(file)
end

local queue = {}
ns.Path.after = function(fn, delay)
	if not delay then
		queue[#queue + 1] = fn
	end
end
local function drain()
	local frames = 0
	while #queue > 0 do
		table.remove(queue, 1)()
		frames = frames + 1
		assert(frames < 10000, "the route search settles")
	end
end

local function check(fromID, toID, dx, dy)
	local from, to = ns.Docks[fromID], ns.Docks[toID]
	ns.Floor.Forget()
	local name = ns.DockTitle(fromID)
	driver.move({ map = from.map, x = from.x + dx, y = from.y + dy, z = 0 })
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

-- With no frame budget the search from both floors finishes, on a fresh map, before the floor settles; the replan
-- from the settled floor must search again rather than reuse its costs (#1530).
do
	local budget = ns.Path.budget
	ns.Path.budget = math.huge
	check(1009, 1010, 0, -9)
	ns.Path.budget = budget
end
-- Thunder Bluff's two lifts each run two cars in separate shafts. Each car has its own Top and Bottom dock and its
-- own route, so a journey from either car's landing rides that car (#1627).
local cars = {
	{ 1005, 1006 }, -- west lift, first car
	{ 1027, 1028 }, -- west lift, second car
	{ 1007, 1008 }, -- north lift, first car
	{ 1029, 1030 }, -- north lift, second car
}
local seen = {}
for _, car in ipairs(cars) do
	local top, bottom = ns.Docks[car[1]], ns.Docks[car[2]]
	assert(top.name == "Top" and bottom.name == "Bottom", car[1] .. ": a car has a Top and a Bottom dock")
	assert(top.site == bottom.site, car[1] .. ": both docks name the same lift")
	assert(not seen[car[1]] and not seen[car[2]], car[1] .. ": each car has its own docks")
	seen[car[1]], seen[car[2]] = true, true
end
check(1005, 1006, 0, -6)
check(1006, 1005, 0, 6)
check(1027, 1028, 0, -6)
check(1028, 1027, 0, 6)
check(1007, 1008, 0, 6)
check(1008, 1007, 0, -6)
check(1029, 1030, 0, -6)
check(1030, 1029, 0, 6)
for _, stops in ipairs({ { 1029, 1030 }, { 1030, 1029 } }) do
	local stop = ns.Docks[stops[1]]
	check(stops[1], stops[2], stop.walk.x - stop.x, stop.walk.y - stop.y)
end
check(1009, 1010, 0, -9)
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
		"movement",
		function()
			local dock = ns.Docks[1005]
			local x, y = dock.x, dock.y - 6
			local st = ns.PathGrid.State(dock.map)
			local _, cell = ns.PathGrid.locate(st, x, y)
			local _, nextCell = ns.PathGrid.locate(st, x + 0.1, y)
			assert(cell == nextCell, "both positions share a cell")
			local findMany, count = ns.Path.FindMany, 0
			ns.Path.FindMany = function(...)
				count = count + 1
				return findMany(...)
			end
			sample(dock.map, x, y)
			if count == 0 then
				drain()
				sample(dock.map, x, y)
			end
			local started = count
			sample(dock.map, x + 0.1, y)
			ns.Path.FindMany = findMany
			drain()
			assert(started > 0 and count == started, "movement on the same cell keeps the pending probes")
			assert(sample(dock.map, x + 0.1, y).z == 130, "the retained probes resolve the floor")
		end,
	},
	{
		"Freewind Post",
		function()
			local x, y = -5399.19, -2497.62
			local start = settle(1, x, y)
			assert(
				start.z and not ns.Floor.Split(1, x, y),
				"a landing over an empty cell resolves on a neighbouring surface"
			)
		end,
	},
	{
		"endpoint rescue",
		function()
			local fixture = assert(loadfile("tests/nav_fixture.lua"))()
			local map, cs = 44, 1600 / 3 / 67
			fixture.install(
				map,
				fixture.format2({
					map = map,
					nx = 1,
					ny = 1,
					cell = { [10] = { [10] = { z = 20 } }, [11] = { [10] = { z = 20 } } },
					floor = { { 10, 10, 26 } },
					node = { { 11, 10, 1 } },
				})
			)
			local x, y = 10.5 * cs, 10.5 * cs
			ns.Docks[1100] = { map = map, x = x + cs, y = y, z = 20 }
			ns.Docks[1101] = { map = map, x = x + cs, y = y, z = 22 }
			ns.Routes[1100] = { kind = "lift", stops = { { dock = 1100 }, { dock = 1101 } } }
			driver.load("Routing/Floor.lua")
			local costs = ns.Path.FindManySync(map, ns.Docks[1100], {
				{ x = x, y = y, z = 20 },
				{ x = x, y = y, z = 26 },
			}, nil, true)
			assert(costs[1] == cs and costs[2] == 0, "ordinary endpoint rescue makes the disconnected ledge cheaper")
			local start = settle(map, x, y)
			ns.Docks[1100], ns.Docks[1101], ns.Routes[1100] = nil, nil, nil
			assert(
				start.z == 20,
				"a disconnected ledge cannot board by being relocated to the landing, got " .. tostring(start.z)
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
