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

check(1005, 1006, -6, -6)
check(1006, 1005, -6, 6)
check(1009, 1010, 0, -9)
check(1010, 1009, 3, 3)

-- The same map position can belong to a different floor after a ride.
ns.IsObservingRide = function()
	return true
end
assert(ns.JourneySearch.Here().z == nil, "a ride drops the last landing's floor")
print("lift floors: one lift leg and destination floor guidance in both directions")
