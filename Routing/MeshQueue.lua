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
-- Milliseconds a frame. On the move a walk keeps to the 3 ms frame rule. Standing still the player is waiting on the
-- walk (WFA-13's one-off job), so it takes the frame's headroom: what is left of a 30 fps frame once the rest of the
-- game's frame time is spent, never under the moving budget and never over `most`.
Mesh.budget, Mesh.most = 3, 24
local FRAME, MARGIN = 1000 / 30, 4
-- The rest of the game's frame time, a running estimate that rises fast and falls slowly, so a heavy frame is
-- believed at once and a light one only once it lasts. It starts at a 60 fps frame. lastStart is the previous pump's
-- clock when that pump ran the frame before, lastSpent its work.
local other, lastStart, lastSpent = 1000 / 60, nil, 0

-- This frame's milliseconds for walks.
function Mesh.Allowance(now)
	if lastStart then
		local sample = min(max(now - lastStart - lastSpent, 0), 200)
		other = other + (sample > other and 0.5 or 0.05) * (sample - other)
	end
	lastStart = now
	-- a client that cannot say counts as moving
	if not GetUnitSpeed or GetUnitSpeed("player") ~= 0 then
		return Mesh.budget
	end
	return min(max(FRAME - other - MARGIN, Mesh.budget), Mesh.most)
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
		lastStart = nil
		return
	end
	local began = T.clock()
	local finish = began + Mesh.Allowance(began)
	while queue[1] and T.clock() < finish do
		local job = front()
		local t0 = T.clock()
		T.Deadline(finish)
		job.started = true
		local outer = Phase.Enter(job.phase)
		local ok, err = coroutine.resume(job.co)
		job.phase = Phase.Enter(outer) or job.phase
		T.Deadline(huge)
		local spent = T.clock() - t0
		job.cpu = job.cpu + spent
		Phase.jobs[job.kind] = (Phase.jobs[job.kind] or 0) + spent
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
	end
	lastSpent = T.clock() - began
	-- an idle gap is no frame to measure
	if not queue[1] then
		lastStart = nil
	end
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

---Queues fn to run sliced in the walks' frame budget, never inside this call; callback(nil, "error") answers when fn
---fails. With `finish`, fn's return value goes to finish(value) outside the coroutine once the job has ended. Returns
---the job, which Mesh.Cancel drops.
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

---Queues decoding tiles `keys` (row * T.ROW + col) of `map` for a reader outside a walk, in the walks' frame budget:
---callback(tiles) gets each prepared tile (MeshTile.Prepare) by key, none for a key the map lacks; nil on an error.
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
