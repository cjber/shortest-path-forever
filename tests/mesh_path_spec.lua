-- Routing/MeshPath.lua on built tiles (tests/mesh_build.lua): Mesh.Find and FindCost answer as ns.Path does. The walk
-- runs from the start to the goal as given, a goal off the mesh ends at the mesh's edge under snapGoal, a map with no
-- mesh answers "nodata" on a later frame, a swum yard costs SWIM unless the player walks on water, and a hazard profile
-- changes the route but not the cost.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()
local Mesh = ns.Mesh

local ROW, COL = 40, 40
local SWIM = 3
local function world(ix, iy)
	local x, y = build.world(ROW, COL, ix, iy)
	return { x = x, y = y, z = 0 }
end

local function near(a, b, what)
	assert(math.abs(a - b) <= 1e-6, string.format("%s: %.9f vs %.9f", what, a, b))
end

local pending
Mesh.after = function(fn)
	pending = fn
end
local function pump()
	while pending do
		local fn = pending
		pending = nil
		fn()
	end
end

-- Find on `map`, answered after the call returns: points, cost, reason, and the job it answered with.
local function find(map, from, to, waterWalking, hazards, snapGoal)
	local got
	local job = Mesh.Find(map, from, to, function(points, cost, owner)
		got = { points = points, cost = cost, owner = owner }
	end, waterWalking, hazards, snapGoal)
	assert(not got, "Find never answers inside the call")
	pump()
	assert(got and got.owner == job, "Find answers once, with its own job")
	return got.points, got.cost
end

local function yards(steps)
	return steps / 15
end

-- The ends: given points, the mesh's edge, snapGoal, and no mesh ------------------------------------------------------
do
	local tile = build.tile(ROW, COL)
	build.grid(tile, { x0 = 16, y0 = 16, n = 26, m = 26, s = 75 })
	build.install(env, 21, { [ROW * build.ROW + COL] = tile })
	local from, to = world(500, 500), world(1500, 800)
	local points, cost = find(21, from, to)
	assert(points[1].x == from.x and points[1].y == from.y, "the walk starts at the start")
	assert(points[#points].x == to.x and points[#points].y == to.y, "and ends at the goal")
	assert(points[1].map == 21 and points.wet == 0, "points carry the map, and no water")
	near(cost, yards(math.sqrt(1000 ^ 2 + 300 ^ 2)), "a straight walk costs its length")

	local off, edge = world(1990, 500), world(1966, 500)
	points, cost = find(21, from, off)
	assert(points[#points].x == off.x and points[#points].y == off.y, "a goal off the mesh is walked to")
	near(points[#points - 1].x, edge.x, "from the mesh's edge")
	near(cost, yards(1490), "the step off the mesh counts")
	points, cost = find(21, from, off, nil, nil, true)
	near(points[#points].x, edge.x, "snapGoal ends at the mesh's edge")
	near(cost, yards(1466), "and costs no step off it")
	points, cost = find(21, off, from)
	assert(points[1].x == off.x and points[1].y == off.y, "a start off the mesh is walked from")
	near(points[2].x, edge.x, "onto the mesh's edge")
	near(cost, yards(1490), "the step onto the mesh counts")

	local answer
	local job = Mesh.Find(999, from, to, function(...)
		answer = { ... }
	end)
	assert(not answer, "no mesh answers on a later frame")
	pump()
	assert(answer[1] == nil and answer[2] == "nodata" and answer[3] == job, "a map with no mesh is nodata")
	job = Mesh.FindCost(999, from, to, function(...)
		answer = { ... }
	end)
	pump()
	assert(answer[1] == nil and answer[2] == "nodata" and answer[3] == job, "FindCost too")
	print("path: ends as given, off the mesh, snapped, and nodata")
end

-- Water: a square lake [541, 1441] by [541, 1441] on the diagonal from (241, 241) to (1741, 1741) --------------------
do
	local tile = build.tile(ROW, COL)
	build.grid(tile, { x0 = 16, y0 = 16, n = 26, m = 26, s = 75 })
	for i = 7, 18 do
		for j = 7, 18 do
			local k = (i * 26 + j) * 2
			tile.cls[k + 1], tile.cls[k + 2] = 2, 2
		end
	end
	build.install(env, 22, { [ROW * build.ROW + COL] = tile })
	local from, to = world(241, 241), world(1741, 1741)
	local straight, swum = yards(1500 * math.sqrt(2)), yards(900 * math.sqrt(2))
	-- round the lake by one of its two far corners: 1200 steps along one side, 300 across
	local round = 2 * yards(math.sqrt(1200 ^ 2 + 300 ^ 2))
	assert(round < straight + (SWIM - 1) * swum, "the fixture's detour is cheaper than swimming")

	-- the end search draws a real walk round it, not always the shortest: dry, no shorter than by a corner, and cheaper
	-- than swimming
	local points, cost = find(22, from, to)
	local swimRound = cost
	assert(points.wet == 0, "a swimmer walks round the lake, dry")
	assert(cost >= round - 1e-6 and cost < straight + (SWIM - 1) * swum, "round the lake costs less than swimming")
	points, cost = find(22, from, to, true)
	near(cost, straight, "walking on water goes straight")
	near(points.wet, swum, "over the lake")
	local costed
	Mesh.FindCost(22, from, to, function(c, reason)
		costed = { c, reason }
	end, true)
	pump()
	near(costed[1], straight, "FindCost costs as Find")
	assert(costed[2] == nil, "with no reason")

	-- the hazard profile charges ten times inside the lake's square: walking on water, the walk still goes round, at
	-- its running length
	local x0, y0 = world(541, 541).x, world(541, 541).y
	local x1, y1 = world(1441, 1441).x, world(1441, 1441).y
	local lo, hi = { x = math.min(x0, x1), y = math.min(y0, y1) }, { x = math.max(x0, x1), y = math.max(y0, y1) }
	local connector = false
	local hazards = {
		Point = function(_, x, y)
			return x >= lo.x and x <= hi.x and y >= lo.y and y <= hi.y and 10 or 1
		end,
		ConnectorWalk = function()
			return connector
		end,
	}
	points, cost = find(22, from, to, true, hazards)
	near(cost, swimRound, "a charged lake is walked round as a swimmer walks it, costed in running yards")
	assert(points.wet == 0, "and dry")
	connector = true
	local _, charged = find(22, from, to, true, hazards)
	near(charged, straight, "a connector walk keeps no profile")
	print("path: round a lake swimming or charged, straight over it walking on water")
end

-- Weighted and plain searches agree where the weights add nothing: on dry ground round walls, a swimmer's walk
-- (weighted) is the water walker's (plain) ---------------------------------------------------------------------------
do
	local seed = 5
	local function rng(lo, hi)
		seed = (seed * 1103515245 + 12345) % 2147483648
		return lo + seed % (hi - lo + 1)
	end
	local hole = {}
	for _ = 1, 68 do
		hole[rng(1, 24) * 10000 + rng(1, 24)] = true
	end
	local tile = build.tile(ROW, COL)
	build.grid(tile, {
		x0 = 16,
		y0 = 16,
		n = 26,
		m = 26,
		s = 75,
		jitter = 15,
		rng = rng,
		skip = function(i, j)
			return hole[i * 10000 + j]
		end,
	})
	build.install(env, 23, { [ROW * build.ROW + COL] = tile })
	local walks = 0
	for _ = 1, 60 do
		local from, to = world(rng(30, 1940), rng(30, 1940)), world(rng(30, 1940), rng(30, 1940))
		local plain, plainCost = find(23, from, to, true)
		local _, weighedCost = find(23, from, to)
		if plain then
			near(weighedCost, plainCost, "a weighted walk on dry ground is the shortest")
			walks = walks + 1
		end
	end
	assert(walks > 40, "most pairs walk")
	print(string.format("path: %d walks round walls, weighted as short as plain", walks))
end
print("mesh_path_spec: ok")
