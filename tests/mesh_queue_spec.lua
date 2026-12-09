-- Routing/MeshQueue.lua: a paused job keeps its coroutine and runs on when resumed, a search already under way keeps
-- its slot (the search state is shared), a finished job is done, and Busy reports frames the queue ran.
local t = 0
local ns = {
	Mesh = { Release = function() end },
	MeshTile = {
		clock = function()
			t = t + 1
			return t
		end,
		Deadline = function() end,
		ROW = 1000,
	},
}
assert(loadfile("Routing/MeshPhase.lua"))("SPF", ns)
assert(loadfile("Routing/MeshQueue.lua"))("SPF", ns)
local Mesh = ns.Mesh
local pending
Mesh.after = function(fn)
	pending = fn
end
Mesh.budget = 1.5 -- one resume a frame under the clock above

local function frame()
	local fn = pending
	pending = nil
	if fn then
		fn()
	end
end

local ran = {}
local function job(name, steps)
	return Mesh.Queue(function() end, function()
		for i = 1, steps do
			ran[#ran + 1] = name .. i
			coroutine.yield()
		end
	end)
end

local a = job("a", 2)
local b = job("b", 1)
Mesh.Pause(b)
assert(b.paused, "a job not yet started pauses")
frame()
assert(ran[1] == "a1", "the first job starts")
Mesh.Pause(a)
assert(not a.paused, "a started search keeps its slot")
frame()
frame()
frame()
assert(a.done and #ran == 2 and ran[2] == "a2", "it runs to the end; the paused job does not run")
assert(Mesh.Busy(), "a frame ran")
assert(not Mesh.Busy(), "nothing since")
Mesh.Resume(b)
assert(not b.paused, "resumed")
frame()
frame()
assert(b.done and ran[3] == "b1", "the resumed job runs on its own coroutine")
Mesh.Resume(b)
assert(pending == nil, "a done job is not queued again")
Mesh.Cancel(a)
local c = job("c", 1)
Mesh.Pause(c)
Mesh.Cancel(c)
frame()
Mesh.Resume(c)
assert(pending == nil and #ran == 3, "a cancelled job stays out")
-- A drawn job runs before cost walks queued ahead of it, never before one already searching.
ran = {}
local cost1 = job("cost", 2)
frame()
local cost2 = job("next", 1)
local drawn = job("draw", 1)
drawn.draw = true
for _ = 1, 6 do
	frame()
end
assert(
	table.concat(ran, " ") == "cost1 cost2 draw1 next1" and cost1.done and cost2.done and drawn.done,
	"the started cost walk finishes, then the drawn job overtakes the queued one"
)
print("mesh queue: pause before start, a running search keeps its slot, resume, done, busy, drawn first")

-- A job that cancels itself from its own callback leaves the job behind it queued.
local selfCancel
selfCancel = Mesh.Queue(function() end, function()
	Mesh.Cancel(selfCancel)
end)
local behind = Mesh.Queue(function() end, function() end)
frame()
frame()
frame()
assert(behind.done, "a job cancelling itself does not drop the one behind it")

-- A Decode callback that errors is called once: the error is the callback's, not the decode's.
ns.MeshTile.Get = function()
	return {}
end
ns.MeshTile.Prepare = function(tile)
	return tile
end
local reported = {}
_G.geterrorhandler = function()
	return function(err)
		reported[#reported + 1] = err
	end
end
local answers = 0
Mesh.Decode(1, { 41 * ns.MeshTile.ROW + 41 }, function(tiles)
	answers = answers + 1
	if tiles then
		error("callback broke")
	end
end)
frame()
frame()
assert(answers == 1, "the callback ran " .. answers .. " times")
assert(#reported == 1 and tostring(reported[1]):find("callback broke"), "its error reaches the error handler once")
print("mesh queue: a Decode callback that errors answers once")

-- The frame's allowance: the moving budget on the move or when the client cannot say; standing, the headroom left in
-- a 30 fps frame once the rest of the frame is spent, between the moving budget and Mesh.most.
local speed
_G.GetUnitSpeed = function()
	return speed
end
speed = 7
assert(Mesh.Allowance(0) == Mesh.budget, "moving keeps the frame rule")
speed = 0
Mesh.budget, Mesh.most = 3, 24
local light = Mesh.Allowance(1000 / 60)
assert(light > Mesh.budget and light <= Mesh.most, "standing takes the light frame's headroom, got " .. light)
local now = 1000 / 60
for _ = 1, 4 do
	now = now + 60
	Mesh.Allowance(now)
end
assert(Mesh.Allowance(now + 60) == Mesh.budget, "a heavy frame leaves only the moving budget")
_G.GetUnitSpeed = nil
print("mesh queue: allowance follows the frame's headroom standing, the frame rule moving")
