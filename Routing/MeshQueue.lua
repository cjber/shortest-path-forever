---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- Sliced jobs for the walk search (Routing/Mesh.lua) and tile decoding. A job runs as a coroutine within a frame
-- budget, as Routing/PathJobs.lua runs the cell grid's. Jobs run one at a time: the search state is shared.
local Mesh = ns.Mesh
local T = ns.MeshTile
local floor, huge = math.floor, math.huge

local queue, scheduled = {}, false
Mesh.budget = 3 -- milliseconds a frame

Mesh.after = function(fn)
	C_Timer.After(0, fn)
end

local pump
local function schedule()
	if not scheduled and queue[1] then
		scheduled = true
		Mesh.after(pump)
	end
end

pump = function()
	scheduled = false
	local finish = T.clock() + Mesh.budget
	while queue[1] and T.clock() < finish do
		local job = queue[1]
		T.Deadline(finish)
		local ok, err = coroutine.resume(job.co)
		T.Deadline(huge)
		if coroutine.status(job.co) == "dead" then
			table.remove(queue, 1)
			if not ok then
				Mesh.Release()
				if geterrorhandler then
					geterrorhandler()(err)
				end
				job.callback(nil, "error")
			end
		end
	end
	schedule()
end

-- Queues coroutine fn as a job; callback(nil, "error") answers it when fn fails (reported to the error handler).
local function enqueue(callback, fn)
	local job = { callback = callback, co = coroutine.create(fn) }
	queue[#queue + 1] = job
	schedule()
	return job
end

---Queues fn to run sliced in the walks' frame budget, never inside this call; callback(nil, "error") answers when fn
---fails. Returns the job, which Mesh.Cancel drops.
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

---Queues decoding tiles `keys` (row * 100 + col) of `map` for a reader outside a walk, in the walks' frame budget:
---callback(tiles) gets each prepared tile (MeshTile.Prepare) by key, none for a key the map lacks; nil on an error.
function Mesh.Decode(map, keys, callback)
	return enqueue(callback, function()
		local tiles = {}
		for _, key in ipairs(keys) do
			local tile = T.Get(map, floor(key / 100), key % 100)
			if tile then
				tiles[key] = T.Prepare(tile)
			end
		end
		callback(tiles)
	end)
end
