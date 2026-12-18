-- Capital coverage and its native evidence generator share the pinned trail identities and coordinate frame.
local floor = math.floor
local TILE = 1600 / 3
local ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local DIGITS = {}
for i = 1, #ALPHABET do
	DIGITS[ALPHABET:byte(i)] = i - 1
end

-- A record is its Nav cell then its Polestar height and weight, three digits each; the height is never read.
local function num(s, i)
	local a, b, c = s:byte(i, i + 2)
	return DIGITS[a] * 4096 + DIGITS[b] * 64 + DIGITS[c]
end

-- City discs around the capital hub in the Nav frame (see the analysis behind issue #1628). Darnassus' hub is hand
-- set; the radii come from hub-distance histograms of the trails.
local CITIES = {
	{ name = "Stormwind", map = 0, x = -8832, y = 490, r = 450 },
	{ name = "Ironforge", map = 0, x = -4821, y = -1155, r = 350 },
	{ name = "Undercity", map = 0, x = 1568, y = 268, r = 450 },
	{ name = "Orgrimmar", map = 1, x = 1677, y = -4316, r = 650 },
	{ name = "Thunder Bluff", map = 1, x = -1197, y = 30, r = 450 },
	{ name = "Darnassus", map = 1, x = 9947, y = 2482, r = 450 },
}

local trails = assert(loadfile("tools/RoadTrails.lua"))()

-- Sorted keys, so every run reads the trails and checks the same pairs in the same order.
local function sortedKeys(t)
	local keys = {}
	for key in pairs(t) do
		keys[#keys + 1] = key
	end
	table.sort(keys)
	return keys
end

-- Every trail record as { k, key, cell, x, y }, in stored order (cell then level), per map.
local function recordsOf(map, layout)
	local C, ny = layout.cells, layout.ny
	local x0, y0, cs = layout.cx0 * TILE, layout.cy0 * TILE, TILE / C
	local records = {}
	for _, cluster in ipairs(sortedKeys(trails[map])) do
		local trail = trails[map][cluster]
		local k = cluster - 1
		local kx, ky = floor(k / ny) * C, (k % ny) * C
		for i = 1, #trail, 6 do
			local cell = num(trail, i)
			records[#records + 1] = {
				k = k,
				key = trail:sub(i, i + 5),
				cell = cell,
				x = x0 + (kx + floor(cell / C) + 0.5) * cs,
				y = y0 + (ky + cell % C + 0.5) * cs,
			}
		end
	end
	return records
end

-- Every 8-adjacent pair of cells in a { [gx * GY + gy] = cell } index of grid cells, each pair once (east, south,
-- south-east and south-west of the first), across cluster edges as within a cluster.
local function adjacentPairs(cells, GX, GY)
	local found = {}
	for _, at in ipairs(sortedKeys(cells)) do
		local gx, gy = floor(at / GY), at % GY
		for _, d in ipairs({ { 1, 0 }, { 0, 1 }, { 1, 1 }, { 1, -1 } }) do
			local nx, ny = gx + d[1], gy + d[2]
			local other = nx < GX and ny >= 0 and ny < GY and cells[nx * GY + ny]
			if other then
				found[#found + 1] = { cells[at], other }
			end
		end
	end
	return found
end

return { cities = CITIES, records = recordsOf, sortedKeys = sortedKeys, adjacentPairs = adjacentPairs }
