-- A diagonal approach reaches a directed drop that lands three columns ahead.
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
local rows = {}
for x = 66, 134 do
	local mask = x == 134 and 0 or 1
	if x == 75 then
		mask = mask + 16
	end
	rows[x] = { [23] = { z = 20, mask = mask } }
end
rows[76][24] = { z = 22, mask = 0 }
-- Beyond the last entrance in each search direction, a one-way side passage stays outside the endpoint tree.
rows[133][23].mask = rows[133][23].mask + 4
rows[133][24] = { z = 20, mask = 0 }
rows[67][24] = { z = 20, mask = 8 }
local data = fixture.format2({
	nx = 3,
	ny = 1,
	cell = rows,
	node = {
		{ 66, 23, 1, out = { { 67, 23, 8, 8 } } },
		{ 67, 23, 1, out = { { 133, 23, 524, 524 } } },
		{ 133, 23, 1, out = { { 134, 23, 8, 8 } } },
		{ 134, 23, 1 },
	},
})
data.format = 4
for k = 0, 2 do
	local encoded = { "A" }
	for x = k * C, k * C + C - 1 do
		for y = 0, C - 1 do
			local value = rows[x] and rows[x][y]
			encoded[#encoded + 1] = "v" .. enc(value and 256 + value.mask or 0, 2)
		end
	end
	data.grid[k + 1] = table.concat(encoded)
end
data.floor[2] = enc(0, 3)
	.. enc(0, 3)
	.. enc(1, 3)
	.. enc((76 - 67) * C + 24, 3)
	.. enc(11, 1)
	.. enc(7, 1)
	.. enc(0, 1)
	.. enc(19, 2)
fixture.install(42, data)
local function point(x)
	return { map = 42, x = (x + 0.5) * cs, y = 23.5 * cs, z = 20 }
end
local a, b = point(66), point(134)
local hz = {
	key = "verify",
	roads = true,
	roadFactor = 1.01,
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
local points, cost = Path.FindSync(42, a, b, false, hz)
local forward = Path.FindManySync(42, a, { b }, false, false, hz)
local reverse = Path.FindManySync(42, b, { a }, false, true, hz)
-- Two 8-yard border crossings and the interior cluster edge's stored 524 yards (the default ratios of an
-- unpainted cluster report the graph edge itself).
local expected = 2 * 8 + 524
assert(points and math.abs(forward[1] - expected) < 1e-8 and math.abs(reverse[1] - expected) < 1e-8)
assert(math.abs(cost - expected) < 1e-8, ("drawn route costs %.8f, graph route costs %.8f"):format(cost, expected))

-- Seed on an entrance in the middle cluster. Its endpoint search settles the opposite entrance
-- and stops before expanding into the side passage. Both local and remote targets still settle.
-- The local searches do walk the cluster grid: two 8-yard border crossings, the diagonal approach
-- to the directed drop, the 19-yard drop, and the rest of the strip.
local dropInterior = (133 - 67 - 4 + math.sqrt(2)) * cs + 19
for _, inbound in ipairs({ false, true }) do
	local x = inbound and 133 or 67
	local last = inbound and 67 or 133
	local branch = point(last)
	branch.y = branch.y + cs
	local costs = Path.FindManySync(42, point(x), { branch, inbound and a or b }, false, inbound, hz)
	local inside = dropInterior
	assert(costs[1] and math.abs(costs[1] - inside - cs) < 1e-8, "walk beyond the last seeded entrance")
	assert(costs[2] and math.abs(costs[2] - inside - 8) < 1e-8, "walk across the last seeded entrance")
	local state = ns.PathGrid.State(42)
	local node = (x - C) * C + 23
	local key = "1:" .. node .. ":3:r:verify" .. (inbound and ":i" or "")
	local tree = assert(state.ends[key].tree)
	local lastIndex = (last - C) * C + 24
	assert(tree.closed[lastIndex] == tree.gen, "the endpoint settled the last entrance")
	assert(tree.closed[lastIndex + 1] ~= tree.gen, "the endpoint stopped before the reachable side passage")
end
