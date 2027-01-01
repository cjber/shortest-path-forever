-- Following a party member: the position read, the throttle, the movement deadband, stopping,
-- and the replan landing on a quiet frame rather than in the tick that asks for it.
local root = "."
local driver = assert(loadfile("tests/journey_driver.lua"))(root)
local ns, env = driver.ns, driver.env

for _, file in ipairs({
	"Data/Routes.lua",
	"Data/Transports.lua",
	"Data/Taxi.lua",
	"Data/Portals.lua",
	"Data/Walks.lua",
	"Routing/PathGrid.lua",
	"Routing/Path.lua",
	"Routing/PathJobs.lua",
}) do
	driver.load(file)
end
for _, map in ipairs({ 0, 1, 2991 }) do
	assert(loadfile("tools/load_nav.lua"))(map)
end
-- The follow's own frame, to see whether the client would still tick it.
local followFrame
local createFrame = env.CreateFrame
env.CreateFrame = function(kind, name, ...)
	local created = createFrame(kind, name, ...)
	if name == "ShortestPathForeverFollowDriver" then
		followFrame = created
	end
	return created
end
driver.load("Journey/Follow.lua")

-- The unit queries and the map read the client answers for a party member.
local member = { map = 1, x = 2500, y = -900 }
local exists = true
env.UnitExists = function()
	return exists
end
env.UnitName = function()
	return "Wife"
end
env.UnitIsUnit = function()
	return false
end
-- The position read inside the throttle is what used to make every frame build a point table: count it.
local reads = 0
env.C_Map.GetBestMapForUnit = function()
	reads = reads + 1
	return member and member.map
end
env.C_Map.GetPlayerMapPosition = function()
	if not member then
		return nil
	end
	return env.CreateVector2D(0.5 - member.y / 50000, 0.5 - member.x / 50000)
end

local printed = {}
ns.Notice = function(message)
	printed[#printed + 1] = message
end

-- Next-frame scheduling is this spec's own queue: nothing runs until the spec says so.
local pending = {}
-- Whether a walking search is in flight; the follow replan must wait for a quiet frame.
local busy = false
ns.Path.Busy = function()
	return busy
end
ns.Path.after = function(fn)
	pending[#pending + 1] = fn
end
local function frames()
	local due = pending
	pending = {}
	for _, fn in ipairs(due) do
		fn()
	end
end

local journeys = 0
local startJourney = ns.StartJourney
ns.StartJourney = function(point)
	journeys = journeys + 1
	return startJourney(point)
end

local notices = 0
ns.PlayerPicked = function()
	notices = notices + 1
end

local here = { map = 1, x = 2827.34, y = -289.24 }
driver.move(here)
assert(ns.StartFollowing("party1"), "start following")
-- The walking search settles over the frames after the click, as it does in the game. The search is sliced by a
-- real-time budget, so a slower machine needs more frames for the same walk: the cap is generous rather than tight.
for _ = 1, 400 do
	if driver.shown() then
		break
	end
	frames()
	driver.update(0)
end
assert(driver.shown(), "the follow journey plans")
assert(ns.IsFollowing(), "following is on")
assert(journeys == 1, "starting plans once")

-- Inside the throttle nothing is replanned, however far the member walks, and nothing is even read: no point table
-- is built on a frame that has nothing to do (#784).
member = { map = 1, x = 2400, y = -1000 }
reads = 0
ns.FollowTick(0.2)
frames()
assert(journeys == 1, "no replan before the throttle is up")
assert(reads == 0, "the member's position is not read inside the throttle")

-- Past the throttle, with a visible move, the replan is queued and lands on the next frame.
ns.FollowTick(0.9)
assert(journeys == 1, "the replan waits for a quiet frame")
frames()
assert(journeys == 2, "the queued replan runs on the next frame")

-- Less than a visible step since the last replan: nothing to do.
ns.FollowTick(1)
frames()
assert(journeys == 2, "a member standing still is not replanned")

-- A real move past the throttle replans again.
member = { map = 1, x = 2200, y = -1400 }
ns.FollowTick(1)
frames()
assert(journeys == 3, "a moving member is followed")

-- A walking search in flight keeps the replan off that frame.
member = { map = 1, x = 2000, y = -1800 }
ns.FollowTick(1)
busy = true
frames()
assert(journeys == 3, "a replan never shares a frame with a search slice")
busy = false
ns.FollowTick(1)
frames()
assert(journeys == 4, "the replan lands once the search is quiet")

-- Caught up: following says so once and leaves the journey where it is.
here = { map = 1, x = 2000, y = -1800 }
driver.move(here)
member = { map = 1, x = 2010, y = -1795 }
local caughtUp = 0
for _, message in ipairs(printed) do
	if message:find("caught up", 1, true) then
		caughtUp = caughtUp + 1
	end
end
ns.FollowTick(1)
frames()
assert(caughtUp == 0, "not caught up yet")
assert(journeys == 4, "no replan once we are together")

-- A member the client cannot place keeps the journey it had.
member = nil
ns.FollowTick(1)
frames()
assert(journeys == 4, "an unplaceable member does not replan")
assert(ns.IsFollowing(), "and does not end the follow")

-- Every completed sample keeps its throttle, including unchanged, arrived and unavailable
-- targets. Previously each of those outcomes allocated two points on every following frame.
jit.off()
local function quiet(label)
	local before = reads
	collectgarbage("collect")
	collectgarbage("stop")
	local memory = collectgarbage("count")
	for _ = 1, 30 do
		ns.FollowTick(1 / 60)
	end
	local growth = collectgarbage("count") - memory
	collectgarbage("restart")
	assert(reads == before, label .. " must wait before reading another point")
	assert(growth == 0, label .. " must allocate zero bytes between samples")
end
quiet("unavailable member")
member = { map = 1, x = 2010, y = -1795 }
ns.FollowTick(1)
quiet("arrived member")
member = { map = 1, x = 2400, y = -1800 }
ns.FollowTick(1)
frames()
ns.FollowTick(1)
quiet("unchanged member")

-- The member leaving the group ends it.
member = { map = 1, x = 2000, y = -1800 }
exists = false
ns.FollowTick(1)
assert(not ns.IsFollowing(), "a departed member ends the follow")

assert(notices == 1, "only the player's start is confirmed mid-fight (#1413), never a replan")

-- In a dungeon the client can keep back whether the member is the player: that must not refuse the follow.
exists = true
local secret = {}
env.UnitIsUnit = function()
	return secret
end
env.canaccessvalue = function(value)
	return value ~= secret
end
assert(ns.StartFollowing("party1"), "a secret answer does not refuse the follow")

-- Party follow pauses inside instances without replanning or printing arrival notices, and resumes on leaving.
do
	local instanceRig = assert(loadfile("tests/instance_rig.lua"))()
	local d, fns, _, state, t = instanceRig("none", 0)
	d.load("Journey/Follow.lua")
	local partyMember = { map = 1, x = 800, y = 0 }
	local followNotices = 0
	fns.Notice = function()
		followNotices = followNotices + 1
	end
	d.env.UnitExists = function()
		return true
	end
	d.env.UnitIsUnit = function()
		return false
	end
	d.env.C_Map.GetBestMapForUnit = function(unit)
		return unit == "party1" and partyMember.map or 1
	end
	d.env.C_Map.GetPlayerMapPosition = function(_, unit)
		if unit == "party1" then
			return d.env.CreateVector2D(0.5 - partyMember.y / 50000, 0.5 - partyMember.x / 50000)
		end
		return d.env.CreateVector2D(0.5, 0.5)
	end
	d.move({ map = 1, x = 0, y = 0, z = 0 })
	assert(fns.StartFollowing("party1", 1), "follow starts outside")
	d.path.settle()
	assert(fns.IsFollowing() and fns.JourneyInfo() ~= nil, "follow active outside")

	state.kind, state.id = "party", 36
	d.move({ map = 36, x = 100, y = 100, z = 0 })
	d.fire("PLAYER_ENTERING_WORLD")
	d.fire("ZONE_CHANGED_NEW_AREA")
	local starts = 0
	local origStart = fns.StartJourney
	fns.StartJourney = function(point, policy)
		starts = starts + 1
		return origStart(point, policy)
	end
	t.resetPlans()
	followNotices = 0
	t.run(60, function()
		partyMember = partyMember.x == 105 and { map = 36, x = 250, y = 100 } or { map = 36, x = 105, y = 100 }
		fns.FollowTick(0.1)
	end)
	assert(fns.JourneySuspended() and fns.JourneyInfo() == nil, "follow suspended inside")
	assert(starts == 0 and t.plans() == 0, "follow makes zero starts or planner calls inside")
	assert(followNotices == 0, "follow prints no caught-up notices inside")

	state.kind, state.id = "none", 0
	partyMember = { map = 1, x = 900, y = 0 }
	d.move({ map = 1, x = 0, y = 0, z = 0 })
	d.fire("PLAYER_ENTERING_WORLD")
	d.fire("ZONE_CHANGED_NEW_AREA")
	fns.FollowTick(1)
	t.run(0.5)
	d.path.settle()
	assert(not fns.JourneySuspended() and fns.JourneyInfo() ~= nil and starts > 0, "follow resumes on leaving")
end

-- Restarting after a stop must re-attach the follow driver's OnUpdate so moving members still replan.
local restarted = journeys
member = { map = 1, x = 2400, y = -1400 }
driver.update(1)
frames()
assert(journeys == restarted + 1, "a restarted follow still ticks its driver and replans")
-- A queued replan from before a restart must not overwrite the new follow destination.
member = { map = 1, x = 2500, y = -1200 }
driver.update(1)
local beforeRestart = journeys
member = { map = 1, x = 2600, y = -1000 }
assert(ns.StartFollowing("party1"), "restarting while a replan is queued succeeds")
frames()
assert(journeys == beforeRestart + 1, "stale queued replan is cleared on restart")
assert(rawget(followFrame, "OnUpdate"), "a follow under way ticks every frame")
ns.StopFollowing()
assert(rawget(followFrame, "OnUpdate") == nil, "stopping detaches the follow driver again")
member = { map = 1, x = 2700, y = -800 }
driver.update(1)
frames()
assert(journeys == beforeRestart + 1, "a stopped follow never replans")

print("follow: ok")
