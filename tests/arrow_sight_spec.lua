-- The arrow aims past a walk's bends to the farthest point the walking search sees from where you stand (Path.Sight),
-- outdoors only, on this map only, and never past a point out of sight.
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns, env = driver.ns, driver.env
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
-- The walking search's line of sight: clear to every point but those the spec hides.
local hidden, asked = {}, 0
ns.Path.Sight = function(map, _, _, height, point)
	asked = asked + 1
	assert(map == point.map and height == 20, "sight is asked on your map at your floor's height")
	return not hidden[point]
end

local size, map = 8, 1
local function point(x, y, z)
	return { map = map, x = (x + 0.5) * size, y = (y + 0.5) * size, z = z or 20 }
end

local function walk()
	hidden = {}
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

local points = walk()
aimAt(points[1], points, points[4], "the arrow aims past bends, stopping before the step end")
assert(ns.GuideTargets() == points[4], "the compass shares the arrow's visible aim")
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
asked = 0
aimAt(points[1], points, points[2], "indoors the arrow keeps each bend")
assert(asked == 0, "indoors the arrow asks no sight")
outdoors = true

points = walk()
hidden[points[2]] = true
aimAt(points[1], points, points[2], "a bend out of sight keeps the arrow on it")

points = walk()
hidden[points[4]] = true
aimAt(points[1], points, points[3], "a point out of sight rules out the farther aim")
points = walk()
hidden[points[3]] = true
aimAt(points[1], points, points[2], "the look-ahead stops at the first point out of sight")
points = walk()
points[3].map = map + 1
aimAt(points[1], points, points[2], "the look-ahead cannot cross a map boundary")

points = { point(61, 10), point(65, 10), point(67, 11), point(68, 11) }
hidden = { [points[2]] = true }
aimAt(points[1], points, points[2], "a target out of sight leaves the arrow at the next bend")
hidden = {}
frame.angle = nil
frame:OnUpdate(0.1)
assert(ns.GuideTargets() == points[3] and frame.angle > 0, "the next tick aims past it once it is in sight")
print("arrow_sight_spec: ok")
