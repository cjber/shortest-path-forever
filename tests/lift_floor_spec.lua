-- A journey from a lift's landing starts on the floor you walked in on (#1472): the client gives no height there, so
-- without it the walking search starts on whichever floor is cheapest and no lift leg is planned. The landings, walks
-- and planner are the shipped ones, on the shipped walking maps.
local shipped = { Docks = {}, Routes = {} }
assert(loadfile("tools/load_nav.lua"))(0)
assert(loadfile("tools/load_nav.lua"))(1)
for _, file in ipairs({ "Data/Transports.lua", "Routing/PathGrid.lua", "Routing/Path.lua", "Routing/PathJobs.lua" }) do
	assert(loadfile(file))("ShortestPathForever", shipped)
end
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns = driver.ns
ns.faction = "Horde"
ns.DockTitle = function(id)
	return ns.Docks[id].site .. ", " .. ns.Docks[id].name
end
local walkedIn
ns.Floor = {
	Band = function() end,
	Sample = function() end,
	Height = function() end,
	Split = function()
		return false
	end,
	Landing = function()
		return true, walkedIn
	end,
}

local function walkCost(from, to)
	local points, cost = shipped.Path.FindSync(from.map, from, to)
	return points and cost or false
end

local function check(here, there)
	local docks = { [here] = shipped.Docks[here], [there] = shipped.Docks[there] }
	ns.Docks, ns.Routes, ns.Portals, ns.TaxiPaths = docks, {}, {}, {}
	for id, route in pairs(shipped.Routes) do
		if docks[route.stops[1].dock] then
			ns.Routes[id] = route
		end
	end
	local at, goal = docks[here], docks[there]
	walkedIn = at.z
	driver.move({ map = at.map, x = at.x, y = at.y })
	local from = assert(ns.JourneySearch.Here())
	local to = { map = goal.map, x = goal.x, y = goal.y, z = goal.z }
	local options = ns.PlanContext.Options(from, to)
	options.walks = {}
	for _, walk in ipairs({
		{ from, to },
		{ from, at },
		{ from, goal },
		{ at, to },
		{ goal, to },
		{ at, goal },
		{ goal, at },
	}) do
		options.walks[#options.walks + 1] = { from = walk[1], to = walk[2], cost = walkCost(walk[1], walk[2]) }
	end
	local lifts = {}
	for _, leg in ipairs(assert(ns.Planner.Plan(options)).legs) do
		if leg.mode == "lift" then
			lifts[#lifts + 1] = leg
		end
	end
	local name = at.site .. " from " .. at.name
	assert(#lifts == 1, name .. ": one lift leg, got " .. #lifts)
	assert(lifts[1].to.id == there, name .. ": the lift goes to the other floor")
	local step = ns.LegStep(lifts[1])
	assert(step:find(goal.site .. ", " .. goal.name, 1, true), name .. ": the step names the floor: " .. step)
end

-- Data/Transports.lua: Thunder Bluff's west lift, then the Undercity's, each from the top and the bottom.
for _, ends in ipairs({ { 1005, 1006 }, { 1009, 1010 } }) do
	check(ends[1], ends[2])
	check(ends[2], ends[1])
end
print("lift floor: a start at either landing of both lifts plans one lift leg to the other floor")
