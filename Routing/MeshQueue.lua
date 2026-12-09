---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- Sliced jobs for the walk search (Routing/Mesh.lua) and tile decoding. A job runs as a coroutine within a frame
-- budget. Jobs run one at a time: the search state is shared. A job someone waits to see (`draw`: a drawn walk, a
-- decode) runs before the cost walks queued ahead of it that have not started.
---@class SPFMesh
local Mesh = ns.Mesh
local T, Phase = ns.MeshTile, ns.MeshPhase
local floor, huge = math.floor, math.huge

local queue, scheduled, pumped = {}, false, false
local min, max = math.min, math.max
-- Milliseconds a frame for the planner's two queues, this one and the plain jobs in Routing/Path.lua: they share one
-- allowance. A player waiting for a route has nothing to follow yet, so the search is that frame's one-off work: it
-- takes 16 ms on the move, where a frame is tight, and what a 30 fps frame leaves standing once the rest of the game
-- is spent, 16 to 30 ms. Once a route is drawn both queues only refine an answer the player already has, and keep to
-- 4 ms a frame between them.
Mesh.waitingFloor, Mesh.waitingCap, Mesh.shown = 16, 30, 4
local FRAME, MARGIN = 1000 / 30, 6
-- A first search is in flight and nothing is drawn to follow yet: Journey/JourneySearch.lua sets it while the player
-- waits, and Mesh.Allowance reads it.
Mesh.waiting = false
-- Specs and tools that drive the queues without a client frame set the allowance every pump gets instead of the rule
-- above: math.huge for none (tools/mesh_walks.lua), a tiny value to slice hard (tests/mesh_search_spec.lua).
Mesh.limit = nil

-- The rest of the game's frame time, a running estimate that rises fast and falls slowly, so a heavy frame is
-- believed at once and a light one only once it lasts. It starts at a 60 fps frame. spent is what both queues ran
-- since the frame `began`; an idle gap samples as one heavy frame, which only holds a standing search at its floor.
local other = 1000 / 60
local spent, began = 0, nil
-- The frame `began` belongs to, as the client's GetTime: it holds one value for the whole frame, so a call reading
-- another value opens the next frame. No GetTime (offline tools) means every call opens one.
local frameKey

---Milliseconds this frame's pump may run. The frame's second pump gets what the first left.
---@param now number
---@return number
function Mesh.Allowance(now)
	if Mesh.limit then
		return Mesh.limit
	end
	local key = GetTime and GetTime()
	if key == nil or not began or key ~= frameKey then
		if began then
			local sample = min(max(now - began - spent, 0), 200)
			other = other + (sample > other and 0.5 or 0.05) * (sample - other)
		end
		began, spent, frameKey = now, 0, key
	end
	-- a client that cannot say counts as moving
	local moving = not GetUnitSpeed or GetUnitSpeed("player") ~= 0
	if not Mesh.waiting then
		return max(Mesh.shown - spent, 0)
	end
	if moving then
		return Mesh.waitingFloor
	end
	return min(max(FRAME - other - MARGIN - spent, Mesh.waitingFloor), Mesh.waitingCap)
end

---Records what a pump spent, off the frame's allowance left for the other queue.
---@param ms number
function Mesh.Spent(ms)
	spent = spent + ms
end

Mesh.after = function(fn)
	C_Timer.After(0, fn)
end

local pump, combatWait
local function schedule()
	if not scheduled and queue[1] then
		scheduled = true
		Mesh.after(pump)
	end
end

-- The job to run: the front one, unless it has not started and a drawn job waits behind it.
local function front()
	local job = queue[1]
	if not job.started and not job.draw then
		for i = 2, #queue do
			if queue[i].draw then
				job = table.remove(queue, i)
				table.insert(queue, 1, job)
				break
			end
		end
	end
	return job
end

-- Walks wait until combat ends.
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
	local started = T.clock()
	local finish = started + Mesh.Allowance(started)
	repeat
		if not queue[1] then
			break
		end
		local job = front()
		local t0 = T.clock()
		T.Deadline(finish)
		job.started = true
		local outer = Phase.Enter(job.phase)
		local ok, err = coroutine.resume(job.co)
		job.phase = Phase.Enter(outer) or job.phase
		T.Deadline(huge)
		local used = T.clock() - t0
		job.cpu = job.cpu + used
		Phase.jobs[job.kind] = (Phase.jobs[job.kind] or 0) + used
		if coroutine.status(job.co) == "dead" then
			-- By identity: the job's own callback may have cancelled it already.
			for i = 1, #queue do
				if queue[i] == job then
					table.remove(queue, i)
					break
				end
			end
			job.done = true
			local answered = ok
			if ok and job.finish then
				-- The decode's answer leaves the coroutine and the callback runs here, so an error in the callback
				-- is not taken for a failed decode (which would call it a second time).
				answered, err = pcall(job.finish, err)
			end
			if not answered then
				if not ok then
					Mesh.Release()
				end
				-- A job a journey owns tells the journey, which records the error and searches again; a throw in the
				-- callback itself is reported and never answered a second time.
				local failed = (job.owner or job).onError
				if failed then
					ns.core.RecordError("walk", err)
					failed()
				else
					if geterrorhandler then
						geterrorhandler()(err)
					end
					if not ok then
						job.callback(nil, "error")
					end
				end
			end
		end
	until T.clock() >= finish
	Mesh.Spent(T.clock() - started)
	schedule()
end

-- Queues coroutine fn as a job; callback(nil, "error") answers it when fn fails (reported to the error handler).
-- With `finish`, fn's return value goes to finish(value) once the job has ended.
local function enqueue(callback, fn, finish)
	local job =
		{ callback = callback, co = coroutine.create(fn), cpu = 0, finish = finish, kind = "walk", phase = "walk" }
	queue[#queue + 1] = job
	schedule()
	return job
end

---Queues fn to run sliced in the planner's frame allowance, never inside this call; callback(nil, "error") answers
---when fn fails. With `finish`, fn's return value goes to finish(value) outside the coroutine once the job has ended.
---Returns the job, which Mesh.Cancel drops.
Mesh.Queue = enqueue

---Drops a queued walk; one already searching stops and releases its tiles. The job is marked cancelled, which
---callers test.
function Mesh.Cancel(job)
	job.cancelled = true
	for i = #queue, 1, -1 do
		if queue[i] == job then
			table.remove(queue, i)
			if i == 1 and coroutine.status(job.co) == "suspended" then
				Mesh.Release()
			end
		end
	end
end

---Takes a job out of the queue until Mesh.Resume. A search already under way holds the search state, which is
---shared, so it keeps its slot and runs to its end.
function Mesh.Pause(job)
	if job.started then
		return
	end
	for i = #queue, 1, -1 do
		if queue[i] == job then
			table.remove(queue, i)
			job.paused = true
		end
	end
end

---Queues a paused job again to run on where it stopped.
function Mesh.Resume(job)
	if job.paused and not job.cancelled then
		job.paused = false
		queue[#queue + 1] = job
		schedule()
	end
end

---Whether a frame ran a job since the last call, or one is queued: idle work skips such frames, as Path.Busy.
function Mesh.Busy()
	local busy = pumped or queue[1] ~= nil
	pumped = false
	return busy
end

---Queues decoding tiles `keys` (row * T.ROW + col) of `map` for a reader outside a walk, in the planner's frame
---allowance: callback(tiles) gets each prepared tile (MeshTile.Prepare) by key, none for a key the map lacks; nil on
---an error.
function Mesh.Decode(map, keys, callback)
	local job = enqueue(callback, function()
		local tiles = {}
		for _, key in ipairs(keys) do
			local tile = T.Get(map, floor(key / T.ROW), key % T.ROW)
			if tile then
				tiles[key] = T.Prepare(tile)
			end
		end
		return tiles
	end, callback)
	job.draw, job.kind, job.phase = true, "decode", "tile load"
	return job
end
