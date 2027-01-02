-- A player who cuts across several bends, or jumps off a ramp before the place the walk drops from, lands beside a
-- later part of the same walk. The journey still counts that walk as followed and searches no new one, so the guide
-- has to rejoin it there instead of pointing back at the bend that was skipped.
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns = driver.ns
for _, file in ipairs({ "UI/Art.lua", "UI/Mover.lua", "UI/TurnAround.lua", "UI/CastButton.lua", "UI/Arrow.lua" }) do
	driver.load(file)
end
ns.db.offPathTolerance = 15

local height
ns.Floor = {
	Height = function()
		return height
	end,
	Sample = function() end,
	Band = function() end,
	Landing = function()
		return false
	end,
	Split = function()
		return false
	end,
}

local function P(x, y, z, extra)
	local point = { map = 1, x = x, y = y, z = z }
	for key, value in pairs(extra or {}) do
		point[key] = value
	end
	return point
end
local function Stand(x, y, z)
	height = z
	driver.move({ map = 1, x = x, y = y })
	return (select(3, ns.GuideState()))
end
local function Begin(walk, known)
	ns.PointGuideArrow(nil)
	height = known and walk[1].z or nil
	driver.move(walk[1])
	ns.PointGuideArrow(walk)
	return (select(3, ns.GuideState()))
end
-- A way round an obstacle: 100 yd aside, 100 on, back again, then on to the goal.
local function Detour(z1, z2, z3, z4, z5)
	return { P(0, 0, z1), P(0, 100, z2), P(100, 100, z3), P(100, 0, z4), P(500, 0, z5) }
end

-- Through a whole journey: the walk is kept, and the guide moves on with the player.
do
	local walk = Detour(0, 1, 1, 2, 2)
	driver.path.draw = function()
		return walk
	end
	driver.begin({ map = 1, x = 0, y = 0 }, { map = 1, x = 500, y = 0 })
	assert(select(2, ns.GuideState()) == walk, "the journey guides along the walk")
	Stand(0, 10)
	driver.update(0.2)
	assert((select(3, ns.GuideState())) == 2, "the guide leads to the first bend")
	local searches = #driver.path.finds
	for x = 10, 200, 10 do
		Stand(x, 0)
		driver.update(0.2)
	end
	for x = 210, 300, 10 do
		Stand(x, 0)
		driver.update(5)
	end
	assert(#driver.path.finds == searches and select(2, ns.GuideState()) == walk, "the journey keeps the walk")
	assert(select(3, ns.GuideState()) == 5, "the guide rejoined the walk where the player stands")
	assert(ns.GuideDistance() == 200, "and counts the yards left from there: " .. tostring(ns.GuideDistance()))
	ns.ClearJourney(false)
	driver.path.draw = nil
end

for _, known in ipairs({ true, false }) do
	local z = known and 1 or nil
	local walk = Detour(0, 1, 1, 2, 2)
	assert(Begin(walk, known) == 2, "the guide starts at the first bend")
	local told = 0
	ns.GuideGuidanceChanged = function()
		told = told + 1
	end
	assert(Stand(200, 3, z and 2) == 5, "standing beside a later leg rejoins the walk there")
	assert(told == 1, "guidance subscribers hear of it once")
	ns.GuideGuidanceChanged = nil

	Begin(walk, known)
	assert(Stand(200, 40, z and 2) == 2, "off every part of the walk the guide waits for a new route")
	assert(Stand(60, 0, z and 2) == 2, "short of the later leg the guide holds")

	-- Beside the stretch under way, however near a later one runs.
	local near = { P(0, 0, 0), P(0, 100, 1), P(20, 100, 1), P(20, 0, 2), P(20, -300, 2) }
	Begin(near, known)
	assert(Stand(12, 50, z and 2) == 2, "a later leg does not take over while the stretch under way is followed")

	-- Walking back along the walk is no shortcut.
	local back = { P(0, 0, 0), P(200, 0, 1), P(200, 100, 1), P(300, 100, 2), P(300, 300, 2) }
	Begin(back, known)
	assert(Stand(200, 50, z and 1) == 3, "the first bend is passed")
	assert(Stand(50, 0, z and 0) == 3, "going back along the walk moves the guide nowhere")

	-- A bend passed early leaves the player on the stretch before it, near a later leg.
	local early = { P(0, 0, 0), P(100, 0, 0), P(100, 100, 0), P(60, 100, 0), P(60, 12, 0), P(-200, 12, 0) }
	Begin(early, known)
	assert(Stand(100, 0, z and 0) == 3, "the bend is passed")
	assert(Stand(50, 10, z and 0) == 3, "the stretch just passed still holds the guide")

	-- A leg split by grade points is rejoined at its turn.
	local graded = Detour(0, 1, 1, 2, 2)
	table.insert(graded, 5, P(300, 0, 2, { grade = true }))
	Begin(graded, known)
	assert(Stand(200, 0, z and 2) == 6, "the guide rests on the turn after the grade point")

	-- A wider tolerance keeps the stretch under way for longer, and a later leg is still joined only close by.
	ns.db.offPathTolerance = 60
	Begin(walk, known)
	assert(Stand(300, 40, z and 2) == 2, "40 yd from a later leg is not on it")
	assert(Stand(300, 20, z and 2) == 5, "20 yd from it is")
	ns.db.offPathTolerance = 15
end

-- With the player's height known.
do
	local down = Detour(40, 40, 30, 10, 10)
	Begin(down, true)
	assert(Stand(200, 0, 10) == 5, "a lower later leg is rejoined from its floor")
	Begin(down, true)
	assert(Stand(200, 2, 16) == 2, "a floor 6 yd over the later leg does not rejoin it")
	assert(Stand(200, 12, 16) == 5, "a hillside beside the later leg does")
	local up = Detour(0, 0, 10, 30, 30)
	Begin(up, true)
	assert(Stand(200, 0, 30) == 5, "a higher later leg is rejoined from its floor")
	-- Stacked floors: the player dropped to the leg right below.
	local stacked = { P(0, 0, 40), P(100, 0, 40), P(100, 60, 30), P(200, 60, 20), P(200, 0, 10), P(-100, 0, 10) }
	Begin(stacked, true)
	assert(Stand(50, 0, 40) == 2, "on the upper floor the guide holds")
	assert(Stand(50, 0, 10) == 6, "on the floor below the guide rejoins the leg there")
end

-- Without it, only what cannot be another floor of the same stairs.
do
	local up = Detour(0, 0, 10, 30, 30)
	Begin(up, false)
	assert(Stand(200, 0) == 2, "a higher later leg may be the next turn of the stairs")
	local down = Detour(40, 40, 30, 10, 10)
	Begin(down, false)
	assert(Stand(200, 0) == 2, "a lower later leg the walk winds down to may be too")
	down[3].jump = 1
	Begin(down, false)
	assert(Stand(200, 0) == 5, "a lower later leg past a drop the walk takes is rejoined")
	local cave = Detour(0, 1, 1, 2, 2)
	cave[4].depth, cave[5].depth = 20, 20
	Begin(cave, false)
	assert(Stand(200, 0) == 2, "a later leg inside a cave is not rejoined from outside")
end

-- The line of a drop is in the air; its landing is where the walk goes on.
do
	local walk = { P(0, 0, 40), P(0, 100, 40), P(100, 100, 40, { jump = 1 }), P(100, 60, 10), P(100, -200, 10) }
	Begin(walk, true)
	assert(Stand(100, 62, 10) == 5, "landing under a drop rejoins the leg after it")
end

-- Walks without heights, and walks that cross to another map, keep their order.
do
	local bare = Detour()
	Begin(bare, false)
	assert(Stand(200, 0) == 2, "a walk without heights is followed bend by bend")
	local across = Detour(0, 1, 1, 2, 2)
	across[3].map = 2
	Begin(across, true)
	assert(Stand(200, 0, 2) == 2, "the guide does not rejoin across another map")
end

-- The real walk down from Stormwind's mage tower, where a player who jumps off the ramp early lands beside it.
ns.PointGuideArrow(nil)
assert(loadfile("tools/load_nav.lua"))(0, ".", driver.env, true)
for _, file in ipairs({ "Routing/PathGrid.lua", "Routing/Path.lua", "Routing/PathJobs.lua" }) do
	driver.load(file)
end
local tower = assert(ns.Path.FindSync(0, { x = -9014.9, y = 871.6, z = 150 }, { x = -8800, y = 1000 }))
local function At(x, y, z)
	height = z
	driver.move({ map = 0, x = x, y = y })
	return (select(3, ns.GuideState()))
end
At(tower[1].x, tower[1].y, tower[1].z)
ns.PointGuideArrow(tower)
local landing = { map = 0, x = -8970, y = 870, z = 106 }
local on = assert(ns.OnWalk(tower, landing), "the journey still counts the landing as on the walk")
local held
for i = 2, 6 do
	held = At(tower[i].x, tower[i].y, tower[i].z)
end
assert(held < on - 1, "the landing lies past the next leg")
assert(At(landing.x, landing.y, landing.z) >= on, "landing beside the walk below the ramp rejoins it")

print("arrow_rejoin_spec: ok")
