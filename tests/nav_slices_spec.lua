-- A walking search reads the clock often enough to stop near its frame budget (#1737). The work between two reads is
-- counted in VM instructions, so the result is the same on every machine: decoding and sizing a cluster, and a
-- search's own loop, each once ran for several client milliseconds unread.
local LONGEST = 100000
local STEP = 100

_G.ShortestPathForeverPathData = nil
assert(loadfile("tools/load_nav.lua"))(0, nil, nil, true)
local ns, frames = {}, {}
for _, file in ipairs({ "Routing/PathGrid.lua", "Routing/Path.lua", "Routing/PathJobs.lua" }) do
	assert(loadfile(file))("ShortestPathForever", ns)
end
local Path = ns.Path
Path.after = function(fn)
	frames[#frames + 1] = fn
end

local ran, longest, where = 0, 0, nil
local function count()
	ran = ran + STEP
	if ran > longest then
		longest, where = ran, debug.traceback("", 2)
	end
end
local now = 0
Path.clock = function()
	now, ran = now + 0.05, 0
	debug.sethook(count, "", STEP) -- a hook belongs to the coroutine that sets it
	return now
end
-- Decompression is the client's own C code, and Lua here.
local encoding = {}
for name, native in pairs(C_EncodingUtil) do
	encoding[name] = function(...)
		debug.sethook()
		local result = native(...)
		debug.sethook(count, "", STEP)
		return result
	end
end
_G.C_EncodingUtil = encoding

-- Stormwind to Lakeshire crosses clusters with many floors.
local found
Path.Find(0, { x = -8840.56, y = 489.7 }, { x = -9429, y = -2231 }, function(points)
	found = points
end)
while #frames > 0 do
	table.remove(frames, 1)()
end
debug.sethook()
assert(found, "expected a walk")
assert(longest <= LONGEST, ("%d instructions ran between two clock reads:%s"):format(longest, where))
print(("nav_slices_spec: at most %d instructions between clock reads: ok"):format(longest))
