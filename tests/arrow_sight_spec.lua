local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns, env = driver.ns, driver.env
local fixture = setfenv(assert(loadfile("tests/nav_fixture.lua")), env)()
local frame
local create = env.CreateFrame
env.CreateFrame = function(...)
	frame = create(...)
	return frame
end
local outdoors = true
env.IsOutdoors = function()
	return outdoors
end
ns.Floor = {
	Band = function() end,
	Height = function()
		return 20
	end,
	Split = function()
		return false
	end,
}
for _, file in ipairs({
	"Routing/PathGrid.lua",
	"UI/Art.lua",
	"UI/Mover.lua",
	"UI/TurnAround.lua",
	"UI/CastButton.lua",
	"UI/Arrow.lua",
	"Core/APIInput.lua",
	"Core/APIStops.lua",
	"Core/API.lua",
}) do
	driver.load(file)
end
ns.Path.Decode = function()
	error("the arrow requested a terrain decode")
end

local size = ns.PathGrid.TILE / 67
local map = 49000
local function install(wall, floor, slope)
	map = map + 1
	local cells = {}
	for x = 8, 72 do
		cells[x] = {}
		for y = 8, 18 do
			cells[x][y] =
				{ z = slope and 20 + math.max(0, y - 10) * 2 or 20, flags = wall and y == 10 and x < 15 and 2 or 0 }
		end
	end
	fixture.install(map, fixture.format2({ nx = 2, ny = 1, cell = cells, floor = floor }))
	local state = ns.PathGrid.State(map)
	assert(ns.PathGrid.grid(state, 0))
	return state
end

local function point(x, y, z)
	return { map = map, x = (x + 0.5) * size, y = (y + 0.5) * size, z = z or 20 }
end

local function walk()
	return { point(10, 10), point(14, 10), point(15, 11), point(16, 12), point(17, 12) }
end

local function aimAt(start, points, expected, message)
	driver.move(start)
	if frame then
		frame.angle = nil
	end
	ns.PointGuideArrow(points)
	local bearing = math.atan2(expected.y - start.y, expected.x - start.x)
	assert(math.abs(frame.angle - bearing) < 1e-9, message)
end

install()
local points = walk()
aimAt(points[1], points, points[4], "the arrow aims past cell bends, stopping before the step end")
assert(ns.GuideTargets() == points[4], "the compass shares the arrow's visible aim")

-- A grade point only holds the ground's height on a straight stretch: nothing that follows the walk stops at one.
local graded = { point(10, 10), point(12, 10, 24), point(14, 10), point(14, 12, 24), point(14, 14), point(16, 14) }
graded[2].grade, graded[4].grade = true, true
driver.move(graded[1])
ns.PointGuideArrow(graded)
local turn, afterTurn = ns.GuideTargets()
assert(turn == graded[3] and afterTurn == graded[5], "the compass marks turns, not changes of height")
local onTurn, _, turnIndex = ns.GuideState()
assert(onTurn == graded[3] and turnIndex == 3, "the guide rests on turns, not changes of height")
local bends = env.ShortestPathForever.API.Guidance()
assert(#bends.waypoints == 4 and bends.index == 2, "public guidance counts bends only")
assert(bends.point.x == ns.APIInput.Place(graded[3]).x, "public guidance names the next bend")
ns.db.arrowDirect = true
turn, afterTurn = ns.GuideTargets()
assert(turn == graded[3] and afterTurn == graded[5], "a direct arrow keeps the compass on turns")
ns.db.arrowDirect = nil
driver.move(point(14, 10.6))
assert(ns.GuideState() == graded[5], "the guide passes a turn onto a leg that begins with a grade point")
-- The arrow is only ever aimed at a turn whose own line was checked, never at one beyond a grade point.
local rise = { point(10, 10), point(14, 10), point(15, 11), point(15.5, 11.5), point(16, 12, 26), point(17, 12, 26) }
rise[4].grade = true
aimAt(rise[1], rise, rise[3], "the arrow stops at the last turn it can check")
aimAt(points[1], points, points[4], "the walk before it is followed again")
local bend, source, index = ns.GuideState()
assert(bend == points[2] and source == points and index == 2, "the canonical path and index still name the next bend")
local guidance = env.ShortestPathForever.API.Guidance()
assert(
	guidance
		and guidance.index == 2
		and guidance.point.x == ns.APIInput.Place(points[2]).x
		and guidance.waypoints[4].x == ns.APIInput.Place(points[4]).x
		and #guidance.waypoints == #points,
	"public guidance still reports the original walk and next bend"
)

outdoors = false
aimAt(points[1], points, points[2], "indoors the arrow keeps each bend")
outdoors = true

install(true)
points = walk()
aimAt(points[1], points, points[2], "a wall blocks both later bends")

-- Inside the normal arrival radius the corner still separates the player from the next leg.
local closeTurn = { point(10, 10), point(12, 10), point(12, 12) }
driver.move(closeTurn[1])
ns.PointGuideArrow(closeTurn)
assert(ns.GuideState() == closeTurn[2], "the arrow advances through a wall before the turn")
driver.move(point(12, 10.4))
assert(ns.GuideState() == closeTurn[3], "a player already on the outgoing leg can continue")

install(nil, { { 15, 12, 40, 1, 0 } })
points = walk()
aimAt(points[1], points, points[3], "an intervening stacked floor rules out the farther aim")
points[3].z = 22
aimAt(points[1], points, points[2], "a following height change stops the look-ahead")
points[3].z, points[3].map = 20, map + 1
aimAt(points[1], points, points[2], "the look-ahead cannot cross a map boundary")

local state = install()
points = { point(61, 10), point(65, 10), point(67, 11), point(68, 11) }
local decodes = ns.Path.decodes
aimAt(points[1], points, points[2], "an undecoded cluster leaves the arrow at the next bend")
frame:OnUpdate(0.1)
assert(ns.Path.decodes == decodes, "the arrow tick decoded no terrain")
assert(ns.PathGrid.grid(state, 1))
frame.angle = nil
frame:OnUpdate(0.1)
assert(ns.GuideTargets() == points[3] and frame.angle > 0, "the next tick can use the decoded cluster")
-- A restarted guide can be horizontally nearer the upper return leg of a switchback.
local hillside = { point(10, 10), point(10, 20), point(11, 20, 30), point(11, 10, 30) }
driver.move(point(10.65, 15))
ns.PointGuideArrow(hillside)
assert(ns.GuideState() == hillside[2], "restart must choose the leg on the player's floor")
local distantLoop = { point(10, 10, 24), point(10, 30, 24), point(40, 30), point(40, 10) }
driver.move(point(10, 15))
ns.PointGuideArrow(distantLoop)
assert(ns.GuideState() == distantLoop[2], "a faraway leg at the same height cannot take over a restart")
driver.move(point(10.65, 15))
ns.PointGuideArrow(hillside)
ns.Floor.Height = function() end
ns.RefreshGuideStops()
assert(ns.GuideState() == hillside[4], "restart without a known floor uses the nearest leg")
-- Cut an open uphill corner about five yards outside its outgoing line.
install(nil, nil, true)
local slope = { point(9, 10), point(12, 10), point(12, 14, 28) }
local player = slope[1]
ns.Floor.Height = function()
	return player.z
end
driver.move(player)
ns.PointGuideArrow(slope)
assert(ns.GuideState() == slope[2], "guidance keeps the uphill turn on approach")
player = point(12.6, 12, 24)
driver.move(player)
assert(ns.GuideState() == slope[3], "a clear graded walk advances a rounded uphill corner")
-- On an unread grid with no settled height the guide can recover after the bend falls outside its arrival radius.
map = map + 1
ns.Floor.Height = function() end
for _, side in ipairs({ 11.4, 12.6 }) do
	local missed = { point(9, 10), point(12, 10), point(12, 17, 28) }
	driver.move(missed[1])
	ns.PointGuideArrow(missed)
	assert(ns.GuideState() == missed[2], "an unobserved corner must still be taken on approach")
	driver.move(point(side, 15))
	assert(ns.GuideState() == missed[3], "either side of the outgoing leg can recover without a terrain decode")
end
-- A long outgoing leg split by grade points is still one leg.
local split = { point(9, 10), point(12, 10), point(12, 13.5, 24), point(12, 17, 28) }
split[3].grade = true
driver.move(split[1])
ns.PointGuideArrow(split)
assert(ns.GuideState() == split[2], "the bend before a split leg is taken on approach")
driver.move(point(12.6, 15))
assert(ns.GuideState() == split[4], "a missed turn recovers beyond the leg's first grade point")
-- Past the bend's own radius a missed turn is behind the player, however far the leg still runs.
local long = { point(9, 10), point(12, 10), point(12, 40, 28) }
driver.move(long[1])
ns.PointGuideArrow(long)
driver.move(point(12.6, 12))
assert(ns.GuideState() == long[2], "beside the bend the guide still waits for it")
driver.move(point(12.6, 14))
assert(ns.GuideState() == long[3], "a missed turn onto a long leg recovers near its start")
-- Routes supplied on unsupported maps have no terrain to check. Preserve level-turn arrival there.
local unmapped = { point(8, 10), point(20, 10), point(20, 22) }
driver.move(unmapped[1])
ns.PointGuideArrow(unmapped)
assert(ns.GuideState() == unmapped[2], "the guide starts at the level turn")
driver.move(point(20.4, 12))
assert(ns.GuideState() == unmapped[3], "a rounded level turn on an unmapped route advances")
print("arrow_sight_spec: ok")
