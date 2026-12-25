-- Entrance graph edge walks follow the strip's directed graph on a 67-tile route; forward and reverse batches
-- agree, and the walk uses the graph edges' stored yards.
local fixture = assert(loadfile("tests/nav_fixture.lua"))()
local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function enc(value, width)
	local out = ""
	for _ = 1, width do
		local digit = value % 64 + 1
		out = alphabet:sub(digit, digit) .. out
		value = math.floor(value / 64)
	end
	return out
end

local C, cs = 67, 1600 / 3 / 67
local tiles, detourTile = 67, 65
local start, goal = C - 1, (tiles - 1) * C
local cell, nodes = {}, {}
for x = start, goal do
	local mask = x == goal and 0 or 1
	if x == detourTile * C + 32 then
		mask = mask + 16
	end
	cell[x] = { [65] = { z = 20, mask = mask } }
end
local middle = detourTile * C + 33
cell[middle][66] = { z = 20, mask = 32 }
cell[middle][67] = { z = 20, mask = 0 }
for k = 0, tiles - 1 do
	local first, last = k * C, (k + 1) * C - 1
	if k > 0 and k < tiles - 1 then
		local out
		if k == detourTile then
			local length = math.floor(32 * cs + math.sqrt(2) * cs + 0.5)
			nodes[#nodes + 1] = { middle, 66, 1, out = { { last, 65, length, length }, { middle, 67, 8, 8 } } }
			nodes[#nodes + 1] = { middle, 67, 1 }
			out = { { middle, 66, length, length } }
		else
			local length = math.floor(66 * cs + 0.5)
			out = { { last, 65, length, length } }
		end
		nodes[#nodes + 1] = { first, 65, 1, out = out }
	end
	if k < tiles - 1 then
		nodes[#nodes + 1] = { last, 65, 1, out = { { last + 1, 65, 8, 8 } } }
	else
		nodes[#nodes + 1] = { first, 65, 1 }
	end
end
local data = fixture.format2({ nx = tiles, ny = 2, cell = cell, node = nodes, degreeWidth = 2 })
data.format = 4
local zero = "v" .. enc(0, 2)
for k = 0, tiles - 1 do
	local encoded = { "A" }
	for x = k * C, (k + 1) * C - 1 do
		local row = cell[x]
		local onStrip = row and "v" .. enc(256 + row[65].mask, 2) or zero
		local branch = row and row[66] and "v" .. enc(256 + row[66].mask, 2) or zero
		encoded[#encoded + 1] = zero:rep(65) .. onStrip .. branch
	end
	data.grid[k * 2 + 1] = table.concat(encoded)
	if k == detourTile then
		-- The side branch ends in a second row of tiles, making its entrance part of the baked graph.
		data.grid[k * 2 + 2] = "A" .. zero:rep(33 * C) .. "v" .. enc(256, 2) .. zero:rep(33 * C + 66)
	end
end
fixture.install(42, data)
local function point(x)
	return { map = 42, x = (x + 0.5) * cs, y = 65.5 * cs, z = 20 }
end
local a, b = point(start), point(goal)
local hz = {
	key = "verify",
	roads = true,
	roadFactor = 1.25,
	Point = function()
		return 1
	end,
	Charged = function()
		return false
	end,
	Near = function()
		return false
	end,
}
local ns = {}
assert(loadfile("Routing/PathGrid.lua"))("ShortestPathForever", ns)
assert(loadfile("Routing/Path.lua"))("ShortestPathForever", ns)
local Path = ns.Path
local forward = Path.FindManySync(42, a, { b }, false, false, hz)
local reverse = Path.FindManySync(42, b, { a }, false, true, hz)
local expected = (tiles - 1) * 8
	+ (tiles - 3) * math.floor(66 * cs + 0.5)
	+ 2 * math.floor(32 * cs + math.sqrt(2) * cs + 0.5)
assert(forward[1] and reverse[1])
assert(
	math.abs(forward[1] - reverse[1]) < 1e-8,
	("the same directed walk costs %.8f forward and %.8f reverse"):format(forward[1], reverse[1])
)
assert(math.abs(forward[1] - expected) < 1e-8, "baked edge pricing keeps the graph route's cost")
