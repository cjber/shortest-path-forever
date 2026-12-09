---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- The walking contract the planner and the map use. Walks are searched on the triangle mesh (Routing/MeshPath.lua,
-- sliced by Routing/MeshQueue.lua); this file adds the plain jobs that plan around them (Run), batches of walk costs
-- from one point (FindMany) and the bounds a plan takes before a walk is measured.
---@class SPFPath
local Path = {}
ns.Path = Path

local Mesh, T = ns.Mesh, ns.MeshTile
local huge, sqrt, max = math.huge, math.sqrt, math.max

-- Milliseconds of plain work a frame. A slice overruns it by about half a millisecond, inside the 3 ms frame rule
-- (#1080). The walks keep their own budget (Mesh.budget).
Path.budget = 2.5
Path.clock = debugprofilestop or function()
	return os.clock() * 1000
end

-- Plain jobs (plans and callbacks), run in order with callbacks first.
local queue = {}
local scheduled, pumped = false, false
local deadline = huge
local pump, combatWait

-- Plain work yields here once the frame's budget is spent, and goes on next frame. A call outside a job's own
-- coroutine never yields: the client can reach a callback from C (a secure hook, another addon's estimate), and no
-- yield may cross that (#717).
function Path.Checkpoint()
	if deadline < huge and Path.clock() > deadline then
		coroutine.yield()
	end
end

-- Next-frame scheduling, or after `seconds`; tests replace it.
---@param fn fun()
---@param seconds? number
function Path.after(fn, seconds)
	C_Timer.After(seconds or 0, fn)
end

local function schedule()
	if not scheduled and #queue > 0 then
		scheduled = true
		Path.after(pump)
	end
end

-- A callback runs as a job of its own at the head of the queue, under the budget left in the frame. It is meant to
-- record the answer and schedule what follows (Path.Run), never to plan itself.
local function notify(job, callback, a, b)
	if callback then
		local co = coroutine.create(function()
			if not job.cancelled then
				callback(a, b, job)
			end
		end)
		table.insert(queue, 1, { co = co, owner = job })
		schedule()
	end
end

-- Plain work so far, for the report's journey timings: frames that ran a slice, and their milliseconds.
Path.work = { frames = 0, cpu = 0 }

pump = function()
	scheduled, pumped = false, true
	if InCombatLockdown and InCombatLockdown() then
		if not combatWait then
			combatWait = CreateFrame("Frame")
			combatWait:SetScript("OnEvent", function(self)
				self:UnregisterEvent("PLAYER_REGEN_ENABLED")
				schedule()
			end)
		end
		combatWait:RegisterEvent("PLAYER_REGEN_ENABLED")
		return
	end
	local began = Path.clock()
	deadline = began + Path.budget
	repeat
		local job = table.remove(queue, 1)
		if not job then
			break
		end
		local co = job.co
		local ok, a, b = coroutine.resume(co, job)
		if not ok then
			job.done, job.co = true, nil
			-- A cancelled job belongs to a search already replaced: its throw is recorded, the current search runs on.
			local failed = (job.owner or job).onError
			if failed then
				ns.core.RecordError("journey search job", a)
				if not job.cancelled then
					failed()
				end
			else
				geterrorhandler()(a)
				if not job.cancelled then
					notify(job, job.callback, nil, "error")
				end
			end
		elseif job.cancelled then
			job.co = nil
		elseif coroutine.status(co) == "dead" then
			job.done, job.co = true, nil
			notify(job, job.callback, a, b)
		elseif a == "wait" then
			-- Waiting for a walk's callback, which resumes it: no queue slot until then.
			job.paused = true
		else
			queue[#queue + 1] = job
		end
	until Path.clock() >= deadline
	deadline = huge
	Path.work.frames, Path.work.cpu = Path.work.frames + 1, Path.work.cpu + Path.clock() - began
	schedule()
end

-- Idle work skips frames a queued job or walk holds or one since the last call spent, so they never share a budget.
-- Both queues are asked every time, so each forgets the frames it reported.
function Path.Busy()
	local busy = pumped or #queue > 0
	pumped = false
	return Mesh.Busy() or busy
end

-- Plain Lua work under the frame budget: a plan, an ordering, a callback's follow-up. fn runs in the job's own
-- coroutine, so Path.Checkpoint inside it yields at the deadline and the work goes on next frame; callback(a, b, job)
-- receives fn's first two results. Nothing between fn and a checkpoint may be a C call (pcall, a hook, a sort's
-- comparator): Lua 5.1 cannot yield across one (#717).
---@param fn fun(job: SPFPathJob): any, any
---@param callback? fun(a: any, b: any, job: SPFPathJob)
---@return SPFPathJob
function Path.Run(fn, callback)
	local job = { callback = callback, co = coroutine.create(fn) }
	table.insert(queue, 1, job)
	schedule()
	return job
end

-- A Path.Run job with a walk outstanding: its callback resumes it (Path.Resume) once it can proceed.
function Path.Wait()
	coroutine.yield("wait")
end

-- Walks ----------------------------------------------------------------------------------------------------------

-- Walks searched on the mesh, so Cancel, Pause and Resume reach the queue that runs them.
local walks = setmetatable({}, { __mode = "k" })

local function walk(job)
	walks[job] = true
	return job
end

-- The terrain over a point at height z: the depth (yd) of the lowest terrain floor above it, nil on the surface, over
-- open ground, or under a floor the client does not call terrain (a bridge, a canopy). A cave's floor has the
-- mountain's terrain above it (MeshTile.IsTerrain, docs/nav-format.md 4.7), which is the cover the walks' underground
-- cue reads (#1015). Decodes the point's tile, as a walk's own tiles are already decoded.
---@param map number
---@param x number
---@param y number
---@param z number
---@return number?
function Path.Depth(map, x, y, z)
	local row, col = T.At(x, y)
	local tile = T.Ready(map, row, col)
	if not tile then
		tile = T.Get(map, row, col)
		if not tile then
			return nil
		end
		T.Prepare(tile)
	end
	local X, Y = x * T.STEPS, y * T.STEPS
	local ceiling
	T.Stack(tile, X, Y, function(t)
		-- a walkable ground floor of the client's terrain over the point: a cave's roof, never a cliff face, which is
		-- steep and no floor
		if T.class(tile, t) == 0 and T.IsTerrain(tile, t) then
			local height = T.Height(tile, t, X, Y)
			if height > z and (not ceiling or height < ceiling) then
				ceiling = height
			end
		end
	end)
	return ceiling and ceiling - z or nil
end

-- The share of the segment a to b before it comes under the terrain, when one end is covered and the other is not, by
-- bisection on Path.Depth; nil when both ends are alike. The walks' drawing fades the covered part from this point
-- (#1015).
---@param map number
---@param a table
---@param b table
---@return number?
function Path.Entrance(map, a, b)
	local into = Path.Depth(map, b.x, b.y, b.z) ~= nil
	if (Path.Depth(map, a.x, a.y, a.z) ~= nil) == into then
		return nil
	end
	local lo, hi = 0, 1
	for _ = 1, 16 do
		local u = (lo + hi) / 2
		local x, y, z = a.x + (b.x - a.x) * u, a.y + (b.y - a.y) * u, a.z + (b.z - a.z) * u
		if (Path.Depth(map, x, y, z) ~= nil) == into then
			hi = u
		else
			lo = u
		end
	end
	return (lo + hi) / 2
end

-- Marks a walk's points with their depth under the terrain, and each segment that crosses the cover with the share of
-- it before the entrance (Path.Depth, Path.Entrance).
local function annotate(map, points)
	for _, p in ipairs(points) do
		p.depth = Path.Depth(map, p.x, p.y, p.z)
	end
	for i = 2, #points do
		local a, b = points[i - 1], points[i]
		-- A rough stretch is a straight line, not the walk: where it goes underground is known once it is refined.
		if not b.rough and (a.depth == nil) ~= (b.depth == nil) then
			a.depthCut = Path.Entrance(map, a, b)
		end
	end
	return points
end

-- A walk between two { x, y, z } points (z optional: it picks the floor to start or end on), searched sliced over
-- frames. callback(points, cost, job) or callback(nil, reason, job): points are { map, x, y, z } from the start to the
-- goal, and points.wet the yards over water. Cost is the walk's running yards, each swum yard counted as three unless
-- waterWalking; hazards (Journey/Hazards.lua) change the route chosen, not its cost. reason is "nodata", "offmesh",
-- "unreachable" or "error". With snapGoal, a goal off the mesh ends the walk where the mesh is nearest it.
---@param map number
---@param from SPFPoint
---@param to SPFPoint
---@param callback fun(points: SPFWalkPoints?, cost: number|string, job: SPFPathJob)
---@param waterWalking? boolean
---@param hazards? SPFHazards
---@param snapGoal? boolean
---@return SPFPathJob
function Path.Find(map, from, to, callback, waterWalking, hazards, snapGoal)
	return walk(Mesh.Find(map, from, to, function(points, cost, job)
		if points then
			annotate(map, points)
		end
		return callback(points, cost, job)
	end, waterWalking, hazards, snapGoal))
end

-- Walks a Find answer's first rough stretch in full: callback(points, nil, job) with the walk that stretch walked, or
-- callback(nil, reason, job).
---@param map number
---@param points SPFWalkPoints
---@param callback fun(points: SPFWalkPoints?, reason: string?, job: SPFPathJob)
---@param waterWalking? boolean
---@param hazards? SPFHazards
---@return SPFPathJob
function Path.Refine(map, points, callback, waterWalking, hazards)
	return walk(Mesh.Refine(map, points, function(refined, reason, job)
		if refined then
			annotate(map, refined)
		end
		return callback(refined, reason, job)
	end, waterWalking, hazards))
end

-- A walk's cost alone: callback(cost, reason, job), the cost Find gives or nil and its reason.
---@param map number
---@param from SPFPoint
---@param to SPFPoint
---@param callback fun(cost: number?, reason: string?, job: SPFPathJob)
---@param waterWalking? boolean
---@param hazards? SPFHazards
---@param connectors? SPFConnectorCache
---@return SPFPathJob
function Path.FindCost(map, from, to, callback, waterWalking, hazards, connectors)
	return walk(Mesh.FindCost(map, from, to, callback, waterWalking, hazards, connectors))
end

-- Whether the line from (x, y) at `height` to point is clear (Routing/MeshSight.lua).
Path.Sight = Mesh.Sight

---@param map number
---@return boolean
function Path.HasData(map)
	return Mesh.Has(map)
end

-- Whether some of map's walking data is already decoded, so drawing a walk there costs no load.
---@param map number
---@return boolean
function Path.IsLoaded(map)
	return T.Loaded(map)
end

-- How a point at height z stands against the terrain under it: "up" on a floor above it, "down" on one below it, nil
-- on the terrain itself, with no height, or where its tile is not decoded: a map pin asks, and never decodes.
---@param map number
---@param x number
---@param y number
---@param z number?
---@return "up"|"down"|nil
function Path.Ground(map, x, y, z)
	if type(z) ~= "number" then
		return nil
	end
	local tile = T.Ready(map, T.At(x, y))
	if not tile then
		return nil
	end
	local X, Y = x * T.STEPS, y * T.STEPS
	local stand = T.Stand(tile, X, Y, z)
	if not stand or T.IsTerrain(tile, stand) then
		return nil
	end
	local height, gap = T.Height(tile, stand, X, Y), nil
	T.Stack(tile, X, Y, function(t)
		if T.IsTerrain(tile, t) then
			gap = height - T.Height(tile, t, X, Y)
		end
	end)
	return gap and (gap > 0 and "up" or gap < 0 and "down") or nil
end
local function plane(from, to)
	local dx, dy = from.x - to.x, from.y - to.y
	return sqrt(dx * dx + dy * dy)
end

-- A walk's cost is never under its length in the plane: each stretch counts at least its yards, a fall its yards
-- in the plane among them. In running yards for both water modes, before the planner divides by walkSpeed.
---@param _ number the map
---@param from SPFPoint
---@param to SPFPoint
---@return number
function Path.LowerBound(_, from, to)
	return plane(from, to)
end

-- Batches ---------------------------------------------------------------------------------------------------------

-- The batch done: every target settled, or the search failed.
local function finished(job, reason)
	job.current, job.done, job.reason = nil, true, reason
	if not job.paused and job.callback then
		job.callback(job.costs, reason, job)
	end
end

-- Target `i` settled: its cost, or false. The answers go to progress while the batch runs; a paused batch keeps them
-- on the job for whoever resumes it. job.radius moves on to what every target still unsettled costs at least: the
-- nearest of them in the plane, or the search's own bound once it gives one, as the planner's charges count.
local function settled(job, i, cost, reason, bound)
	if job.cancelled or job.done then
		return
	end
	if reason == "error" then
		return finished(job, "error")
	end
	job.costs[i] = cost or false
	-- A walk off the mesh found no triangle on the map for either end, the batch's own point included.
	if reason == "offmesh" then
		job.offmesh = true
	end
	job.revision = job.revision + 1
	local order = job.order
	while job.next <= #order and job.costs[order[job.next]] ~= nil do
		job.next = job.next + 1
	end
	local n = order[job.next]
	job.radius = n and max(plane(job.from, job.targets[n]), bound or 0) or huge
	if not n then
		finished(job, job.offmesh and "offmesh" or nil)
	elseif not job.paused and job.progress then
		job.progress(job.costs, nil, job)
	end
end

-- The batch's search (Mesh.FindMany) over the targets not yet settled, queued as its own job.
local function search(job)
	local targets, index = {}, {}
	for _, i in ipairs(job.order) do
		if job.costs[i] == nil then
			targets[#targets + 1] = job.targets[i]
			index[#targets] = i
		end
	end
	-- Settles reach the batch from inside the search's job; each goes out on a later frame, in order, as a walk's
	-- answer does, so the journey's callbacks run outside it.
	local batch = Mesh.FindMany(
		job.map,
		job.from,
		targets,
		job.waterWalking,
		job.reverse,
		job.hazards,
		function(k, cost, reason, bound)
			Path.after(function()
				settled(job, index[k], cost, reason, bound)
			end)
		end,
		function()
			return job.paused or job.cancelled
		end,
		job.connectors
	)
	job.batch, job.current = batch, batch.job
	batch.job.owner = job
end

-- Walk costs from one point to many: callback(costs, reason, job) completes once and progress(costs, nil, job) runs
-- as each target settles. costs[i] is nil until settled, then the running-yard cost or false when no walk joins them;
-- reverse measures each target's walk to `from`. job.radius is a bound on every unsettled walk, as the hazard
-- profile charges it (math.huge once all are settled). A map with no walking data completes with every
-- cost false and reason "nodata".
---@param map number
---@param from SPFPoint
---@param targets SPFPoint[]
---@param callback fun(costs: (number|false)[], reason: string?, job: SPFPathJob)
---@param waterWalking? boolean
---@param reverse? boolean
---@param progress? fun(costs: (number|false)[], reason: nil, job: SPFPathJob)
---@param hazards? SPFHazards
---@param connectors? SPFConnectorCache
---@return SPFPathJob
function Path.FindMany(map, from, targets, callback, waterWalking, reverse, progress, hazards, connectors)
	local job = {
		map = map,
		from = from,
		targets = targets,
		waterWalking = waterWalking,
		hazards = hazards,
		connectors = connectors,
		reverse = reverse,
		callback = callback,
		progress = progress,
		costs = {},
		order = {},
		next = 1,
		radius = 0,
		revision = 0,
		offmesh = false,
	}
	if not Mesh.Has(map) then
		for i = 1, #targets do
			job.costs[i] = false
		end
		Path.after(function()
			if not job.cancelled then
				job.done, job.reason = true, "nodata"
				if not job.paused and job.callback then
					job.callback(job.costs, "nodata", job)
				end
			end
		end)
		return job
	end
	-- Even a target at the same XY can lie on a disconnected floor or need to snap to one.
	local distance = {}
	for i, target in ipairs(targets) do
		job.order[i] = i
		distance[i] = plane(from, target)
	end
	table.sort(job.order, function(a, b)
		return distance[a] < distance[b] or distance[a] == distance[b] and a < b
	end)
	job.valid = true
	job.radius = job.order[1] and distance[job.order[1]] or huge
	if job.order[1] then
		search(job)
	else
		-- Answers come on a later frame, as every walk's does.
		Path.after(function()
			if not job.cancelled then
				finished(job, nil)
			end
		end)
	end
	return job
end

-- Whether a finished or paused batch also answers from the exact same coordinates and matching floor data.
---@param job SPFPathJob?
---@param point SPFPoint
function Path.ReuseMany(job, point)
	if not job or not job.valid or job.map ~= point.map then
		return false
	end
	local from = job.from
	local a, b = from.band, point.band
	local sameBand = a == b or (a and b and a.lo == b.lo and a.hi == b.hi)
	return from.x == point.x and from.y == point.y and from.z == point.z and sameBand == true
end

-- Jobs --------------------------------------------------------------------------------------------------------------

local function unqueue(job)
	for i = #queue, 1, -1 do
		local queued = queue[i]
		if queued == job or queued.owner == job then
			table.remove(queue, i)
			if queued ~= job then
				queued.cancelled = true
			end
		end
	end
end

-- A paused job keeps what it settled and runs on from there after Resume; a callback still queued for it is dropped.
-- A walk already under way runs to its end.
---@param job SPFPathJob
function Path.Pause(job)
	if walks[job] then
		return Mesh.Pause(job)
	end
	job.paused = true
	if job.current then
		Mesh.Pause(job.current)
	end
	unqueue(job)
end

---@param job SPFPathJob
function Path.Resume(job)
	if walks[job] then
		return Mesh.Resume(job)
	end
	if not job.paused or job.done or job.cancelled then
		return
	end
	job.paused = false
	if job.targets then
		-- a batch whose search stopped for the pause queues the rest; one that never started is queued again
		if job.current.done then
			job.current = job.batch.resume()
			job.current.owner = job
		else
			Mesh.Resume(job.current)
		end
	else
		queue[#queue + 1] = job
		schedule()
	end
end

-- A batch whose costs are all a journey needs: it stops, and answers no one.
---@param job SPFPathJob
function Path.ReleaseMany(job)
	Path.Pause(job)
	job.callback, job.progress = nil, nil
end

---@param job SPFPathJob
function Path.Cancel(job)
	if walks[job] then
		return Mesh.Cancel(job)
	end
	job.cancelled = true
	if job.current then
		Mesh.Cancel(job.current)
		job.current = nil
	end
	unqueue(job)
	job.co = nil
end
