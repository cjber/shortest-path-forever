---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- S1 of a walking mesh tile (docs/nav-format.md): the vertices and triangles decoded into the tile's strings, with
-- the adjacency, the corners and the shore. Loads after Routing/MeshTile.lua and before the modules that read them.
local MeshTile = ns.MeshTile

local byte, floor = string.byte, math.floor
local OPEN, CORNER = MeshTile.OPEN, MeshTile.CORNER
local STEEP = 1
local LIQUID = 2 -- classes 2 (water) and 3 (ocean) are swum unless the player walks on water
local Check, Packer, varint, zigzag, word =
	MeshTile.Check, MeshTile.Packer, MeshTile.varint, MeshTile.zigzag, MeshTile.word
local cornerOf, across, class, onLine = MeshTile.cornerOf, MeshTile.across, MeshTile.class, MeshTile.onLine

-- Half-edges: entry i of the flat corner list (1-based, of triangle floor((i - 1) / 3)) stands for the edge from that
-- corner to the next. Each vertex lists the half-edges leaving it in two flat arrays, head[v + 1] (0 for none) and
-- link[i], so an edge's holders are found along its tail's list, a vertex's few edges, with no table keyed by edge.
local function hold(tri, head, link, i)
	local v = tri[i] + 1
	link[i], head[v] = head[v], i
end

-- The number of half-edges a -> b and the last one found (0 for none).
local function holders(tri, head, link, a, b)
	local n, last, i = 0, 0, head[a + 1]
	while i > 0 do
		local k = (i - 1) % 3
		if tri[i - k + (k + 1) % 3] == b then
			n, last = n + 1, i
		end
		i = link[i]
	end
	return n, last
end

-- head for nv vertices with none listed, filled in order so it stays a flat array.
local function heads(nv)
	local head = {}
	for v = 1, nv do
		head[v] = 0
	end
	return head
end

-- S1 vertices and triangles in coding 0: vertex deltas, then high-water corners. Returns the vertices' x, y, z
-- (1-based lists), the corners (flat, 1-based), no entry list, the half-edge lists and the position after them.
local function plainS1(tile)
	local s, pos = tile.s1, 1
	local xs, ys, zs = {}, {}, {}
	local ix, iy, iz = 0, 0, 0
	for i = 1, tile.nv do
		local dx, dy, dz
		dx, pos = zigzag(s, pos)
		dy, pos = zigzag(s, pos)
		dz, pos = zigzag(s, pos)
		ix, iy, iz = ix + dx, iy + dy, iz + dz
		xs[i], ys[i], zs[i] = ix, iy, iz
		if i % 4096 == 0 then
			Check()
		end
	end
	local tri, head, link, high = {}, heads(tile.nv), {}, -1
	for i = 1, tile.nt * 3 do
		local k
		k, pos = varint(s, pos)
		if k == 0 then
			high = high + 1
			tri[i] = high
		else
			tri[i] = high - k + 1
		end
		hold(tri, head, link, i)
		if i % 6144 == 0 then
			Check()
		end
	end
	return xs, ys, zs, tri, nil, head, link, pos
end

-- The triangles of S1 coding 1 (mesh_gen.encode_s1): replays the encoder's depth-first walk over shared edges,
-- reading a decision only where the placed triangles do not settle it. Returns the flat corners, entry[t + 1] the
-- triangle the walk came from (false for a walk's first), basis[v + 1] the edge p * 3 + e whose corners e, e + 1 and
-- e + 2 (a, b, d) predict a new vertex v as a + b - d (false for none), the half-edge lists and the position after.
local function walk(tile)
	local s, pos = tile.s1, 1
	local nv, nt = tile.nv, tile.nt
	local tri, entry, head, link = {}, {}, heads(nv), {}
	local basis, left, right = {}, {}, {} -- left[v + 1], right[v + 1]: the rim (mesh_gen.Rim)
	for v = 1, nv do
		basis[v], left[v], right[v] = false, false, false
	end
	local stack, top, n, high = {}, 0, 0, -1
	local function placed(a, b)
		local i = head[a + 1]
		while i > 0 do
			local k = (i - 1) % 3
			if tri[i - k + (k + 1) % 3] == b then
				return true
			end
			i = link[i]
		end
		return false
	end
	local function place(a, b, c, from)
		if b < a and b < c then
			a, b, c = b, c, a
		elseif c < a and c < b then
			a, b, c = c, a, b
		end
		local o = n * 3
		tri[o + 1], tri[o + 2], tri[o + 3] = a, b, c
		hold(tri, head, link, o + 1)
		hold(tri, head, link, o + 2)
		hold(tri, head, link, o + 3)
		if not placed(b, a) then
			left[b + 1], right[a + 1] = a, b
		end
		if not placed(c, b) then
			left[c + 1], right[b + 1] = b, c
		end
		if not placed(a, c) then
			left[a + 1], right[c + 1] = c, a
		end
		entry[n + 1] = from
		stack[top + 1], stack[top + 2], stack[top + 3] = o + 2, o + 1, o
		top, n = top + 3, n + 1
		if n % 4096 == 0 then
			Check()
		end
	end
	while n < nt do
		if top == 0 then
			local c = {}
			for k = 1, 3 do
				local d
				d, pos = varint(s, pos)
				if d == 0 then
					high = high + 1
					c[k] = high
				else
					c[k] = high - d + 1
				end
			end
			place(c[1], c[2], c[3], false)
		else
			local key = stack[top]
			top = top - 1
			local p, e = floor(key / 3), key % 3
			local a, b = tri[p * 3 + e + 1], tri[p * 3 + (e + 1) % 3 + 1]
			if not placed(b, a) then
				local d
				d, pos = varint(s, pos)
				if d > 0 then
					local c
					if d == 1 then
						high = high + 1
						c = high
						basis[c + 1] = key
					elseif d == 2 then
						c = left[a + 1]
					elseif d == 3 then
						c = right[b + 1]
					else
						c = high - d + 4
					end
					place(b, a, c, p)
				end
			end
		end
	end
	return tri, entry, basis, head, link, pos
end

-- S1 vertices and triangles in coding 1: the walk, then the position residuals against the parallelogram
-- prediction. Returns as plainS1, with the walk's entry.
local function walkedS1(tile)
	local s, nv = tile.s1, tile.nv
	local tri, entry, basis, head, link, pos = walk(tile)
	-- residuals: x and y as zigzag(r >> 2), then a byte (x & 3) + (y & 3) * 4 per vertex, z as zigzag
	local xs, ys, zs = {}, {}, {}
	for i = 1, nv do
		xs[i], pos = zigzag(s, pos)
	end
	for i = 1, nv do
		ys[i], pos = zigzag(s, pos)
	end
	for i = 1, nv do
		local lo = byte(s, pos)
		xs[i] = xs[i] * 4 + lo % 4
		ys[i] = ys[i] * 4 + floor(lo / 4)
		pos = pos + 1
	end
	local px, py, pz = 0, 0, 0
	for v = 0, nv - 1 do
		local dz
		dz, pos = zigzag(s, pos)
		local key = basis[v + 1]
		if key then
			local o, e = key - key % 3, key % 3
			local a, b, d = tri[o + e + 1] + 1, tri[o + (e + 1) % 3 + 1] + 1, tri[o + (e + 2) % 3 + 1] + 1
			px, py, pz = xs[a] + xs[b] - xs[d], ys[a] + ys[b] - ys[d], zs[a] + zs[b] - zs[d]
		end
		px, py, pz = px + xs[v + 1], py + ys[v + 1], pz + dz
		xs[v + 1], ys[v + 1], zs[v + 1] = px, py, pz
		if v % 4096 == 0 then
			Check()
		end
	end
	return xs, ys, zs, tri, entry, head, link, pos
end

-- S1's vertices and triangles, with t (three corners), c (class byte), p (piece) and comp (ground component) packed
-- into the tile. Returns the positions, the corners and the half-edge lists; the walk's entry list ends here.
local function triangles(tile)
	local nt, s = tile.nt, tile.s1
	local xs, ys, zs, tri, entry, head, link, pos = (tile.coding == 1 and walkedS1 or plainS1)(tile)
	local tris = Packer()
	for i = 1, nt * 3 do
		tris.put(tri[i], tile.w)
	end
	tile.t = tris.done()
	tile.c = s:sub(pos, pos + nt - 1)
	pos = pos + nt
	-- pieces: coding 1 stores 0 for the piece of the triangle the walk came from, else piece + 1. entry[t] becomes
	-- t's piece once read: the triangle a walk came from is placed, so read, before it.
	local pieces = Packer()
	for t = 1, nt do
		local p
		p, pos = varint(s, pos)
		if entry then
			p = p == 0 and entry[entry[t] + 1] or p - 1
			entry[t] = p
		end
		pieces.put(p, tile.pw)
	end
	tile.p = pieces.done()
	-- components: plain varints in either coding
	local comps = Packer()
	for _ = 1, nt do
		local c
		c, pos = varint(s, pos)
		comps.put(c, tile.cw)
	end
	tile.comp = comps.done()
	-- terrain: a bit a triangle, the rest of S1
	tile.terrain = s:sub(pos)
	assert(#tile.terrain == floor((nt + 7) / 8), "mesh tile S1 ends off its terrain bits")
	return xs, ys, zs, tri, head, link
end

-- The tile's a (three neighbours), with the vertices the corner pass starts from: flag (steep ground's), out (the
-- open edge leaving a vertex, t * 3 + e, false for more than one), shore (where liquid meets dry ground) and slope
-- (steep ground's). Returns them with the positions; the corners and half-edge lists end here.
-- Triangles join across an edge one holds a -> b and the other b -> a. A directed edge two triangles hold (folded
-- ground the bake left in one piece) is ambiguous, so it joins nothing and stays a wall on both.
local function adjacency(tile)
	local nt, w = tile.nt, tile.w
	local xs, ys, zs, tri, head, link = triangles(tile)
	local adj = Packer()
	local flag, out, shore, slope = {}, {}, {}, {}
	for t = 0, nt - 1 do
		local o = t * 3
		local steep, liquid = class(tile, t) == STEEP, class(tile, t) >= LIQUID
		for e = 0, 2 do
			local a, b = tri[o + e + 1], tri[o + (e + 1) % 3 + 1]
			local n, i = holders(tri, head, link, b, a)
			if n == 1 and holders(tri, head, link, a, b) == 1 then
				local u = floor((i - 1) / 3)
				adj.put(u, w)
				if (class(tile, u) >= LIQUID) ~= liquid then
					shore[a], shore[b] = true, true
				end
			else
				adj.put(tile.open, w)
				out[a] = out[a] == nil and o + e
			end
			if steep then
				flag[a], slope[a] = true, true
			end
		end
		if t % 4096 == 0 then
			Check()
		end
	end
	tile.a = adj.done()
	return xs, ys, zs, flag, out, shore, slope
end

---Decodes S1 into the tile's strings: v (6 bytes a vertex), t, a, c, p, comp and terrain. Adjacency comes from shared
---directed edges, found along the half-edge lists; each scratch list lives in the function that last reads it, so the
---decode holds the corners, the half-edge lists and the positions at most.
function MeshTile.Geometry(tile)
	if tile.t then
		return tile
	end
	local nv = tile.nv
	local xs, ys, zs, flag, out, shore, slope = adjacency(tile)
	MeshTile.Gates(tile)
	local Joined, JoinTo = MeshTile.Joined, MeshTile.JoinTo
	-- a join carries a cone across on its edges' common line (Routing/Mesh.lua pass); with an end off that line the cone
	-- can turn inside out and re-cover the tile without end, so the encoder refuses such a join (mesh_gen.join_keys)
	for i = 0, tile.njoins * 2 - 1 do
		local ka, kb = word(tile.joinKey, tile.jw, i), JoinTo(tile, i)
		local t, e, u, f = floor(ka / 3), ka % 3, floor(kb / 3), kb % 3
		local a, b = cornerOf(tile, t, e) + 1, cornerOf(tile, t, (e + 1) % 3) + 1
		local c, d = cornerOf(tile, u, f) + 1, cornerOf(tile, u, (f + 1) % 3) + 1
		local ux, uy = xs[b] - xs[a], ys[b] - ys[a]
		for _, p in ipairs({ c, d }) do
			if ux * (ys[p] - ys[a]) - uy * (xs[p] - xs[a]) ~= 0 then
				error(string.format("mesh tile %d_%d joins edges %d and %d off one line", tile.row, tile.col, ka, kb))
			end
		end
	end
	-- Corners, where a shortest walk can bend: the vertices of steep ground (walked one way only), the ends of open edges
	-- on a tile border (a walk goes on into the next tile), and the obstacle corners that jut into the walkable ground.
	-- A vertex's ground is its fan in plan, followed across shared edges and across the joins that cover the point (a
	-- join carries a cone across, so ground joined to ground is one floor to a walk). With ground all round the point
	-- once, nothing blocks a walk there; a fan that closes only after turning more than once (ground overlapping itself
	-- round the point) is a corner, as is any fan holding steep ground. Otherwise the fan runs from a wall out to a wall
	-- in, and the corner juts when it turns through more than half a circle between them; a walk only touches the
	-- others. The turn is followed edge by edge, not read from the two walls, as the fan can pass a whole circle. A
	-- vertex on two open edges out keeps its flag, as the search cannot pass between its fans, and so does one whose fan
	-- meets two joins over the same ground. The shore's vertices are kept apart in tile.shore, one bit a vertex
	-- (MeshTile.bitAt): only a weighted walk bends there (a swum yard costs more than a run one, Routing/MeshPath.lua);
	-- a walk whose cost is its length bends only where something blocks it. The vertices of steep ground are kept in
	-- tile.slope's bits as well: the search roots each one it reaches (Routing/Mesh.lua rootSlope).
	local fanSteep, fanWet, fanDry
	-- One way round the point (ax, ay) from corner e of triangle t, counter-clockwise when ccw. Each sector is a
	-- triangle with the point at its corner j, or inside its edge j; a step leaves by the edge on the turning side and
	-- appends that edge's direction from the point to dirs. Returns "wall" and the leaving edge's far end q, "loop" back
	-- at the start, or "lost" where two joins cover one stretch of ground.
	local function sweep(t, e, ccw, ax, ay, dirs)
		local u, j, inner, seen = t, e, false, {}
		while true do
			local c = class(tile, u)
			fanSteep = fanSteep or c == STEEP
			fanWet, fanDry = fanWet or c >= LIQUID, fanDry or c < LIQUID
			local g = ccw and not inner and (j + 2) % 3 or j
			local q = cornerOf(tile, u, ccw and g or (j + 1) % 3)
			local qx, qy = xs[q + 1] - ax, ys[q + 1] - ay
			local nb = not inner and across(tile, u, g) or OPEN
			if nb ~= OPEN then
				local v = cornerOf(tile, u, j)
				u = nb
				j = cornerOf(tile, u, 0) == v and 0 or cornerOf(tile, u, 1) == v and 1 or 2
			else
				-- a join's edge runs the other way along the line; it covers the point when it holds it and goes on
				-- from it towards q
				local n, nu, nj, ni = 0, nil, nil, nil
				local first, m = Joined(tile, u * 3 + g)
				for i = first, first + m - 1 do
					local kb = JoinTo(tile, i)
					local o, h = floor(kb / 3), kb % 3
					local cv, dv = cornerOf(tile, o, h) + 1, cornerOf(tile, o, (h + 1) % 3) + 1
					local sc = (xs[cv] - ax) * qx + (ys[cv] - ay) * qy
					local sd = (xs[dv] - ax) * qx + (ys[dv] - ay) * qy
					if ccw and sc <= 0 and sd > 0 then
						n, nu, nj, ni = n + 1, o, h, sc ~= 0
					elseif not ccw and sd <= 0 and sc > 0 then
						n, nu, nj, ni = n + 1, o, sd == 0 and (h + 1) % 3 or h, sd ~= 0
					end
				end
				if n == 0 then
					return "wall", q
				elseif n > 1 then
					return "lost"
				end
				u, j, inner = nu, nj, ni
			end
			local n = #dirs
			dirs[n + 1], dirs[n + 2] = qx, qy
			if u == t and j == e and not inner then
				return "loop"
			end
			local key = (u * 3 + j) * 2 + (inner and 1 or 0)
			if seen[key] then
				return "lost"
			end
			seen[key] = true
		end
	end
	-- Whether direction (dx, dy) lies at or past half a circle counter-clockwise from (ux, uy).
	local function past(ux, uy, dx, dy)
		local d = ux * dy - uy * dx
		return d < 0 or d == 0 and ux * dx + uy * dy < 0
	end
	for a, k in pairs(out) do
		if not k then
			flag[a] = true
		elseif not flag[a] then
			local t, e = floor(k / 3), k % 3
			local ax, ay = xs[a + 1], ys[a + 1]
			local b = cornerOf(tile, t, (e + 1) % 3)
			local ccw, cw = {}, {}
			fanSteep, fanWet, fanDry = false, false, false
			local how, x = sweep(t, e, true, ax, ay, ccw)
			if how == "loop" then
				-- turns: the times the fan comes round past the start's edge again, a half circle on from it first
				local sx, sy, turns, half = xs[b + 1] - ax, ys[b + 1] - ay, 0, false
				for i = 1, #ccw, 2 do
					local dx, dy = ccw[i], ccw[i + 1]
					if not half then
						half = past(sx, sy, dx, dy)
					elseif not past(sx, sy, dx, dy) then
						turns, half = turns + 1, false
					end
				end
				flag[a] = fanSteep or turns > 1
			elseif how == "wall" then
				local back, o = sweep(t, e, false, ax, ay, cw)
				if back ~= "wall" or fanSteep then
					flag[a] = true
				else
					local ox, oy, wx, wy = xs[o + 1], ys[o + 1], xs[x + 1], ys[x + 1]
					local ux, uy = ox - ax, oy - ay
					local half = false
					for i = 1, #cw, 2 do
						half = half or past(ux, uy, cw[i], cw[i + 1])
					end
					for i = 1, #ccw, 2 do
						half = half or past(ux, uy, ccw[i], ccw[i + 1])
					end
					wx, wy = wx - ax, wy - ay
					local turn = ux * wy - uy * wx
					flag[a] = onLine(ax, ay, ox, oy) ~= nil
						or onLine(wx + ax, wy + ay, ax, ay) ~= nil
						or half
						or turn < 0
						or (turn == 0 and ux * wx + uy * wy > 0)
				end
			else
				flag[a] = true
			end
			shore[a] = shore[a] or fanWet and fanDry
		end
	end
	local verts, shores, slopes = Packer(), Packer(), Packer()
	local shoreBits, slopeBits, bit = 0, 0, 1
	for i = 1, nv do
		assert(zs[i] >= 0 and zs[i] < CORNER, "mesh tile height out of range")
		verts.u16(xs[i])
		verts.u16(ys[i])
		verts.u16(zs[i] + (flag[i - 1] and CORNER or 0))
		shoreBits = shoreBits + (shore[i - 1] and bit or 0)
		slopeBits = slopeBits + (slope[i - 1] and bit or 0)
		if bit == 128 or i == nv then
			shores.u8(shoreBits)
			slopes.u8(slopeBits)
			shoreBits, slopeBits, bit = 0, 0, 1
		else
			bit = bit * 2
		end
	end
	tile.v, tile.shore, tile.slope = verts.done(), shores.done(), slopes.done()
	tile.s1 = nil
	return tile
end
