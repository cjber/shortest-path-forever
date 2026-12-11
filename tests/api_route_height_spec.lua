-- A routing place can identify one floor of a stack by its world height.
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns, env, path = driver.ns, driver.env, driver.path
driver.load("UI/Looks.lua")
driver.load("Core/APIInput.lua")
driver.load("Core/APIWalks.lua")
driver.load("Core/APIStops.lua")
driver.load("Core/API.lua")
local API = env.ShortestPathForever.API
local FROM = { map = 1, x = 0.5, y = 0.5, z = -43.1 }
local TO = { map = 1, x = 0.5014, y = 0.5, z = 0 }
local UNSET = { map = 1, x = 0.5014, y = 0.5 }

local function height(point, wanted, label)
	assert(point.z == wanted, label .. ": expected " .. tostring(wanted) .. ", got " .. tostring(point.z))
end

local function receive() end

path.auto = false
local stop = assert(API.WalkPath("Height", FROM, TO, receive))
local walk = path.finds[1]
height(walk.from, FROM.z, "WalkPath origin")
height(walk.to, TO.z, "WalkPath destination")
stop()

stop = assert(API.EstimateWalks("Height", FROM, { TO, UNSET }, receive))
local batch = path.batches[1]
height(batch.from, FROM.z, "EstimateWalks origin")
height(batch.targets[1], TO.z, "EstimateWalks destination")
height(batch.targets[2], nil, "EstimateWalks destination without an explicit height")
stop()

local function runFlatPlan()
	for _ = 1, 100 do
		local ran = false
		path.runAll()
		for _, pending in ipairs(path.waiting(path.batches)) do
			for i, adding in pairs(pending.adding or {}) do
				if adding then
					pending.adding[i] = nil
					local target = pending.targets[i]
					pending.costs[i] = math.sqrt((pending.from.x - target.x) ^ 2 + (pending.from.y - target.y) ^ 2)
					pending.revision = (pending.revision or 0) + 1
					ran = true
					if pending.progress and not pending.paused then
						pending.progress(pending.costs, nil, pending)
					end
				end
			end
		end
		for _, probe in ipairs(path.waiting(path.probes)) do
			local x, y = probe.from.x - probe.to.x, probe.from.y - probe.to.y
			ran = true
			path.finish(probe, math.sqrt(x * x + y * y))
		end
		if not ran then
			return
		end
	end
end

local sameFloor = { map = 1, x = TO.x, y = TO.y, z = FROM.z }
local origin = { map = FROM.map, x = FROM.x, y = FROM.y, z = FROM.z }
local goal = { map = TO.map, x = TO.x, y = TO.y, z = TO.z }
API.Estimate(origin.map, origin.x, origin.y, goal.map, goal.x, goal.y)
stop = assert(API.PlanRoute("Height", origin, goal, receive))
origin.z, goal.z = 12, 34
runFlatPlan()
local leg = path.finds[2]
height(leg.from, FROM.z, "PlanRoute snapshots the walk origin")
height(leg.to, TO.z, "PlanRoute snapshots the walk destination")
stop()

stop = assert(API.PlanRoute("Height", FROM, sameFloor, receive))
runFlatPlan()
local other = path.finds[3]
height(other.from, FROM.z, "PlanRoute origin with a different destination height")
height(other.to, sameFloor.z, "PlanRoute does not reuse a cached walk to the wrong floor")
stop()

stop = assert(API.PlanRoute("Height", origin, sameFloor, receive))
runFlatPlan()
local otherOrigin = path.finds[4]
height(otherOrigin.from, origin.z, "PlanRoute does not reuse a cached walk from the wrong floor")
height(otherOrigin.to, sameFloor.z, "PlanRoute keeps the same destination height")
stop()

local measured = #path.probes
stop = assert(API.PlanRoute("Height", { map = FROM.map, x = FROM.x, y = FROM.y }, UNSET, receive))
path.runAll()
assert(#path.probes == measured, "a route without explicit height retains its estimate behavior")
local without = path.finds[5]
height(without.from, nil, "PlanRoute origin without an explicit height")
height(without.to, nil, "PlanRoute destination without an explicit height")
stop()

local function invalid(cancel, reason)
	assert(cancel == nil and reason == "invalid", "a supplied invalid height refuses with invalid")
end

for _, z in ipairs({ "55.718", false, {}, math.huge, -math.huge, 0 / 0, driver.secret }) do
	local bad = { map = TO.map, x = TO.x, y = TO.y, z = z }
	invalid(API.WalkPath("Height", bad, TO, receive))
	invalid(API.WalkPath("Height", FROM, bad, receive))
	invalid(API.EstimateWalks("Height", bad, { TO }, receive))
	invalid(API.EstimateWalks("Height", FROM, { TO, bad }, receive))
	invalid(API.PlanRoute("Height", bad, TO, receive))
	invalid(API.PlanRoute("Height", FROM, bad, receive))
end
assert(
	#path.finds == 5 and #path.batches == 1 and #path.probes == measured and #path.runs == 0,
	"invalid heights start no work"
)

-- In the shipped Undercity map, the flight master is a short walk from the west lift bottom. The lift top
-- has the exact same horizontal coordinates and is a long walk around the sewers.
package.path = "tests/?.lua;" .. package.path
local meshEnv = require("mesh_env")
local shipped = meshEnv.load()
shipped.Docks, shipped.Routes = {}, {}
meshEnv.unpack(".")
local function loadShipped(file)
	assert(loadfile(file))("ShortestPathForever", shipped)
end
loadShipped("Data/Transports.lua")
loadShipped("Routing/Path.lua")

local scheduled = {}
local function after(fn)
	scheduled[#scheduled + 1] = fn
end
shipped.Mesh.after, shipped.Path.after = after, after

local function pump()
	while #scheduled > 0 do
		table.remove(scheduled, 1)()
	end
end

local function runWalk(map, from, to, water)
	local points, cost
	shipped.Path.Find(map, from, to, function(p, c)
		points, cost = p, c
	end, water)
	pump()
	return points, cost
end

local function findMany(map, from, targets)
	local costs
	shipped.Path.FindMany(map, from, targets, function(result)
		costs = result
	end)
	pump()
	return costs
end

local project, back = env.C_Map.GetWorldPosFromMapPos, env.C_Map.GetMapPosFromWorldPos
env.C_Map.GetWorldPosFromMapPos = function(map, point)
	assert(map == 1420, "use the Tirisfal map for all three places")
	return project(0, point)
end
env.C_Map.GetMapPosFromWorldPos = function(map, point)
	assert(map == 0, "project Eastern Kingdoms back onto the Tirisfal map")
	return back(1420, point)
end
local function tirisfal(x, y, z)
	return { map = 1420, x = 0.5 - y / 50000, y = 0.5 - x / 50000, z = z }
end

local city = tirisfal(1568.62, 267.97, -43.1) -- Data/Taxi.lua node 11
local bottom = tirisfal(1596.15, 291.8, -40.784) -- Data/Transports.lua dock 1010
local top = tirisfal(1596.15, 291.8, 55.718) -- Data/Transports.lua dock 1009
local function short(cost)
	assert(type(cost) == "number" and cost < 150, "the lift bottom is a short walk, got " .. tostring(cost))
end
local cityPath, cityCosts
assert(API.WalkPath("Undercity", city, bottom, function(result)
	cityPath = result
end))
local cityWalk = path.finds[#path.finds]
path.finish(cityWalk, runWalk(cityWalk.map, cityWalk.from, cityWalk.to))
short(assert(cityPath).yards)
assert(API.EstimateWalks("Undercity", city, { bottom, top }, function(costs)
	cityCosts = costs
end))
local cityBatch = path.batches[#path.batches]
path.finish(cityBatch, findMany(cityBatch.map, cityBatch.from, cityBatch.targets))

short(cityCosts[1])
assert(type(cityCosts[2]) == "number" and cityCosts[2] > 1000, "the lift top is a long walk around the sewers")

ns.faction = "Horde"
ns.Docks = { [1009] = shipped.Docks[1009], [1010] = shipped.Docks[1010] }
ns.Routes = { [206491] = shipped.Routes[206491] }
ns.DockTitle = function(id)
	return ns.Docks[id].site .. ", " .. ns.Docks[id].name
end
path.bound = shipped.Path.LowerBound
local ruins = tirisfal(1650, 240, 55.718)
local route, refusal, answered
local function complete(result, reason)
	route, refusal, answered = result, reason, true
end
local cancel = assert(API.PlanRoute("Undercity", city, ruins, complete))
path.runAll()
local canceled = assert(path.waiting(path.probes)[1], "a route with height measures a candidate walk")
cancel()
cancel()
assert(canceled.cancelled, "cancelling the route stops the pending walk measurement")
path.finish(canceled, 1200)
assert(not answered, "the measurement's late answer does not emit a route")

ns.JourneyWaterWalking = function()
	return false
end
assert(API.PlanRoute("Undercity", city, ruins, complete))
path.runAll()
assert(not answered, "the plan waits for its walks")
ns.JourneyWaterWalking = function()
	return true
end
for _ = 1, 32 do
	if answered then
		break
	end
	local probe = path.waiting(path.probes)[1]
	local find = path.waiting(path.finds)[1]
	assert(probe or find, "the plan has a cost or geometry job to resolve")
	if probe then
		local _, cost = runWalk(probe.map, probe.from, probe.to, probe.water)
		path.finish(probe, type(cost) == "number" and cost or nil, type(cost) == "string" and cost or nil)
	else
		assert(find.water == false, "geometry uses the water-walking mode the plan priced")
		path.finish(find, runWalk(find.map, find.from, find.to, find.water))
	end
end

assert(answered, "all candidate walks settled")
assert(route, refusal)
assert(#route.legs == 3, "the route walks to the lift, rides it and walks to the Ruins")
assert(route.legs[1].mode == "walk" and route.legs[1].waypoints, "the first leg walks to the lower landing")
assert(route.legs[2].mode == "lift", "the middle leg takes the west lift")
assert(route.legs[3].mode == "walk" and route.legs[3].waypoints, "the last leg walks across the Ruins")

-- #1329: the old grid returned this exact chord as a dry straight leg through the canal bank.
-- Use the API's explicit upper-floor request and its real path search against the shipped pack.
local function stormwind(x, y)
	return { map = 1453, x = x, y = y, z = 98 }
end

env.C_Map.GetWorldPosFromMapPos = function(map, point)
	assert(map == 1453)
	local x, y = point:GetXY()
	return 0, env.CreateVector2D(-7996 - y * 1158, 1723 - x * 1738)
end
env.C_Map.GetMapPosFromWorldPos = function(map, point)
	assert(map == 0)
	local x, y = point:GetXY()
	return 1453, env.CreateVector2D((1723 - y) / 1738, (-7996 - x) / 1158)
end

local start, destination = stormwind(0.6457107, 0.6942435), stormwind(0.6457107, 0.6598831)
local canalPath, canalPoints
ns.Path = shipped.Path
local find = shipped.Path.Find
shipped.Path.Find = function(map, from, to, callback, ...)
	return find(map, from, to, function(points, cost, job)
		canalPoints = points
		callback(points, cost, job)
	end, ...)
end
assert(API.WalkPath("Stormwind", start, destination, function(result, reason)
	canalPath = assert(result, reason)
end, { waterWalking = false }))
pump()

assert(canalPath and canalPoints and canalPoints.wet == 0, "the canal bank detour stays dry")
assert(#canalPath.waypoints == #canalPoints, "the API preserves the detour's vertices")
local first, last = canalPath.waypoints[1], canalPath.waypoints[#canalPath.waypoints]
assert(math.abs(first.x - start.x) < 1e-9 and math.abs(first.y - start.y) < 1e-9)
assert(math.abs(last.x - destination.x) < 1e-9 and math.abs(last.y - destination.y) < 1e-9)
local detours = false
for index, point in ipairs(canalPath.waypoints) do
	assert(canalPoints[index].z > 95 and canalPoints[index].z < 100, "the walk follows the upper bank")
	if math.abs(point.x - start.x) * 1738 >= 0.5 then
		detours = true
	end
end
assert(detours, "the public waypoints leave the blocked canal-bank chord")

print("api_route_height_spec ok")
