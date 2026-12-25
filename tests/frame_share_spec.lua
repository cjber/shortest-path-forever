-- While a journey waits for its first route, its search takes a third of the player's own frame, never a fixed time: a
-- fixed 12 ms more than halved the frame rate of a client drawing 144 frames a second (#1805).
local ns = {}
for _, file in ipairs({ "Routing/PathGrid.lua", "Routing/Path.lua", "Routing/PathJobs.lua" }) do
	assert(loadfile(file))("ShortestPathForever", ns)
end
local Path = ns.Path
local nextFrame
Path.after = function(fn)
	nextFrame = fn
end
local now, plan, fps = 0, nil, 0
Path.clock = function()
	now = now + 0.01
	return now
end
_G.GetFramerate = function()
	return fps
end
function ns.JourneyPlan()
	return plan
end
function ns.JourneyStatus()
	return true
end

-- Endless work: how long one frame of it runs.
local job = Path.Run(function()
	while true do
		Path.Checkpoint()
	end
end)
local function slice()
	local began, run = now, nextFrame
	run()
	return now - began
end
for rate, most in pairs({ [240] = 2.5, [144] = 2.5, [60] = 1000 / 60 / 3, [30] = 1000 / 30 / 3, [10] = 12 }) do
	fps = rate
	local spent = slice()
	assert(math.abs(spent - most) < 0.2, ("at %d fps a frame searched %.2f ms, not %.2f"):format(rate, spent, most))
end
-- A long search stops being gentle: at a third of a fast client's frame a trip across continents took twice as long.
fps = 144
now = now + 5000
assert(slice() < 2.7, "time spent waiting, such as in combat, counts as searching")
Path.work.cpu = Path.work.cpu + 1001
assert(math.abs(slice() - 12) < 0.2, "a long search is still held to a share of the frame")
-- A followed route ends the wait, so the next search without one starts gently again.
plan = {}
slice()
plan = nil
assert(slice() < 2.7, "a new wait does not start gently")
-- With a route to follow, the search keeps to the small budget at any frame rate.
plan, fps = {}, 10
assert(slice() < 2.7, "a followed route's search exceeds its budget")
Path.Cancel(job)
print("frame_share_spec: ok")
