-- Routing/Mesh.lua on built tiles (tests/mesh_build.lua): the exact search (Mesh.Run) against the analytic shortest
-- walk on flat ground, round walls and across tile borders, and the planned walk (Mesh.Walk) never shorter than it nor
-- through a wall; down steep ground and over falls; the sliced request and the tile cache. The reported walks
-- (mesh_repros_spec.lua) hold the real terrain.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()
local Mesh, T = ns.Mesh, ns.MeshTile

local seed = 7
local function rng(lo, hi)
	seed = (seed * 1103515245 + 12345) % 2147483648
	return lo + seed % (hi - lo + 1)
end

local ROW, COL = 40, 40
local function world(ix, iy)
	local x, y = build.world(ROW, COL, ix, iy)
	return { x = x, y = y, z = 0 }
end

local function near(a, b, tol, what)
	assert(math.abs(a - b) <= tol, string.format("%s: %.6f vs %.6f", what, a, b))
end

-- The exact search's walk from world point a to b over every tile of `map`, taking falls unless `falls` is false: its
-- points and length in yards, or nil.
local function exact(map, a, b, falls, expectedTopology)
	Mesh.Begin(map, { falls = falls ~= false })
	local function placed(p)
		local tile = Mesh.Use(T.At(p.x, p.y))
		local X, Y = p.x * T.STEPS, p.y * T.STEPS
		return { tile = tile, t = T.Locate(tile, X, Y, p.z), x = X, y = Y, z = p.z }
	end
	local from, to = placed(a), placed(b)
	local possible
	if expectedTopology ~= nil then
		possible = Mesh.MayReach({ from }, { to })
		assert(possible == expectedTopology, "unexpected local topology result")
		Mesh.Release()
		Mesh.Begin(map, { falls = falls ~= false })
		from, to = placed(a), placed(b)
	end
	Mesh.Run({ from }, { to }, true)
	local points, length
	if to.g then
		assert(possible ~= false, "the topology probe rejected a reachable exact goal")
		points, length = Mesh.Trace(to)
	end
	Mesh.Release()
	return points, length
end

-- Flat ground, jittered irregular triangles: every exact walk is the straight line, and no planned walk is shorter ---
do
	local tile = build.tile(ROW, COL)
	build.grid(tile, { x0 = 16, y0 = 16, n = 40, m = 40, s = 48, jitter = 19, rng = rng })
	build.install(env, 1, { [ROW * build.ROW + COL] = tile })
	local worst, planned, total = 0, 0, 0
	for _ = 1, 200 do
		local a = world(rng(30, 1900), rng(30, 1900))
		local b = world(rng(30, 1900), rng(30, 1900))
		local points, length = exact(1, a, b)
		assert(points and #points == 2, "an exact flat walk has no bends")
		local straight = math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2)
		worst = math.max(worst, length / straight)
		local w = assert(Mesh.Walk(1, a, b), "flat walk")
		assert(w.length >= straight - 1e-9, "a planned walk is no shorter than the straight line")
		planned = math.max(planned, w.length / straight)
		total = total + w.stats.expanded
	end
	near(worst, 1, 1e-9, "flat worst ratio")
	print(
		string.format(
			"flat: 200 walks, exact worst ratio %.9f, planned worst %.4f, mean expansions %.1f",
			worst,
			planned,
			total / 200
		)
	)
end

-- Polygons (MeshTile.Polygons): every triangle in one strictly convex polygon whose corners are its triangles' corners,
-- each across link the same edge reversed, and fewer polygons than triangles on flat jittered ground ----------------
do
	local tile = T.Polygons(T.Get(1, ROW, COL))
	local owned, corners = 0, {}
	for P = 0, tile.np - 1 do
		local first, m = T.polygon(tile, P)
		assert(m >= 3, "a polygon has three corners or more")
		for k = 0, m - 1 do
			local t, e = T.slot(tile, first + k)
			local v = T.cornerOf(tile, t, e)
			local w = T.cornerOf(tile, T.slot(tile, first + (k + 1) % m))
			local x = T.cornerOf(tile, T.slot(tile, first + (k + 2) % m))
			local Q, j = T.Across(tile, t, e)
			assert(T.cornerOf(tile, t, (e + 1) % 3) == w, "a slot's edge ends at the next corner")
			assert(T.polyOf(tile, t) == P, "slot triangle is the polygon's")
			local ax, ay = T.vertex(tile, v)
			local bx, by = T.vertex(tile, w)
			local cx, cy = T.vertex(tile, x)
			assert(m == 3 or T.cross(ax, ay, bx, by, cx, cy) > 0, "polygon strictly convex")
			if Q == T.OPEN then
				assert(T.across(tile, t, e) == T.OPEN, "open slot on an open edge")
			else
				local qFirst, qm = T.polygon(tile, Q)
				local fv = T.cornerOf(tile, T.slot(tile, qFirst + j))
				local fw = T.cornerOf(tile, T.slot(tile, qFirst + (j + 1) % qm))
				assert(fv == w and fw == v and T.polyOf(tile, T.across(tile, t, e)) == Q, "across is the edge reversed")
			end
		end
	end
	for t = 0, tile.nt - 1 do
		local P = T.polyOf(tile, t)
		assert(P < tile.np, "triangle owned")
		owned = owned + 1
		local first, m = T.polygon(tile, P)
		for k = 0, m - 1 do
			corners[P * 16777216 + T.cornerOf(tile, T.slot(tile, first + k))] = true
		end
		for c = 0, 2 do
			assert(corners[P * 16777216 + T.cornerOf(tile, t, c)], "triangle corners are polygon corners")
		end
	end
	assert(owned == tile.nt and tile.np < tile.nt, "merged")
	print(string.format("polygons: %d triangles in %d convex polygons", tile.nt, tile.np))
end

-- Walls: quads left out; the shortest walk is the visibility-graph path over the walls' outer corners ----------------
-- A wall is a set of left-out squares of side s from (16, 16), keyed i * 10000 + j.
local function walls(hole, s)
	local w = { hole = hole, s = s, squares = {} }
	for k in pairs(hole) do
		w.squares[#w.squares + 1] = { 16 + math.floor(k / 10000) * s, 16 + (k % 10000) * s }
	end
	-- whether (x, y) lies in a closed left-out square
	function w.covered(x, y)
		local fi, fj = (x - 16) / s, (y - 16) / s
		for i = math.floor(fi - 1e-9), math.floor(fi + 1e-9) do
			for j = math.floor(fj - 1e-9), math.floor(fj + 1e-9) do
				if hole[i * 10000 + j] then
					return true
				end
			end
		end
		return false
	end
	return w
end

-- Whether segment a-b passes through the interior of the walls' union.
local function blocked(w, ax, ay, bx, by)
	local s = w.s
	for _, h in ipairs(w.squares) do
		local x0, y0, x1, y1 = h[1], h[2], h[1] + s, h[2] + s
		local t0, t1 = 0, 1
		local dx, dy = bx - ax, by - ay
		local ok = math.max(ax, bx) >= x0
			and math.min(ax, bx) <= x1
			and math.max(ay, by) >= y0
			and math.min(ay, by) <= y1
		for _, c in ipairs({ { -dx, ax - x0 }, { dx, x1 - ax }, { -dy, ay - y0 }, { dy, y1 - ay } }) do
			local p, q = c[1], c[2]
			if p == 0 then
				if q < 0 then
					ok = false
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
		if ok and t1 - t0 > 1e-9 then
			-- the chord's midpoint is in the union's interior when the points just round it all are (a seam counts)
			local mx, my = ax + dx * (t0 + t1) / 2, ay + dy * (t0 + t1) / 2
			if
				w.covered(mx + 1e-6, my + 1e-6)
				and w.covered(mx + 1e-6, my - 1e-6)
				and w.covered(mx - 1e-6, my + 1e-6)
				and w.covered(mx - 1e-6, my - 1e-6)
			then
				return true
			end
		end
	end
	return false
end

-- The walls' outer corners (one of the four squares round the point left out) and which see each other, built once.
local function corners(w)
	local s, hole, pts, seen = w.s, w.hole, {}, {}
	for k in pairs(hole) do
		local i, j = math.floor(k / 10000), k % 10000
		for _, c in ipairs({ { 0, 0 }, { 1, 0 }, { 0, 1 }, { 1, 1 } }) do
			local ci, cj = i + c[1], j + c[2]
			local n = 0
			for _, q in ipairs({ { -1, -1 }, { -1, 0 }, { 0, -1 }, { 0, 0 } }) do
				n = n + (hole[(ci + q[1]) * 10000 + cj + q[2]] and 1 or 0)
			end
			if n == 1 and not seen[ci * 10000 + cj] then
				seen[ci * 10000 + cj] = true
				pts[#pts + 1] = { 16 + ci * s, 16 + cj * s }
			end
		end
	end
	local sees = {}
	for u = 1, #pts do
		sees[u] = {}
		for v = 1, u - 1 do
			if not blocked(w, pts[u][1], pts[u][2], pts[v][1], pts[v][2]) then
				sees[u][v], sees[v][u] = true, true
			end
		end
	end
	w.pts, w.sees = pts, sees
end

-- The visibility-graph shortest walk from a to b round the walls, in steps (math.huge when there is none).
local function visibility(w, a, b)
	local pts, n = w.pts, #w.pts
	local function d2(p, q)
		return math.sqrt((p[1] - q[1]) ^ 2 + (p[2] - q[2]) ^ 2)
	end
	if not blocked(w, a[1], a[2], b[1], b[2]) then
		return d2(a, b)
	end
	local d, done, toB = {}, {}, {}
	for i = 1, n do
		d[i] = blocked(w, a[1], a[2], pts[i][1], pts[i][2]) and math.huge or d2(a, pts[i])
		toB[i] = not blocked(w, b[1], b[2], pts[i][1], pts[i][2])
	end
	local best = math.huge
	for _ = 1, n do
		local u, du = nil, math.huge
		for i = 1, n do
			if not done[i] and d[i] < du then
				u, du = i, d[i]
			end
		end
		if not u or du >= best then
			break
		end
		done[u] = true
		if toB[u] then
			best = math.min(best, du + d2(pts[u], b))
		end
		for v in pairs(w.sees[u]) do
			if not done[v] then
				d[v] = math.min(d[v], du + d2(pts[u], pts[v]))
			end
		end
	end
	return best
end

do
	local S, N = 48, 40
	local hole = {}
	-- a long wall with a gap, an L and a scatter of single blocks
	for j = 5, 30 do
		hole[10 * 10000 + j] = true
	end
	for i = 20, 32 do
		hole[i * 10000 + 25] = true
	end
	for j = 10, 25 do
		hole[32 * 10000 + j] = true
	end
	-- single blocks, none touching another only at a corner: the mesh does not pass such a zero-width pinch (its
	-- triangles meet there at a vertex, not an edge), where the visibility graph would
	local function pinch(i, j)
		for _, d in ipairs({ { 1, 1 }, { 1, -1 }, { -1, 1 }, { -1, -1 } }) do
			local di, dj = i + d[1], j + d[2]
			if hole[di * 10000 + dj] and not hole[di * 10000 + j] and not hole[i * 10000 + dj] then
				return true
			end
		end
		return false
	end
	local placed = 0
	while placed < 25 do
		local i, j = rng(1, N - 2), rng(1, N - 2)
		if not hole[i * 10000 + j] and not pinch(i, j) then
			hole[i * 10000 + j] = true
			placed = placed + 1
		end
	end
	local wall = walls(hole, S)
	corners(wall)
	local tile = build.tile(ROW, COL)
	build.grid(tile, {
		x0 = 16,
		y0 = 16,
		n = N,
		m = N,
		s = S,
		rng = rng,
		skip = function(i, j)
			return hole[i * 10000 + j]
		end,
	})
	build.install(env, 2, { [ROW * build.ROW + COL] = tile })
	-- a tile's local steps (build.world) of a walk point
	local gx = (T.ORIGIN - ROW) * build.TILE_STEPS - build.XY_BIAS
	local gy = (T.ORIGIN - COL) * build.TILE_STEPS - build.XY_BIAS
	local worst, low, planned, walks, total = 0, math.huge, 0, 0, 0
	while walks < 150 do
		local ax, ay, bx, by = rng(30, 1900), rng(30, 1900), rng(30, 1900), rng(30, 1900)
		if not wall.covered(ax, ay) and not wall.covered(bx, by) then
			local _, length = exact(2, world(ax, ay), world(bx, by))
			local w = Mesh.Walk(2, world(ax, ay), world(bx, by))
			local want = visibility(wall, { ax, ay }, { bx, by }) / 15
			local where = string.format("wall walk %d,%d -> %d,%d", ax, ay, bx, by)
			if want < math.huge then
				assert(length and w, where)
				local ratio = length / want
				near(ratio, 1, 1e-9, where)
				assert(w.length >= length - 1e-9, where .. ": the planned walk is no shorter than the exact")
				for i = 2, #w.points do
					local p, q = w.points[i - 1], w.points[i]
					assert(not blocked(wall, p.X - gx, p.Y - gy, q.X - gx, q.Y - gy), where .. ": through a wall")
				end
				worst, low = math.max(worst, ratio), math.min(low, ratio)
				planned = math.max(planned, w.length / length)
				walks, total = walks + 1, total + w.stats.expanded
			else
				assert(not length and not w, where .. ": a walk through the walls")
			end
		end
	end
	near(worst, 1, 1e-9, "wall worst ratio")
	near(low, 1, 1e-9, "wall lowest ratio")
	print(
		string.format(
			"walls: %d walks, exact ratio %.9f to %.9f, planned worst %.4f, mean expansions %.1f",
			walks,
			low,
			worst,
			planned,
			total / walks
		)
	)
end

-- Across a tile border: two flat tiles with misaligned border vertices are one open floor ------------------------
do
	local a, b = build.tile(ROW, COL), build.tile(ROW, COL + 1)
	build.grid(a, { x0 = 16, y0 = 16, n = 40, m = 40, s = 48, jitter = 19, rng = rng })
	build.grid(b, { x0 = 16, y0 = 816, n = 80, m = 50, s = 24, jitter = 10, rng = rng })
	local tiles = { [ROW * build.ROW + COL] = a, [ROW * build.ROW + COL + 1] = b }
	build.gates(tiles)
	local peered = 0
	for _, g in ipairs(a.gates) do
		peered = peered + #g.peers
	end
	assert(peered == 1, "one gate faces the other tile")
	build.install(env, 3, tiles)
	local worst, planned = 0, 0
	for _ = 1, 60 do
		local p = world(rng(30, 1900), rng(30, 1900))
		local x, y = build.world(ROW, COL + 1, rng(30, 1900), rng(846, 2000))
		local q = { x = x, y = y, z = 0 }
		local straight = math.sqrt((p.x - q.x) ^ 2 + (p.y - q.y) ^ 2)
		local _, length = exact(3, p, q)
		worst = math.max(worst, assert(length, "exact border walk") / straight)
		local w = assert(Mesh.Walk(3, p, q), "border walk")
		assert(w.length >= straight - 1e-9, "a planned walk is no shorter than the straight line")
		planned = math.max(planned, w.length / straight)
	end
	near(worst, 1, 1e-9, "border worst ratio")
	-- walks between touching tiles are searched over both, so none bends at a gate's middle; the bar is the
	-- scoreboard's length bar, within 5% of exact
	assert(planned <= 1.05, string.format("a border walk %.3f times the straight line", planned))
	print(string.format("border: 60 walks, exact worst ratio %.9f, planned worst %.4f", worst, planned))
	-- a budget that fits the walk's two decoded tiles and no more: the walk pins both
	local budget = T.budget
	local from = world(500, 500)
	local to = (function()
		local x, y = build.world(ROW, COL + 1, 500, 1900)
		return { x = x, y = y, z = 0 }
	end)()
	assert(Mesh.Walk(3, from, to), "walk across the border")
	assert(exact(3, from, to, true, true), "the exact search crosses the joined border")
	T.budget = T.Bytes(T.Get(3, ROW, COL)) + T.Bytes(T.Get(3, ROW, COL + 1)) + 1
	T.Clear()
	assert(Mesh.Walk(3, from, to), "walk with a budget of two decoded tiles")
	T.budget = budget
end

-- Two tiles whose floors stop short of their shared border: no gate joins them, so the gate graph answers at once ----
do
	local a, b = build.tile(ROW, COL), build.tile(ROW, COL + 1)
	build.grid(a, { x0 = 16, y0 = 400, n = 10, m = 10, s = 75 })
	build.grid(b, { x0 = 16, y0 = 1016, n = 10, m = 10, s = 75 })
	local tiles = { [ROW * build.ROW + COL] = a, [ROW * build.ROW + COL + 1] = b }
	build.gates(tiles)
	build.install(env, 9, tiles)
	local x, y = build.world(ROW, COL + 1, 300, 1300)
	local q = { x = x, y = y, z = 0 }
	local w, reason = Mesh.Walk(9, world(300, 700), q)
	assert(not w and reason == "unreachable", "no gate, no walk")
	assert(not Mesh.Walk(9, q, world(300, 700)), "nor back")
	assert(not exact(9, world(300, 700), q, true, false), "the exact search also misses without a gate")
	print("apart: tiles no gate joins are unreachable")
end

-- Different floors at the same XY remain separate without a transition.
do
	local tile = build.tile(ROW, COL)
	build.grid(tile, { x0 = 16, y0 = 16, n = 5, m = 5, s = 75, piece = 0 })
	build.grid(tile, {
		x0 = 16,
		y0 = 16,
		n = 5,
		m = 5,
		s = 75,
		piece = 1,
		z = function()
			return 40
		end,
	})
	build.install(env, 12, { [ROW * build.ROW + COL] = tile })
	local lower, upper = world(200, 200), world(200, 200)
	upper.z = 40
	assert(not exact(12, lower, upper, true, false), "the same XY on a different floor is unreachable")
	assert(not exact(12, upper, lower, true, false), "the opposite floor is also unreachable")
end

-- An enclosed goal beyond open ground: a 10 by 6 block of open tiles, then a tile whose floor joins the block and
-- whose far strip, cut off from that floor, joins only a last tile holding the goal. The goal's side runs out first,
-- so the walk ends unreachable without the search settling the whole block ------------------------------------------
do
	local tiles = {}
	local function add(row, col, y0, m)
		local tile = build.tile(row, col)
		build.grid(tile, { x0 = 16, y0 = y0, n = 10, m = m, s = 200 })
		tiles[row * build.ROW + col] = tile
	end
	for row = ROW, ROW + 9 do
		for col = COL, COL + 5 do
			add(row, col, 16, 10)
		end
	end
	-- col + 1 lies across local y 16: the next tile's floor reaches its y 2016
	add(ROW, COL + 6, 1016, 5)
	local strip = build.tile(ROW, COL + 6)
	build.grid(strip, { x0 = 16, y0 = 16, n = 10, m = 4, s = 200 })
	local mid = tiles[ROW * build.ROW + COL + 6]
	local base = #mid.verts
	for _, v in ipairs(strip.verts) do
		mid.verts[#mid.verts + 1] = v
	end
	for t, tri in ipairs(strip.tris) do
		mid.tris[#mid.tris + 1] = { tri[1] + base, tri[2] + base, tri[3] + base }
		mid.cls[#mid.cls + 1], mid.piece[#mid.piece + 1] = strip.cls[t], strip.piece[t]
	end
	add(ROW, COL + 7, 1216, 4)
	build.gates(tiles)
	build.install(env, 11, tiles)
	local function at(row, col, ix, iy)
		local x, y = build.world(row, col, ix, iy)
		return { x = x, y = y, z = 0 }
	end
	local from = at(ROW, COL, 1000, 1000)
	assert(Mesh.Walk(11, from, at(ROW, COL + 6, 1000, 1500)), "the block's floor joins the middle tile's")
	assert(Mesh.Walk(11, at(ROW, COL + 6, 1000, 400), at(ROW, COL + 7, 1000, 1600)), "the strip joins the last tile")
	local touched, getFar = {}, T.GetFar
	T.GetFar = function(map, row, col)
		touched[row * build.ROW + col] = true
		return getFar(map, row, col)
	end
	T.Clear()
	local w, reason = Mesh.Walk(11, from, at(ROW, COL + 7, 1000, 1600))
	T.GetFar = getFar
	assert(not w and reason == "unreachable", "the enclosed goal is unreachable")
	assert(not touched[(ROW + 9) * build.ROW + COL], "the proof leaves the far side of the block unsearched")
	print("enclosed: a goal walled off from open ground is proved unreachable from its own side")
end

-- A far target on a ledge in mid air: no node of its tile is reachable from it, so its reverse search starts empty
-- and the batch answers it unreachable (the walks bake met one on the world pack) ------------------------------------
do
	local tiles = {}
	for col = COL, COL + 2 do
		local tile = build.tile(ROW, col)
		build.grid(tile, { x0 = 16, y0 = 16, n = 10, m = 10, s = 200 })
		tiles[ROW * build.ROW + col] = tile
	end
	local last = tiles[ROW * build.ROW + COL + 2]
	local base = #last.verts
	for _, v in ipairs({ { 900, 900, 400 }, { 1100, 900, 400 }, { 900, 1100, 400 } }) do
		last.verts[#last.verts + 1] = v
	end
	last.tris[#last.tris + 1] = { base + 1, base + 2, base + 3 }
	last.cls[#last.cls + 1], last.piece[#last.piece + 1] = 0, 1
	build.gates(tiles)
	build.install(env, 13, tiles)
	local function at(col, ix, iy, z)
		local x, y = build.world(ROW, col, ix, iy)
		return { x = x, y = y, z = z or 0 }
	end
	local answers = {}
	local pending
	local after, budget = Mesh.after, Mesh.budget
	Mesh.after, Mesh.budget = function(fn)
		pending = fn
	end, math.huge
	Mesh.FindMany(
		13,
		at(COL, 1000, 1000),
		{ at(COL + 2, 950, 950, 400), at(COL + 2, 1500, 1500) },
		false,
		false,
		nil,
		function(i, yards, reason)
			answers[i] = yards or reason
		end,
		function()
			return false
		end
	)
	while pending do
		local fn = pending
		pending = nil
		fn()
	end
	Mesh.after, Mesh.budget = after, budget
	assert(answers[1] == "unreachable", "the ledge in mid air: " .. tostring(answers[1]))
	assert(type(answers[2]) == "number", "the ground under it is reached: " .. tostring(answers[2]))
	print("ledge: a far target that reaches no node of its tile is unreachable")
end

-- A join whose ends are off one line. Across one, pass carries a cone to ends that can lie outside it, so the cone
-- turns inside out and re-covers the tile without end (tile 53_31: a crack one step wide; a sliver whose two edges
-- meet at a corner and bound the same ground). Joins are derived at decode only between edges on one line, so both
-- shapes decode and a walk to ground nothing reaches ends unreachable -------------------------------------------------
do
	local function ends(map, verts, tris, piece)
		local tile = build.tile(ROW, COL)
		for _, v in ipairs(verts) do
			tile.verts[#tile.verts + 1] = { v[1] + 16, v[2] + 16, 0 }
		end
		tile.tris, tile.piece = tris, piece
		tile.cls = {}
		for t = 1, #tris do
			tile.cls[t] = 0
		end
		build.install(env, map, { [ROW * build.ROW + COL] = tile })
		local ok, w, reason = pcall(Mesh.Walk, map, world(36, 121), world(320, 320))
		return ok and not w and reason == "unreachable", ok and reason or w
	end
	-- a floor, then a far triangle no walk reaches, so the search would run until nothing is left
	local floor = { { 0, 100 }, { 100, 100 }, { 100, 110 }, { 0, 110 } }
	local far = { { 300, 300 }, { 320, 300 }, { 300, 320 } }
	-- the sliver east of the floor, its west edge on the floor's east edge, its south-east edge sharing corner (100, 102)
	local verts = { floor[1], floor[2], floor[3], floor[4], { 100, 107 }, { 100, 102 }, { 101, 104 }, { 101, 105 } }
	verts[9], verts[10], verts[11] = far[1], far[2], far[3]
	local tris = { { 1, 2, 3 }, { 1, 3, 4 }, { 5, 6, 8 }, { 8, 6, 7 }, { 9, 10, 11 } }
	local ok, why = ends(6, verts, tris, { 0, 0, 0, 0, 1 })
	assert(ok, "a sliver beside a floor ends unreachable: " .. tostring(why))
	-- a second floor one step east of the first, a crack between them
	verts = { floor[1], floor[2], floor[3], floor[4], { 101, 100 }, { 200, 100 }, { 200, 110 }, { 101, 110 } }
	verts[9], verts[10], verts[11] = far[1], far[2], far[3]
	tris = { { 1, 2, 3 }, { 1, 3, 4 }, { 5, 6, 7 }, { 5, 7, 8 }, { 9, 10, 11 } }
	ok, why = ends(7, verts, tris, { 0, 0, 0, 0, 1 })
	assert(ok, "floors across a crack end unreachable: " .. tostring(why))
	print("off line: no join is derived off its edges' line, and the search ends")
end

-- A corner whose fan turns through more than a whole circle: four triangles round (100, 100) from its open edge out
-- east to its open edge in, just north of east, so the last overlaps the first in plan (tile 53_31 folds so round a
-- shore vertex and round ground ones). A walk from the first to the last goes round the fan and bends at the corner;
-- read from the fan's two ends alone, the sweep looks under half a circle and the corner is not one ----------------
do
	local tile = build.tile(ROW, COL)
	for _, v in ipairs({ { 100, 100 }, { 160, 100 }, { 100, 160 }, { 40, 100 }, { 100, 40 }, { 160, 101 } }) do
		tile.verts[#tile.verts + 1] = { v[1] + 16, v[2] + 16, 0 }
	end
	tile.tris = { { 1, 2, 3 }, { 1, 3, 4 }, { 1, 4, 5 }, { 1, 5, 6 } }
	tile.piece, tile.cls = { 0, 0, 0, 0 }, { 0, 0, 0, 0 }
	build.install(env, 8, { [ROW * build.ROW + COL] = tile })
	local a, c, b = world(146, 141), world(116, 116), world(146, 91)
	local w = assert(Mesh.Walk(8, a, b), "a walk round the fan")
	local function d(p, q)
		return math.sqrt((p.x - q.x) ^ 2 + (p.y - q.y) ^ 2)
	end
	near(w.length, d(a, c) + d(c, b), 1e-9, "round the fan's corner")
	print("folded fan: a corner whose fan turns past a whole circle is bent at")
end

-- A seam: two floors meeting on one line, joined, the east one split at (100, 150) on it. A join carries a walk
-- across, so a vertex on the seam with floor all round it, or a straight wall through it, is no corner (on the weld
-- seams of tile 52_35 such vertices rooted three quarters of the cost pass's work). Where the east floor stops short
-- of the seam's end, its corner on the seam juts into the joined ground and the exact walk round it bends there --
do
	local function seam(map, top)
		local tile = build.tile(ROW, COL)
		local verts = { { 0, 100 }, { 100, 100 }, { 100, 200 }, { 0, 200 }, { 100, 100 }, { 200, 100 }, { 100, 150 } }
		verts[8] = { 200, top }
		tile.tris = { { 1, 2, 3 }, { 1, 3, 4 }, { 7, 5, 6 }, { 7, 6, 8 } }
		if top > 150 then
			verts[9] = { 100, top }
			tile.tris[5] = { 7, 8, 9 }
		end
		for _, v in ipairs(verts) do
			tile.verts[#tile.verts + 1] = { v[1] + 16, v[2] + 16, 0 }
		end
		tile.piece, tile.cls = {}, {}
		for t = 1, #tile.tris do
			tile.piece[t], tile.cls[t] = 0, 0
		end
		build.install(env, map, { [ROW * build.ROW + COL] = tile })
		local a, b = world(66, 206), world(206, 126)
		assert(Mesh.Walk(map, a, b), "a walk across the seam")
		local _, length = exact(map, a, b)
		local w = { length = assert(length, "an exact walk across the seam") }
		local seamCorners, built = {}, T.Get(map, ROW, COL)
		for v = 0, built.nv - 1 do
			local x, y = T.vertex(built, v)
			if x - built.gx == 116 and T.corner(built, v) then
				seamCorners[#seamCorners + 1] = y - built.gy - 16
			end
		end
		table.sort(seamCorners)
		return w, a, b, table.concat(seamCorners, " ")
	end
	local w, a, b, seamCorners = seam(11, 200)
	assert(seamCorners == "", "no corner on a seam with floor across it, got " .. seamCorners)
	near(w.length, math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2), 1e-9, "straight across the seam")
	w, a, b, seamCorners = seam(12, 150)
	assert(seamCorners == "150", "the short floor's corner on the seam juts, got " .. seamCorners)
	local c = world(116, 166)
	local function d(p, q)
		return math.sqrt((p.x - q.x) ^ 2 + (p.y - q.y) ^ 2)
	end
	near(w.length, d(a, c) + d(c, b), 1e-9, "round the short floor's corner")
	print("seam: a joined vertex is a corner only where the joined ground juts")
end

-- One long open edge faces 160 disjoint edges. Even that single source must leave room for a frame deadline.
do
	local tile, count = build.tile(ROW, COL), 160
	local function triangle(a, b, c)
		local v, t = #tile.verts, #tile.tris + 1
		tile.verts[v + 1], tile.verts[v + 2], tile.verts[v + 3] = a, b, c
		tile.tris[t], tile.cls[t], tile.piece[t] = { v + 1, v + 2, v + 3 }, 0, 0
	end
	triangle({ 100, 100, 0 }, { 100, 100 + 4 * count, 0 }, { 80, 100, 0 })
	for k = count, 1, -1 do
		local y = 100 + k * 4
		triangle({ 100, y, 0 }, { 100, y - 4, 0 }, { 120, y - 2, 0 })
	end
	build.install(env, 14, { [ROW * build.ROW + COL] = tile })
	local built, sort, largest = assert(T.Get(14, ROW, COL)), table.sort, 0
	-- luacheck: push globals table.sort
	table.sort = function(list, cmp)
		largest = math.max(largest, #list)
		return sort(list, cmp)
	end
	T.Geometry(built)
	table.sort = sort
	-- luacheck: pop
	assert(largest <= 128, "uninterruptible sort of " .. largest .. " directed joins")
	local first, n = T.Joined(built, 0)
	assert(built.njoins == count and n == count, "every short edge meets the long edge")
	for k = 1, count do
		local key = k * 3
		assert(T.JoinTo(built, first + k - 1) == key, "destinations remain in edge order")
		local reverse, peers = T.Joined(built, key)
		assert(peers == 1 and T.JoinTo(built, reverse) == 0, "every short edge links back")
	end
end

-- Steep ground: a band rising 50 yd over 300 steps across the whole floor is walked down, never up -----------------
do
	local tile = build.tile(ROW, COL)
	build.grid(tile, {
		x0 = 16,
		y0 = 16,
		n = 30,
		m = 10,
		s = 60,
		rng = rng,
		z = function(i)
			return math.max(0, math.min(50, (i - 10) * 10))
		end,
		steep = function(i)
			return i >= 10 and i < 15
		end,
	})
	build.install(env, 4, { [ROW * build.ROW + COL] = tile })
	local low, high = world(240, 400), world(1440, 300)
	high.z = 50
	assert(not Mesh.Walk(4, low, high), "no walk up steep ground")
	local w = assert(Mesh.Walk(4, high, low), "a walk down steep ground")
	assert(exact(4, high, low, true, true), "the topology probe permits a downhill exact walk")
	assert(not exact(4, low, high, true, true), "the exact search rules out the uphill direction")
	-- the walk turns into and out of steep ground at shore turn points, each within one 2 yd grid gap of the straight
	-- line's crossing
	local straight = math.sqrt((high.x - low.x) ^ 2 + (high.y - low.y) ^ 2)
	local turns = #w.points - 2
	assert(
		w.length >= straight - 1e-9 and w.length <= straight + 2 * turns,
		string.format("down the slope: %.6f for %.6f straight with %d turns", w.length, straight, turns)
	)
	print(
		string.format(
			"steep: up refused, down within a turn gap of straight (%.3f yd over, %d turns)",
			w.length - straight,
			turns
		)
	)
end

-- Falls: a plateau and a floor 30 yd below with no slope between, joined by one baked fall --------------------------
do
	local function fallTile(height)
		local tile = build.tile(ROW, COL)
		build.grid(tile, {
			x0 = 16,
			y0 = 16,
			n = 10,
			m = 10,
			s = 75,
			piece = 0,
			z = function()
				return height
			end,
		})
		local first = #tile.tris
		build.grid(tile, { x0 = 1216, y0 = 16, n = 10, m = 10, s = 75, piece = 1 })
		local function nearest(lo, hi, x, y)
			local best, bt = math.huge, nil
			for t = lo, hi do
				local cx, cy = 0, 0
				for _, v in ipairs(tile.tris[t]) do
					cx, cy = cx + tile.verts[v][1] / 3, cy + tile.verts[v][2] / 3
				end
				local d = (cx - x) ^ 2 + (cy - y) ^ 2
				if d < best then
					best, bt = d, t
				end
			end
			return bt
		end
		-- the ledge off the start's first edge, the landing at its triangle's first corner, a lattice point of it
		local start, finish = nearest(1, first, 766, 400), nearest(first + 1, #tile.tris, 1216, 400)
		local v = tile.verts[tile.tris[finish][1]]
		tile.falls[1] = {
			height = height,
			cs = 150,
			start = build.tri(start),
			edge = 0,
			drow = 0,
			dcol = 0,
			finish = build.tri(finish),
			landing = { v[1], v[2] },
		}
		return tile
	end
	local top, bottom = world(300, 400), world(2000, 400)
	top.z = 30
	for _, case in ipairs({
		{ 10, nil, true },
		{ 14, true, true },
		{ 10, false, false },
	}) do
		ShortestPathForeverMesh[5] = nil
		T.Clear()
		top.z = case[1]
		build.install(env, 5, { [ROW * build.ROW + COL] = fallTile(case[1]) })
		local w = Mesh.Walk(5, top, bottom, { falls = case[2] })
		assert((w ~= nil) == case[3], string.format("fall %d yd with falls %s", case[1], tostring(case[2])))
		if w then
			local landed = false
			for _, p in ipairs(w.points) do
				landed = landed or p.fall
			end
			assert(landed, "the walk takes the fall")
		end
		assert(not Mesh.Walk(5, bottom, top, { falls = case[2] }), "no walk up a fall")
		assert((exact(5, top, bottom, case[2], case[3]) ~= nil) == case[3], "the exact search obeys falls")
		assert(not exact(5, bottom, top, case[2], false), "no exact walk up a fall")
	end
	print("falls: taken unless the walk takes none")
end

-- Steps: ground and a floor 1.5 yd above it, one lattice step apart in the next tile, with no join across the gap:
-- the baked steps are the only way on and off the floor, always taken: the exact walk goes straight through them, and
-- a planned walk onto the floor reaches the border from its end by the reverse search ---------------------------------
do
	local function stepTile(steps)
		local tile = build.tile(ROW, COL + 1)
		local below = build.grid(tile, { x0 = 16, y0 = 1516, n = 10, m = 10, s = 50, piece = 0 })
		local first = #tile.tris
		local above = build.grid(tile, {
			x0 = 16,
			y0 = 1015,
			n = 10,
			m = 10,
			s = 50,
			piece = steps and 0 or 1, -- the baker's pieces join a step's ends (mesh_in.pieces_of)
			z = function()
				return 1.5
			end,
		})
		-- the triangle from lo to hi with the edge between vertices v and w, that edge, and its midpoint, a lattice
		-- point and the edge's ledge point
		local function at(lo, hi, v, w)
			for t = lo, hi do
				local tri = tile.tris[t]
				for c = 1, 3 do
					local a, b = tri[c], tri[c % 3 + 1]
					if a == v and b == w or a == w and b == v then
						local p, q = tile.verts[v], tile.verts[w]
						return build.tri(t), c - 1, { (p[1] + q[1]) / 2, (p[2] + q[2]) / 2 }
					end
				end
			end
		end
		if steps then
			-- each edge's ledge point at x = 291, across the one-step gap from the other's
			local ft, fe, fp = at(first + 1, #tile.tris, above[5 * 10000 + 10], above[6 * 10000 + 10])
			local gt, ge, gp = at(1, first, below[5 * 10000], below[6 * 10000])
			for _, s in ipairs({ { ft, fe, gt, gp }, { gt, ge, ft, fp } }) do
				tile.falls[#tile.falls + 1] = {
					step = true,
					start = s[1],
					edge = s[2],
					drow = 0,
					dcol = 0,
					finish = s[3],
					landing = s[4],
				}
			end
			table.sort(tile.falls, function(p, q)
				return p.start < q.start
			end)
		end
		return tile
	end
	local ground = world(291, 1000)
	local x, y = build.world(ROW, COL + 1, 291, 1250)
	local floor = { x = x, y = y, z = 1.5 }
	local straight = math.sqrt((ground.x - floor.x) ^ 2 + (ground.y - floor.y) ^ 2)
	for _, steps in ipairs({ true, false }) do
		local a = build.tile(ROW, COL)
		build.grid(a, { x0 = 16, y0 = 16, n = 10, m = 10, s = 200 })
		local tiles = { [ROW * build.ROW + COL] = a, [ROW * build.ROW + COL + 1] = stepTile(steps) }
		build.gates(tiles)
		ShortestPathForeverMesh[10] = nil
		T.Clear()
		build.install(env, 10, tiles)
		for _, case in ipairs({ { ground, floor, "onto" }, { floor, ground, "off" } }) do
			for _, opts in ipairs({ {}, { falls = false } }) do
				local falls = opts.falls
				local what = string.format("a step %s the floor, falls %s", case[3], tostring(falls))
				local w = Mesh.Walk(10, case[1], case[2], { falls = falls })
				if not steps then
					assert(not w, what .. ": no way without the steps")
					assert(not exact(10, case[1], case[2], falls, false), what .. ": no exact walk without the steps")
				else
					local _, length = exact(10, case[1], case[2], falls, true)
					near(
						assert(length, what .. ": an exact walk"),
						straight,
						1e-9,
						what .. ": straight through the step"
					)
					assert(w, what .. ": a planned walk")
					assert(w.length >= straight - 1e-9, what .. ": the planned walk is no shorter")
				end
			end
		end
	end
	print("steps: on and off a floor a lattice step away, with and without falls, both ways")
end

-- Sliced requests answer as Walk does, a frame budget at a time; a cancelled one releases its tiles ----------------
do
	local pending
	Mesh.after = function(fn)
		pending = fn
	end
	Mesh.budget = 0.05
	local p, q = world(100, 100), world(1900, 1900)
	local want = Mesh.Walk(2, p, q)
	local got, frames = nil, 0
	Mesh.Request(2, p, q, nil, function(w)
		got = w
	end)
	while pending do
		local fn = pending
		pending = nil
		frames = frames + 1
		fn()
	end
	assert(got and math.abs(got.length - want.length) < 1e-9, "sliced walk")
	local job = Mesh.Request(2, q, p, nil, function()
		error("a cancelled walk answered")
	end)
	pending()
	Mesh.Cancel(job)
	assert(Mesh.Walk(2, p, q), "a walk after a cancelled one")
	local points, cost, cs, answered = nil, nil, nil, {}
	local found = Mesh.Find(2, p, q, function(a, b, owner)
		points, cost, answered.find = a, b, owner
	end)
	local costed = Mesh.FindCost(2, p, q, function(a, b, owner)
		cs, answered.cost = a, owner
		assert(not b, "FindCost has no reason when it answers")
	end)
	while pending do
		local fn = pending
		pending = nil
		fn()
	end
	assert(cost == want.length and cs == want.length, "Find and FindCost cost the walk")
	assert(answered.find == found and answered.cost == costed, "each answers with its own job")
	assert(
		#points == #want.points and points[1].map == 2 and points[#points].x == want.points[#want.points].x,
		"points"
	)
	-- A map whose pack holds no triangle: every end is off the mesh, as an end anywhere on a map with ground snaps to it.
	local EMPTY = 11
	build.install(env, EMPTY, {})
	local missed
	Mesh.Find(EMPTY, world(300, 300), world(-5000, -5000), function(a, b)
		missed = a == nil and b
	end)
	while pending do
		local fn = pending
		pending = nil
		fn()
	end
	assert(missed == "offmesh", "Find passes the reason on")
	-- A batch standing off the mesh says so.
	assert(loadfile("Routing/Path.lua"))("ShortestPathForever", ns)
	ns.Path.after = Mesh.after
	local reason
	ns.Path.FindMany(EMPTY, world(-5000, -5000), { world(300, 300) }, function(costs, why)
		reason = { costs[1], why }
	end)
	while pending do
		local fn = pending
		pending = nil
		fn()
	end
	assert(reason[1] == false and reason[2] == "offmesh", "a point off the mesh fails its batch")
	-- Colocated targets wait for the sliced search to resolve their floors.
	local here = world(300, 300)
	here.z = 0
	local above, same = { map = 2, x = here.x, y = here.y, z = 40 }, { map = 2, x = here.x, y = here.y, z = 0 }
	local batch = ns.Path.FindMany(2, here, { above, same }, function() end)
	assert(batch.costs[1] == nil and batch.costs[2] == nil, "colocated targets are not priced before resolution")
	ns.Path.Cancel(batch)
	print(string.format("requests: sliced walk in %d frames, cancel releases, Find and FindCost answer", frames))
end
