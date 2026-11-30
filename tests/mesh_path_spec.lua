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
	build.grid(tile, { x0 = 16, y0 = 16, n = 40, m = 40, s = 75 })
	build.install(env, 21, { [ROW * 100 + COL] = tile })
	local from, to = world(1000, 1000), world(2000, 1300)
	local points, cost = find(21, from, to)
	assert(points[1].x == from.x and points[1].y == from.y, "the walk starts at the start")
	assert(points[#points].x == to.x and points[#points].y == to.y, "and ends at the goal")
	assert(points[1].map == 21 and points.wet == 0, "points carry the map, and no water")
	near(cost, yards(math.sqrt(1000 ^ 2 + 300 ^ 2)), "a straight walk costs its length")

	local off, edge = world(3040, 1000), world(3016, 1000)
	points, cost = find(21, from, off)
	assert(points[#points].x == off.x and points[#points].y == off.y, "a goal off the mesh is walked to")
	near(points[#points - 1].x, edge.x, "from the mesh's edge")
	near(cost, yards(2040), "the step off the mesh counts")
	points, cost = find(21, from, off, nil, nil, true)
	near(points[#points].x, edge.x, "snapGoal ends at the mesh's edge")
	near(cost, yards(2016), "and costs no step off it")
	points, cost = find(21, off, from)
	assert(points[1].x == off.x and points[1].y == off.y, "a start off the mesh is walked from")
	near(points[2].x, edge.x, "onto the mesh's edge")
	near(cost, yards(2040), "the step onto the mesh counts")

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

-- Water: a square lake [766, 2266] by [766, 2266] on the diagonal from (391, 391) to (2641, 2641) --------------------
do
	local tile = build.tile(ROW, COL)
	build.grid(tile, { x0 = 16, y0 = 16, n = 40, m = 40, s = 75 })
	for i = 10, 29 do
		for j = 10, 29 do
			local k = (i * 40 + j) * 2
			tile.cls[k + 1], tile.cls[k + 2] = 2, 2
		end
	end
	build.install(env, 22, { [ROW * 100 + COL] = tile })
	local from, to = world(391, 391), world(2641, 2641)
	local straight, swum = yards(2250 * math.sqrt(2)), yards(1500 * math.sqrt(2))
	-- round the lake by one of its two far corners: 1875 steps along one side, 375 across
	local round = 2 * yards(math.sqrt(1875 ^ 2 + 375 ^ 2))
	assert(round < straight + (SWIM - 1) * swum, "the fixture's detour is cheaper than swimming")

	local points, cost = find(22, from, to)
	near(cost, round, "a swimmer walks round the lake")
	assert(points.wet == 0 and #points == 3, "by one corner, dry")
	local bend = points[2]
	local a, b = world(2266, 766), world(766, 2266)
	assert(
		(math.abs(bend.x - a.x) < 1e-9 and math.abs(bend.y - a.y) < 1e-9)
			or (math.abs(bend.x - b.x) < 1e-9 and math.abs(bend.y - b.y) < 1e-9),
		"the bend is a corner of the lake"
	)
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
	local x0, y0 = world(766, 766).x, world(766, 766).y
	local x1, y1 = world(2266, 2266).x, world(2266, 2266).y
	local lo, hi = { x = math.min(x0, x1), y = math.min(y0, y1) }, { x = math.max(x0, x1), y = math.max(y0, y1) }
	local function inside(ax, ay, bx, by)
		-- the share of segment a-b in the box (Liang-Barsky)
		local t0, t1 = 0, 1
		local dx, dy = bx - ax, by - ay
		for _, c in ipairs({ { -dx, ax - lo.x }, { dx, hi.x - ax }, { -dy, ay - lo.y }, { dy, hi.y - ay } }) do
			local p, q = c[1], c[2]
			if p == 0 then
				if q < 0 then
					return 0
				end
			else
				local r = q / p
				if p < 0 then
					t0 = math.max(t0, r)
				else
					t1 = math.min(t1, r)
				end
			end
		end
		return math.max(0, t1 - t0)
	end
	local connector = false
	local hazards = {
		Charged = function(_, minX, minY, maxX, maxY)
			return minX <= hi.x and maxX >= lo.x and minY <= hi.y and maxY >= lo.y
		end,
		Segment = function(_, ax, ay, bx, by)
			return 1 + 9 * inside(ax, ay, bx, by)
		end,
		ConnectorWalk = function()
			return connector
		end,
	}
	points, cost = find(22, from, to, true, hazards)
	near(cost, round, "a charged lake is walked round, costed in running yards")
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
	for _ = 1, 160 do
		hole[rng(1, 38) * 10000 + rng(1, 38)] = true
	end
	local tile = build.tile(ROW, COL)
	build.grid(tile, {
		x0 = 16,
		y0 = 16,
		n = 40,
		m = 40,
		s = 75,
		jitter = 15,
		rng = rng,
		skip = function(i, j)
			return hole[i * 10000 + j]
		end,
	})
	build.install(env, 23, { [ROW * 100 + COL] = tile })
	local walks = 0
	for _ = 1, 60 do
		local from, to = world(rng(30, 2990), rng(30, 2990)), world(rng(30, 2990), rng(30, 2990))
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
