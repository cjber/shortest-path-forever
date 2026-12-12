-- Two independent walkable levels around the Trade District range-check fixtures.
-- The lower passage runs straight. The upper street bends around a building.
local fixture = assert(loadfile("tests/nav_fixture.lua"))()
local cells, floors = {}, {}
local directions = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 }, { 1, 1 }, { 1, -1 }, { -1, 1 }, { -1, -1 } }
local function onStreet(x, y)
	return x >= 26 and x <= 35 and y >= 13 and y <= 19 and (x ~= 30 or y ~= 15)
end
for x = 26, 35 do
	cells[x] = {}
	for y = 13, 19 do
		cells[x][y] = { z = 60 }
		if onStreet(x, y) then
			local steps = {}
			for i, d in ipairs(directions) do
				if onStreet(x + d[1], y + d[2]) then
					steps[i - 1] = (x == 32 and y == 16 and d[1] == 0 and d[2] == 1) and 2 or 1
				end
			end
			floors[#floors + 1] = { x, y, 96, 1, steps }
		end
	end
end
-- A short ramp reaches a second upper landing. A fresh measurement there can rule out both upper surfaces.
floors[#floors + 1] = { 32, 17, 100, 1, { [3] = 1 } }
local map = fixture.format3({ nx = 1, ny = 1, cell = cells, floor = floors })
map.cx0, map.cy0 = -17, 1
return map
