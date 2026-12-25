-- A first search draws its estimate, then follows a route of settled walks while the proof continues, once every
-- route the bounds still allow starts with the same walk.
-- The walk being followed is measured with the plan; a later walk waits until its leg is reached. A cancelled or
-- restarted search never speaks late.
local SPEED = 7
local function at(a, b)
	return a.map == b.map and a.x == b.x and a.y == b.y
end

local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns, walking = driver.ns, driver.path
local Search = ns.JourneySearch
walking.auto = false
walking.bound = function(_, from, to)
	-- What the walking search can promise before it has searched: the bare straight line.
	return math.sqrt((from.x - to.x) ^ 2 + (from.y - to.y) ^ 2)
end

-- Two passages lead on from the start's side to C, from A and from B; C walks on to the goal. A takes aSeconds to
-- walk to, B bSeconds once its walk is known.
local from, goal = { map = 1, x = 0, y = 0 }, { map = 1, x = 1000, y = 5000 }
local enter = { A = { map = 1, x = 500, y = 100 }, B = { map = 1, x = 500, y = 200 } }
local exit = { map = 1, x = 500, y = 4000 }
local exit2 = { map = 1, x = 900, y = 4600 }
ns.Portals = {
	{ name = "Passage to A", kind = "passage", from = enter.A, to = exit, seconds = 5 },
	{ name = "Passage to B", kind = "passage", from = enter.B, to = exit, seconds = 5 },
}
local seconds = { A = 300, B = 200 }
local origin = from
local function yards(a, b)
	if at(a, b) then
		return 0
	elseif at(a, origin) and at(b, enter.A) then
		return seconds.A * SPEED
	elseif at(a, origin) and at(b, enter.B) then
		return seconds.B * SPEED
	elseif at(b, goal) and at(a, exit) then
		return 600 * SPEED
	elseif at(b, goal) and at(a, exit2) then
		return seconds.D * SPEED
	end
	return 100000 * SPEED
end

local news, route, progress = {}, nil, { index = 1 }
local onRoute
local function listen(planned, what)
	news[#news + 1] = what
	if what == "route" then
		route, progress.index, progress.departed = planned, 1, false
		if onRoute then
			onRoute()
		end
	end
end
local function heard()
	local list = table.concat(news, " ")
	news = {}
	return list
end
local function via()
	return route and (at(route.legs[1].to, enter.A) and "A" or at(route.legs[1].to, enter.B) and "B")
end
local made
local function begin()
	made = #walking.batches
	origin = from
	driver.move(from)
	route, progress.index, progress.departed = nil, 1, false
	Search.Clear(false)
	Search.Start(goal, nil, progress, listen)
end
-- Settles some targets of an endpoint batch and runs the search's progress callback, as a slice of it would.
local function settle(batch, costOf)
	local costs = {}
	for i, target in ipairs(batch.targets) do
		costs[i] = costOf(target, i)
	end
	batch.costs, batch.valid, batch.revision = costs, true, batch.revision + 1
	batch.progress(costs, nil, batch)
	walking.runAll()
end
-- The start batch knows A; the goal batch knows everything: B is the walk still being searched.
local function half()
	local start, back = walking.batches[made + 1], walking.batches[made + 2]
	start.snapped, back.snapped = true, true
	settle(back, function(target)
		return yards(target, goal)
	end)
	settle(start, function(target)
		return at(target, enter.A) and yards(origin, target) or at(target, origin) and 0 or nil
	end)
	return start, back
end
local function geometry(fail)
	for _, job in ipairs(walking.waiting(walking.finds)) do
		if fail and fail(job) then
			walking.finish(job, nil, "unreachable")
		else
			walking.finish(job, { job.from, job.to }, yards(job.from, job.to))
		end
	end
end
-- Spends the probe budget on searches that learn nothing, so the endpoint searches must prove the route.
local function exhaust()
	for _, probe in ipairs(walking.waiting(walking.probes)) do
		probe.cpu = math.huge
		walking.finish(probe, nil, "spent")
	end
end
local function finish(batch)
	local costs = {}
	for i, target in ipairs(batch.targets) do
		costs[i] = at(batch.from, goal) and yards(target, goal) or yards(batch.from, target)
	end
	walking.finish(batch, costs)
end

-- While a walk not yet measured could start a faster route, nothing is followed: offering A would send the player one
-- way while the proof may choose B (#1032). The proof's route is then the one route.
seconds.B = 280
begin()
assert(heard() == "searching" and not route)
local start, back = half()
assert(heard() == "rough" and not route, "the estimate is drawn at once, never followed")
geometry()
assert(heard() == "" and not route, "no offer while B's bound could beat A")
assert(#walking.waiting(walking.finds) == 0, "no walk is drawn before the proof")
exhaust()
finish(start)
finish(back)
geometry()
assert(heard() == "route" and via() == "B" and not route.provisional, "the optimum is the route")
-- The later walk is measured as the next stage, after the walk on show (#1641).
assert(Search.Status() == 1 and #walking.waiting(walking.finds) == 1, "the later walk is searched next")
geometry()
assert(Search.Status() == 0, "every walk is measured")
Search.Reset()

-- With the first walk settled and shared by every route the bounds still allow, the player follows it while the goal
-- side is proved: two passages lead on from A, and the walk on from the second one is still being searched. The
-- proof keeps the offered route without redrawing it, or replaces it exactly once.
local portals = ns.Portals
ns.Portals = {
	{ name = "Passage to C", kind = "passage", from = enter.A, to = exit, seconds = 5 },
	{ name = "Passage to D", kind = "passage", from = enter.A, to = exit2, seconds = 5 },
}
local function exitOf(planned)
	local far = planned.legs[2] and planned.legs[2].to
	return far and (at(far, exit) and "C" or at(far, exit2) and "D")
end
for _, secondsD in ipairs({ 200, 900 }) do
	seconds.D = secondsD
	begin()
	assert(heard() == "searching" and not route)
	local startBatch, goalBatch = walking.batches[made + 1], walking.batches[made + 2]
	startBatch.snapped, goalBatch.snapped = true, true
	settle(goalBatch, function(target)
		return not at(target, exit2) and yards(target, goal) or nil
	end)
	settle(startBatch, function(target)
		return at(target, enter.A) and yards(origin, target) or at(target, origin) and 0 or nil
	end)
	assert(heard() == "rough" and not route)
	geometry()
	assert(heard() == "route" and via() == "A" and exitOf(route) == "C" and route.provisional, "follow the shared walk")
	assert(Search.Status() > 0 and select(2, Search.Status()) == 0, "the proof is still in progress")
	local first = route
	local leg = first.legs[1]
	assert(leg.measured and not leg.walkDeferred and #leg.walkPoints >= 2)
	exhaust()
	finish(startBatch)
	finish(goalBatch)
	geometry()
	if secondsD < 600 then
		assert(heard() == "route" and exitOf(route) == "D" and route ~= first, "replace the offer exactly once")
	else
		assert(heard() == "times" and route == first, "keep the offered route without redrawing")
	end
	assert(not route.provisional and Search.Status() == 0)
	driver.update(0.2)
	Search.Poll()
	geometry()
	assert(heard() == "", "the proved route stays in place")
	Search.Reset()
end
ns.Portals = portals

-- A cancelled search is never heard from again, though its rough route was drawn.
begin()
heard()
start, back = half()
assert(heard() == "rough")
Search.Cancel()
finish(start)
finish(back)
geometry()
assert(heard() == "" and not route, "a cancelled search is never heard from again")
Search.Reset()

-- A restart while the rough route shows (the travel policy changed) settles once to the optimum.
seconds.B = 200
begin()
heard()
start, back = half()
assert(heard() == "rough")
origin = { map = 1, x = 40, y = 10 }
driver.move(origin)
Search.Poll(true)
-- The goal's costs are kept; only the start's search begins again.
local previous = start
start = walking.batches[#walking.batches]
assert(start ~= previous and not start.reverse and previous.cancelled)
exhaust()
finish(start)
finish(back)
geometry()
local told = heard()
-- Nothing was followed, so the restart is a first search again: it draws its new estimate, then the one route.
assert(told == "searching rough route" and via() == "B", told)
geometry()
driver.update(0.2)
Search.Poll()
assert(heard() == "", "no oscillation after settling")
Search.Reset()

-- A walk beyond the one being followed is measured with the plan when its ground is already read: the whole route is
-- drawn as walked, not as a straight line across the map. (A walk on a map not read yet still waits for arrival;
-- journey_arrival_spec covers that.)
begin()
heard()
start, back = half()
exhaust()
finish(start)
finish(back)
geometry()
heard()
local settled = route
local last = settled.legs[#settled.legs]
-- Measured in stages (#1641): the walk from C is searched once the walk on show lands, not when its leg is reached.
assert(last.mode == "walk" and not last.measured and #walking.waiting(walking.finds) == 1, "the walk from C is next")
geometry()
assert(last.measured and not last.walkPlaceholder and #last.walkPoints >= 2, "the walk from C is drawn as walked")
local finds = #walking.finds
progress.index, progress.departed = #settled.legs, false
-- The journey resumes where the player now stands, at the exit of the passage.
origin = last.from
driver.move(origin)
made = #walking.batches
Search.Start(goal, settled, progress, listen)
finish(walking.batches[made + 1])
geometry()
assert(route == settled and progress.index == #settled.legs, "progress is kept")
assert(#walking.finds == finds, "reaching C reuses the measured walk")
assert(last.measured and not last.walkDeferred and #last.walkPoints >= 2, "the walk from C stays drawn")
assert(Search.Status() == 0)
Search.Reset()
-- A route listener can end the journey immediately, including a route starting at a passage.
from = enter.A
for _, stop in ipairs({ Search.Reset, Search.Cancel }) do
	onRoute = stop
	begin()
	heard()
	start, back = half()
	exhaust()
	finish(start)
	finish(back)
	geometry()
	assert(Search.Status() == 0, "a listener's cancellation leaves no endpoint searches running")
end
onRoute = nil
Search.Reset()

-- A bind point's walks finishing after the search has published its route are never heard from late (#516).
from = { map = 1, x = 0, y = 0 }
local hearth = { map = 1, x = 900, y = 4900, spell = 8690, cast = 10000, bind = true }
-- On cooldown: the search never waits for its walks, though it hears when they end.
ns.teleports, ns.teleportReady = { hearth }, { 10 ^ 12 }
local far, bound = true, walking.bound
-- B's walk looks too far to matter until the route is shown, then worth measuring, as a boat's later departure would.
walking.bound = function(map, a, b)
	if far and (at(a, enter.B) or at(b, enter.B)) then
		return 10 ^ 7
	end
	return bound(map, a, b)
end
begin()
local landing
start, back = nil, nil
for i = made + 1, #walking.batches do
	local batch = walking.batches[i]
	if at(batch.from, hearth) then
		landing = batch
	elseif batch.reverse then
		back = batch
	else
		start = batch
	end
end
-- Both have settled the targets on their own node; only B, far away, is still unknown.
back.snapped, start.snapped = true, true
settle(back, function(target)
	return yards(target, goal)
end)
settle(start, function(target)
	return not at(target, enter.B) and yards(origin, target) or nil
end)
geometry()
exhaust()
geometry()
assert(heard():find("route") and via() == "A" and Search.Status() == 0, "the search is over")
far = false
local costs = {}
for i = 1, #landing.targets do
	costs[i] = 1000
end
walking.finish(landing, costs)
assert(heard() == "" and via() == "A", "a search that is over is never heard from")
walking.bound, ns.teleports, ns.teleportReady = bound, nil, nil
Search.Reset()

-- Helpers for the companion portal fixtures below: each drives the same fake path with its own batches.
local function planar(a, b)
	return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2)
end
local function baseWaiting(list)
	local base = {}
	for _, job in ipairs(walking.waiting(list)) do
		base[job] = true
	end
	return base
end
local function newWaiting(list, base)
	local found = {}
	for _, job in ipairs(walking.waiting(list)) do
		if not base[job] then
			found[#found + 1] = job
		end
	end
	return found
end
local function findBatches(batchMark)
	local startJob, goalJob
	for i = batchMark + 1, #walking.batches do
		local job = walking.batches[i]
		if job.reverse then
			goalJob = job
		else
			startJob = job
		end
	end
	assert(startJob and goalJob, "both endpoint batches were searched")
	for _, job in ipairs({ startJob, goalJob }) do
		job.valid, job.snapped, job.cpu, job.revision = true, true, 1000, 1
	end
	return startJob, goalJob
end

-- A landmark answer while a companion portal's pair walk is still being measured never settles on that walk.
do
	local savedPortals, savedProviders, savedWalks = ns.Portals, ns.PortalProviders, ns.Walks
	local routes = {
		{
			name = "First hop",
			kind = "portal",
			from = { map = 1, x = 0, y = 0 },
			to = { map = 1, x = 0, y = -9000 },
			seconds = 5,
			custom = true,
		},
		{
			name = "Second hop",
			kind = "portal",
			from = { map = 1, x = 0, y = -11000 },
			to = { map = 1, x = 0, y = -20000 },
			seconds = 5,
			custom = true,
		},
	}
	ns.Portals = {}
	ns.PortalProviders = {
		Snapshot = function()
			return routes
		end,
	}
	-- Bake the outer endpoints only, so both batches select landmarks without a baked shortcut between portals.
	ns.Walks = {
		[1] = {
			["portal1999999 zzz"] = { 0, 0, 0 },
			["portal2000002 zzz"] = { 0, 0, 0 },
		},
	}
	local baseProbes = baseWaiting(walking.probes)
	local settledRoute
	local batchMark = #walking.batches
	driver.move({ map = 1, x = 0, y = 0 })
	Search.Clear(false)
	Search.Start({ map = 1, x = 0, y = -20000 }, nil, { index = 1 }, function(planned, what)
		if what == "route" then
			settledRoute = planned
		end
	end)
	local startJob, goalJob = findBatches(batchMark)
	for i, target in ipairs(startJob.targets) do
		startJob.costs[i] = planar(startJob.from, target)
	end
	for i, target in ipairs(goalJob.targets) do
		goalJob.costs[i] = planar(goalJob.from, target)
	end
	goalJob.progress(goalJob.costs, nil, goalJob)
	startJob.progress(startJob.costs, nil, startJob)
	walking.runAll()
	local landmarks = {}
	for _, probe in ipairs(newWaiting(walking.probes, baseProbes)) do
		if not (probe.from.y == -9000 and probe.to.y == -11000) then
			landmarks[#landmarks + 1] = probe
		end
	end
	assert(#landmarks == 4, "both endpoints measure their landmark")
	for _, probe in ipairs(landmarks) do
		probe.cpu = 1
		walking.finish(probe, planar(probe.from, probe.to))
	end
	local pairProbe
	for _, probe in ipairs(newWaiting(walking.probes, baseProbes)) do
		if probe.from.y == -9000 and probe.to.y == -11000 then
			pairProbe = probe
		end
	end
	assert(pairProbe, "the pair walk is still being measured")
	local pending, round = Search.Status()
	assert(pending > 0 and round == 0, "the search stays pending and does not settle on the unmeasured pair walk")
	assert(settledRoute == nil, "no route is settled before the pair walk is measured")
	pairProbe.cpu = 1
	walking.finish(pairProbe, planar(pairProbe.from, pairProbe.to))
	for _ = 1, 4 do
		for _, find in ipairs(newWaiting(walking.finds, {})) do
			walking.finish(find, { find.from, find.to }, planar(find.from, find.to))
		end
	end
	assert(
		settledRoute and settledRoute.legs[2].mode == "walk" and not settledRoute.legs[2].estimated,
		"the route is settled only with its pair walk measured"
	)
	Search.Reset()
	ns.Portals, ns.PortalProviders, ns.Walks = savedPortals, savedProviders, savedWalks
end

-- A reused start batch at a changed height estimates its start walks from here, matching the planner's start node.
do
	local savedPortals, savedProviders, savedWalks = ns.Portals, ns.PortalProviders, ns.Walks
	local savedFloor, savedReuse = ns.Floor, walking.Path.ReuseMany
	local S, G = { map = 1, x = 0, y = 0 }, { map = 1, x = 0, y = -9100 }
	local A1, B1 = { map = 1, x = 100, y = 0 }, { map = 1, x = 200, y = 0 }
	local EXIT = { map = 1, x = 0, y = -9000 }
	local routes = {
		{ name = "Route A", kind = "portal", from = A1, to = EXIT, seconds = 5, custom = true },
		{ name = "Route B", kind = "portal", from = B1, to = EXIT, seconds = 5, custom = true },
	}
	ns.Portals = {}
	ns.PortalProviders = {
		Snapshot = function()
			return routes
		end,
	}
	ns.Walks = {
		[1] = {
			["portal2000000 portal2000002"] = { 0, 0, 0 },
			["portal1999999 zzz"] = { 0, 0, 0 },
		},
	}
	walking.Path.ReuseMany = function()
		return true
	end
	local floorZ = 10
	ns.Floor = {
		Sample = function() end,
		Height = function()
			return floorZ
		end,
		Band = function() end,
		Landing = function() end,
		Split = function()
			return false
		end,
	}
	local Walks = Search.Walks
	local Prepare = Walks.Prepare
	local prepared = {}
	Walks.Prepare = function(plan, ...)
		local first = plan.legs[1]
		prepared[#prepared + 1] = {
			fromX = first and first.from.x,
			fromZ = first and first.from.z,
			toX = first and first.to.x,
			estimated = first and first.estimated,
			yards = first and first.yards,
		}
		return Prepare(plan, ...)
	end
	local baseProbes = baseWaiting(walking.probes)
	local batchMark = #walking.batches
	driver.move(S)
	Search.Clear(false)
	Search.Start(G, nil, { index = 1 }, function() end)
	walking.runAll()
	floorZ = 10.25
	Search.Start(G, nil, { index = 1 }, function() end)
	local startJob, goalJob = findBatches(batchMark)
	for i, target in ipairs(startJob.targets) do
		if at(target, G) then
			startJob.costs[i] = false
		elseif at(target, A1) then
			startJob.costs[i] = 800
		elseif at(target, B1) then
			startJob.costs[i] = 300
		elseif at(target, EXIT) then
			startJob.costs[i] = 10000
		end
	end
	for i, target in ipairs(goalJob.targets) do
		if at(target, A1) or at(target, B1) then
			goalJob.costs[i] = false
		end
	end
	goalJob.progress(goalJob.costs, nil, goalJob)
	startJob.progress(startJob.costs, nil, startJob)
	walking.runAll()
	local landmarks = {}
	for _, probe in ipairs(newWaiting(walking.probes, baseProbes)) do
		if probe.from.kind == nil and probe.to.kind == nil then
			landmarks[#landmarks + 1] = probe
		end
	end
	assert(#landmarks == 4, "start and goal measure their landmarks")
	for _, probe in ipairs(landmarks) do
		probe.cpu = 1
		walking.finish(probe, 50)
	end
	local offer = prepared[1]
	assert(
		offer and offer.fromZ == 10.25 and offer.toX == 200 and offer.yards == 300 and not offer.estimated,
		"the offer plan starts from here with the measured start walk to B"
	)
	Walks.Prepare = Prepare
	Search.Reset()
	ns.Floor = savedFloor
	walking.Path.ReuseMany = savedReuse
	ns.Portals, ns.PortalProviders, ns.Walks = savedPortals, savedProviders, savedWalks
end

-- The landmark offer's first walk is judged against the expected plan, not the proof plan's different first walk.
do
	local savedPortals, savedProviders, savedWalks = ns.Portals, ns.PortalProviders, ns.Walks
	local S, G = { map = 1, x = 0, y = 0 }, { map = 1, x = 0, y = -10000 }
	local A1, A2 = { map = 1, x = 100, y = 0 }, { map = 1, x = 0, y = -9000 }
	local B1, B2 = { map = 1, x = 1000, y = 0 }, { map = 1, x = 0, y = -9950 }
	local C1, C2 = { map = 1, x = 0, y = -9200 }, { map = 1, x = 0, y = -9800 }
	local routes = {
		{ name = "Route A", kind = "portal", from = A1, to = A2, seconds = 5, custom = true },
		{ name = "Route B", kind = "portal", from = B1, to = B2, seconds = 5, custom = true },
		{ name = "Route C", kind = "portal", from = C1, to = C2, seconds = 5, custom = true },
	}
	ns.Portals = {}
	ns.PortalProviders = {
		Snapshot = function()
			return routes
		end,
	}
	ns.Walks = { [1] = { ["portal1999999 portal2000001"] = { 50, 50, 50 } } }
	local Walks = Search.Walks
	local Prepare = Walks.Prepare
	local prepared = {}
	Walks.Prepare = function(plan, ...)
		local first = plan.legs[1]
		prepared[#prepared + 1] = {
			toX = first and first.to.x,
			estimated = first and first.estimated,
		}
		return Prepare(plan, ...)
	end
	local baseProbes = baseWaiting(walking.probes)
	local batchMark = #walking.batches
	driver.move(S)
	Search.Clear(false)
	Search.Start(G, nil, { index = 1 }, function() end)
	local startJob, goalJob = findBatches(batchMark)
	for i, target in ipairs(startJob.targets) do
		if at(target, A1) then
			startJob.costs[i] = 100
		elseif at(target, B1) then
			startJob.costs[i] = nil
		else
			startJob.costs[i] = false
		end
	end
	for i, target in ipairs(goalJob.targets) do
		if at(target, B2) then
			goalJob.costs[i] = 50
		elseif at(target, C2) then
			goalJob.costs[i] = 200
		else
			goalJob.costs[i] = false
		end
	end
	goalJob.progress(goalJob.costs, nil, goalJob)
	startJob.progress(startJob.costs, nil, startJob)
	walking.runAll()
	local landmarks = {}
	for _, probe in ipairs(newWaiting(walking.probes, baseProbes)) do
		if (at(probe.from, S) and at(probe.to, A1)) or (at(probe.from, A1) and at(probe.to, S)) then
			landmarks[#landmarks + 1] = probe
		end
	end
	assert(#landmarks == 2, "the start measures its landmark while the proof still prefers A")
	for _, probe in ipairs(landmarks) do
		probe.cpu = 1
		walking.finish(probe, 0)
	end
	local offer = prepared[1]
	assert(
		offer and offer.toX == 1000 and offer.estimated,
		"the offer starts with the expected plan's first walk to B, not the proof plan's walk to A"
	)
	Walks.Prepare = Prepare
	Search.Reset()
	ns.Portals, ns.PortalProviders, ns.Walks = savedPortals, savedProviders, savedWalks
end

-- Settling the proof stops any landmark jobs still running.
do
	local savedPortals, savedProviders, savedWalks = ns.Portals, ns.PortalProviders, ns.Walks
	local S, G = { map = 1, x = 0, y = 0 }, { map = 1, x = 0, y = -10000 }
	local A1, A2 = { map = 1, x = 100, y = 0 }, { map = 1, x = 0, y = -9000 }
	local B1, B2 = { map = 1, x = 1000, y = 0 }, { map = 1, x = 0, y = -9950 }
	local routes = {
		{ name = "Route A", kind = "portal", from = A1, to = A2, seconds = 5, custom = true },
		{ name = "Route B", kind = "portal", from = B1, to = B2, seconds = 5, custom = true },
	}
	ns.Portals = {}
	ns.PortalProviders = {
		Snapshot = function()
			return routes
		end,
	}
	ns.Walks = { [1] = { ["portal1999999 zzz"] = { 0, 0, 0 } } }
	local baseProbes = baseWaiting(walking.probes)
	local batchMark = #walking.batches
	driver.move(S)
	Search.Clear(false)
	Search.Start(G, nil, { index = 1 }, function() end)
	local startJob, goalJob = findBatches(batchMark)
	for i, target in ipairs(startJob.targets) do
		if at(target, A1) then
			startJob.costs[i] = 5000
		elseif at(target, B1) then
			startJob.costs[i] = nil
		else
			startJob.costs[i] = false
		end
	end
	for i, target in ipairs(goalJob.targets) do
		goalJob.costs[i] = at(target, B2) and 50 or false
	end
	goalJob.progress(goalJob.costs, nil, goalJob)
	startJob.progress(startJob.costs, nil, startJob)
	walking.runAll()
	local landmarks, walkProbe = {}, nil
	for _, probe in ipairs(newWaiting(walking.probes, baseProbes)) do
		if (at(probe.from, S) and at(probe.to, A1)) or (at(probe.from, A1) and at(probe.to, S)) then
			landmarks[#landmarks + 1] = probe
		elseif at(probe.from, S) and at(probe.to, B1) then
			walkProbe = probe
		end
	end
	assert(#landmarks == 2, "landmark jobs are running")
	assert(walkProbe, "the last walk is being probed")
	walkProbe.cpu = 1
	walking.finish(walkProbe, 300)
	for _, probe in ipairs(landmarks) do
		assert(probe.cancelled, "a landmark job is stopped once the proof settles")
	end
	assert(#newWaiting(walking.probes, baseProbes) == 0, "no landmark probe stays queued")
	Search.Reset()
	ns.Portals, ns.PortalProviders, ns.Walks = savedPortals, savedProviders, savedWalks
end

print(
	"journey_progressive_spec: the measured offer guides before the proof, the optimum replaces it only when different, "
		.. "a later walk is drawn when its leg is reached, a finished search stays quiet: ok"
)
