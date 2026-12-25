-- Planning a walk through charged ground expands a comparable number of nodes at every Follow roads detour (#1818).
local ns = {}
assert(loadfile("tools/load_nav.lua"))(0)
for _, file in ipairs({
	"Data/RoadCells.lua",
	"Data/RoadEdges.lua",
	"Routing/PathGrid.lua",
	"Routing/Path.lua",
	"Routing/PathJobs.lua",
}) do
	assert(loadfile(file))("ShortestPathForever", ns)
end
local Grid, Path = ns.PathGrid, ns.Path

-- A several-thousand-yard walk across alternating 1500-yard bands charged 1.6x, like a high-level zone.
local function pointFactor(_, x, y)
	return (math.floor(x / 1500) + math.floor(y / 1500)) % 2 == 0 and 1.6 or 1
end
local function profile(factor)
	return {
		key = "detour-speed-" .. factor,
		roads = true,
		roadFactor = factor,
		Point = pointFactor,
		Chord = function()
			return 1
		end,
		Near = function()
			return false
		end,
		Charged = function(_, x0, y0, x1, y1)
			return pointFactor(0, x0, y0) > 1
				or pointFactor(0, x1, y1) > 1
				or pointFactor(0, x0, y1) > 1
				or pointFactor(0, x1, y0) > 1
		end,
	}
end
local from, to = { x = -5350, y = -2950 }, { x = -10094.8, y = -1159.5 }
local function findSync(factor)
	local points, cost, expansions = Path.FindSync(0, from, to, false, profile(factor))
	assert(points and cost, ("factor %s reaches the goal"):format(factor))
	return expansions, cost
end
local function findManySync(factor)
	local costs, reason, expansions = Path.FindManySync(0, from, { to }, false, false, profile(factor))
	assert(costs[1], reason or ("factor " .. factor .. " reaches the goal"))
	return expansions, costs[1]
end

-- The baked search walks the same entrance graph as the 1.5 search; only a different chosen route can move its
-- node count. Allow 2x for a different route and endpoints; a grid search per entrance costs hundreds of times more.
local LIMIT = 2
local baseSync = findSync(1.5)
for _, factor in ipairs({ 1.25, 2, 3 }) do
	local expansions = findSync(factor)
	assert(
		expansions <= baseSync * LIMIT,
		("FindSync at %s expanded %d nodes, above %d at 1.5"):format(factor, expansions, baseSync * LIMIT)
	)
end
local baseMany = findManySync(1.5)
for _, factor in ipairs({ 1.25, 2, 3 }) do
	local expansions = findManySync(factor)
	assert(
		expansions <= baseMany * LIMIT,
		("FindManySync at %s expanded %d nodes, above %d at 1.5"):format(factor, expansions, baseMany * LIMIT)
	)
end

local hazards = assert(io.open("Journey/Hazards.lua"))
local maxPercent = assert(tonumber(hazards:read("*a"):match("local ROAD_DETOUR_MAX = (%d+)")))
hazards:close()
assert(Grid.ROAD_MAX == 1 + maxPercent / 100, "the strong baked factor follows the slider maximum")
print("road_detour_speed_spec: ok")
