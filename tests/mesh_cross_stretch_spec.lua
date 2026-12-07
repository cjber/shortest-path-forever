-- A gate-graph crossing steps over the seam only where the two floors meet within a step. Tile B's floor rises away
-- from its far end, so along its border with tile A (flat) the floors meet only near that end: the peer stretch the
-- baker gives (tools/baker/mesh_in.py stretches). The walk from A through B to C crosses the A - B seam inside that
-- stretch, never at a gate's middle where B stands too high.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()
local Mesh = ns.Mesh

local ROW, COL, MAP = 40, 40, 12
local a, b, c = build.tile(ROW, COL), build.tile(ROW, COL + 1), build.tile(ROW, COL + 2)
build.grid(a, { x0 = 16, y0 = 16, n = 20, m = 20, s = 100 })
-- B's floor runs from x 1216 to 2016 along the seam, 1.5 yd higher each 100 steps short of x 1816
build.grid(b, {
	x0 = 1216,
	y0 = 16,
	n = 8,
	m = 20,
	s = 100,
	z = function(i)
		return math.max(0, 6 - i) * 1.5
	end,
})
build.grid(c, { x0 = 16, y0 = 16, n = 20, m = 20, s = 100 })
local tiles = { [ROW * build.ROW + COL] = a, [ROW * build.ROW + COL + 1] = b, [ROW * build.ROW + COL + 2] = c }
build.gates(tiles)
-- the fixture's builder matches gates by overlap alone; the baker keeps only where the floors stand within the
-- player's step (2 yd) of each other: from x 1716 on (B 1.5 yd up there), to the gates' common end
local LO = 1716
for _, pair in ipairs({ { a, 2 }, { b, 3 } }) do
	for _, g in ipairs(pair[1].gates) do
		if g.side == pair[2] then
			for _, peer in ipairs(g.peers) do
				peer[2] = LO
			end
		end
	end
end
build.install(env, MAP, tiles)

local function world(col, ix, iy)
	local x, y = build.world(ROW, col, ix, iy)
	return { x = x, y = y, z = 0 }
end
local w = assert(Mesh.Walk(MAP, world(COL, 300, 1000), world(COL + 2, 300, 1000)), "the walk through B")
assert(w.stats.mode == "gates", "the walk crosses the gate graph, got " .. tostring(w.stats.mode))
-- A's low-y border is B's high-y one: the line steps over it at a seam point inside the stretch
local _, seam = build.world(ROW, COL, 0, 16)
local from = build.world(ROW, COL + 1, LO, 0)
local inside = false
for _, p in ipairs(w.points) do
	inside = inside or math.abs(p.y - seam) < 1e-6 and p.x >= from - 1e-6
end
assert(inside, "the line steps over the A - B seam inside the peer stretch")
print(string.format("mesh cross stretch: %.1f yd, the A - B seam crossed where the floors meet", w.length))

-- A gate can bind several polygon edges. Each emitted crossing still lies on the source edge being expanded.
do
	local T, edges = ns.MeshTile, ns.MeshEdges
	Mesh.Begin(MAP, { falls = false })
	local tile = Mesh.Use(ROW, COL)
	local crossings = 0
	for key, gate in pairs(tile.edgeGate) do
		if tile.gate[gate].side == 2 then
			local triangle, edge = math.floor(key / 3), key % 3
			local polygon = T.polyOf(tile, triangle)
			local boundary = T.EdgeIn(tile, polygon, triangle, edge)
			local ax = T.vertex(tile, T.cornerOf(tile, triangle, edge))
			local bx = T.vertex(tile, T.cornerOf(tile, triangle, (edge + 1) % 3))
			for i = 1, edges.Beyond(tile, polygon, boundary, Mesh.Use) do
				if edges.bTile[i] ~= tile then
					local cx, dx = edges.bCx[i], edges.bDx[i]
					for _, u in ipairs({ edges.bU0[i], edges.bU1[i] }) do
						local x = cx + u * (dx - cx)
						assert(x >= math.min(ax, bx) and x <= math.max(ax, bx), "crossing stays on its source edge")
					end
					crossings = crossings + 1
				end
			end
		end
	end
	assert(crossings > 1, "the fixture exercises overlapping edges")
	Mesh.Release()
end

-- Short, straight walks can emit the placed goal on top of a point already drawn at the same XY.
-- The placed height wins when the renderer merges those points.
do
	local low, high = build.tile(ROW, COL), build.tile(ROW, COL + 1)
	build.grid(low, { x0 = 16, y0 = 16, n = 20, m = 20, s = 100 })
	build.grid(high, {
		x0 = 16,
		y0 = 16,
		n = 20,
		m = 20,
		s = 100,
		z = function()
			return 0.5
		end,
	})
	local pair = { [ROW * build.ROW + COL] = low, [ROW * build.ROW + COL + 1] = high }
	build.gates(pair)
	build.install(env, MAP + 1, pair)

	local start = world(COL, 351, 18)
	local goal = world(COL + 1, 351, 2014)
	goal.z = 0.5
	for _ = 1, 2 do
		local walk = assert(Mesh.Walk(MAP + 1, start, goal, { falls = false }))
		assert(walk.stats.mode == "direct" and #walk.points == 2)
		assert(walk.points[1].z == start.z and walk.points[2].z == goal.z, "the placed heights survive rendering")
		assert(math.abs(walk.length3d - math.sqrt(walk.length ^ 2 + 0.5 ^ 2)) < 1e-9)
		start, goal = goal, start
	end
end

-- The reverse funnel turns on the seam endpoint at a later portal than the crossing.
do
	-- Put water under B's dry deck. Its upper gate now has one distinct piece under it.
	local firstWater = #b.cls + 1
	build.grid(b, { x0 = LO, y0 = 1916, n = 4, m = 2, s = 50, piece = 1 })
	for t = firstWater, #b.cls do
		b.cls[t] = 2
	end
	local hi = LO + 100
	for _, gate in ipairs(b.gates) do
		if gate.side == 3 then
			gate.lo, gate.hi, gate.z0, gate.z1, gate.floor = LO, hi, 3, 0, 1
		end
	end
	for _, pair in ipairs({ { a, 2 }, { b, 3 } }) do
		for _, gate in ipairs(pair[1].gates) do
			if gate.side == pair[2] then
				for _, peer in ipairs(gate.peers) do
					peer[3] = hi
				end
			end
		end
	end
	local map = MAP + 2
	build.install(env, map, tiles)
	local walk = ns.MeshWalk
	Mesh.Begin(map, { falls = false })
	local start = assert(walk.place(map, world(COL, 300, 100)))[1]
	local goal = assert(walk.place(map, world(COL + 1, 1900, 1940)))[1]
	local result = Mesh.Spread({ goal }, { start }, { reverse = true })
	assert(result.cost[1], "reverse spread crosses the constrained seam")
	local _, path = result.path(1)
	local line = {}
	walk.addReversed(line, path, goal.tile)
	local points = walk.finish(line)
	assert(#points == 3 and points[1].col == COL and points[3].col == COL + 1)
	assert(points[2].z == 0 and points[2].col == COL + 1, "the seam keeps its floor and outgoing tile")
	Mesh.Release()

	-- Force this reconstructed segment through the public pricing entry point.
	local segmentStart, segmentEnd = points[2], points[3]
	local request = Mesh.Request
	Mesh.Request = function(_, _, _, opts, callback)
		local cost, wet = opts.measure({ segmentStart, segmentEnd })
		callback({ points = { segmentStart, segmentEnd }, cost = cost, wet = wet })
		return {}
	end
	local priced, cost
	Mesh.Find(map, segmentStart, segmentEnd, function(resultPoints, resultCost)
		priced, cost = resultPoints, resultCost
	end)
	Mesh.Request = request
	assert(priced and priced[1].z == 0 and priced.wet == 0, "the seam departs on the dry deck")
	assert(math.abs(cost - walk.dist(segmentStart.x, segmentStart.y, segmentEnd.x, segmentEnd.y)) < 1e-9)
end
