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
local huge, sqrt = math.huge, math.sqrt

-- Plain work runs under the frame allowance the walks also use (Mesh.Allowance, Routing/MeshQueue.lua): the two
-- queues share it.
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
	deadline = began + Mesh.Allowance(began)
	repeat
		local job = table.remove(queue, 1)
		if not job then
			break
		end
		local co = job.co
		local outer = ns.MeshPhase.Enter("plan")
		local ok, a, b = coroutine.resume(co, job)
		ns.MeshPhase.Enter(outer)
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
	local spent = Path.clock() - began
	Mesh.Spent(spent)
	Path.work.frames, Path.work.cpu = Path.work.frames + 1, Path.work.cpu + spent
	schedule()
end

-- Idle work skips frames a queued job or walk holds or one since the last call spent, so they never share a frame's
-- allowance. Both queues are asked every time, so each forgets the frames it reported.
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
	return walk(Mesh.Find(map, from, to, callback, waterWalking, hazards, snapGoal))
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
	return walk(Mesh.Refine(map, points, callback, waterWalking, hazards))
end

-- A walk's cost alone: callback(cost, reason, job), the cost Find gives or nil and its reason.
---@param map number
---@param from SPFPoint
---@param to SPFPoint
---@param callback fun(cost: number?, reason: string?, job: SPFPathJob)
---@param waterWalking? boolean
---@param hazards? SPFHazards
---@param store SPFEndStore?
---@param role string?
---@return SPFPathJob
function Path.FindCost(map, from, to, callback, waterWalking, hazards, store, role)
	return walk(Mesh.FindCost(map, from, to, callback, waterWalking, hazards, store, role))
end

-- Whether the line from (x, y) at `height` to point is clear (Routing/MeshSight.lua).
Path.Sight = Mesh.Sight

---@param map number
---@return boolean
function Path.HasData(map)
	return Mesh.Has(map)
end

-- Whether map has walking data that loads only on arriving there (behind its loading screen).
---@param map number
---@return boolean
function Path.Away(map)
	return Mesh.Away(map)
end

-- Whether some of map's walking data is already decoded, so drawing a walk there costs no load.
---@param map number
---@return boolean
function Path.IsLoaded(map)
	return T.Loaded(map)
end

-- The long-range layer's kept route between two ends as a coarse line, for a walk not measured yet: the entrances its
-- search passed through, in walking order. nil when no batch kept a route for this pair, hazards and swimming mode.
---@param map number
---@param from SPFPoint
---@param to SPFPoint
---@param waterWalking? boolean
---@param hazards? SPFHazards
---@return SPFWalkPoints?
function Path.LayerPoints(map, from, to, waterWalking, hazards)
	local route = Mesh.LayerRoute(map, from, to, waterWalking, hazards)
	if not route then
		return nil
	end
	local d = route.data
	local points = { { map = map, x = from.x, y = from.y } }
	for _, e in ipairs(route.chain) do
		points[#points + 1] = { map = map, x = d.ex[e] / T.STEPS, y = d.ey[e] / T.STEPS }
	end
	points[#points + 1] = { map = map, x = to.x, y = to.y }
	return points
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

-- The batch done: every target settled, or the search failed. Its answer is delivered even when the batch was paused
-- with its search already under way: a paused job has no other way to report costs it settled.
local function finished(job, reason)
	job.current, job.done, job.reason = nil, true, reason
	if job.callback then
		job.callback(job.costs, reason, job)
	end
end

-- Target `i` settled: its cost, or false. The answers go to progress while the batch runs; a paused batch keeps them
-- on the job for whoever resumes it. job.radius moves on to what every target still unsettled costs at least: the
-- nearest of them in the plane. A lazy batch never completes: each request settles on its own and later ones follow.
local function settled(job, i, cost, reason)
	if job.cancelled or job.done then
		return
	end
	if reason == "error" then
		job.adding = {}
		return finished(job, "error")
	end
	job.costs[i] = cost or false
	job.adding[i] = nil
	-- A walk off the mesh found no triangle on the map for either end, the batch's own point included.
	if reason == "offmesh" then
		job.offmesh = true
	end
	job.revision = job.revision + 1
	if job.lazy then
		job.radius = huge
		if not job.paused and job.progress then
			job.progress(job.costs, nil, job)
		end
		return
	end
	local order = job.order
	while job.next <= #order and job.costs[order[job.next]] ~= nil do
		job.next = job.next + 1
	end
	local n = order[job.next]
	job.radius = n and plane(job.from, job.targets[n]) or huge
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
		function(k, cost, reason)
			Path.after(function()
				settled(job, index[k], cost, reason)
			end)
		end,
		function()
			return job.paused or job.cancelled
		end,
		job.store,
		job.role,
		job.targetRole
	)
	job.batch, job.current = batch, batch.job
	batch.job.owner = job
end

local function SamePoint(a, b)
	return a.map == b.map and a.x == b.x and a.y == b.y and a.z == b.z
end

-- A lazy batch's next request: the index of `target` (appended when the batch did not know it) and its walk's search.
-- The cost arrives through progress like any other settle, and asking again for a settled or searching target only
-- returns its index.
---@param target SPFPoint
---@return integer
local function add(job, target)
	local index
	for i, known in ipairs(job.targets) do
		if SamePoint(known, target) then
			index = i
			break
		end
	end
	if not index then
		index = #job.targets + 1
		job.targets[index], job.order[index] = target, index
	end
	if job.costs[index] ~= nil or job.adding[index] or job.done or job.cancelled then
		return index
	end
	job.adding[index] = true
	job.revision = job.revision + 1
	if not job.batch then
		-- One mesh batch for every request: its source spread, gate search and long-range layer are shared by each
		-- target, so a later request costs its own end and walk, never the batch's setup again.
		job.batch = Mesh.FindMany(
			job.map,
			job.from,
			job.targets,
			job.waterWalking,
			job.reverse,
			job.hazards,
			function(i, cost, reason)
				Path.after(function()
					settled(job, i, cost, reason)
				end)
			end,
			function()
				return job.paused or job.cancelled
			end,
			job.store,
			job.role,
			job.targetRole,
			true
		)
	end
	job.batch.add(job.targets[index])
	job.current = job.batch.job
	job.current.owner = job
	return index
end

-- Walk costs from one point to many: callback(costs, reason, job) completes once and progress(costs, nil, job) runs
-- as each target settles. costs[i] is nil until settled, then the running-yard cost or false when no walk joins them;
-- reverse measures each target's walk to `from`. job.radius is the nearest unsettled target's distance in the plane,
-- as every later target is at least that far; a lazy batch has no radius because its targets wait on request.
-- A map with no walking data completes with every cost false and reason "nodata". A lazy batch prices only the
-- targets job.add(target) asks for, one at a time, sharing this batch's end store and swimming mode.
---@param map number
---@param from SPFPoint
---@param targets SPFPoint[]
---@param callback fun(costs: (number|false)[], reason: string?, job: SPFPathJob)
---@param waterWalking? boolean
---@param reverse? boolean
---@param progress? fun(costs: (number|false)[], reason: nil, job: SPFPathJob)
---@param hazards? SPFHazards
---@param store SPFEndStore?
---@param role string?
---@param targetRole string?
---@param lazy? boolean price only targets job.add asks for
---@return SPFPathJob
function Path.FindMany(
	map,
	from,
	targets,
	callback,
	waterWalking,
	reverse,
	progress,
	hazards,
	store,
	role,
	targetRole,
	lazy
)
	local job = {
		map = map,
		from = from,
		targets = targets,
		waterWalking = waterWalking,
		hazards = hazards,
		store = store,
		role = role,
		targetRole = targetRole,
		reverse = reverse,
		callback = callback,
		progress = progress,
		lazy = lazy,
		adding = {},
		costs = {},
		order = {},
		next = 1,
		radius = 0,
		revision = 0,
		offmesh = false,
	}
	function job.add(point)
		return add(job, point)
	end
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
	-- An equal distance is broken by where the target stands, then by its place in the batch: never by when a search
	-- learned of it.
	table.sort(job.order, function(a, b)
		if distance[a] ~= distance[b] then
			return distance[a] < distance[b]
		end
		local ta, tb = targets[a], targets[b]
		if ta.x ~= tb.x then
			return ta.x < tb.x
		end
		if ta.y ~= tb.y then
			return ta.y < tb.y
		end
		return a < b
	end)
	job.valid = true
	job.radius = job.order[1] and distance[job.order[1]] or huge
	if lazy then
		return job
	end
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
	if job.lazy then
		if job.current and not job.current.done then
			Mesh.Resume(job.current)
		end
	elseif job.targets then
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
