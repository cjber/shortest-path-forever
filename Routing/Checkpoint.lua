---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

---@class SPFPath
local Path = {}
ns.Path = Path

-- Milliseconds of path work a frame. A slice overruns it by about half a millisecond, inside the 3 ms frame
-- rule (#1080).
Path.budget = 2.5
Path.clock = debugprofilestop or function()
	return os.clock() * 1000
end

-- Only the job's own search can yield. Quiet queries may run under a C callback (#717).
local deadline, quiet = math.huge, false

function Path.Deadline(limit)
	deadline, quiet = limit, false
end

function Path.Checkpoint()
	if not quiet and deadline < math.huge and Path.clock() > deadline then
		coroutine.yield()
	end
end

-- The next deadline also restores slicing if a query raises (#803).
---@param fn fun(...): any
---@return any ...
function Path.Quiet(fn, ...)
	local was = quiet
	quiet = true
	local a, b, c = fn(...)
	quiet = was
	return a, b, c
end
