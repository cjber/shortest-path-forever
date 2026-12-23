-- Clicking Ironforge's own map picks a city floor under the spot rather than the mountain above it (#1793), while
-- a click on Dun Morogh over the city keeps no height.
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns = driver.ns

assert(loadfile("tools/load_nav.lua"))(0)
for _, file in ipairs({
	"Data/Zones.lua",
	"Data/Routes.lua",
	"Data/Transports.lua",
	"Data/Taxi.lua",
	"Routing/PathGrid.lua",
	"Routing/Path.lua",
	"Routing/PathJobs.lua",
	"Data/Heights.lua",
	"Core/APIInput.lua",
	"Core/APIStops.lua",
}) do
	driver.load(file)
end

local Path = ns.Path
local cityBox = assert(ns.Zones[1455], "Ironforge map bounds")
local zoneBox = assert(ns.Zones[1426], "Dun Morogh map bounds")

local function vector(x, y)
	return {
		x = x,
		y = y,
		GetXY = function(self)
			return self.x, self.y
		end,
	}
end

local function worldToMap(box, wx, wy)
	return (box.maxY - wy) / (box.maxY - box.minY), (box.maxX - wx) / (box.maxX - box.minX)
end

local function mapToWorld(box, mx, my)
	return box.maxX - my * (box.maxX - box.minX), box.maxY - mx * (box.maxY - box.minY)
end

local boxes = { [1455] = cityBox, [1426] = zoneBox }
driver.env.C_Map.GetWorldPosFromMapPos = function(uiMapID, pos)
	local box = boxes[uiMapID]
	if not box then
		return nil
	end
	local wx, wy = mapToWorld(box, pos.x, pos.y)
	return box.map, vector(wx, wy)
end
driver.env.C_Map.GetMapPosFromWorldPos = function(continent, world, id)
	local box = boxes[id]
	if not box or box.map ~= continent then
		return nil
	end
	local wx, wy = world:GetXY()
	local mx, my = worldToMap(box, wx, wy)
	return id, vector(mx, my)
end

local function clickAt(uiMapID, wx, wy)
	local mx, my = worldToMap(boxes[uiMapID], wx, wy)
	return assert(ns.WorldPoint(uiMapID, mx, my))
end

local function pathLength(points)
	local total = 0
	for i = 2, #points do
		local a, b = points[i - 1], points[i]
		total = total + math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2)
	end
	return total
end

do
	local goal = clickAt(1455, -4828, -1359)
	assert(goal.z and goal.z < 545, "Ironforge click picks a city floor, not the mountain: " .. tostring(goal.z))

	local gate = clickAt(1455, -4991.4, -856.2)
	local route = assert(Path.FindSync(0, gate, goal), "route from outside the city gate to the click")
	local length = pathLength(route)
	assert(length < 800, ("route stays inside the city (%.1f yd)"):format(length))
	for _, point in ipairs(route) do
		assert(point.z and point.z < 545, "route stays below the mountain: " .. tostring(point.z))
	end

	-- The mountainside outside the west wall lies under 545 too: a click there still ends on the city floor.
	local west = clickAt(1455, -5071, -1096)
	local short = pathLength(assert(Path.FindSync(0, ns.TaxiNodes[6], west)))
	assert(short < 800, ("a click at the map's edge is not sent up the mountainside (%.1f yd)"):format(short))

	-- A named NPC's spawn height outranks the city floor the map names, so an NPC on a ledge keeps it.
	local ledge = ns.OnSpawnFloor(clickAt(1455, -4634, -932))
	assert(ledge.z and ledge.z > 512, "an NPC on a ledge keeps its spawn height: " .. tostring(ledge.z))

	local over = clickAt(1426, -4828, -1359)
	assert(over.z == nil, "a click on Dun Morogh over Ironforge keeps nil height: " .. tostring(over.z))
end

print("ironforge_click_spec: ok")
