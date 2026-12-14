-- A goal-zone charge only weighs which route the search prefers: every threshold that is a real time (a Hearthstone's
-- minimum saving, the long-walk ride margin, the flight allowance, the undiscovered-flight hint) is measured on the
-- arrival the player gets, not the charged score (#1300). The fixtures are hand-made plans, with no client or maps.
local ns = {}
assert(loadfile("Locales/enUS.lua"))("ShortestPathForever", ns)
assert(loadfile("Transport/Model.lua"))("ShortestPathForever", ns)
assert(loadfile("Routing/Savings.lua"))("ShortestPathForever", ns)
assert(loadfile("Routing/PlanBounds.lua"))("ShortestPathForever", ns)
assert(loadfile("Routing/Planner.lua"))("ShortestPathForever", ns)
assert(loadfile("Routing/LegPoints.lua"))("ShortestPathForever", ns)

local function point(x)
	return { map = 1, x = x, y = 0 }
end

-- Every walk into the goal pays 700 yards (100 s at 7 yards a second), whichever way it comes.
local hazards = {
	key = "spec",
	goalZone = 1,
	Segment = function()
		return 1
	end,
	Charge = function()
		return 700
	end,
}

local function arrival(plan)
	return plan and math.floor(plan.arrive / 1000)
end

-- 1. A Hearthstone must save its minimum in real time. The ride is 540 s real (600 charged) and the walk 560 s real
-- (720 charged): charged, the walk loses by 120 s and the cooldown is spent for a 20 s saving.
do
	local plan = { arrive = 540000, charged = 600000, legs = { { teleport = { bind = true } } } }
	local walk = { arrive = 560000, charged = 720000, legs = { { mode = "walk" } } }
	local asked
	local kept = ns.Savings.Apply(plan, function(_, _, cutoff)
		asked = cutoff
		-- A real search returns nothing at or past its cutoff.
		return walk.arrive < cutoff and walk or nil
	end, { hearthMinimum = 120000, teleportMinimum = 0, withoutHearth = false })
	assert(asked == 540000 + 120000, "the cutoff is the real arrival plus the minimum")
	assert(kept == walk, "a 20 s saving does not keep a Hearthstone that must save two minutes")
end

-- 2. The long-walk ride preference: a 600 s walk (700 charged) against a 630 s flight and walk (730 charged) is within
-- the 10% margin in real time.
local function Ride(seconds)
	return {
		from = point(0),
		to = point(4200),
		now = 0,
		walkSpeed = 7,
		hazards = hazards,
		taxiNodes = { [1] = point(0), [2] = point(3300) },
		taxiPaths = { { from = 1, to = 2, seconds = seconds } },
		taxiKnown = { [1] = true, [2] = true },
		exactMaps = { [1] = true },
		walks = {
			{ from = point(0), to = point(4200), cost = 4200 },
			{ from = point(0), to = point(0), cost = 0 },
			{ from = point(3300), to = point(4200), cost = 900 },
			{ from = point(3300), to = point(3300), cost = 0 },
		},
	}
end
do
	local plan = assert(ns.Planner.Plan(Ride(500)))
	assert(plan.preferred and #plan.legs > 1, "a ride within the margin of the walk's real time wins the long walk")
	assert(arrival(plan) <= 660, "and it arrives inside the margin")
end

-- 3. The undiscovered-flight hint: the unknown flight is quicker in real time than the walk, so the walk is flagged.
local function Hint(seconds)
	return {
		from = point(0),
		to = point(4200),
		now = 0,
		walkSpeed = 7,
		hazards = hazards,
		faction = "Alliance",
		taxiNodes = { [1] = point(700), [2] = point(3300) },
		taxiPaths = { { from = 1, to = 2, seconds = seconds } },
		taxiKnown = {},
		exactMaps = { [1] = true },
		walks = {
			{ from = point(0), to = point(4200), cost = 4200 },
			{ from = point(0), to = point(700), cost = 700 },
			{ from = point(3300), to = point(4200), cost = 900 },
		},
		unknownFlightNotice = true,
	}
end
do
	local plan = assert(ns.Planner.Plan(Hint(320)))
	assert(plan.legs[#plan.legs].mode == "walk" and #plan.legs == 1, "the undiscovered flight is not taken")
	assert(plan.unknownFlight, "a flight that saves real time is hinted though the charge scores it near the walk")
end
-- 4. The flight allowance compares real time on foot: 560 s after the landing (660 charged) is less than the 600 s
-- direct walk, though its charged score is more.
do
	local landing = point(280)
	local options = Ride(100)
	options.flightAllowance = 5
	options.taxiNodes[2] = landing
	options.walks[3] = { from = landing, to = point(4200), cost = 3920 }
	options.walks[4] = { from = landing, to = landing, cost = 0 }
	local plan = assert(ns.Planner.Plan(options))
	assert(plan.preferred and plan.legs[1].mode == "flight", "the charge does not count as walking")
end
print("planner_charged_cutoff_spec: thresholds are real time")
