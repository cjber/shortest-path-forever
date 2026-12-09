-- Routing/MeshQueue.lua: a paused job keeps its coroutine and runs on when resumed, a search already under way keeps
-- its slot (the search state is shared), a finished job is done, Busy reports frames the queue ran, and one frame
-- allowance is shared by the walks and the plain queue.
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
Mesh.limit = 1.5 -- one resume a frame under the clock above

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

-- One frame's allowance is shared by the walks and the plain queue: while the player waits for a route the search is
-- the frame's one-off work, 16 ms on the move or what a 30 fps frame leaves standing (16 to 30 ms); once a route is
-- drawn both queues keep to 4 ms. What one queue already spent comes off the other's share. A frame is the client's
-- GetTime, which steps here one call at a time.
local speed, now, clientFrame = 7, 0, 0
_G.GetUnitSpeed = function()
	return speed
end
_G.GetTime = function()
	return clientFrame
end
local function nextFrame(ms)
	now = now + ms
	clientFrame = clientFrame + 1
	return now
end
Mesh.limit = nil
Mesh.waiting = true
assert(Mesh.Allowance(now) == 16, "waiting on the move: the 16 ms floor")

-- 40 light standing frames of 2 ms: the rest of the game's frame time falls, and the allowance rises off the floor
-- towards the 30 ms cap.
speed = 0
for _ = 1, 40 do
	Mesh.Allowance(nextFrame(2))
end
local standing = Mesh.Allowance(nextFrame(2))
assert(standing > 16 and standing <= 30, "standing on a light frame takes the headroom, got " .. standing)
Mesh.Spent(5)
local left = Mesh.Allowance(now)
assert(
	math.abs(left - (standing - 5)) < 1e-9,
	"the second pump gets what the first left, got " .. left .. " of " .. standing
)

-- A heavy frame leaves the floor for a waiting player standing still.
assert(Mesh.Allowance(nextFrame(60)) == 16, "a heavy frame leaves the 16 ms floor")

-- With a route drawn both queues refine it under 4 ms a frame.
Mesh.waiting = false
assert(Mesh.Allowance(nextFrame(2)) == 4, "a drawn route keeps the frame to 4 ms")
Mesh.Spent(1)
assert(Mesh.Allowance(now) == 3, "the rest of the frame goes to the other queue")

-- A frame only the walk pump ran, then a frame the plain pump opens alone: the new frame's own share is whole, not
-- reduced by what the walk pump spent on the last one.
Mesh.Spent(3)
assert(Mesh.Allowance(nextFrame(2)) == 4, "the queue that opens a frame is not charged for the frame before")
_G.GetUnitSpeed, _G.GetTime = nil, nil
print("mesh queue: allowance is one frame's work while waiting, 4 ms once a route is drawn")

-- Combat pauses the queue until it ends, as the plain queue does.
local inCombat, combatFrame = true, nil
_G.InCombatLockdown = function()
	return inCombat
end
_G.CreateFrame = function()
	combatFrame = {
		SetScript = function(self, _, fn)
			self.onEvent = fn
		end,
		RegisterEvent = function() end,
		UnregisterEvent = function() end,
	}
	return combatFrame
end
Mesh.limit = 1.5
local held = job("combat", 1)
frame()
assert(not held.started and combatFrame, "a walk waits for combat to end")
inCombat = false
combatFrame.onEvent(combatFrame)
frame()
frame()
assert(held.done, "the walk runs once combat ends")
_G.InCombatLockdown, _G.CreateFrame = nil, nil
print("mesh queue: combat pauses the queue until it ends")
