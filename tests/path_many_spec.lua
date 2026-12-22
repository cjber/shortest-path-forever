local ns = {}
for _, file in ipairs({ "Routing/PathGrid.lua", "Routing/Path.lua", "Routing/PathJobs.lua" }) do
	assert(loadfile(file))("ShortestPathForever", ns)
end
assert(loadfile("Data/Taxi.lua"))("ShortestPathForever", ns)
for _, map in ipairs({ 0, 1, 2991 }) do
	assert(loadfile("tools/load_nav.lua"))(map)
end
local Path = ns.Path

-- Verify the shipped graph, not just the generator. A format 1 graph is symmetric; a format 2 one is directed, since a
-- steep step is downhill only and a drop is never climbed, so a reverse edge may be absent. Every edge keeps the
-- price order that stays true either way: a swim yard never costs less than walking on water over the same step.
local Grid = ns.PathGrid
for _, map in ipairs({ 0, 1, 2991 }) do
	local state, count = Grid.State(map), 0
	for cluster in pairs(state.D.graph) do
		for _, from in ipairs(Grid.nodesOf(state, cluster - 1)) do
			local edges = Grid.adjacent(state, from)
			for i = 1, #edges, 3 do
				local to, swim, walk = edges[i], edges[i + 1], edges[i + 2]
				assert(swim >= walk, "an edge's swim cost is below its water-walking cost")
				if state.fmt < 2 then
					local reverse, symmetric = Grid.adjacent(state, to), false
					for j = 1, #reverse, 3 do
						if reverse[j] == from and reverse[j + 1] == swim and reverse[j + 2] == walk then
							symmetric = true
							break
						end
					end
					assert(symmetric, "asymmetric format 1 graph edge")
				end
				count = count + 1
			end
		end
	end
	print(string.format("map %d: %d directed graph edges", map, count))
end

local comparisons = 0
local function compare(map, from, targets, water)
	local costs = Path.FindManySync(map, from, targets, water)
	local reverse = Path.FindManySync(map, from, targets, water, true)
	for i, to in ipairs(targets) do
		local points, cost = Path.FindSync(map, from, to, water)
		assert(
			points and math.abs(costs[i] - cost) < 1e-6 or not points and costs[i] == false,
			string.format("forward %d/%d: %s vs %s", map, i, tostring(costs[i]), tostring(cost))
		)
		if points then
			assert(Path.LowerBound(map, from, to) <= cost + 1e-6, "geometric bound exceeded a forward cost")
		end
		points, cost = Path.FindSync(map, to, from, water)
		assert(
			points and math.abs(reverse[i] - cost) < 1e-6 or not points and reverse[i] == false,
			string.format("reverse %d/%d: %s vs %s", map, i, tostring(reverse[i]), tostring(cost))
		)
		if points then
			assert(Path.LowerBound(map, to, from) <= cost + 1e-6, "geometric bound exceeded a reverse cost")
		end
		comparisons = comparisons + 2
	end
end
for _, id in ipairs({ 26, 6, 25 }) do
	local from, targets = ns.TaxiNodes[id], {}
	for _, target in pairs(ns.TaxiNodes) do
		if target.map == from.map then
			targets[#targets + 1] = target
		end
	end
	targets[#targets + 1] = { x = 0, y = 100000 }
	targets[#targets + 1] = { x = 5500, y = -1500 }
	for _, water in ipairs({ false, 1 }) do
		compare(from.map, from, targets, water)
	end
end
-- Same-cluster, zero distance, rooftop fallback, layered landings and directed local water costs.
for _, water in ipairs({ false, 1.5, 1 }) do
	compare(0, { x = -5293, y = -3157 }, {
		{ x = -5293, y = -3157 },
		{ x = -5300, y = -3200 },
		{ x = -5293, y = -3220 },
		{ x = -9010, y = 870 },
		{ x = 1596.15, y = 291.8, z = -40.784 },
		{ x = 1596.15, y = 291.8, z = 55.718 },
	}, water)
end
local off = Path.FindManySync(1, { x = 5500, y = -1500 }, { ns.TaxiNodes[27] })
assert(off[1] == false)
local missing, reason = Path.FindManySync(999, { x = 0, y = 0 }, { { x = 1, y = 1 } })
assert(missing[1] == false and reason == "nodata")

local frame, called, done
Path.after = function(fn)
	frame = fn
end
Path.budget = -1
local cancelled = Path.FindMany(1, ns.TaxiNodes[27], { ns.TaxiNodes[32] }, function()
	called = true
end)
frame()
assert(cancelled.frames == 1 and coroutine.status(cancelled.co) == "suspended")
Path.Cancel(cancelled)
local job = Path.FindMany(1, ns.TaxiNodes[27], { ns.TaxiNodes[32] }, function(costs, err, finished)
	assert(costs[1] and not err)
	done = finished
end)
Path.budget = 3
while frame do
	local fn = frame
	frame = nil
	fn()
end
assert(not called and done == job and job.frames > 1)
assert(job.reason == nil, "a found batch keeps no reason")
-- A finished batch keeps its answer on the job, for a caller whose queued callback a pause dropped.
local nodata = Path.FindMany(999, { x = 0, y = 0 }, { { x = 1, y = 1 } }, function() end)
Path.Pause(nodata)
Path.Resume(nodata)
while frame do
	local fn = frame
	frame = nil
	fn()
end
assert(nodata.done and nodata.reason == "nodata" and nodata.costs[1] == false, "the job says why it found nothing")
-- An invalid job reports one terminal error and leaves a geometry job behind it runnable.
local previousHandler, reported, failures = rawget(_G, "geterrorhandler"), nil, 0
rawset(_G, "geterrorhandler", function()
	return function(message)
		reported = message
	end
end)
Path.FindMany(0, { x = "invalid", y = 0 }, { { x = 0, y = 0 } }, function(costs, err)
	assert(costs == nil and err == "error")
	failures = failures + 1
end)
local recovered
Path.Find(0, { x = -9459, y = 43 }, { x = -8914, y = -135 }, function(points)
	recovered = points
end)
while frame do
	local fn = frame
	frame = nil
	fn()
end
rawset(_G, "geterrorhandler", previousHandler)
assert(reported and failures == 1 and recovered)
print(string.format("path_many_spec: %d exact forward/reverse comparisons, queue and cancellation ok", comparisons))

-- Every published frontier bounds every still-unsettled target, even while another map's local grid
-- search owns the scratch heap. Pausing one batch must leave its peer and a geometry search runnable.
local isolated = {}
for _, file in ipairs({ "Routing/PathGrid.lua", "Routing/Path.lua", "Routing/PathJobs.lua" }) do
	assert(loadfile(file))("ShortestPathForever", isolated)
end
Path = isolated.Path
Path.clusters = 4
Path.after = function(fn)
	frame = fn
end
local sources = { ns.TaxiNodes[26], ns.TaxiNodes[6] }
local targetLists = {
	{ ns.TaxiNodes[27], ns.TaxiNodes[39], ns.TaxiNodes[26], { x = 5500, y = -1500 } },
	{ ns.TaxiNodes[7], ns.TaxiNodes[6], ns.TaxiNodes[67] },
}
local expected, incremental, complete = {}, {}, {}
for i, from in ipairs(sources) do
	expected[i] = Path.FindManySync(from.map, from, targetLists[i], i == 2 and 1, i == 2)
end
local realClock, fakeTime, pauses = Path.clock, 0, 0
Path.clock = function()
	fakeTime = fakeTime + 0.01
	return fakeTime
end
Path.budget = 0.05
local function check(i, costs, current)
	for target, cost in ipairs(expected[i]) do
		if costs[target] ~= nil then
			assert(costs[target] == cost, "an incremental cost must already be exact")
		elseif cost then
			assert(current.radius <= cost + 1e-6, "frontier exceeded an unsettled target's cost")
		end
	end
end
for i, from in ipairs(sources) do
	incremental[i] = Path.FindMany(
		from.map,
		from,
		targetLists[i],
		function(costs, err, current)
			assert(not err)
			check(i, costs, current)
			complete[i] = true
		end,
		i == 2 and 1,
		i == 2,
		function(costs, _, current)
			check(i, costs, current)
			if i == 1 and pauses == 0 and current.radius > 0 then
				Path.Pause(current)
				pauses = pauses + 1
			end
		end
	)
end
local geometry
Path.Find(1, ns.TaxiNodes[26], ns.TaxiNodes[39], function(points)
	geometry = points
end)
while frame do
	local fn = frame
	frame = nil
	fn()
end
assert(pauses == 1 and not complete[1] and complete[2] and geometry)
local released = incremental[1]
local callback, progressCallback, savedCosts = released.callback, released.progress, released.costs
Path.ReleaseMany(released)
assert(not released.co and not released.scratch and not released.callback and not released.progress)
-- Asked from a path job, as the journey search asks: its source cluster may have been let go meanwhile.
local reused
Path.Run(function()
	reused = Path.ReuseMany(released, sources[1], true)
end)
while frame do
	local fn = frame
	frame = nil
	fn()
end
assert(released.costs == savedCosts and reused)
released.callback, released.progress = callback, progressCallback
Path.Resume(released)
while frame do
	local fn = frame
	frame = nil
	fn()
end
assert(complete[1])
-- Roads and hazards charge the walk they choose, never the yards it reports, so the frontier is bounded in yards too.
local charged = {
	key = "charged",
	roads = true,
	roadFactor = 1.5,
	Point = function(_, x)
		return x > 5000 and 3 or 1
	end,
	Charged = function()
		return true
	end,
	Near = function()
		return false
	end,
}
expected[3] = Path.FindManySync(1, sources[1], targetLists[1], nil, false, charged)
local slices = 0
Path.FindMany(
	1,
	sources[1],
	targetLists[1],
	function(costs, err, current)
		assert(not err)
		check(3, costs, current)
		complete[3] = true
	end,
	nil,
	false,
	function(costs, _, current)
		check(3, costs, current)
		slices = slices + 1
	end,
	charged
)
while frame do
	local fn = frame
	frame = nil
	fn()
end
assert(complete[3] and slices > 1, "the charged batch is checked while it runs")
Path.clock, Path.budget = realClock, 3
print("incremental frontier bounds, cross-map interleaving, pause/release/resume and geometry: ok")
