local map, loaded, away, jobs = 1, {}, {}, {}
-- The real Path.LayerPoints, when the plan's batches kept no layer line for a pair.
local function noLayer() end
local ns = {
	JourneySearch = {
		Walks = {},
	},
	PlanContext = {},
	db = {},
	JourneyPosition = function()
		return 0, 0, 0, map
	end,
	Path = {
		Away = function(m)
			return away[m] == true
		end,
		HasData = function(m)
			return not away[m]
		end,
		IsLoaded = function(m)
			return loaded[m] == true
		end,
		Find = function(m, from, to, callback)
			local job = { map = m, from = from, to = to, callback = callback }
			jobs[#jobs + 1] = job
			return job
		end,
		Refine = function(m, points, callback)
			local job = { map = m, points = points, callback = callback, refine = true }
			jobs[#jobs + 1] = job
			return job
		end,
		Cancel = function() end,
		LayerPoints = noLayer,
	},
}
assert(loadfile("Journey/JourneyEstimate.lua"))("ShortestPathForever", ns)
ns.JourneySearch.SamePlace = ns.JourneyEstimate.SamePlace
assert(loadfile("Routing/LabelHeap.lua"))("ShortestPathForever", ns)
assert(loadfile("Routing/PlannerWalks.lua"))("ShortestPathForever", ns)
assert(loadfile("Routing/Planner.lua"))("ShortestPathForever", ns)
assert(loadfile("Routing/LegPoints.lua"))("ShortestPathForever", ns)
assert(loadfile("Journey/JourneyWalks.lua"))("ShortestPathForever", ns)
local Walks = ns.JourneySearch.Walks
local refinedCalls = 0
function Walks.Refined()
	refinedCalls = refinedCalls + 1
end
local function plan(estimated)
	return {
		legs = {
			{
				mode = "walk",
				from = { map = 0, x = 1, y = 2 },
				to = { map = 0, x = 3, y = 4 },
				yards = 195,
				estimated = estimated,
			},
		},
	}
end
local distant = plan()
Walks.Prepare(distant, nil, false, function() end)
assert(#jobs == 0 and Walks.Pending() == 0, "exact distant geometry must not load a continent")
assert(distant.legs[1].yards == 195 and distant.legs[1].walkCost == 195)
assert(not distant.legs[1].walkError and not distant.legs[1].measured)
assert(not Walks.NeedsPrepare(distant))
map = 0
assert(Walks.NeedsPrepare(distant))
local arrived = distant
Walks.Prepare(arrived, nil, false, function() end)
assert(#jobs == 1 and jobs[1].map == 0, "geometry must be searched on arrival")
local points = { arrived.legs[1].from, arrived.legs[1].to, wet = 0 }
jobs[1].callback(points, 195, jobs[1])
assert(arrived.legs[1].measured and Walks.Pending() == 0)
Walks.Clear()
map = 1
local unproved = plan(true)
Walks.Prepare(unproved, nil, false, function() end)
assert(#jobs == 2, "estimated costs must still be proved even on another continent")
Walks.Cancel()
loaded[0] = true
Walks.Prepare(plan(), nil, false, function() end)
assert(#jobs == 3, "already loaded terrain should still refine distant geometry")
-- A continent whose tiles load on arrival draws even an estimated walk as a placeholder, searched once they load.
Walks.Cancel()
away[0] = true
local abroad = plan(true)
Walks.Prepare(abroad, nil, false, function() end)
assert(#jobs == 3 and abroad.legs[1].walkDeferred and abroad.legs[1].walkPlaceholder, "no search before arrival")
assert(not abroad.legs[1].walkError, "a continent not entered yet is no missing map")
map = 0
assert(not Walks.NeedsPrepare(abroad), "arrival waits for the continent's tiles")
away[0] = nil
assert(Walks.NeedsPrepare(abroad))
Walks.Prepare(abroad, nil, false, function() end)
assert(#jobs == 4 and jobs[4].map == 0, "the walk is searched once its tiles load")
Walks.Cancel()
map = 1
print("journey_walks_spec: ok")

-- A failed search never leaves its straight placeholder as the leg's points, and never caches it as a measured
-- walk: a later Prepare must not resurrect the line (#894).
do
	Walks.Clear()
	Walks.Cancel()
	map = 0
	local failed = plan()
	local before = #jobs
	Walks.Prepare(failed, nil, false, function() end)
	assert(#jobs == before + 1, "the walk is searched")
	jobs[#jobs].callback(nil, "offmesh", jobs[#jobs])
	local leg = failed.legs[1]
	assert(not leg.measured and leg.walkPlaceholder, "a failed walk is an unmeasured placeholder")
	assert(#leg.walkPoints == 0, "the failed search drops the straight line")
	assert(Walks.Pending() == 0)
	local again = plan()
	local searched = #jobs
	Walks.Prepare(again, nil, false, function() end)
	leg = again.legs[1]
	assert(#jobs == searched, "the failure is cached, not searched again")
	assert(not leg.measured and leg.walkPlaceholder, "the cached failure stays unmeasured")
	assert(#leg.walkPoints == 0, "the cache does not resurrect the straight line")
end

-- A failed walk on one floor must never mask a walk at the same XY on another floor.
do
	Walks.Clear()
	Walks.Cancel()
	local lower, upper = plan(), plan()
	lower.legs[1].from.band = { lo = -0.25, hi = 0.25 }
	upper.legs[1].from.band = { lo = 5.75, hi = 6.25 }
	Walks.Prepare(lower, nil, false, function() end)
	jobs[#jobs].callback(nil, "unreachable", jobs[#jobs])
	assert(lower.legs[1].walkError == "unreachable")
	assert(not Walks.Measured(upper.legs[1]), "an old floor's failure must not count as this floor's measure")
	local searched = #jobs
	Walks.Prepare(upper, nil, false, function() end)
	assert(#jobs == searched + 1, "a new floor must be searched")
	local upperPoints = { upper.legs[1].from, upper.legs[1].to, wet = 0 }
	jobs[#jobs].callback(upperPoints, 20, jobs[#jobs])
	assert(upper.legs[1].measured and upper.legs[1].walkPoints == upperPoints)

	local equalUpper = plan()
	equalUpper.legs[1].from.band = { lo = 5.75, hi = 6.25 }
	assert(Walks.Measured(equalUpper.legs[1]).points == upperPoints, "equal band values share the measurement")
end

-- The old route may still be on screen while searching, but its old-floor geometry must not stand in.
do
	Walks.Clear()
	Walks.Cancel()
	local lower, upper = plan(), plan()
	local old, new = lower.legs[1], upper.legs[1]
	old.from.band = { lo = -0.25, hi = 0.25 }
	new.from.band = { lo = 5.75, hi = 6.25 }
	old.measured, old.walkDrawn = true, true
	old.walkPoints = { old.from, old.to }
	ns.OnWalk = function()
		return 1 -- The old path is still underneath in the plane.
	end
	assert(not Walks.SameJourney(upper, lower, 1, new.from), "overlapping floors represent different route starts")
	Walks.Prepare(upper, lower.legs, false, function() end)
	assert(new.walkPlaceholder and not new.walkDrawn, "do not draw geometry from the old floor")
end

-- A plan publishes as soon as the walk the player is on is measured. Every other walking leg is drawn from what is
-- already known: a layer line the plan's batches kept, or a straight placeholder.
do
	Walks.Clear()
	Walks.Cancel()
	map = 1
	loaded[1] = true
	local before = #jobs
	local multi = {
		legs = {
			{ mode = "walk", from = { map = 1, x = 1, y = 2 }, to = { map = 1, x = 3, y = 4 }, yards = 100 },
			{ mode = "flight", from = { map = 1, x = 3, y = 4 }, to = { map = 1, x = 5, y = 6 }, yards = 0 },
			{ mode = "walk", from = { map = 1, x = 5, y = 6 }, to = { map = 1, x = 7, y = 8 }, yards = 200 },
		},
	}
	local coarse = {
		{ map = 1, x = 5, y = 6 },
		{ map = 1, x = 6, y = 7 },
		{ map = 1, x = 7, y = 8 },
	}
	ns.Path.LayerPoints = function(m, _, to)
		return m == 1 and to.x == 7 and coarse or nil
	end
	Walks.Prepare(multi, nil, false, function() end)
	assert(#jobs == before + 1, "only the walk the player is on is searched")
	assert(Walks.Pending() == 1, "one search is running")
	local first, later = multi.legs[1], multi.legs[3]
	assert(later.walkPoints == coarse and later.walkPlaceholder and not later.measured)
	assert(not later.walkDrawn and not later.walkError, "the later walk is drawn as a hint")
	jobs[#jobs].callback({ first.from, first.to, wet = 0 }, 100, jobs[#jobs])
	assert(first.measured and Walks.Pending() == 0)
	-- Reaching the later leg measures it then, through the same queue.
	assert(Walks.NeedsPrepare(multi, 3), "the reached walk still needs its geometry")
	Walks.Prepare(multi, nil, false, function() end, 3)
	assert(#jobs == before + 2, "the reached walk is searched")
	jobs[#jobs].callback({ later.from, later.to, wet = 0 }, 200, jobs[#jobs])
	assert(later.measured and not later.walkPlaceholder and Walks.Pending() == 0)
	ns.Path.LayerPoints = noLayer
end

-- A reached walk that costs more than the plan chose it on tells the journey to search again; one that matches the
-- chosen cost does not.
do
	for _, measured in ipairs({ 200, 250 }) do
		Walks.Clear()
		Walks.Cancel()
		map = 1
		local multi = {
			legs = {
				{ mode = "walk", from = { map = 1, x = 1, y = 2 }, to = { map = 1, x = 3, y = 4 }, yards = 100 },
				{ mode = "flight", from = { map = 1, x = 3, y = 4 }, to = { map = 1, x = 5, y = 6 }, yards = 0 },
				{ mode = "walk", from = { map = 1, x = 5, y = 6 }, to = { map = 1, x = 7, y = 8 }, yards = 200 },
			},
		}
		Walks.Prepare(multi, nil, false, function() end)
		local first = multi.legs[1]
		jobs[#jobs].callback({ first.from, first.to, wet = 0 }, 100, jobs[#jobs])
		local done, replans = 0, 0
		Walks.Prepare(
			multi,
			nil,
			false,
			function()
				done = done + 1
			end,
			3,
			function()
				replans = replans + 1
			end
		)
		local later = multi.legs[3]
		jobs[#jobs].callback({ later.from, later.to, wet = 0 }, measured, jobs[#jobs])
		assert(done == 1 and replans == (measured > 200 and 1 or 0), "a costlier walk replans")
	end
end

-- A walk answered with rough stretches is shown at once and walked in full a stretch at a time, each refinement
-- landing on the leg and telling the journey, until no rough stretch is left.
do
	Walks.Clear()
	Walks.Cancel()
	map = 1
	local leg = plan().legs[1]
	local roughPlan = { legs = { leg } }
	Walks.Prepare(roughPlan, nil, false, function() end)
	local find = jobs[#jobs]
	local mid = { map = 0, x = 2, y = 3, rough = { 1, 2 } }
	local rough = { leg.from, mid, leg.to, wet = 0 }
	find.callback(rough, 195, find)
	assert(leg.walkPoints == rough and leg.measured, "the rough walk is drawn at once")
	local refine = jobs[#jobs]
	assert(refine.refine and refine.points == rough, "its rough stretch is walked next")
	local half = { leg.from, { map = 0, x = 1.5, y = 2.5 }, mid, leg.to, wet = 1 }
	refine.callback(half, nil, refine)
	assert(leg.walkPoints == half and leg.wet == 1 and refinedCalls == 1, "a refinement lands on the leg")
	assert(jobs[#jobs].refine and jobs[#jobs].points == half, "a walk still rough is walked on")
	local full = { leg.from, { map = 0, x = 1.5, y = 2.5 }, { map = 0, x = 2, y = 3 }, leg.to, wet = 1 }
	local last = #jobs
	jobs[last].callback(full, nil, jobs[last])
	assert(leg.walkPoints == full and refinedCalls == 2 and #jobs == last, "a walk with no rough stretch stops")
end

-- The map draws a partly refined walk as runs: walked stretches solid, rough ones in the placeholder's style, each run
-- starting where the last ended.
do
	local p = {}
	for i = 1, 6 do
		p[i] = { map = 0, x = i, y = 0 }
	end
	p[3].rough, p[4].rough = { 1 }, { 1, 2 }
	local runs = ns.Planner.WalkRuns(p)
	assert(#runs == 3, "walked, rough, walked")
	assert(not runs[1].rough and #runs[1].points == 2 and runs[1].points[2] == p[2])
	assert(runs[2].rough and runs[2].points[1] == p[2] and runs[2].points[3] == p[4])
	assert(not runs[3].rough and runs[3].points[1] == p[4] and runs[3].points[3] == p[6])
end
print("journey_walks refine: ok")
