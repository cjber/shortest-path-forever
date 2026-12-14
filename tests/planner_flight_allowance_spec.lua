local ns = {}
assert(loadfile("Locales/enUS.lua"))("ShortestPathForever", ns)
assert(loadfile("Transport/Model.lua"))("ShortestPathForever", ns)
assert(loadfile("Routing/Savings.lua"))("ShortestPathForever", ns)
assert(loadfile("Routing/PlanBounds.lua"))("ShortestPathForever", ns)
assert(loadfile("Routing/Planner.lua"))("ShortestPathForever", ns)

local start = { map = 1, x = 0, y = 0 }
local goal = { map = 1, x = 700, y = 0 }
local options = {
	from = start,
	to = goal,
	now = 1000,
	walkSpeed = 7,
	taxiNodes = { [1] = start, [2] = goal },
	taxiPaths = { { from = 1, to = 2, seconds = 220 } },
	exactMaps = { [1] = true },
	walks = {
		{ from = start, to = goal, cost = 700 },
		{ from = start, to = start, cost = 0 },
		{ from = goal, to = goal, cost = 0 },
	},
}
local original = assert(ns.Planner.Plan(options))
options.flightAllowance = 0
local walk = assert(ns.Planner.Plan(options))
assert(#walk.legs == 1 and walk.legs[1].mode == "walk")
assert(walk.arrive == original.arrive and walk.arrive == 101000)

options.flightAllowance = 2
local tooSlow = assert(ns.Planner.Plan(options))
assert(tooSlow.legs[1].mode == "walk", "123 extra seconds exceeds a two minute allowance")

options.flightAllowance = 3
local flight = assert(ns.Planner.Plan(options))
assert(#flight.legs == 1 and flight.legs[1].mode == "flight", "a three minute allowance prefers the flight")
assert(flight.arrive == 224000 and flight.legs[1].arrive == flight.arrive, "ETA includes boarding and the full flight")

options.lowerBound = true
assert(assert(ns.Planner.Plan(options)).arrive == walk.arrive, "preference does not change the arrival lower bound")

options.lowerBound = false
options.walks[1].estimated = true
local estimated = assert(ns.Planner.Plan(options))
assert(estimated.legs[1].mode == "flight")
assert(estimated.needsStart and #estimated.pendingWalks == 1, "the competing walk still needs proof")

local function point(x, y)
	return { map = 1, x = x, y = y or 0 }
end

local function modes(planned)
	local list = {}
	for _, leg in ipairs(planned.legs) do
		list[#list + 1] = leg.mode
	end
	return table.concat(list, ",")
end

-- Two ways to the same flight point: the earlier one walks to it, the later one flies in through a hop. The earlier
-- label walks more than the direct walk and can never reach the goal under the allowance; the later, shorter walk can.
-- Dominance keeps both: time alone would let the earlier label discard the only qualifying arrival.
do
	local from, hop, boarding, landing, to = point(0), point(100), point(200), point(300), point(400)
	local o = {
		from = from,
		to = to,
		now = 0,
		walkSpeed = 7,
		taxiNodes = { hop, boarding, landing },
		taxiPaths = { { from = 1, to = 2, seconds = 200 }, { from = 2, to = 3, seconds = 10 } },
		walks = {
			-- The direct walk: 1000 s on foot.
			{ from = from, to = to, cost = 7000 },
			-- 150 s to board, against 20 s to the hop: 1050 s against 920 s of walking once the goal is reached.
			{ from = from, to = boarding, cost = 1050 },
			{ from = from, to = hop, cost = 140 },
			{ from = landing, to = to, cost = 6300 },
		},
		flightAllowance = 5,
		exactMaps = { [1] = true },
	}
	local planned = assert(ns.Planner.Plan(o))
	assert(planned.preferred and modes(planned) == "walk,flight,walk", "got " .. modes(planned))
	assert(
		math.floor(planned.arrive) == 1133000,
		"the later, shorter walk is the one the search keeps: " .. planned.arrive
	)
end
print("planner_flight_allowance_spec: the allowance replaces walking")
