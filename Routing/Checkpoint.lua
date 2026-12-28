---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

---@class SPFPath
local Path = {}
ns.Path = Path

-- Allow half a millisecond between checks (#1080), inside Retail's 2.5 ms
-- planning limit and Forever's 3 ms frame limit.
Path.budget = ns.RetailRead and 2 or 2.5
Path.clock = debugprofilestop or function()
	return os.clock() * 1000
end

-- Only the job's own search can yield. Quiet queries may run under a C callback (#717).
local deadline, quiet = math.huge, false

function Path.Deadline(limit)
	deadline, quiet = limit, false
end

function Path.Checkpoint()
	if not quiet and deadline < math.huge then
		local now = Path.clock()
		if now > deadline or ns.RetailRead and now == deadline then
			coroutine.yield()
		end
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
