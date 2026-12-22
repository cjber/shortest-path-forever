-- A walking search reads the clock often enough to stop near its frame budget (#1737). The work between two reads is
-- counted in VM instructions, so the result is the same on every machine: decoding and sizing a cluster, a
-- search's own loop and the hunt for reachable ground each once ran for several client milliseconds unread.
if jit then
	jit.off() -- compiled code never calls the count hook
end
local LONGEST = 100000
local STEP = 100

_G.ShortestPathForeverPathData = nil
for _, map in ipairs({ 0, 1 }) do
	assert(loadfile("tools/load_nav.lua"))(map, nil, nil, true)
end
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
	debug.sethook(count, "", STEP) -- in plain Lua a hook covers only the coroutine that sets it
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

local function drain()
	while #frames > 0 do
		table.remove(frames, 1)()
	end
	debug.sethook()
	ran = 0
end

local answered = 0
local function answer()
	answered = answered + 1
end
-- Stormwind to Lakeshire crosses clusters with many floors.
Path.Find(0, { x = -8840.56, y = 489.7 }, { x = -9429, y = -2231 }, answer)
drain()
-- Around Ironforge an entrance has many edges. The second search has them all decoded.
for _ = 1, 2 do
	Path.FindCoarse(0, { x = -4821, y = -1155 }, { x = -3792, y = -783 }, answer)
	drain()
end
-- Nothing walks from the first point to the second, so the search proves it and looks for the nearest ground that does.
Path.FindMany(1, { x = -441, y = -2596 }, { { x = -1197, y = 29 } }, answer, nil, true)
drain()
Path.FindMany(1, { x = -1200, y = 30, z = 165 }, { { x = -2300, y = -400 } }, answer, nil, true)
drain()
assert(answered == 5, "expected five answers")
assert(longest <= LONGEST, ("%d instructions ran between two clock reads:%s"):format(longest, where))
print(("nav_slices_spec: at most %d instructions between clock reads: ok"):format(longest))
