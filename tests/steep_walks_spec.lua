local ns = {}
for _, file in ipairs({ "Data/RoadCells", "Data/RoadEdges", "Routing/PathGrid", "Routing/Path", "Routing/PathJobs" }) do
	assert(loadfile(file .. ".lua"))("ShortestPathForever", ns)
end
local Path, Grid = ns.Path, ns.PathGrid
local failures = {}
local function check(name, fn)
	local ok, why = pcall(fn)
	if not ok then
		failures[#failures + 1] = name .. " " .. why
	end
end
for _, map in ipairs({ 0, 1 }) do
	assert(loadfile("tools/load_nav.lua"))(map, nil, nil, true)
end
local function route(map, a, b)
	local points, yards = Path.FindSync(map, a, b)
	assert(points, yards)
	return points, yards
end
-- The tested cell can have several layers. Check the actual directed landing,
-- including that a base mask does not offer a second, cheaper way through.
local function priced(map, k, from, to, yards)
	local st = Grid.State(map)
	Grid.grid(st, k)
	local x, y = Grid.spot(st, k, from)
	local tx, ty = Grid.spot(st, k, to)
	x, y = math.floor(x), math.floor(y)
	local clusters, nodes, costs, walks = {}, {}, {}, {}
	local dx, dy = math.floor(tx) - x, math.floor(ty) - y
	local seen = false
	for i = 1, Grid.neighbours(st, k, from, x, y, dx, dy, true, clusters, nodes, costs, nil, walks) do
		if clusters[i] == k and nodes[i] == to then
			assert(costs[i] == yards and walks[i], ("expected a %d yard walk, got %s"):format(yards, costs[i]))
			seen = true
		end
	end
	assert(seen, "missing walking connection")
end
check("1846 walk", function()
	priced(1, 1781, 1507, 4752, 19)
end)
check("1851 walk", function()
	priced(0, 447, 4864, 1531, 21)
end)
check("Barrens walk", function()
	priced(1, 1139, 858, 4779, 15)
end)
check("repeated walks", function()
	local st = Grid.State(0)
	Grid.grid(st, 447)
	local seen, repeats = {}, 0
	for _, links in ipairs({ st.links[447], st.linksIn[447] }) do
		for key, list in pairs(links) do
			if type(key) == "number" and (#list == 1 or #list == 2) then
				local code = table.concat(list, ",")
				if seen[code] then
					assert(seen[code] == list, "identical short links kept separate tables")
					repeats = repeats + 1
				end
				seen[code] = list
			end
		end
	end
	assert(repeats > 0, "expected repeated links")
end)
local function passes(points, x, y, z)
	for i = 2, #points do
		local a, b = points[i - 1], points[i]
		local dx, dy = b.x - a.x, b.y - a.y
		local t = math.max(0, math.min(1, ((x - a.x) * dx + (y - a.y) * dy) / (dx * dx + dy * dy)))
		local height = (a.z or a.ground) * (1 - t) + (b.z or b.ground) * t
		if math.abs(height - z) <= 2.01 and (a.x + t * dx - x) ^ 2 + (a.y + t * dy - y) ^ 2 < 0.01 then
			return true
		end
	end
	return false
end
check("1846", function()
	local p, d = route(1, { x = 6471.1, y = 408.3 }, { x = 7210.97, y = -742.12 })
	assert(not passes(p, 6587.065, 258.706, 54), ("line crosses the hillside at 6587, 259 (%.3f yd)"):format(d))
end)
check("1851", function()
	local p, d = route(0, { x = -5703.2, y = -1670.8, z = 378 }, { x = -5694.07, y = -1701.92 })
	assert(not passes(p, -5691.542, -1671.642, 393), ("line crosses the hillside at -5692, -1672 (%.3f yd)"):format(d))
end)
check("1851 turn", function()
	local p = route(0, { x = -5703.2, y = -1670.8, z = 378 }, { x = -5694.07, y = -1701.92 })
	local follow = assert(loadfile("tests/walk_follow.lua"))().new(ns)
	local failure = follow.check(0, p, 378)
	assert(not failure, failure and failure.kind)
	local turns = false
	for _, pt in ipairs(p) do
		if pt.y > -1667.66 then
			turns = true
		end
	end
	assert(turns, "missing turn around the hillside")
end)
check("turn height", function()
	local p = route(0, { x = -9056, y = 152.6, z = 115.1 }, { x = -8835.8, y = 490.1, z = 109.7 })
	local follow = assert(loadfile("tests/walk_follow.lua"))().new(ns)
	local failure = follow.check(0, p, 115.1, 109.7)
	assert(not failure, failure and failure.kind)
end)
check("Barrens", function()
	local p, d = route(1, { x = -425.871, y = -2256.716, z = 98 }, { x = -401.99, y = -2177.114, z = 154 })
	assert(not passes(p, -433.831, -2228.856, 109.5), ("line climbs through -434, -2229 (%.3f yd)"):format(d))
end)
check("Ironforge ramp", function()
	local _, d = route(0, { x = -4971.1, y = -991, z = 718 }, { x = -4963.2, y = -991, z = 728 })
	assert(d < 9, ("expected one step, got %.3f yd"):format(d))
end)
check("Slavering Ghoul exit", function()
	local p, d = route(0, { x = 1060.5, y = -1896.2, z = 31.9 }, { x = 1072.1, y = -1918.8, z = 59.8 })
	assert(passes(p, 1062.687, -1914.428, 31), ("left the straight ramp (%.3f yd)"):format(d))
end)
local F = assert(loadfile("tests/nav_fixture.lua"))()
local function point(st, x, y, z)
	return { x = (x + 0.5) * st.cs, y = (y + 0.5) * st.cs, z = z }
end
check("cheap drop", function()
	local map = 49063
	local data = F.format3({
		nx = 2,
		ny = 1,
		cell = {
			[60] = { [10] = { z = 30 } },
			[66] = { [17] = { z = 24 } },
			[67] = { [17] = { z = 20 } },
		},
		link = { { 60, 10, 6, 7, 4 }, { 66, 17, 1, 0, 5 }, { 60, 10, 7, 7, 7 } },
		node = {
			{ 60, 10, 1, out = { { 67, 17, 7, 7 } } },
			{ 66, 17, 1, out = { { 67, 17, 5, 5 } } },
			{ 67, 17, 1 },
		},
	})
	-- The seven-yard drop spans seven diagonals. Each interval therefore
	-- costs at most 70 hundredths of a yard on the projected axes.
	data.graphX, data.graphY = {}, {}
	for i = 0, 133 do
		data.graphX[i + 1] = i * 70
		data.graphY[i + 1] = i * 70
	end
	F.install(map, data)
	local st = Grid.State(map)
	local a, b = point(st, 60, 10, 30), point(st, 67, 17, 20)
	local _, cost = Path.FindSync(map, a, b)
	local batch = Path.FindManySync(map, a, { b })[1]
	assert(cost == 7 and cost == batch, ("single %s, batch %s"):format(cost, batch))
end)

assert(#failures == 0, table.concat(failures, "\n"))
print("Walking routes and cheap drops passed")
