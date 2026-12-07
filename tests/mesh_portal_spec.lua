-- Portals (docs/nav-format.md 4.3) in Routing/Mesh.lua and Routing/MeshSight.lua: a step across a gap between two open
-- edges, crossed straight, from the ledge to the landing and back only where the step is walkable both ways. A walk the
-- edges' ends bound bends there, whether or not the mesh marks them corners.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()
local Mesh, T, MeshSight = ns.Mesh, ns.MeshTile, ns.MeshSight

local ROW, COL = 40, 40
local O, S = 16, 10 -- local steps of the fixture's origin, and of one fixture unit
-- The gap between a ledge at x = 100 and its landing at XB: 7 steps, within the reach a step's landing may lie from its
-- ledge (mesh_sections.PORTAL_REACH)
local G = 7 / S
local XB = 100 + G

local function at(x, y, z)
	local wx, wy = build.world(ROW, COL, O + x * S, O + y * S)
	return { x = wx, y = wy, z = z }
end

local function near(a, b)
	return math.abs(a - b) < 1e-9
end

-- Ledge ground A over [0, 100] by [0, 100] at 20 yd, and landing ground B to the right of a gap, each convex and
-- fanned from one corner. B's corners are given counter-clockwise from its lower left, its left edge b4 -> b1 the
-- landing's side, with heights z(x, y) and class `cls`. The ledge is the edge of A's right side from y l0 to l1, the
-- landing the edge of B's left side from y v1 down to v0; an end inside its side splits the side there, on a straight
-- line, so no mesh corner marks it.
local function fixture(map, o)
	local tile = build.tile(ROW, COL)
	local function vert(x, y, z)
		tile.verts[#tile.verts + 1] =
			{ O + math.floor(x * S + 0.5), O + math.floor(y * S + 0.5), math.floor(z * 2 + 0.5) }
		return #tile.verts
	end
	-- the fan from ring[1] over the ring, and the triangle and edge (as a join's) of the ring's edge from k to k + 1
	local function fan(ring, cls, piece, k)
		local edge
		for i = 2, #ring - 1 do
			tile.tris[#tile.tris + 1] = { ring[1], ring[i], ring[i + 1] }
			tile.cls[#tile.tris], tile.piece[#tile.tris] = cls, piece
			if i == k then
				edge = { #tile.tris, 1 }
			end
		end
		return edge
	end
	local a = { vert(0, 0, 20), vert(100, 0, 20) }
	for _, y in ipairs({ o.l0, o.l1 }) do
		if y > 0 and y < 100 then
			a[#a + 1] = vert(100, y, 20)
		end
	end
	local k = o.l0 > 0 and 3 or 2
	a[#a + 1], a[#a + 2] = vert(100, 100, 20), vert(0, 100, 20)
	local ledge = fan(a, 0, 0, k)
	local p = o.b
	local b = { vert(p[2][1], p[2][2], o.z(p[2][1], p[2][2])) }
	for i = 3, 4 do
		b[#b + 1] = vert(p[i][1], p[i][2], o.z(p[i][1], p[i][2]))
	end
	for _, y in ipairs({ o.v1, o.v0 }) do
		if y > 0 and y < 100 then
			b[#b + 1] = vert(p[1][1], y, o.z(p[1][1], y))
		end
	end
	b[#b + 1] = vert(p[1][1], p[1][2], o.z(p[1][1], p[1][2]))
	k = o.v1 < 100 and 4 or 3
	local landing = fan(b, o.cls or 0, 1, k)
	tile.portals = { { ledge[1], ledge[2], landing[1], landing[2], o.both } }
	if o.mirror then
		tile.portals[2] = { landing[1], landing[2], ledge[1], ledge[2], true }
	end
	build.install(env, map, { [ROW * build.ROW + COL] = tile })
	return tile
end

local function flat(z)
	return function()
		return z
	end
end
local GAP = { { XB, 0 }, { XB + 100, 0 }, { XB + 100, 100 }, { XB, 100 } }

-- A gap of G, one way, the ledge and landing y 20 to 80.
fixture(1, { b = GAP, z = flat(19), l0 = 20, l1 = 80, v0 = 20, v1 = 80 })
do
	local w = assert(Mesh.Walk(1, at(50, 45, 20), at(160, 45, 19)), "straight across the gap")
	assert(#w.points == 2 and near(w.length, 110 * S / 15), "the step is crossed straight: " .. w.length)
	-- above them: the walk bends at the ledge's upper end and the landing's, neither a mesh corner
	w = assert(Mesh.Walk(1, at(50, 95, 20), at(160, 95, 19)), "round the edges' ends")
	local want = (math.sqrt(50 ^ 2 + 15 ^ 2) + G + math.sqrt((160 - XB) ^ 2 + 15 ^ 2)) * S / 15
	assert(#w.points == 4 and near(w.length, want), string.format("%.9f vs %.9f", w.length, want))
	local _, why = Mesh.Walk(1, at(160, 45, 19), at(50, 45, 20))
	assert(why == "unreachable", "a one-way step is not climbed back")

	local function placed(point)
		local tile = Mesh.Use(ROW, COL)
		local x, y = point.x * T.STEPS, point.y * T.STEPS
		return { tile = tile, t = assert(T.Locate(tile, x, y, point.z)), x = x, y = y, z = point.z }
	end
	local ledge, landing = at(50, 45, 20), at(160, 45, 19)
	for _, case in ipairs({ { ledge, landing, true }, { landing, ledge, false } }) do
		Mesh.Begin(1, { falls = true })
		assert(Mesh.MayReach({ placed(case[1]) }, { placed(case[2]) }) == case[3], "one-way portal topology")
		Mesh.Release()
		Mesh.Begin(1, { falls = true })
		local start, goal = placed(case[1]), placed(case[2])
		Mesh.Run({ start }, { goal }, true)
		assert((goal.g ~= nil) == case[3], "one-way portal exact search")
		Mesh.Release()
	end
	print("portal: crossed straight, bending at the edges' ends, one way")
end

-- A landing shorter than the ledge, y 20 to 60, the ledge passing its end by G: a walk the ledge passes bends once, at
-- the landing's upper end.
fixture(7, { b = GAP, z = flat(19), l0 = 20, l1 = 60 + G, v0 = 20, v1 = 60 })
do
	local w = assert(Mesh.Walk(7, at(50, 42, 20), at(160, 98, 19)), "round the landing's end")
	local want = (math.sqrt((XB - 50) ^ 2 + 18 ^ 2) + math.sqrt((160 - XB) ^ 2 + 38 ^ 2)) * S / 15
	assert(#w.points == 3 and near(w.length, want), string.format("%.9f vs %.9f", w.length, want))
	print("portal: a walk bends at the landing's end alone")
end

-- A landing whose upper end V = (XB, 60) is fanned to a zigzag rim, so its ground at V is three polygons: the walk from
-- (XB - 30, 8) reaches V across the gap, and the two polygons from the landing round to 55 degrees lie wholly right of
-- its line, so the goal left of it, in the third, is reached only by turning round V through both.
do
	local tile = build.tile(ROW, COL)
	local function vert(x, y, z)
		tile.verts[#tile.verts + 1] = { O + math.floor(x * S + 0.5), O + math.floor(y * S + 0.5), z * 2 }
		return #tile.verts
	end
	local function tri(a, b, c, piece)
		tile.tris[#tile.tris + 1] = { a, b, c }
		tile.cls[#tile.tris], tile.piece[#tile.tris] = 0, piece
		return #tile.tris
	end
	local D = XB - 110
	local a1, a2, a3, a4 = vert(0, 0, 20), vert(100, 0, 20), vert(100, 100, 20), vert(0, 100, 20)
	local a5 = vert(100, 60, 20)
	local ledge = tri(a1, a2, a5, 0)
	tri(a1, a5, a3, 0)
	tri(a1, a3, a4, 0)
	local v = vert(XB, 60, 19)
	local rim = { vert(XB, 0, 19), vert(152.4 + D, 17.6, 19), vert(130 + D, 60, 19), vert(162 + D, 90, 19) }
	rim[5], rim[6] = vert(121.5 + D, 76.4, 19), vert(XB, 100, 19)
	local landing = tri(v, rim[1], rim[2], 1)
	for i = 2, 5 do
		tri(v, rim[i], rim[i + 1], 1)
	end
	tile.portals = { { ledge, 1, landing, 0, false } }
	build.install(env, 10, { [ROW * build.ROW + COL] = tile })
	local w = assert(Mesh.Walk(10, at(80 + D, 8, 20), at(112 + D, 85, 19)), "round the landing's end through its fan")
	local want = (math.sqrt(30 ^ 2 + 52 ^ 2) + math.sqrt(2 ^ 2 + 25 ^ 2)) * S / 15
	assert(#w.points == 3 and near(w.length, want), string.format("%d points, %.9f vs %.9f", #w.points, w.length, want))
	print("portal: a walk turns round the landing's end through the ground beside it")
end

-- The same gap walkable both ways.
fixture(2, { b = GAP, z = flat(19), l0 = 20, l1 = 80, v0 = 20, v1 = 80, both = true })
do
	local w = assert(Mesh.Walk(2, at(160, 95, 19), at(50, 95, 20)), "back across a two-way step")
	local want = (math.sqrt(50 ^ 2 + 15 ^ 2) + G + math.sqrt((160 - XB) ^ 2 + 15 ^ 2)) * S / 15
	assert(near(w.length, want), "the mirrored bend: " .. w.length)
	print("portal: a two-way step is crossed back")
end

-- The same pair stored again from the landing's side: the tile does not load, since the search would cross the step
-- once a row and fork at every crossing.
fixture(9, { b = GAP, z = flat(19), l0 = 20, l1 = 80, v0 = 20, v1 = 80, both = true, mirror = true })
do
	local ok, why = pcall(Mesh.Walk, 9, at(50, 45, 20), at(160, 45, 19))
	assert(not ok and why:find("mesh tile 40_40 stores the portal between edges %d+ and %d+ twice"), tostring(why))
	print("portal: a pair of edges stored twice is refused at load")
end

-- A chain of k two-way steps, strips 25 by 50 across gaps of G at heights 20 and 19 in turn, searched to exhaustion
-- (a second target stands on ground nothing reaches) forward from the first strip and in reverse from the last. The
-- start sees the whole chain, so a step's ends root turned to what it cannot see, which is nothing: every strip added
-- costs the search the same expansions. A pair stored twice would double the cones at every crossing.
do
	-- a strip's width, and the chain's pitch
	local W = 25
	local P = W + G
	local function chain(map, k)
		local tile, last = build.tile(ROW, COL), nil
		local function quad(x0, y0, z, piece)
			local n = #tile.verts
			for _, p in ipairs({ { x0, y0 }, { x0 + W, y0 }, { x0 + W, y0 + 50 }, { x0, y0 + 50 } }) do
				tile.verts[#tile.verts + 1] = { O + math.floor(p[1] * S + 0.5), O + p[2] * S, z * 2 }
			end
			local t = #tile.tris
			tile.tris[t + 1], tile.tris[t + 2] = { n + 1, n + 2, n + 3 }, { n + 1, n + 3, n + 4 }
			tile.cls[t + 1], tile.cls[t + 2], tile.piece[t + 1], tile.piece[t + 2] = 0, 0, piece, piece
			return t
		end
		for i = 1, k + 1 do
			local t = quad((i - 1) * P, 0, i % 2 == 1 and 20 or 19, i - 1)
			if last then
				-- the right edge of the last strip (its first triangle's edge 1) to this one's left (its second's edge 2)
				tile.portals[#tile.portals + 1] = { last, 1, t + 2, 2, true }
			end
			last = t + 1
		end
		quad(0, 100, 20, k + 1)
		build.install(env, map, { [ROW * build.ROW + COL] = tile })
		local function search(from, to, reverse)
			return Mesh.Guarded(function()
				Mesh.Begin(map, { falls = false, reverse = reverse })
				local held = Mesh.Use(ROW, COL)
				local function point(x, y, z)
					local X, Y = held.gx + O + x * S, held.gy + O + y * S
					return { tile = held, t = T.Locate(held, X, Y, z), x = X, y = Y, z = z }
				end
				local goal = point(to[1], 25, to[2])
				Mesh.Run({ point(from[1], 25, from[2]) }, { goal, point(W / 2, 125, 20) })
				assert(near(goal.g, k * P * S), "straight along the chain: " .. tostring(goal.g))
				local n = Mesh.Running().expanded
				Mesh.Release()
				return n
			end)
		end
		local first, final = { W / 2, 20 }, { k * P + W / 2, k % 2 == 0 and 20 or 19 }
		return search(first, final), search(final, first, true)
	end
	local there, back = {}, {}
	for k = 1, 6 do
		there[k], back[k] = chain(20 + k, k)
	end
	for k = 3, 6 do
		assert(there[k] - there[k - 1] == there[2] - there[1], "expansions forward: " .. table.concat(there, " "))
		assert(back[k] - back[k - 1] == back[2] - back[1], "expansions in reverse: " .. table.concat(back, " "))
	end
	print("portal: a chain of two-way steps costs the search the same expansions a step")
end

-- A notch: the landing edge leaves the ledge edge's lower corner at a slant, so the gap is a triangle.
fixture(
	3,
	{ b = { { 100, 0 }, { 200, 0 }, { 200, 100 }, { 150, 100 } }, z = flat(19), l0 = 0, l1 = 100, v0 = 0, v1 = 100 }
)
do
	local w = assert(Mesh.Walk(3, at(50, 90, 20), at(170, 90, 19)), "across the notch")
	assert(#w.points == 2 and near(w.length, 120 * S / 15), "the notch is crossed straight: " .. w.length)
	print("portal: a notch is crossed straight")
end

-- A steep landing, walked only downhill: falling away from the ledge it is walked on, rising from it it is not.
local function tilt(k)
	return function(x)
		return 19 + k * (x - XB) / 100
	end
end
fixture(4, { b = GAP, z = tilt(-14), cls = 1, l0 = 20, l1 = 80, v0 = 20, v1 = 80 })
fixture(5, { b = GAP, z = tilt(14), cls = 1, l0 = 20, l1 = 80, v0 = 20, v1 = 80 })
do
	local w = assert(Mesh.Walk(4, at(50, 45, 20), at(160, 45, tilt(-14)(160))), "down a steep landing")
	-- onto steep ground the search turns only at the edge's 2 yd grid points (Mesh.lua shore): within one gap per turn
	local straight = 110 * S / 15
	assert(w.length >= straight - 1e-9 and w.length - straight <= 2 * (#w.points - 2), "down the landing: " .. w.length)
	local _, why = Mesh.Walk(5, at(50, 45, 20), at(160, 45, tilt(14)(160)))
	assert(why == "unreachable", "a steep landing is not walked uphill")
	print("portal: a steep landing is walked downhill only")
end

-- A water landing under the weighted search: the gap counts as the ground before it, the water as three yards a yard.
fixture(6, { b = GAP, z = flat(19), cls = 2, l0 = 20, l1 = 80, v0 = 20, v1 = 80 })
do
	local pending
	Mesh.after = function(fn)
		pending = fn
	end
	local points, cost
	Mesh.Find(6, at(50, 45, 20), at(160, 45, 19), function(p, c)
		points, cost = p, c
	end)
	while pending do
		local fn = pending
		pending = nil
		fn()
	end
	-- onto ground of another rate the search turns only at the edge's 2 yd grid points (Mesh.lua shore): within one gap
	-- per turn, at the swim's rate
	local swim, slack = 160 - XB, 2 * (#points - 2)
	local want = (50 + G + 3 * swim) * S / 15
	assert(points and cost >= want - 1e-9 and cost - want <= 3 * slack, "the swim is weighed past the gap: " .. cost)
	assert(math.abs(points.wet - swim * S / 15) <= slack, "the yards over water: " .. tostring(points.wet))
	print("portal: a weighted walk swims on past the gap")
end

-- A walk into the next tile ends on a landing below a one-way step. The exact search walks straight down across the
-- border and the gap; the planned walk's goal end search runs in reverse from the goal to its tile's gates, crossing
-- the step from its landing back to its ledge, and is no shorter.
do
	local a, b = build.tile(ROW, COL), build.tile(ROW, COL + 1)
	local function quad(tile, x0, y0, x1, y1, z)
		local n = #tile.verts
		for _, p in ipairs({ { x0, y0 }, { x1, y0 }, { x1, y1 }, { x0, y1 } }) do
			tile.verts[#tile.verts + 1] = { p[1], p[2], z * 2 }
		end
		local t = #tile.tris
		tile.tris[t + 1], tile.tris[t + 2] = { n + 1, n + 2, n + 3 }, { n + 1, n + 3, n + 4 }
		for i = t + 1, t + 2 do
			tile.cls[i], tile.piece[i] = 0, z == 19 and 1 or 0
		end
	end
	quad(a, 16, 16, 2016, 2016, 20)
	quad(b, 16, 1016, 2016, 2016, 20) -- the ledge ground, at A's border
	quad(b, 16, 16, 2016, 1009, 19) -- the landing ground, across a gap of 7 steps
	b.portals = { { 1, 0, 4, 1 } }
	local tiles = { [ROW * build.ROW + COL] = a, [ROW * build.ROW + COL + 1] = b }
	build.gates(tiles)
	build.install(env, 8, tiles)
	local function point(col, ix, iy, z)
		local x, y = build.world(ROW, col, ix, iy)
		return { x = x, y = y, z = z }
	end
	local from, to = point(COL, 1000, 1200, 20), point(COL + 1, 1000, 500, 19)
	local length = Mesh.Guarded(function()
		Mesh.Begin(8, { falls = true })
		local function placed(p)
			local tile = Mesh.Use(T.At(p.x, p.y))
			local X, Y = p.x * T.STEPS, p.y * T.STEPS
			return { tile = tile, t = T.Locate(tile, X, Y, p.z), x = X, y = Y, z = p.z }
		end
		local goal = placed(to)
		Mesh.Run({ placed(from) }, { goal }, true)
		local _, run = Mesh.Trace(goal)
		Mesh.Release()
		return run
	end)
	assert(near(length, 2700 / 15), "straight down across the border and the gap: " .. length)
	local w = assert(Mesh.Walk(8, from, to), "down the step in the next tile")
	assert(w.length >= length - 1e-9, "the planned walk down the step: " .. w.length)
	print("portal: a reverse search crosses a one-way step from its landing")
end

-- The line of sight across the gap: one way, or either way when measuring a line the search walked.
do
	local tile = T.Prepare(T.Get(1, ROW, COL))
	local function get(row, col)
		return row == ROW and col == COL and tile or nil
	end
	local function on(x, y, z)
		local X, Y = tile.gx + O + x * S, tile.gy + O + y * S
		return X, Y, T.Locate(tile, X, Y, z)
	end
	local X0, Y, t0 = on(50, 45, 20)
	local X1, _, t1 = on(160, 45, 19)
	local far, u = MeshSight.Walk(tile, t0, X0, Y, X1, Y, get)
	assert(far == tile and u == t1, "the line lands on the landing's far triangle")
	assert(not MeshSight.Walk(tile, t1, X1, Y, X0, Y, get), "the line does not climb a one-way step")
	far, u = MeshSight.Walk(tile, t1, X1, Y, X0, Y, get, nil, true)
	assert(far == tile and u == t0, "measured back from its end, the line crosses either way")
	local _, high, t2 = on(50, 95, 20)
	assert(not MeshSight.Walk(tile, t2, X0, high, X1, high, get), "above the ledge and landing is a wall")
	print("portal: the line of sight crosses a gap between its edges, one way")
end
