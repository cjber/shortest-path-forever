-- Routing/Mesh.lua on steep ground against the model it walks: a walk is a line through mesh corners whose every
-- stretch crosses steep ground strictly downhill (Mesh.Descends) and stays on the mesh. The reference walker below is
-- Dijkstra over every corner pair the model allows, tested in exact integer arithmetic. The search must find a walk
-- whenever the model has one, and the walk it returns must be one the model allows, so its cost is never below the
-- model's optimum. On steep ground the search's walk is valid, not proven shortest: the spec reports how many are
-- longer than the optimum.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()
local Mesh, T = ns.Mesh, ns.MeshTile

local ROW, COL = 40, 40
local function world(ix, iy, z)
	local x, y = build.world(ROW, COL, ix, iy)
	return { x = x, y = y, z = z }
end

-- The local step position of a walk point, which the search only ever puts on a vertex or an end.
local function lattice(p)
	local ox, oy = build.world(ROW, COL, 0, 0)
	local ix, iy = (p.x - ox) * 15, (p.y - oy) * 15
	local rx, ry = math.floor(ix + 0.5), math.floor(iy + 0.5)
	assert(math.abs(ix - rx) < 1e-6 and math.abs(iy - ry) < 1e-6, "a walk point off the lattice")
	return rx, ry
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
	build.install(env, 21, { [ROW * 100 + COL] = tile })
	local function at(X, Y, z)
		return world(O + X * S, O + Y * S, z)
	end
	local w = assert(Mesh.Walk(21, at(5, 5, 95), at(4, 12, 88)), "a walk bending at the steep vertex inside the cone")
	local want = (5 + math.sqrt(36 + 49)) * S / 15
	assert(#w.points == 3 and math.abs(w.length - want) < 1e-9, string.format("%.6f vs %.6f", w.length, want))
	print("steep two normals: the walk bends at the shared vertex")
end

-- The model -----------------------------------------------------------------------------------------------------------

-- Fractions n / d with d > 0, compared exactly: every value is a small integer product.
local function lessF(an, ad, bn, bd)
	return an * bd < bn * ad
end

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

-- Whether the line a -> b is a walk the model allows: the stretches of it each triangle holds (closed, of positive
-- length) that the triangle lets it take (any way on ground, strictly downhill on steep) cover all of it.
local function allowed(tris, ax, ay, bx, by)
	if ax == bx and ay == by then
		return true
	end
	local spans = {}
	for _, m in ipairs(tris) do
		local ln, ld, hn, hd = 0, 1, 1, 1
		local empty = false
		for e = 1, 3 do
			local p, q = m[e], m[e % 3 + 1]
			local c0 = (q[1] - p[1]) * (ay - p[2]) - (q[2] - p[2]) * (ax - p[1])
			local c1 = (q[1] - p[1]) * (by - p[2]) - (q[2] - p[2]) * (bx - p[1])
			local d = c1 - c0
			if d == 0 then
				empty = empty or c0 < 0
			elseif d > 0 then
				if lessF(ln, ld, -c0, d) then
					ln, ld = -c0, d
				end
			elseif lessF(c0, -d, hn, hd) then
				hn, hd = c0, -d
			end
		end
		if not empty and lessF(ln, ld, hn, hd) then
			if not m.nx or m.nx * (bx - ax) + m.ny * (by - ay) > 0 then
				spans[#spans + 1] = { ln, ld, hn, hd }
			end
		end
	end
	table.sort(spans, function(p, q)
		return lessF(p[1], p[2], q[1], q[2])
	end)
	local rn, rd = 0, 1
	for _, s in ipairs(spans) do
		if lessF(rn, rd, s[1], s[2]) then
			return false
		end
		if lessF(rn, rd, s[3], s[4]) then
			rn, rd = s[3], s[4]
		end
	end
	return not lessF(rn, rd, 1, 1)
end

-- The model's shortest walk from a to b over the vertices, in steps (math.huge when it has none).
local function optimum(tris, pts, a, b)
	local nodes = { a }
	for _, p in ipairs(pts) do
		nodes[#nodes + 1] = p
	end
	nodes[#nodes + 1] = b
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
		if u == n then
			return du
		end
		done[u] = true
		local p = nodes[u]
		for v = 1, n do
			local q = nodes[v]
			if not done[v] then
				local nd = du + math.sqrt((p[1] - q[1]) ^ 2 + (p[2] - q[2]) ^ 2)
				if nd < (d[v] or math.huge) and allowed(tris, p[1], p[2], q[1], q[2]) then
					d[v] = nd
				end
			end
		end
	end
	return math.huge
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
local walks, none, longer, worst, costs, costlier = 0, 0, 0, 1, 0, 0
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
		build.install(env, 22, { [ROW * 100 + COL] = tile })
		local tris = model(tile)
		-- the model bends where the search may: the tile's corners (MeshTile.Geometry)
		local tl = T.Prepare(T.Get(22, ROW, COL))
		local pts = {}
		for v = 0, tl.nv - 1 do
			if T.corner(tl, v) then
				local X, Y = T.vertex(tl, v)
				pts[#pts + 1] = { X - ((31 - ROW) * 8000 - 16), Y - ((31 - COL) * 8000 - 16) }
			end
		end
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
		local ends, wants, gots = {}, {}, {}
		for _ = 1, a and PAIRS or 0 do
			local b = spot()
			if b then
				local want = optimum(tris, pts, a, b)
				ends[#ends + 1], wants[#ends + 1] = b, want
				local w = Mesh.Walk(22, world(a[1], a[2]), world(b[1], b[2]))
				local what = string.format("fixture %d, %d,%d -> %d,%d", f, a[1], a[2], b[1], b[2])
				assert(
					(w ~= nil) == (want < math.huge),
					string.format("%s: model %s, search %s", what, want, w and w.length)
				)
				if w then
					walks = walks + 1
					local px, py = lattice(w.points[1])
					assert(px == a[1] and py == a[2], what .. ": the walk starts at its start")
					for k = 2, #w.points do
						local qx, qy = lattice(w.points[k])
						assert(allowed(tris, px, py, qx, qy), string.format("%s: stretch %d not allowed", what, k - 1))
						px, py = qx, qy
					end
					assert(px == b[1] and py == b[2], what .. ": the walk ends at its goal")
					local got = w.length * 15
					gots[#ends] = got
					assert(got >= want * (1 - 1e-12), string.format("%s: %.6f below the optimum %.6f", what, got, want))
					if got > want * (1 + 1e-12) then
						longer = longer + 1
						worst = math.max(worst, got / want)
					end
				else
					none = none + 1
				end
			end
		end
		-- the bake's search, every end from one start at once (Mesh.Costs, no goal to aim at)
		if ends[1] then
			local function placed(p)
				local X, Y = (31 - ROW) * 8000 - 16 + p[1], (31 - COL) * 8000 - 16 + p[2]
				local t = assert(T.Locate(tl, X, Y), "an end on the mesh")
				return { row = ROW, col = COL, t = t, x = X, y = Y, z = T.Height(tl, t, X, Y) }
			end
			local points = { placed(a) }
			points[1].from = true
			for i, b in ipairs(ends) do
				points[i + 1] = placed(b)
				points[i + 1].to = true
			end
			Mesh.Costs(22, points, { [ROW * 100 + COL] = true })
			for i = 1, #ends do
				local p = { g = points[1].g[i + 1] }
				local want, what = wants[i], string.format("fixture %d costs, end %d", f, i)
				assert((p.g ~= nil) == (want < math.huge), string.format("%s: model %s, search %s", what, want, p.g))
				assert(not p.g or p.g >= want * (1 - 1e-12), string.format("%s: %.6f below %.6f", what, p.g or 0, want))
				-- and no higher than the walk Mesh.Walk returned, which the model allows
				local walked = gots[i] or math.huge
				assert(
					not p.g or p.g <= walked * (1 + 1e-12),
					string.format("%s: %.6f above %.6f", what, p.g or 0, walked)
				)
				costs, costlier = costs + 1, costlier + ((p.g or 0) > want * (1 + 1e-12) and 1 or 0)
			end
		end
	end
end
print(
	string.format(
		"steep model: %d walks match it (%d longer than the optimum, worst x%.4f), %d without a walk in either; "
			.. "%d bake costs (%d above the optimum)",
		walks,
		longer,
		worst,
		none,
		costs,
		costlier
	)
)
