-- #1445: other addons can plan the route a journey would take, with its places and walk bends, without starting one.
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns, env, path = driver.ns, driver.env, driver.path
driver.load("UI/Looks.lua")
driver.load("Core/APIInput.lua")
driver.load("Core/APIWalks.lua")
driver.load("Core/APIStops.lua")
driver.load("Core/API.lua")
local API = env.ShortestPathForever.API
assert(type(API.PlanRoute) == "function", "PlanRoute is published")

local FROM = { map = 1, x = 0.5, y = 0.5 }
local TO = { map = 1, x = 0.5014, y = 0.5 }
local function equal(actual, expected, label)
	assert(actual == expected, label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
end
local answers = {}
local function receive(route, reason)
	answers[#answers + 1] = { route = route, reason = reason }
end

path.auto = false
local cancel = API.PlanRoute("Owner", FROM, TO, receive)
equal(type(cancel), "function", "a request returns a cancel function")
equal(#answers, 0, "no synchronous callback")
equal(#path.finds, 0, "the plan comes before any walk search")
path.runAll()
equal(#answers, 0, "a walk leg is still being searched")
equal(#path.finds, 1, "one walk search")
local job = path.finds[1]
equal(job.hazards, nil, "plain walking")
local points = { job.from, { map = 1, x = 0, y = -50, z = 27 }, job.to }
path.finish(job, points, 117)
equal(#answers, 1, "one result")
local route = answers[1].route
equal(answers[1].reason, nil, "success has no reason")
equal(route.seconds, API.Estimate(1, 0.5, 0.5, 1, 0.5014, 0.5), "the estimate's seconds")
equal(route.navVersion, API.NavVersion(), "freshness token")
equal(#route.legs, 1, "one leg")
equal(route.legs[1].mode, "walk", "mode")
equal(type(route.legs[1].text), "string", "the step's words")
equal(route.legs[1].from ~= nil and route.legs[1].to ~= nil, true, "leg places")
equal(#route.legs[1].waypoints, 3, "start, bend and end")
equal(route.legs[1].waypoints[2].z, nil, "waypoints report only map coordinates")
local detail = API.EstimateDetail(1, 0.5, 0.5, 1, 0.5014, 0.5)
equal(#detail.legs, #route.legs, "the same plan as EstimateDetail")

local journey, reason = API.Journey()
equal(journey, nil, "no journey started")
equal(reason, "none", "journey slot remains empty")

-- A walk that cannot be searched keeps no waypoints.
API.PlanRoute("Owner", FROM, TO, receive)
path.runAll()
path.finish(path.finds[2], nil, "offmesh")
equal(#answers, 2, "a failed walk still answers")
equal(answers[2].route.legs[1].waypoints, nil, "no waypoints for an unsearched walk")

-- A new request replaces the owner's, and cancelling silences a late answer.
local first = API.PlanRoute("Owner", FROM, TO, receive)
path.runAll()
local late = path.finds[3]
API.PlanRoute("Owner", FROM, TO, receive)
equal(late.cancelled, true, "a new request cancels the old one")
first()
path.finish(late, points, 117)
equal(#answers, 2, "replaced request stayed silent")
local last = API.PlanRoute("Owner", FROM, TO, receive)
last()
last()
path.runAll()
equal(#answers, 2, "cancelled request stayed silent")

-- A water walking aura that ends between two walks leaves both at the price the route was planned at.
do
	local estimate, price = ns.EstimateIn, ns.JourneyWaterCost
	local cost, asked = 1, #path.finds
	ns.JourneyWaterCost = function()
		return cost
	end
	ns.EstimateIn = function()
		local a, b, c = { map = 1, x = 0, y = 0 }, { map = 1, x = 50, y = 0 }, { map = 1, x = 90, y = 0 }
		return 10,
			nil,
			{
				{ mode = "walk", from = a, to = b, depart = 0, arrive = 5 },
				{ mode = "walk", from = b, to = c, depart = 5, arrive = 10 },
			}
	end
	local done
	API.PlanRoute("Aura", FROM, TO, function(result)
		done = result
	end)
	path.runAll()
	cost = 3
	path.finish(path.finds[asked + 1], points, 50)
	path.finish(path.finds[asked + 2], points, 40)
	assert(done, "both walks answer the request")
	equal(path.finds[asked + 1].water, 1, "the first walk's price")
	equal(path.finds[asked + 2].water, 1, "the second walk's price")
	ns.EstimateIn, ns.JourneyWaterCost = estimate, price
end

-- No route across unconnected continents.
API.PlanRoute("Other", FROM, { map = 2, x = 0.5, y = 0.5 }, receive)
path.runAll()
equal(answers[3].route, nil, "no route")
equal(answers[3].reason, "unreachable", "unreachable")

local function refused(expected, handle, refusal)
	equal(handle, nil, "refused request has no cancel function")
	equal(refusal, expected, "refusal reason")
end
refused("invalid", API.PlanRoute(" ", FROM, TO, receive))
refused("invalid", API.PlanRoute("Owner", nil, TO, receive))
refused("invalid", API.PlanRoute("Owner", FROM, { map = 1, x = 2, y = 0.5 }, receive))
refused("invalid", API.PlanRoute("Owner", FROM, TO, nil))
local db = ns.db
ns.db = nil
refused("loading", API.PlanRoute("Owner", FROM, TO, receive))
ns.db = db
env.InCombatLockdown = function()
	return true
end
refused("combat", API.PlanRoute("Owner", FROM, TO, receive))
print("api_plan_route_spec ok")
