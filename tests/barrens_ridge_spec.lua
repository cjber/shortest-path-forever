-- A Gold Road -> Camp Taurajo walk climbed steep faces by borrowing a portal's height outside the two cells.
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns = driver.ns
assert(loadfile("tools/load_nav.lua"))(1, ".", driver.env, true)
for _, file in ipairs({ "Routing/PathGrid.lua", "Routing/Path.lua", "Routing/PathJobs.lua" }) do
	driver.load(file)
end

local from = { map = 1, x = -1771.144279, y = -1906.467662, z = 100 }
local to = { map = 1, x = -1779.104478, y = -1898.507463, z = 110 }
local points, cost = ns.Path.FindSync(1, from, to)
assert(points, "the Barrens ridge has a walkable way around")
local direct = math.sqrt((to.x - from.x) ^ 2 + (to.y - from.y) ^ 2)
assert(cost > direct + 0.01, "the walk must go around the steep face rather than climb the direct grid step")
assert(ns.Path.FindSync(1, to, from), "the reverse walk remains reachable")
local goldRoad = assert(
	ns.Path.FindSync(1, { x = 1575, y = -2625 }, { x = -2380.67, y = -1882.67, z = 95.85 }),
	"Gold Road to Camp Taurajo remains reachable"
)
-- Every turn of the uphill detour fits inside the guide's normal bend arrival radius.
for _, file in ipairs({ "UI/Art.lua", "UI/Mover.lua", "UI/TurnAround.lua", "UI/CastButton.lua", "UI/Arrow.lua" }) do
	driver.load(file)
end
driver.move(from)
ns.db.guideStops = true
local height = from.z
ns.Floor = ns.Floor or {}
ns.Floor.Height = function()
	return height
end
ns.PointGuideArrow(points)
-- With step-end marks on, the arrow still steers around the uphill turn (#1732) while the compass marks only the
-- step's end (#1872).
local arrowTarget = ns.GuideState()
assert(
	arrowTarget and (arrowTarget.x - to.x) ^ 2 + (arrowTarget.y - to.y) ^ 2 > 1,
	"the arrow steers around the ridge, not straight up it"
)
assert(ns.GuideTargets() == points[#points], "step-end marks keep the compass on the step's end")
ns.db.guideStops = false
assert(ns.GuideTargets() == arrowTarget, "with step-end marks off, the compass shares the measured uphill turn")
ns.db.guideStops = true
for _, point in ipairs(points) do
	height = point.z
	driver.move(point)
	ns.AdvanceGuide()
end
assert(ns.GuideState() == points[#points], "following the uphill turns reaches the summit")

-- Real Kalimdor walking map (#1873): walking beside a sloped outgoing leg passes the bend where PathGrid.Sight
-- confirms walkable ground onto the leg, and holds the bend where a cliff or climb blocks the way across.
local function checkRealBend(walk, mx, my, h)
	height = walk[1].z
	driver.move(walk[1])
	ns.PointGuideArrow(nil)
	ns.PointGuideArrow(walk)
	height = h
	driver.move({ map = 1, x = mx, y = my, z = h })
	return ns.AdvanceGuide()
end
local slopeWalk = {}
for j = 23, 31 do
	slopeWalk[#slopeWalk + 1] = goldRoad[j]
end
local s1, s2 = goldRoad[29], goldRoad[30]
local sdx, sdy = s2.x - s1.x, s2.y - s1.y
local slen = math.sqrt(sdx * sdx + sdy * sdy)
local sx, sy = s1.x + 0.75 * sdx + 12 * (-sdy / slen), s1.y + 0.75 * sdy + 12 * (sdx / slen)
assert(
	checkRealBend(slopeWalk, sx, sy, 142),
	"walkable Kalimdor hillside beside a sloped leg passes the bend via its grade point"
)
local savedSight = ns.PathGrid.Sight
ns.PathGrid.Sight = nil
assert(not checkRealBend(slopeWalk, sx, sy, 142), "the same sloped bend holds without walking-grid sight")
ns.PathGrid.Sight = savedSight
local hillWalk = { goldRoad[13], goldRoad[14], goldRoad[15] }
local hillX = hillWalk[2].x + 0.7 * (hillWalk[3].x - hillWalk[2].x)
local hillY = hillWalk[2].y + 0.7 * (hillWalk[3].y - hillWalk[2].y)
assert(not checkRealBend(hillWalk, hillX, hillY + 12, 126), "blocked Kalimdor climb beside a sloped leg holds the bend")

print("barrens_ridge_spec: ok")
