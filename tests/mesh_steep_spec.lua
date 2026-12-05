-- Routing/Mesh.lua on steep ground against the model it walks: a walk is a line whose every stretch crosses steep
-- ground strictly downhill (Mesh.Descends) and stays on the mesh, bending at mesh corners and at turn points on the
-- edges of steep ground (Mesh.lua `shore`). The reference walker below is Dijkstra over the corners and the grids of
-- turn points on those edges, the sampled-turn model; a stretch on steep ground lies in one steep triangle, as the
-- search turns on every edge into and out of it. The exact search (Mesh.Run) must find a walk whenever the model has
-- one, no longer than the model's, and every walk it returns must keep the steep rule. Its other turns (the ends of a
-- cone's interval, the crossing toward the goal) may make it shorter than the model, or find a walk the model has none
-- for: the spec reports how often. The planned walk (Mesh.Walk) is found whenever the search finds one and keeps the
-- steep rule too.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()
local Mesh, T = ns.Mesh, ns.MeshTile

local ROW, COL = 40, 40
-- the tile's vertex (0, 0) in global steps, on both axes as ROW == COL
local ORIGIN = (T.ORIGIN - ROW) * build.TILE_STEPS - build.XY_BIAS
local function world(ix, iy, z)
	local x, y = build.world(ROW, COL, ix, iy)
	return { x = x, y = y, z = z }
end

-- The tile-local step position of a walk point.
local function lattice(p)
	return p.X - ORIGIN, p.Y - ORIGIN
end

-- Two steep triangles falling different ways: T1 = A V C falls east, T2 = V F C north-east. From r in T1 to q in T2
-- the walk bends at their shared vertex V, which lies inside r's cone where the level line through r cuts it, never at
-- an end of the cone's interval.
do
	local S, O = 40, 400
	local tile = build.tile(ROW, COL)
	local P = { A = { 0, 0, 100 }, V = { 10, 5, 90 }, C = { 0, 10, 100 }, F = { 10, 20, 60 } }
	local id = {}
	for _, k in ipairs({ "A", "V", "C", "F" }) do
		local p = P[k]
		tile.verts[#tile.verts + 1] = { O + p[1] * S, O + p[2] * S, p[3] * 2 }
		id[k] = #tile.verts
	end
	tile.tris = { { id.A, id.V, id.C }, { id.V, id.F, id.C } }
	tile.cls, tile.piece = { 1, 1 }, { 0, 0 }
	build.install(env, 21, { [ROW * build.ROW + COL] = tile })
	local function at(X, Y, z)
		return world(O + X * S, O + Y * S, z)
	end
	local w = assert(Mesh.Walk(21, at(5, 5, 95), at(4, 12, 88)), "a walk turning on the shared edge")
	-- r leaves T1 east of the level line x = 5 and crosses V C there, where T2 lets it on to q: the shortest such walk
	-- turns at (5, 7.5), which only a level step reaches, so the walk turns at a turn point past it, within two turn
	-- gaps (2 yd each, V C being short) of that bound and far short of the bend at V
	local bound = (2.5 + math.sqrt(1 + 4.5 ^ 2)) * S / 15
	assert(#w.points == 3 and w.length > bound and w.length < bound + 4, string.format("%.6f vs %.6f", w.length, bound))
	local turn = w.points[2]
	assert(turn.X - ORIGIN > O + 5 * S, "the turn is strictly downhill of r")
	print(
		string.format("steep two normals: the walk turns on the shared edge, %.3f yd over the bound", w.length - bound)
	)
end

-- The model -----------------------------------------------------------------------------------------------------------

-- The model's mesh: triangles { a, b, c } counter-clockwise as local integer points, steep ones with their integer
-- downhill direction (Mesh.Downhill's formula).
local function model(tile)
	local tris = {}
	for t, tri in ipairs(tile.tris) do
		local a, b, c = tile.verts[tri[1]], tile.verts[tri[2]], tile.verts[tri[3]]
		local m = { a, b, c }
		if tile.cls[t] == 1 then
			m.nx = (b[2] - a[2]) * (c[3] - a[3]) - (b[3] - a[3]) * (c[2] - a[2])
			m.ny = (b[3] - a[3]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[3] - a[3])
		end
		tris[#tris + 1] = m
	end
	return tris
end

-- Whether the line a -> b is a stretch of a walk the model allows: the stretches of it each triangle holds (closed, of
-- positive length) that the triangle lets it take cover all of it. Ground lets any way; steep ground only strictly
-- downhill, and only a stretch wholly in it, since the search turns on every edge into and out of steep ground. Turn
-- points are off the lattice, so this is float geometry with a slack of TOL steps.
local TOL = 1e-6
local function allowed(tris, ax, ay, bx, by)
	local dx, dy = bx - ax, by - ay
	local len = math.sqrt(dx * dx + dy * dy)
	if len == 0 then
		return true
	end
	local eps = TOL / len
	local spans = {}
	for _, m in ipairs(tris) do
		local lo, hi, empty = 0, 1, false
		for e = 1, 3 do
			local p, q = m[e], m[e % 3 + 1]
			local el = math.sqrt((q[1] - p[1]) ^ 2 + (q[2] - p[2]) ^ 2)
			local c0 = ((q[1] - p[1]) * (ay - p[2]) - (q[2] - p[2]) * (ax - p[1])) / el
			local c1 = ((q[1] - p[1]) * (by - p[2]) - (q[2] - p[2]) * (bx - p[1])) / el
			local d = c1 - c0
			if math.abs(d) <= TOL then
				empty = empty or c0 < -TOL
			elseif d > 0 then
				lo = math.max(lo, -c0 / d)
			else
				hi = math.min(hi, c0 / -d)
			end
		end
		if not empty and hi - lo > eps and (not m.nx or m.nx * dx + m.ny * dy > 0 and lo <= eps and hi >= 1 - eps) then
			spans[#spans + 1] = { lo, hi }
		end
	end
	table.sort(spans, function(p, q)
		return p[1] < q[1]
	end)
	local reach = 0
	for _, s in ipairs(spans) do
		if s[1] > reach + eps then
			return false
		end
		reach = math.max(reach, s[2])
	end
	return reach >= 1 - eps
end

-- The model's turn points: the tile's corners, and on each polygon edge into or out of steep ground the grid Mesh.lua
-- `shore` puts there, SHORE_GAP (2 yd) doubled until the edge holds at most 32 gaps, from the corner k of the polygon
-- the walk enters. A grid point is a turn only for a walk into that polygon, from outside the edge (`into`).
local function turnPoints(tl, tris)
	local function steepAt(x, y)
		for _, m in ipairs(tris) do
			local inside = true
			for e = 1, 3 do
				local p, q = m[e], m[e % 3 + 1]
				inside = inside and (q[1] - p[1]) * (y - p[2]) - (q[2] - p[2]) * (x - p[1]) > 0
			end
			if inside then
				return m.nx ~= nil
			end
		end
		return false
	end
	local pts = {}
	for v = 0, tl.nv - 1 do
		if T.corner(tl, v) then
			local X, Y = T.vertex(tl, v)
			pts[#pts + 1] = { X - ORIGIN, Y - ORIGIN }
		end
	end
	local done = {}
	for t = 0, tl.nt - 1 do
		local P = T.polyOf(tl, t)
		if not done[P] then
			done[P] = true
			local entered = T.class(tl, t) == 1
			local first, m = T.polygon(tl, P)
			for k = 0, m - 1 do
				local cx, cy = T.vertex(tl, T.cornerOf(tl, T.slot(tl, first + k)))
				local dx, dy = T.vertex(tl, T.cornerOf(tl, T.slot(tl, first + (k + 1) % m)))
				local length = math.sqrt((dx - cx) ^ 2 + (dy - cy) ^ 2)
				local ux, uy = (dx - cx) / length, (dy - cy) / length
				local gap = 2 * T.STEPS
				while length / gap > 32 do
					gap = gap * 2
				end
				local i = 1
				while i * gap < length - 1e-7 do
					local x, y = cx + i * gap * ux - ORIGIN, cy + i * gap * uy - ORIGIN
					-- into steep ground, or out of it: the ground just outside the edge is steep
					if entered or steepAt(x + uy * 0.01, y - ux * 0.01) then
						pts[#pts + 1] = { x, y, into = { cx - ORIGIN, cy - ORIGIN, dx - ORIGIN, dy - ORIGIN } }
					end
					i = i + 1
				end
			end
		end
	end
	return pts
end

-- Where point p lies from the edge of grid point q: its distance, positive inside the polygon the grid turns into.
local function inward(q, p)
	local e = q.into
	local ex, ey = e[3] - e[1], e[4] - e[2]
	return (ex * (p[2] - e[2]) - ey * (p[1] - e[1])) / math.sqrt(ex * ex + ey * ey)
end

-- Whether the model's stretch from p may end at q: a grid point only from outside its edge, and a stretch from a grid
-- point only into its polygon, as the search turns there into that polygon alone.
local function arrives(p, q)
	return (not q.into or inward(q, p) < -TOL) and (not p.into or inward(p, q) > TOL)
end

-- The model's shortest walks from a: a function of b giving the cost in steps (math.huge when it has none).
local function settle(tris, pts, a)
	local nodes = { a }
	for _, p in ipairs(pts) do
		nodes[#nodes + 1] = p
	end
	local n = #nodes
	local d, done = { [1] = 0 }, {}
	for _ = 1, n do
		local u, du = nil, math.huge
		for i = 1, n do
			if not done[i] and (d[i] or math.huge) < du then
				u, du = i, d[i]
			end
		end
		if not u then
			break
		end
		done[u] = true
		local p = nodes[u]
		for v = 2, n do
			local q = nodes[v]
			if not done[v] then
				local nd = du + math.sqrt((p[1] - q[1]) ^ 2 + (p[2] - q[2]) ^ 2)
				if nd < (d[v] or math.huge) and arrives(p, q) and allowed(tris, p[1], p[2], q[1], q[2]) then
					d[v] = nd
				end
			end
		end
	end
	return function(b)
		local best = math.huge
		for u = 1, n do
			local p = nodes[u]
			if d[u] then
				local nd = d[u] + math.sqrt((p[1] - b[1]) ^ 2 + (p[2] - b[2]) ^ 2)
				if nd < best and (not p.into or inward(p, b) > TOL) and allowed(tris, p[1], p[2], b[1], b[2]) then
					best = nd
				end
			end
		end
		return best
	end
end

-- Random steep fixtures ----------------------------------------------------------------------------------------------
-- A grid of jittered quads, some left out (no two meeting only at a corner), some steep, heights at random so each
-- steep triangle falls its own way. Ends are lattice points on the mesh.
local seed = 1309
local function rng(lo, hi)
	seed = (seed * 1103515245 + 12345) % 2147483648
	return lo + math.floor(seed / 65536) % (hi - lo + 1)
end

local N, S, FIXTURES, PAIRS = 6, 60, 150, 6
local walks, none, extra, shorter, best, costs, cheaper = 0, 0, 0, 0, 1, 0, 0
for f = 1, FIXTURES do
	local hole, steepQ = {}, {}
	for i = 0, N - 1 do
		for j = 0, N - 1 do
			hole[i * 100 + j] = rng(0, 9) == 0
			steepQ[i * 100 + j] = rng(0, 9) < 6
		end
	end
	local pinch = false
	for i = 1, N - 1 do
		for j = 1, N - 1 do
			local a, b, c, d =
				hole[(i - 1) * 100 + j - 1], hole[i * 100 + j - 1], hole[i * 100 + j], hole[(i - 1) * 100 + j]
			pinch = pinch or (a == c and b == d and a ~= b)
		end
	end
	if not pinch then
		local heights = {}
		for i = 0, N do
			for j = 0, N do
				heights[i * 100 + j] = rng(0, 60)
			end
		end
		local tile = build.tile(ROW, COL)
		build.grid(tile, {
			x0 = 16,
			y0 = 16,
			n = N,
			m = N,
			s = S,
			jitter = 15,
			rng = rng,
			z = function(i, j)
				return heights[i * 100 + j]
			end,
			skip = function(i, j)
				return hole[i * 100 + j]
			end,
			steep = function(i, j)
				return steepQ[i * 100 + j]
			end,
		})
		T.Clear()
		build.install(env, 22, { [ROW * build.ROW + COL] = tile })
		local tris = model(tile)
		-- the model turns where the search must: the tile's corners (MeshTile.Geometry) and the steep edges' grids
		local tl = T.Prepare(T.Get(22, ROW, COL))
		local pts = turnPoints(tl, tris)
		local function onMesh(x, y)
			for _, m in ipairs(tris) do
				local inside = true
				for e = 1, 3 do
					local p, q = m[e], m[e % 3 + 1]
					inside = inside and (q[1] - p[1]) * (y - p[2]) - (q[2] - p[2]) * (x - p[1]) >= 0
				end
				if inside then
					return true
				end
			end
			return false
		end
		local function spot()
			local x, y = rng(16, 16 + N * S), rng(16, 16 + N * S)
			return onMesh(x, y) and { x, y } or nil
		end
		local a = spot()
		local walker = a and settle(tris, pts, a)
		local function placed(p)
			local X, Y = ORIGIN + p[1], ORIGIN + p[2]
			local t = assert(T.Locate(tl, X, Y), "an end on the mesh")
			return { row = ROW, col = COL, t = t, x = X, y = Y, z = T.Height(tl, t, X, Y) }
		end
		-- the exact search's walk from a to b: its points and length in steps, or nil
		local function exact(b)
			Mesh.Begin(22, { falls = true })
			local function onTile(p)
				local q = placed(p)
				q.tile = Mesh.Use(ROW, COL)
				return q
			end
			local from, to = onTile(a), onTile(b)
			Mesh.Run({ from }, { to }, true)
			local points, length
			if to.g then
				points, length = Mesh.Trace(to)
			end
			Mesh.Release()
			return points, length and length * 15
		end
		-- a walk's points start at a, end at b and keep the steep rule
		local function kept(points, b, what)
			local px, py = lattice(points[1])
			assert(px == a[1] and py == a[2], what .. ": the walk starts at its start")
			for k = 2, #points do
				local qx, qy = lattice(points[k])
				assert(allowed(tris, px, py, qx, qy), string.format("%s: stretch %d not allowed", what, k - 1))
				px, py = qx, qy
			end
			assert(px == b[1] and py == b[2], what .. ": the walk ends at its goal")
		end
		local ends, wants = {}, {}
		for _ = 1, a and PAIRS or 0 do
			local b = spot()
			if b then
				local want = walker(b)
				ends[#ends + 1], wants[#ends + 1] = b, want
				local points, got = exact(b)
				local what = string.format("fixture %d, %d,%d -> %d,%d", f, a[1], a[2], b[1], b[2])
				assert(points or want == math.huge, string.format("%s: model %s, no walk from the search", what, want))
				local w = Mesh.Walk(22, world(a[1], a[2]), world(b[1], b[2]))
				assert((w ~= nil) == (points ~= nil), what .. ": the planned walk is found where the search finds one")
				if points then
					walks = walks + 1
					extra = extra + (want == math.huge and 1 or 0)
					kept(points, b, what)
					kept(w.points, b, what .. ", planned")
					assert(got <= want * (1 + 1e-9), string.format("%s: %.6f above the model's %.6f", what, got, want))
					if want < math.huge and got < want * (1 - 1e-9) then
						shorter = shorter + 1
						best = math.min(best, got / want)
					end
				else
					none = none + 1
				end
			end
		end
		-- the bake's search, every end from one start at once (Mesh.Costs, no goal to aim at): no dearer than the model
		if ends[1] then
			local targets = {}
			for i, b in ipairs(ends) do
				targets[i] = placed(b)
			end
			Mesh.Costs(22, placed(a), targets, { [ROW * build.ROW + COL] = true })
			for i, p in ipairs(targets) do
				local want, what = wants[i], string.format("fixture %d costs, end %d", f, i)
				assert(p.g or want == math.huge, string.format("%s: model %s, no cost from the search", what, want))
				assert(not p.g or p.g <= want * (1 + 1e-9), string.format("%s: %.6f above %.6f", what, p.g or 0, want))
				costs, cheaper = costs + 1, cheaper + (p.g and p.g < want * (1 - 1e-9) and 1 or 0)
			end
		end
	end
end
print(
	string.format(
		"steep model: %d walks, none above the sampled-turn model (%d shorter, best x%.4f; %d where it has none), "
			.. "%d without a walk in either; %d bake costs (%d below the model)",
		walks,
		shorter,
		best,
		extra,
		none,
		costs,
		cheaper
	)
)
