-- A first search draws its estimate, then publishes only the route its proof commits, once every route the bounds
-- still allow has been proved.
-- A walk the player has not reached is drawn from what the plan knows and measured when they get there; a cancelled or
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

-- While a walk not yet measured could start a faster route, nothing is followed: the proof's route is the one route.
seconds.B = 280
begin()
assert(heard() == "searching" and not route)
local start, back = half()
assert(heard() == "rough" and not route, "the estimate is drawn at once, never followed")
geometry()
assert(heard() == "" and not route, "no route is followed while B's bound could beat A")
assert(#walking.waiting(walking.finds) == 0, "no walk is drawn before the proof")
exhaust()
finish(start)
finish(back)
geometry()
assert(heard() == "route" and via() == "B" and Search.Status() == 0, "the optimum is the route")
Search.Reset()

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

-- A walk beyond the one being followed is drawn from what the plan knows: the measurements it chose the leg on, or a
-- placeholder, and its geometry is searched when the player reaches it. (A walk on a map not read yet waits for
-- arrival; journey_arrival_spec covers that.)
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
assert(
	last.mode == "walk" and not last.measured and last.walkPlaceholder and #last.walkPoints >= 2,
	"the later walk from C is drawn without a search"
)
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
assert(#walking.finds == finds + 1 and last.measured, "the reached walk is measured then")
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

-- A retarget can arrive between position samples while the old batches are paused.
local many, connectors = ns.Path.FindMany, nil
ns.Path.FindMany = function(...)
	connectors = select(9, ...)
	return many(...)
end
begin()
assert(connectors and connectors.rows)
driver.move(nil)
Search.Start(enter.B, nil, progress, listen, true)
assert(connectors.rows == nil, "a retarget waiting for position releases the prior endpoint rows")
Search.Reset()
ns.Path.FindMany = many
print(
	"journey_progressive_spec: the proof publishes the one route, a later walk is drawn and measured when it is "
		.. "reached, a finished search stays quiet: ok"
)
