---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- S1 of a walking mesh tile (docs/nav-format.md): the vertices and triangles decoded into the tile's strings, with
-- the adjacency, the corners and the shore. Loads after Routing/MeshTile.lua and before the modules that read them.
local MeshTile = ns.MeshTile

local floor, min, max, abs, byte = math.floor, math.min, math.max, math.abs, string.byte
local OPEN, CORNER = MeshTile.OPEN, MeshTile.CORNER
local STEEP = 1
local LIQUID = 2 -- classes 2 (water) and 3 (ocean) are swum unless the player walks on water
local Check, Packer, varint, zigzag = MeshTile.Check, MeshTile.Packer, MeshTile.varint, MeshTile.zigzag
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

-- The triangles of S1 coding 1 (mesh_sections.encode_s1): replays the encoder's depth-first walk over shared edges,
-- reading a decision only where the placed triangles do not settle it. Returns the flat corners, entry[t + 1] the
-- triangle the walk came from (false for a walk's first), the half-edge lists and the position after.
local function walk(tile)
	local s = tile.s1
	-- the decision bytes at sp, then the varints at pos
	local nsym, sp = varint(s, 1)
	local pos = sp + nsym
	local ends = pos
	local nv, nt = tile.nv, tile.nt
	local tri, entry, head, link = {}, {}, heads(nv), {}
	local left, right = {}, {} -- left[v + 1], right[v + 1]: the rim (mesh_sections.Rim)
	for v = 1, nv do
		left[v], right[v] = false, false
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
				local d = byte(s, sp)
				sp = sp + 1
				if d > 0 then
					local c
					if d == 1 then
						high = high + 1
						c = high
					elseif d == 2 then
						c = left[a + 1]
					elseif d == 3 then
						c = right[b + 1]
					else
						d, pos = varint(s, pos)
						c = high - d
					end
					place(b, a, c, p)
				end
			end
		end
	end
	if sp ~= ends then
		error(
			string.format(
				"mesh tile %d_%d S1 walk reads %d of %d decision bytes",
				tile.row,
				tile.col,
				sp - ends + nsym,
				nsym
			)
		)
	end
	return tri, entry, head, link, pos
end

-- The triangle across each half-edge i (0-based, false for none): the one holding the reverse b -> a, when exactly one
-- triangle holds it and exactly one holds a -> b. A directed edge two triangles hold (folded ground the bake left in
-- one piece) is ambiguous, so it joins nothing and stays a wall on both.
local function neighbours(tri, head, link, nt)
	local nb = {}
	for i = 1, nt * 3 do
		local k = (i - 1) % 3
		local a, b = tri[i], tri[i - k + (k + 1) % 3]
		local n, j = holders(tri, head, link, b, a)
		nb[i] = n == 1 and holders(tri, head, link, a, b) == 1 and floor((j - 1) / 3)
		if i % 6144 == 0 then
			Check()
		end
	end
	return nb
end

-- num / den rounded half up (mesh_sections.rounded): exact in doubles at these sizes.
local function rounded(num, den)
	return floor((2 * num + den) / (2 * den))
end

-- S1 vertices and triangles in coding 1: the walk, then the positions along the outlines
-- (mesh_sections.encode_positions). Returns as plainS1, with the walk's entry and the neighbour list.
local function walkedS1(tile)
	local s, nv, nt = tile.s1, tile.nv, tile.nt
	local tri, entry, head, link, pos = walk(tile)
	local nb = neighbours(tri, head, link, nt)
	-- each vertex's open half-edges out, smallest first: first[v + 1] and after[i], 0 for none
	local first, after, used = heads(nv), {}, {}
	for i = 1, nt * 3 do
		after[i], used[i] = 0, false
	end
	for i = nt * 3, 1, -1 do
		if not nb[i] then
			local v = tri[i] + 1
			after[i], first[v] = first[v], i
		end
	end
	local n
	n, pos = varint(s, pos)
	local pp = pos -- the plain deltas
	pos = pos + n
	-- filled in loop order, so made whole first: they stay arrays (false for not yet placed)
	local xs, ys, zs, seen, order, nplaced = {}, {}, {}, {}, {}, 0
	for v = 1, nv do
		xs[v], ys[v], zs[v], seen[v] = false, false, false, 0
	end
	local px, py = 0, 0
	local function put(v, x, y)
		xs[v], ys[v] = x, y
		nplaced = nplaced + 1
		order[nplaced] = v
		px, py = x, y
		if nplaced % 4096 == 0 then
			Check()
		end
	end
	-- vertex v (1-based) of a loop whose previous two vertices are p1 and p2 (nil before the loop has them)
	local function visit(v, p1, p2)
		if xs[v] then
			return
		end
		local rx, ry
		if p1 and p2 and (xs[p1] ~= xs[p2] or ys[p1] ~= ys[p2]) then
			local along, cross
			along, pos = zigzag(s, pos)
			cross, pos = zigzag(s, pos)
			-- mesh_sections.step_in_frame inverted: (dx, dy) mirrored and swapped so 0 <= dy <= dx
			local dx, dy = xs[p1] - xs[p2], ys[p1] - ys[p2]
			local fx, fy = dx < 0, dy < 0
			dx, dy = fx and -dx or dx, fy and -dy or dy
			local swap = dy > dx
			if swap then
				dx, dy = dy, dx
			end
			rx, ry = along, cross + rounded(along * dy, dx)
			if swap then
				rx, ry = ry, rx
			end
			rx, ry = fx and -rx or rx, fy and -ry or ry
			put(v, xs[p1] + rx, ys[p1] + ry)
		else
			rx, pp = zigzag(s, pp)
			ry, pp = zigzag(s, pp)
			if p1 then
				put(v, xs[p1] + rx, ys[p1] + ry)
			else
				put(v, px + rx, py + ry)
			end
		end
	end
	for i = 1, nt * 3 do
		if not nb[i] and not used[i] then
			used[i] = true
			local k = (i - 1) % 3
			local start, cur = tri[i] + 1, tri[i - k + (k + 1) % 3] + 1
			visit(start)
			local p2, p1 = nil, start
			while cur ~= start do
				visit(cur, p1, p2)
				p2, p1 = p1, cur
				local j = first[cur]
				while j > 0 and used[j] do
					j = after[j]
				end
				if j == 0 then
					break
				end
				used[j] = true
				local h = (j - 1) % 3
				cur = tri[j - h + (h + 1) % 3] + 1
			end
		end
	end
	-- the rest against the rounded mean of their placed neighbours: the corners of the triangles at v, each once
	-- (seen[q] holds the mark of the last sum that took q)
	local function around(v, mark, a, b)
		local sa, sb, m, i = 0, 0, 0, head[v]
		while i > 0 do
			local k = (i - 1) % 3
			for d = 1, 2 do
				local q = tri[i - k + (k + d) % 3] + 1
				if seen[q] ~= mark and a[q] then
					seen[q] = mark
					sa, sb, m = sa + a[q], b and sb + b[q] or sb, m + 1
				end
			end
			i = link[i]
		end
		return sa, sb, m
	end
	for v = 1, nv do
		if not xs[v] then
			local sx, sy, m = around(v, v, xs, ys)
			local rx, ry
			rx, pos = zigzag(s, pos)
			ry, pos = zigzag(s, pos)
			if m > 0 then
				put(v, rounded(sx, m) + rx, rounded(sy, m) + ry)
			else
				put(v, px + rx, py + ry)
			end
		end
	end
	local pz = 0
	for o = 1, nv do
		local v = order[o]
		local sz, _, m = around(v, -v, zs)
		local r
		r, pos = zigzag(s, pos)
		zs[v] = (m > 0 and rounded(sz, m) or pz) + r
		pz = zs[v]
		if o % 4096 == 0 then
			Check()
		end
	end
	return xs, ys, zs, tri, entry, head, link, pos, nb
end

-- S1's vertices and triangles, with t (three corners), c (class byte), p (piece) and comp (ground component) packed
-- into the tile. Returns the positions, the corners and the half-edge lists; the walk's entry list ends here.
local function triangles(tile)
	local nt, s = tile.nt, tile.s1
	local xs, ys, zs, tri, entry, head, link, pos, nb = (tile.coding == 1 and walkedS1 or plainS1)(tile)
	local tris = Packer()
	for i = 1, nt * 3 do
		tris.put(tri[i], tile.w)
	end
	tile.t = tris.done()
	tile.c = s:sub(pos, pos + nt - 1)
	pos = pos + nt
	-- pieces: coding 0 stores a varint a triangle; coding 1 one a walk (mesh_sections.walk_pieces), numbered by first use
	-- (0 the next new one, else piece + 1), which the walk's other triangles take from the one it came from. entry[t]
	-- becomes t's piece: the triangle a walk came from is placed, so read, before it.
	local pieces, count = Packer(), 0
	for t = 1, nt do
		local p
		if not entry then
			p, pos = varint(s, pos)
		elseif entry[t] then
			p = entry[entry[t] + 1]
		else
			p, pos = varint(s, pos)
			p = p == 0 and count or p - 1
			count = max(count, p + 1)
		end
		if entry then
			entry[t] = p
		end
		pieces.put(p, tile.pw)
	end
	tile.p = pieces.done()
	-- components: coding 0 stores a varint a triangle; coding 1 one a region (mesh_sections.region_components), the
	-- non-steep triangles joined by shared edges, numbered by first use from 1, steep triangles 0 by their class
	local comps = Packer()
	if entry then
		local comp, todo, c = {}, {}, tile.c
		count = 0
		for t = 1, nt do
			comp[t] = byte(c, t) ~= STEEP and -1 or 0
		end
		for t = 1, nt do
			if comp[t] < 0 then
				local v
				v, pos = varint(s, pos)
				v = v == 0 and count or v - 1
				count = max(count, v + 1)
				comp[t], todo[1] = v + 1, t
				local n = 1
				while n > 0 do
					local u = todo[n]
					n = n - 1
					for i = u * 3 - 2, u * 3 do
						local w = nb[i]
						if w and comp[w + 1] < 0 then
							comp[w + 1], n = v + 1, n + 1
							todo[n] = w + 1
						end
					end
				end
			end
			comps.put(comp[t], tile.cw)
			if t % 4096 == 0 then
				Check()
			end
		end
	else
		for _ = 1, nt do
			local c
			c, pos = varint(s, pos)
			comps.put(c, tile.cw)
		end
	end
	tile.comp = comps.done()
	-- terrain: a bit a triangle, the rest of S1
	tile.terrain = s:sub(pos)
	assert(#tile.terrain == floor((nt + 7) / 8), "mesh tile S1 ends off its terrain bits")
	return xs, ys, zs, tri, nb or neighbours(tri, head, link, nt)
end

-- The tile's joins (docs/nav-format.md 4.2), which S2 does not store: every pair of open edges off the tile's sides
-- that form a seam (tools/baker/surface_gen.py seam): on one lattice line, running opposite ways, overlapping for a
-- positive length, and within STEP_UP in height at both ends of the overlap. A folded ground wall, an open edge over
-- the same two vertices as another open edge, is never joined. Edges are bucketed by line (the reduced direction with
-- its sign fixed, and the cross product of a point with it); a line of one edge stays a number, and each line of more
-- is swept along its major axis. Packs each join both ways, sorted by key and then by the pair's place in (key_a,
-- key_b) order, as tile.joinKey (the key) and tile.joinTo (the key it meets), words of tile.jw bytes.
local function joins(tile, xs, ys, zs, tri, nb)
	local nt, rise = tile.nt, MeshTile.STEP_UP * 2 -- the step in stored heights, two a yard
	local lines, multi, multiAxis = {}, {}, {}
	for i = 1, nt * 3 do
		if not nb[i] then
			local k = (i - 1) % 3
			local a, b = tri[i] + 1, tri[i - k + (k + 1) % 3] + 1
			local ax, ay, bx, by = xs[a], ys[a], xs[b], ys[b]
			if (ax ~= bx or ay ~= by) and not onLine(ax, ay, bx, by) then
				local ux, uy = bx - ax, by - ay
				local g, r = abs(ux), abs(uy)
				while r > 0 do
					g, r = r, g % r
				end
				ux, uy = ux / g, uy / g
				if ux < 0 or ux == 0 and uy < 0 then
					ux, uy = -ux, -uy
				end
				local dir, off = ux * 65536 + uy, ux * ay - uy * ax -- |uy| < 2 ^ 15: coordinates are under 8032
				local byOff = lines[dir]
				if not byOff then
					byOff = {}
					lines[dir] = byOff
				end
				local line = byOff[off]
				if not line then
					byOff[off] = i
				elseif type(line) == "number" then
					line = { line, i }
					byOff[off] = line
					multi[#multi + 1], multiAxis[#multi + 1] = line, abs(ux) >= abs(uy) and xs or ys
				else
					line[#line + 1] = i
				end
			end
		end
		if i % 6144 == 0 then
			Check()
		end
	end
	-- per line, in scratch arrays by place p: each edge's ends, extent along the axis and wall mark, and the places
	-- in order of the extent's low end
	local K, pairs_, A, B, LO, HI, WALL, ORD = nt * 3, {}, {}, {}, {}, {}, {}, {}
	for li = 1, #multi do
		local line, axis = multi[li], multiAxis[li]
		local n = #line
		for p = 1, n do
			local i = line[p]
			local k = (i - 1) % 3
			local a, b = tri[i] + 1, tri[i - k + (k + 1) % 3] + 1
			local lo = min(axis[a], axis[b])
			A[p], B[p], LO[p], HI[p], WALL[p] = a, b, lo, max(axis[a], axis[b]), false
			local q = p - 1
			while q > 0 and LO[ORD[q]] > lo do
				ORD[q + 1], q = ORD[q], q - 1
			end
			ORD[q + 1] = p
		end
		-- a wall's edges share both vertices, so both ends along the axis
		for x = 1, n - 1 do
			local p = ORD[x]
			for y = x + 1, n do
				local q = ORD[y]
				if LO[q] ~= LO[p] then
					break
				end
				if A[p] == A[q] and B[p] == B[q] or A[p] == B[q] and B[p] == A[q] then
					WALL[p], WALL[q] = true, true
				end
			end
		end
		for x = 1, n - 1 do
			local p = ORD[x]
			if not WALL[p] then
				local a, b = A[p], B[p]
				local pa, la, za, dz = axis[a], axis[b] - axis[a], zs[a], zs[b] - zs[a]
				for y = x + 1, n do
					local q = ORD[y]
					if LO[q] >= HI[p] then
						break
					end
					local c, d = A[q], B[q]
					local pc, lc = axis[c], axis[d] - axis[c]
					if not WALL[q] and la * lc < 0 then
						-- each edge's height at s is h / l, l its run along the axis; the two compare cross-multiplied
						local zc, dc, limit = zs[c], zs[d] - zs[c], rise * abs(la * lc)
						local s, t = LO[q], min(HI[p], HI[q])
						if
							abs((za * la + (s - pa) * dz) * lc - (zc * lc + (s - pc) * dc) * la) <= limit
							and abs((za * la + (t - pa) * dz) * lc - (zc * lc + (t - pc) * dc) * la) <= limit
						then
							local i, j = line[p], line[q]
							pairs_[#pairs_ + 1] = (min(i, j) - 1) * K + max(i, j) - 1
						end
					end
				end
			end
		end
	end
	local n = #pairs_
	tile.njoins = n
	table.sort(pairs_)
	local order, to = {}, {}
	n = n * 2
	for j = 1, n / 2 do
		local ka = floor(pairs_[j] / K)
		local kb = pairs_[j] - ka * K
		order[j * 2 - 1], to[j * 2 - 1] = ka * n + j * 2 - 2, kb
		order[j * 2], to[j * 2] = kb * n + j * 2 - 1, ka
	end
	table.sort(order)
	local jw, keys, tos = MeshTile.width(K), Packer(), Packer()
	for i = 1, n do
		local k = order[i]
		keys.put(floor(k / n), jw)
		tos.put(to[k % n + 1], jw)
	end
	tile.joinKey, tile.joinTo, tile.jw = keys.done(), tos.done(), jw
end

-- The tile's a (three neighbours, as neighbours finds them), with the vertices the corner pass starts from: flag
-- (steep ground's), out (the open edge leaving a vertex, t * 3 + e, false for more than one), shore (where liquid
-- meets dry ground) and slope (steep ground's). Returns them with the positions; the corners and neighbours end here.
local function adjacency(tile)
	local nt, w = tile.nt, tile.w
	local xs, ys, zs, tri, nb = triangles(tile)
	local adj = Packer()
	local flag, out, shore, slope = {}, {}, {}, {}
	for t = 0, nt - 1 do
		local o = t * 3
		local steep, liquid = class(tile, t) == STEEP, class(tile, t) >= LIQUID
		for e = 0, 2 do
			local a, b = tri[o + e + 1], tri[o + (e + 1) % 3 + 1]
			local u = nb[o + e + 1]
			if u then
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
	joins(tile, xs, ys, zs, tri, nb)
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
	local Joined, JoinTo = MeshTile.Joined, MeshTile.JoinTo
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
