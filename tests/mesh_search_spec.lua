-- Routing/Mesh.lua on hand-built tiles: decoding, the in-tile search, the funnel, steep ground, crossings between tiles,
-- falls, tile eviction and the sliced request. The crop specs (mesh_crop_spec.lua) hold the real terrain.
local ns = {}
assert(loadfile("Routing/Mesh.lua"))("SPF", ns)
local Mesh = ns.Mesh
local T = Mesh.TILE
local QXY, QZ, BXY, BZ = 32, 16, 512, 1024 * 16

local function planeOf(values, delta)
	local lo, hi, prev = {}, {}, 0
	for i, v in ipairs(values) do
		local d = delta and (v - prev) % 65536 or v % 65536
		prev = v
		lo[i], hi[i] = string.char(d % 256), string.char(math.floor(d / 256))
	end
	return table.concat(lo) .. table.concat(hi)
end

local function u32(v)
	return string.char(v % 256, math.floor(v / 256) % 256, math.floor(v / 65536) % 256, math.floor(v / 16777216))
end

-- A flat n by n grid of quads over x in [x0, x0 + n s], y in [y0, y0 + n s], each split in two, with the quads in
-- `holes` left out and those in `steep` flagged. Returns the tile's bytes. Vertices are (i, j) lattice points.
local function grid(row, col, n, s, z, holes, steep, ramp)
	local ox, oy = (31 - row) * T, (31 - col) * T
	local verts, vid = {}, {}
	local function vertex(i, j)
		local k = i * 1000 + j
		if not vid[k] then
			local h = z + (ramp and ramp(i, j) or 0)
			verts[#verts + 1] = { i, j, math.floor(i * s * QXY + 0.5) + BXY, math.floor(j * s * QXY + 0.5) + BXY, math.floor(h * QZ + 0.5) + BZ }
			vid[k] = #verts
		end
		return vid[k]
	end
	local tris, flag = {}, {}
	for i = 0, n - 1 do
		for j = 0, n - 1 do
			if not (holes and holes[i * 1000 + j]) then
				local a, b, c, d = vertex(i, j), vertex(i + 1, j), vertex(i + 1, j + 1), vertex(i, j + 1)
				tris[#tris + 1] = { a, b, c }
				tris[#tris + 1] = { a, c, d }
				local st = steep and steep[i * 1000 + j] and 1 or 0
				flag[#flag + 1] = st
				flag[#flag + 1] = st
			end
		end
	end
	-- vertices sorted as the encoder does, by (x, y, z)
	table.sort(verts, function(p, q)
		if p[3] ~= q[3] then
			return p[3] < q[3]
		elseif p[4] ~= q[4] then
			return p[4] < q[4]
		end
		return p[5] < q[5]
	end)
	local order = {}
	for k, v in ipairs(verts) do
		order[v[1] * 1000 + v[2]] = k - 1
	end
	local byId = {}
	for k, v in pairs(vid) do
		byId[v] = k
	end
	local edges, nbr = {}, {}
	for t, tri in ipairs(tris) do
		nbr[t] = { 0, 0, 0 }
		for k = 1, 3 do
			local p, q = tri[k], tri[k % 3 + 1]
			local key = math.min(p, q) * 100000 + math.max(p, q)
			if edges[key] then
				local u, ku = edges[key][1], edges[key][2]
				nbr[t][k], nbr[u][ku] = u, t
			else
				edges[key] = { t, k }
			end
		end
	end
	local border = {}
	for t, tri in ipairs(tris) do
		for k = 1, 3 do
			local p, q = tri[k], tri[k % 3 + 1]
			local key = math.min(p, q) * 100000 + math.max(p, q)
			if edges[key][1] == t and edges[key][2] == k and nbr[t][k] == 0 then
				local pi, qi = byId[p], byId[q]
				local pi1, pj1 = math.floor(pi / 1000), pi % 1000
				local qi1, qj1 = math.floor(qi / 1000), qi % 1000
				if (pi1 == 0 and qi1 == 0) or (pi1 == n and qi1 == n) or (pj1 == 0 and qj1 == 0) or (pj1 == n and qj1 == n) then
					border[#border + 1] = { t, k - 1 }
				end
			end
		end
	end
	local nt, nv = #tris, #verts
	local xs, ys, zs, ta, tb, tc, n1, n2, n3, st = {}, {}, {}, {}, {}, {}, {}, {}, {}, {}
	for k, v in ipairs(verts) do
		xs[k], ys[k], zs[k] = v[3], v[4], v[5]
	end
	-- corners by sorted vertex number
	local pos = {}
	for k, v in pairs(vid) do
		pos[v] = order[k]
	end
	for t, tri in ipairs(tris) do
		ta[t], tb[t], tc[t] = pos[tri[1]], pos[tri[2]], pos[tri[3]]
		n1[t], n2[t], n3[t] = nbr[t][1] - t, nbr[t][2] - t, nbr[t][3] - t
		if nbr[t][1] == 0 then n1[t] = -t end
		if nbr[t][2] == 0 then n2[t] = -t end
		if nbr[t][3] == 0 then n3[t] = -t end
		st[t] = string.char(flag[t])
	end
	local bt, bk = {}, {}
	for k, e in ipairs(border) do
		bt[k], bk[k] = e[1] - 1, e[2]
	end
	local kbytes = {}
	for k = 1, #bk do
		kbytes[k] = string.char(bk[k])
	end
	return table.concat({
		u32(nv), u32(nt), u32(0), u32(#border), u32(0), u32(0),
		planeOf(xs, true), planeOf(ys, true), planeOf(zs, true),
		planeOf(ta, true), planeOf(tb), planeOf(tc),
		planeOf(n1), planeOf(n2), planeOf(n3),
		table.concat(st),
		planeOf(bt), table.concat(kbytes),
	}), ox, oy
end

local tiles = {}
Mesh.source = function(row, col)
	return tiles[row * 64 + col]
end
local function reset(limit)
	Mesh.Clear()
	tiles = {}
	Mesh.limit = limit or 40
end
local function near(a, b, tol, what)
	assert(math.abs(a - b) <= tol, what .. ": " .. tostring(a) .. " vs " .. tostring(b))
end
-- The corridor search charges portal middles, so a walk may run a little over the shortest path, never under it.
local function within(length, shortest, over, what)
	assert(length >= shortest - 0.5 and length <= shortest * (1 + over), what .. ": " .. length .. " vs " .. shortest)
end

-- Tile (31, 31) covers x in (0, T], y in (0, T]: origin (0, 0).
local row, col = 31, 31

-- 1. Open ground: a straight walk is the straight line, and the corridor of triangles is straightened.
reset()
tiles[row * 64 + col] = grid(row, col, 20, 10, 5)
local walk = Mesh.Walk({ 15, 15, 5 }, { 185, 95, 5 })
assert(walk, "open ground has a walk")
within(walk.length, math.sqrt(170 ^ 2 + 80 ^ 2), 0.06, "open ground length")

-- 2. A wall with a gap: the walk bends round the wall's end, never through it.
reset()
local holes = {}
for j = 0, 14 do
	holes[10 * 1000 + j] = true -- a wall along x in [100, 110] from y 0 to 150
end
tiles[row * 64 + col] = grid(row, col, 20, 10, 5, holes)
walk = Mesh.Walk({ 55, 55, 5 }, { 155, 55, 5 })
assert(walk, "a walk round the wall")
-- the wall is 10 yards thick: the walk touches both its corners
local expected = math.sqrt(45 ^ 2 + 95 ^ 2) + 10 + math.sqrt(45 ^ 2 + 95 ^ 2)
within(walk.length, expected, 0.12, "walk round the wall's end")

-- 3. A wall with no gap: no walk.
reset()
holes = {}
for j = 0, 19 do
	holes[10 * 1000 + j] = true
end
tiles[row * 64 + col] = grid(row, col, 20, 10, 5, holes)
assert(Mesh.Walk({ 55, 55, 5 }, { 155, 55, 5 }) == nil, "a closed wall has no walk")

-- 4. Steep ground is walked down and never up: a steep band across a slope.
reset()
local steep = {}
for j = 0, 19 do
	steep[8 * 1000 + j], steep[9 * 1000 + j] = true, true
end
tiles[row * 64 + col] = grid(row, col, 20, 10, 5, nil, steep, function(i)
	return (20 - i) * 0.5 -- falls toward +x
end)
assert(Mesh.Walk({ 15, 95, 15 }, { 185, 95, 6 }), "downhill across steep ground walks")
assert(Mesh.Walk({ 185, 95, 6 }, { 15, 95, 15 }) == nil, "uphill across steep ground has no walk")

-- 5. Two tiles that meet along x = T: a walk crosses the border, and the walk is the straight line.
reset()
local side = T / 16
tiles[row * 64 + col] = grid(row, col, 16, side, 5)
tiles[(row - 1) * 64 + col] = grid(row - 1, col, 16, side, 5)
walk = Mesh.Walk({ T - 40, 207, 5 }, { T + 60, 263, 5 })
assert(walk, "a walk across the tile border")
within(walk.length, math.sqrt(100 ^ 2 + 56 ^ 2), 0.06, "crossing length")
assert(Mesh.Resident() == 2, "both tiles resident")

-- 6. Eviction: a limit of one tile keeps one tile once no search holds it.
reset(1)
tiles[row * 64 + col] = grid(row, col, 4, 10, 5)
tiles[(row + 1) * 64 + col] = grid(row + 1, col, 4, 10, 5)
assert(Mesh.Tile(row, col) and Mesh.Tile(row + 1, col))
assert(Mesh.Resident() == 1, "one tile resident, got " .. Mesh.Resident())

-- 7. A sliced request answers as the synchronous walk does, over several frames.
reset()
holes = {}
for j = 0, 14 do
	holes[10 * 1000 + j] = true
end
tiles[row * 64 + col] = grid(row, col, 20, 10, 5, holes)
local clockNow = 0
Mesh.clock = function()
	clockNow = clockNow + 0.05
	return clockNow
end
local frames, queued = 0, {}
Mesh.after = function(fn)
	queued[#queued + 1] = fn
end
local answer
Mesh.budget = 0.4
Mesh.Request({ 55, 55, 5 }, { 155, 55, 5 }, function(w)
	answer = w
end)
while #queued > 0 do
	local fn = table.remove(queued, 1)
	frames = frames + 1
	fn()
end
assert(frames > 1, "the request spans more than one frame, got " .. frames)
Mesh.Deadline(math.huge)
local direct = Mesh.Walk({ 55, 55, 5 }, { 155, 55, 5 })
assert(answer and direct and math.abs(answer.length - direct.length) < 1e-6, "the sliced walk is the direct walk")

-- A cancelled request releases its tiles.
reset()
tiles[row * 64 + col] = grid(row, col, 20, 10, 5)
queued = {}
local job = Mesh.Request({ 15, 15, 5 }, { 185, 185, 5 }, function() end)
Mesh.Pump()
Mesh.Cancel(job)
Mesh.Clear()
assert(Mesh.Resident() == 0)

print("mesh search: open ground, walls, steep ground, tile limits, eviction and sliced requests: ok")
