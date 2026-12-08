---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- S1 of a walking mesh tile (docs/nav-format.md): the vertices and triangles decoded into the tile's strings, with
-- the adjacency, the corners and the shore. Loads after Routing/MeshTile.lua and before the modules that read them.
---@class SPFMeshTile
local MeshTile = ns.MeshTile

local floor, min, max, abs, byte = math.floor, math.min, math.max, math.abs, string.byte
local CORNER = MeshTile.CORNER
local STEEP = 1
local LIQUID = 2 -- classes 2 (water) and 3 (ocean) are swum unless the player walks on water
local Check, Packer, varint, zigzag = MeshTile.Check, MeshTile.Packer, MeshTile.varint, MeshTile.zigzag
local class, onLine = MeshTile.class, MeshTile.onLine
local bitAt = MeshTile.bitAt

-- Half-edges: entry i of the flat corner list (1-based, of triangle floor((i - 1) / 3)) stands for the edge from that
-- corner to the next. Each vertex lists the half-edges leaving it in two flat arrays, head[v + 1] (0 for none) and
-- link[i], so an edge's holders are found along its tail's list, a vertex's few edges, with no table keyed by edge.
-- to[i] is the edge's head, the next corner, kept so a walk along a list reads it with no corner arithmetic.
local function hold(tri, head, link, to, o)
	for i = o + 1, o + 3 do
		local v = tri[i] + 1
		link[i], head[v] = head[v], i
	end
	to[o + 1], to[o + 2], to[o + 3] = tri[o + 2], tri[o + 3], tri[o + 1]
end

-- The number of half-edges a -> b and the last one found (0 for none).
local function holders(to, head, link, a, b)
	local n, last, i = 0, 0, head[a + 1]
	while i > 0 do
		if to[i] == b then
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

-- A probability's next value after a 0 (ZERO) and after a 1 (ONE): one index in place of the update's arithmetic, which
-- the decoder pays on every bit
local ZERO, ONE = {}, {}
for q = 0, 2048 do
	ZERO[q], ONE[q] = q + (2048 - q - (2048 - q) % 32) / 32, q - (q - q % 32) / 32
end

-- The range coder of coding 1 (tools/baker/mesh_range.py) over the n bytes of s from pos. Returns bit(p, i), the
-- next bit under probability p[i] (of being 0, out of 2048), which it adapts by 1/32 of the distance to the bit, and
-- value(m), the next signed value under the value model m with its slot at most 8 as a context. Every product stays
-- below 2^43, exact in doubles.
local function rangeCoder(s, pos, n)
	-- the stream's first byte is the encoder's empty carry byte, always 0
	local code = ((byte(s, pos + 1) * 256 + byte(s, pos + 2)) * 256 + byte(s, pos + 3)) * 256 + byte(s, pos + 4)
	local range, at, stop = 4294967295, pos + 5, pos + n
	local function more()
		while range < 16777216 do
			if at >= stop then
				error("mesh tile range coder reads past its stream")
			end
			range, code, at = range * 256, code * 256 + byte(s, at), at + 1
		end
	end
	local function bit(p, i)
		local q = p[i]
		local bound = (range - range % 2048) / 2048 * q
		if code < bound then
			range, p[i] = bound, ZERO[q]
			if range < 16777216 then
				more()
			end
			return 0
		end
		code, range, p[i] = code - bound, range - bound, ONE[q]
		if range < 16777216 then
			more()
		end
		return 1
	end
	-- mesh_range.Encoder.value: the slot (5-bit tree), the sign, two bits under the slot's tree, the rest at even odds
	local function value(m)
		-- bit(m, node) written out: a value reads five to seven of these, and the call costs as much as the bit
		local node = 1
		for _ = 1, 5 do
			local q = m[node]
			local bound = (range - range % 2048) / 2048 * q
			if code < bound then
				range, m[node], node = bound, ZERO[q], node * 2
			else
				code, range, m[node], node = code - bound, range - bound, ONE[q], node * 2 + 1
			end
			if range < 16777216 then
				more()
			end
		end
		local slot = node - 32
		if slot == 0 then
			return 0, 0
		end
		local neg, a, k, base = bit(m, 32 + slot), 1, slot - 2, 64 + slot * 4
		node = 1
		while k >= 0 and k > slot - 4 do
			local i = base + node
			local q = m[i]
			local bound = (range - range % 2048) / 2048 * q
			if code < bound then
				range, m[i], node, a = bound, ZERO[q], node * 2, a * 2
			else
				code, range, m[i], node, a = code - bound, range - bound, ONE[q], node * 2 + 1, a * 2 + 1
			end
			if range < 16777216 then
				more()
			end
			k = k - 1
		end
		for _ = 0, k do
			range, a = (range - range % 2) / 2, a * 2
			if code >= range then
				code, a = code - range, a + 1
			end
			if range < 16777216 then
				more()
			end
		end
		return neg == 1 and -a or a, min(slot, 8)
	end
	return bit, value
end

MeshTile.rangeCoder = rangeCoder -- S3's record columns too (MeshGraph.lua)

-- n models of size probabilities each, at even odds
-- Model tables a finished decode handed back (MeshTile.freeModels), by size: a cold plan decodes many tiles, and fresh
-- tables for each were a tenth of its garbage. A taken table is reset to even odds, so it reads as a new one.
local spareModels = {}
local function models(n, size)
	local list, free = {}, spareModels[size]
	for k = 1, n do
		local p = free and free[#free]
		if p then
			free[#free] = nil
		else
			p = {}
		end
		for i = 0, size - 1 do
			p[i] = 1024
		end
		list[k] = p
	end
	return list
end
MeshTile.models = models

-- Hands the model tables of `list` (from models(n, size)) back for the next decode.
local function freeModels(list, size)
	local free = spareModels[size]
	if not free then
		free = {}
		spareModels[size] = free
	end
	for k = 1, #list do
		free[#free + 1] = list[k]
	end
end
MeshTile.freeModels = freeModels

-- The triangle across each half-edge i (0-based, false for none): the one holding the reverse b -> a, when exactly one
-- triangle holds it and exactly one holds a -> b. A directed edge two triangles hold (folded ground the bake left in
-- one piece) is ambiguous, so it joins nothing and stays a wall on both. Each undirected edge is looked up once, from
-- its half-edge with the smaller tail: a pair found sets both of its entries, and an edge held one way only has none.
local function neighbours(tri, head, link, to, nt)
	local nb = {}
	for i = 1, nt * 3 do
		nb[i] = false
	end
	for i = 1, nt * 3 do
		local a, b = tri[i], to[i]
		if a < b then
			local n, j = holders(to, head, link, b, a)
			if n == 1 and holders(to, head, link, a, b) == 1 then
				nb[i], nb[j] = floor((j - 1) / 3), floor((i - 1) / 3)
			end
		end
		if i % 64 == 0 then
			Check()
		end
	end
	return nb
end

-- S1 vertices and triangles in coding 0: vertex deltas, then high-water corners. Returns the vertices' x, y, z
-- (1-based lists), the corners (flat, 1-based), no entry list, the position after them and the neighbour list.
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
		if i % 64 == 0 then
			Check()
		end
	end
	local tri, head, link, to, high = {}, heads(tile.nv), {}, {}, -1
	for i = 1, tile.nt * 3 do
		local k
		k, pos = varint(s, pos)
		if k == 0 then
			high = high + 1
			tri[i] = high
		else
			tri[i] = high - k + 1
		end
		if i % 3 == 0 then
			hold(tri, head, link, to, i - 3)
		end
		if i % 64 == 0 then
			Check()
		end
	end
	return xs, ys, zs, tri, nil, pos, neighbours(tri, head, link, to, tile.nt)
end

local START = 5 -- mesh_sections.START: a walk's first triangle as a decision context

-- The triangles of S1 coding 1 (mesh_sections.encode_walk): replays the encoder's depth-first walk over shared edges,
-- decoding a decision only where the placed triangles do not settle it. Returns the flat corners, entry[t + 1] the
-- triangle the walk came from plus one, times 8, plus the decision that placed t (START for a walk's first, from zero),
-- and the half-edge lists.
local function walk(tile, bit, value)
	local nv, nt = tile.nv, tile.nt
	-- per (edge, decision that placed its triangle, previous decision): the four bits (open, new, before, after)
	local DECIDE = 3 * (START + 1) * (START + 1) * 4
	local decide = models(1, DECIDE)[1]
	local starts, old = models(1, 192)[1], models(1, 192)[1]
	local last = START
	local tri, entry, head, link, to = {}, {}, heads(nv), {}, {}
	local left, right = {}, {} -- left[v + 1], right[v + 1]: the rim (mesh_sections.Rim)
	for v = 1, nv do
		left[v], right[v] = false, false
	end
	local stack, top, n, high = {}, 0, 0, -1
	local function placed(a, b)
		local i = head[a + 1]
		while i > 0 do
			if to[i] == b then
				return true
			end
			i = link[i]
		end
		return false
	end
	local function place(a, b, c, from, made)
		if b < a and b < c then
			a, b, c = b, c, a
		elseif c < a and c < b then
			a, b, c = c, a, b
		end
		local o = n * 3
		tri[o + 1], tri[o + 2], tri[o + 3] = a, b, c
		hold(tri, head, link, to, o)
		if not placed(b, a) then
			left[b + 1], right[a + 1] = a, b
		end
		if not placed(c, b) then
			left[c + 1], right[b + 1] = b, c
		end
		if not placed(a, c) then
			left[a + 1], right[c + 1] = c, a
		end
		entry[n + 1] = (from + 1) * 8 + made
		stack[top + 1], stack[top + 2], stack[top + 3] = o + 2, o + 1, o
		top, n = top + 3, n + 1
		if n % 64 == 0 then
			Check()
		end
	end
	while n < nt do
		if top == 0 then
			local c = {}
			for k = 1, 3 do
				local d = value(starts)
				if d == 0 then
					high = high + 1
					c[k] = high
				else
					c[k] = high - d + 1
				end
			end
			last = START
			place(c[1], c[2], c[3], -1, START)
		else
			local key = stack[top]
			top = top - 1
			local p, e = floor(key / 3), key % 3
			local a, b = tri[p * 3 + e + 1], tri[p * 3 + (e + 1) % 3 + 1]
			if not placed(b, a) then
				local q, d = ((e * (START + 1) + entry[p + 1] % 8) * (START + 1) + last) * 4, 0
				while d < 4 and bit(decide, q + d) == 1 do
					d = d + 1
				end
				last = d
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
						c = high - value(old)
					end
					place(b, a, c, p, d)
				end
			end
		end
	end
	freeModels({ decide }, DECIDE)
	freeModels({ starts, old }, 192)
	return tri, entry, head, link, to
end

-- num / den rounded half up (mesh_sections.rounded): exact in doubles at these sizes.
local function rounded(num, den)
	return floor((2 * num + den) / (2 * den))
end

local PLAIN, FRAME, MEAN = 0, 1, 2 -- mesh_sections' kinds of position residual

-- S1 vertices and triangles in coding 1: the range coded stream (mesh_sections.encode_s1), the walk, then the
-- positions along the outlines (mesh_sections.encode_positions). Returns as plainS1, with the walk's entry and the
-- neighbour list.
local function walkedS1(tile)
	local s, nv, nt = tile.s1, tile.nv, tile.nt
	local n, coded = varint(s, 1)
	local bit, value = rangeCoder(s, coded, n)
	local tri, entry, head, link, to = walk(tile, bit, value)
	local nb = neighbours(tri, head, link, to, nt)
	-- x then y per kind, by the slot of the previous x and of this x; heights by the previous height's slot and the
	-- count of placed neighbours (at most 4)
	local xy, heights, sx = models(6 * 9, 192), models(9 * 5, 192), 0
	local function residual(kind)
		local rx, ry
		rx, sx = value(xy[kind * 18 + sx + 1])
		ry = value(xy[kind * 18 + 9 + sx + 1])
		return rx, ry
	end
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
		if nplaced % 64 == 0 then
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
			local along, cross = residual(FRAME)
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
			rx, ry = residual(PLAIN)
			if p1 then
				put(v, xs[p1] + rx, ys[p1] + ry)
			else
				put(v, px + rx, py + ry)
			end
		end
	end
	-- the outlines: an open half-edge, then on from its head by the smallest open one leaving it that is not walked yet;
	-- walked ones are nil in nb until the end
	local function nextOpen(v)
		local best, i = 0, head[v]
		while i > 0 do
			if nb[i] == false and (best == 0 or i < best) then
				best = i
			end
			i = link[i]
		end
		return best
	end
	for i = 1, nt * 3 do
		if nb[i] == false then
			nb[i] = nil
			local start, cur = tri[i] + 1, to[i] + 1
			visit(start)
			local p2, p1 = nil, start
			while cur ~= start do
				visit(cur, p1, p2)
				p2, p1 = p1, cur
				local j = nextOpen(cur)
				if j == 0 then
					break
				end
				nb[j] = nil
				cur = to[j] + 1
			end
		end
	end
	for i = 1, nt * 3 do
		if nb[i] == nil then
			nb[i] = false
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
			local ax, ay, m = around(v, v, xs, ys)
			local rx, ry = residual(MEAN)
			if m > 0 then
				put(v, rounded(ax, m) + rx, rounded(ay, m) + ry)
			else
				put(v, px + rx, py + ry)
			end
		end
	end
	local pz, slot = 0, 0
	for o = 1, nv do
		local v = order[o]
		local az, _, m = around(v, -v, zs)
		local r
		r, slot = value(heights[slot * 5 + min(m, 4) + 1])
		zs[v] = (m > 0 and rounded(az, m) or pz) + r
		pz = zs[v]
		if o % 64 == 0 then
			Check()
		end
	end
	freeModels(xy, 192)
	freeModels(heights, 192)
	return xs, ys, zs, tri, entry, coded + n, nb
end

-- S1's vertices and triangles, with t (three corners), c (class byte), p (piece) and comp (ground component) packed
-- into the tile. Returns the positions, the corners and the half-edge lists; the walk's entry list ends here.
local classExpansion = {}
for value = 0, 255 do
	local char = string.char
	classExpansion[char(value)] = char(value % 4, floor(value / 4) % 4, floor(value / 16) % 4, floor(value / 64))
end

local function triangles(tile)
	local nt, s = tile.nt, tile.s1
	local xs, ys, zs, tri, entry, pos, nb = (tile.coding == 1 and walkedS1 or plainS1)(tile)
	tile.t = MeshTile.packWords(tri, nt * 3, tile.w)
	if tile.classPacked then
		local size = floor((nt + 3) / 4)
		tile.c = (s:sub(pos, pos + size - 1):gsub(".", classExpansion)):sub(1, nt)
		pos = pos + size
	else
		tile.c = s:sub(pos, pos + nt - 1)
		pos = pos + nt
	end
	-- pieces: coding 0 stores a varint a triangle; coding 1 one a walk (mesh_sections.walk_pieces), numbered by first use
	-- (0 the next new one, else piece + 1), which the walk's other triangles take from the one it came from. entry[t]
	-- becomes t's piece: the triangle a walk came from is placed, so read, before it.
	local count = 0
	local pa = entry or {} -- pa[t]: triangle t's piece, written over the walk's entries as they are read
	for t = 1, nt do
		local p
		if not entry then
			p, pos = varint(s, pos)
		elseif entry[t] >= 8 then
			p = entry[floor(entry[t] / 8)]
		else
			p, pos = varint(s, pos)
			p = p == 0 and count or p - 1
			count = max(count, p + 1)
		end
		pa[t] = p
		if t % 64 == 0 then
			Check()
		end
	end
	tile.p = MeshTile.packWords(pa, nt, tile.pw)
	-- components: coding 0 stores a varint a triangle; coding 1 one a region (mesh_sections.region_components), the
	-- non-steep triangles joined by shared edges, numbered by first use from 1, steep triangles 0 by their class
	local comp = {}
	if entry then
		local todo, c = {}, tile.c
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
			if t % 64 == 0 then
				Check()
			end
		end
	else
		for t = 1, nt do
			comp[t], pos = varint(s, pos)
		end
	end
	tile.comp = MeshTile.packWords(comp, nt, tile.cw)
	assert(pos == #s + 1, "mesh tile S1 ends off its components")
	return xs, ys, zs, tri, nb, pa
end

-- Group nearby source keys so ordinary seams fit in one bounded native sort.
local JOIN_GROUP = 128
local function addJoin(groups, key, to, edges)
	local at = floor(key / JOIN_GROUP) + 1
	local group = groups[at]
	if not group then
		group = {}
		groups[at] = group
	end
	group[#group + 1] = key * edges + to
end

-- A single source can face arbitrarily many shorter edges. Merge oversized groups in Lua so the deadline
-- is checked during every pass, including the final merge of the two longest runs.
local function sortJoins(group)
	local n = #group
	if n <= JOIN_GROUP then
		table.sort(group)
		return group
	end
	local out, width = {}, 1
	while width < n do
		for lo = 1, n, width * 2 do
			local mid, hi = min(lo + width, n + 1), min(lo + width * 2, n + 1)
			local left, right = lo, mid
			for i = lo, hi - 1 do
				if left < mid and (right >= hi or group[left] <= group[right]) then
					out[i], left = group[left], left + 1
				else
					out[i], right = group[right], right + 1
				end
				if i % JOIN_GROUP == 0 then
					Check()
				end
			end
		end
		group, out, width = out, group, width * 2
	end
	return group
end

-- The tile's joins (docs/nav-format.md 4.2), which S2 does not store: every pair of open edges off the tile's sides
-- that form a seam (tools/baker/surface_gen.py seam): on one lattice line, running opposite ways, overlapping for a
-- positive length, and within STEP_UP in height at both ends of the overlap. A folded ground wall, an open edge over
-- the same two vertices as another open edge, is never joined. Edges are bucketed by line (the reduced direction with
-- its sign fixed, and the cross product of a point with it); a line of one edge stays a number, and each line of more
-- is swept along its major axis. Each join is stored both ways, first by source key, then by destination key.
-- For a given source this also gives the order of the undirected (lower key, higher key) pairs.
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
		if i % 64 == 0 then
			Check()
		end
	end
	-- per line, in scratch arrays by place p: each edge's ends, extent along the axis and wall mark, and the places
	-- in order of the extent's low end
	local K, groups = nt * 3, {}
	local A, B, LO, HI, WALL, ORD = {}, {}, {}, {}, {}, {}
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
				if n > JOIN_GROUP and q % JOIN_GROUP == 0 then
					Check()
				end
			end
			ORD[q + 1] = p
		end
		-- a wall's edges share both vertices, so both ends along the axis
		for x = 1, n - 1 do
			local p = ORD[x]
			if x % 16 == 0 then
				Check()
			end
			for y = x + 1, n do
				local q = ORD[y]
				if n > JOIN_GROUP and y % JOIN_GROUP == 0 then
					Check()
				end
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
			if x % 16 == 0 then
				Check()
			end
			if not WALL[p] then
				local a, b = A[p], B[p]
				local pa, la, za, dz = axis[a], axis[b] - axis[a], zs[a], zs[b] - zs[a]
				for y = x + 1, n do
					local q = ORD[y]
					if n > JOIN_GROUP and y % JOIN_GROUP == 0 then
						Check()
					end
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
							addJoin(groups, i - 1, j - 1, K)
							addJoin(groups, j - 1, i - 1, K)
						end
					end
				end
			end
		end
		-- a line's pass is quadratic in its edges, so a count of lines bounds no slice
		Check()
	end
	local jw, keys, tos = MeshTile.width(K), {}, {}
	local n = 0
	for g = 1, floor((K - 1) / JOIN_GROUP) + 1 do
		local group = groups[g]
		if group then
			for i, pair in ipairs(sortJoins(group)) do
				local key = floor(pair / K)
				n = n + 1
				keys[n], tos[n] = key, pair - key * K
				if i % JOIN_GROUP == 0 then
					Check()
				end
			end
			Check()
		end
	end
	tile.njoins = n / 2
	tile.joinKey, tile.joinTo, tile.jw = MeshTile.packWords(keys, n, jw), MeshTile.packWords(tos, n, jw), jw
end

-- The tile's a (three neighbours, as neighbours finds them), with the vertices the corner pass starts from: flag
-- (steep ground's), out (the open edge leaving a vertex, t * 3 + e, false for more than one), shore (where liquid
-- meets dry ground) and slope (steep ground's). Returns them with the positions; the corners and neighbours end here.
local function adjacency(tile)
	local nt, w = tile.nt, tile.w
	local xs, ys, zs, tri, nb, pa = triangles(tile)
	local swept, nv = tile.swept, tile.nv
	-- per vertex (v + 1): steep ground's (flag), whether liquid meets dry ground there (shore) and the open edge
	-- leaving it (out: t * 3 + e + 1, 0 for none, -1 for more than one); a swept tile stores flag and shore, so they
	-- are not found. slope is steep ground's vertices as the stored bytes of bits.
	local flag, out, shore, slope = {}, {}, {}, {}
	for k = 1, floor((nv + 7) / 8) do
		slope[k] = 0
	end
	if not swept then
		for v = 1, nv do
			flag[v], out[v], shore[v] = false, 0, false
		end
	end
	-- the open edges that lie on a tile side (key t * 3 + e), which MeshTile.Bind groups into gates
	local border = {}
	for t = 0, nt - 1 do
		local o = t * 3
		local steep, liquid = class(tile, t) == STEEP, class(tile, t) >= LIQUID
		for e = 0, 2 do
			local a, b = tri[o + e + 1], tri[o + (e + 1) % 3 + 1]
			local u = nb[o + e + 1]
			if u then
				if not swept and (class(tile, u) >= LIQUID) ~= liquid then
					shore[a + 1], shore[b + 1] = true, true
				end
			else
				if not swept then
					out[a + 1] = out[a + 1] == 0 and o + e + 1 or -1
				end
				if onLine(xs[a + 1], ys[a + 1], xs[b + 1], ys[b + 1]) then
					border[#border + 1] = o + e
				end
			end
			if steep then
				local k, m = floor(a / 8) + 1, 2 ^ (a % 8)
				if floor(slope[k] / m) % 2 == 0 then
					slope[k] = slope[k] + m
				end
				if not swept then
					flag[a + 1] = true
				end
			end
		end
		if t % 64 == 0 then
			Check()
		end
	end
	tile.a, tile.border = MeshTile.packWords(nb, nt * 3, w, tile.open), border
	joins(tile, xs, ys, zs, tri, nb)
	return xs, ys, zs, flag, out, shore, slope, tri, nb, pa
end

-- The convex polygons (Routing/MeshPoly.lua MeshTile.Polygons), merged here while the decode's arrays are at hand:
-- tri (flat corners), nb (the triangle across each half-edge, false for none), pa (pieces) and the positions. Same
-- rule and order as MeshPoly's: a polygon grows from its lowest free triangle across its longest edge that keeps it
-- strictly convex, among non-steep counter-clockwise triangles of its class and piece.
local function polygons(tile, xs, ys, tri, nb, pa)
	local nt, iw, c = tile.nt, tile.w, tile.c
	-- own[t]: the polygon holding triangle t - 1, false for none yet; ok[t]: whether it may merge (non-steep, turning)
	local own, ok = {}, {}
	for t = 1, nt do
		local o = t * 3
		local a, b, d = tri[o - 2] + 1, tri[o - 1] + 1, tri[o] + 1
		local ax, ay = xs[a], ys[a]
		own[t] = false
		ok[t] = byte(c, t) ~= STEEP and (xs[b] - ax) * (ys[d] - ay) - (ys[b] - ay) * (xs[d] - ax) > 0
		if t % 64 == 0 then
			Check()
		end
	end
	local vs, ks, px, py = {}, {}, {}, {} -- the polygon growing: corners (1-based vertex), slot keys, positions
	-- slots: a word per polygon corner, the triangle (iw bytes) then the corner slot (a byte above it); ps: each
	-- polygon's first corner as a 4-byte word, then the total
	local slots, ps, top = {}, {}, 256 ^ iw
	local np, total = 0, 0
	for t0 = 1, nt do
		if not own[t0] then
			own[t0] = np
			local m, o = 3, t0 * 3 - 3
			for k = 1, 3 do
				local v = tri[o + k] + 1
				vs[k], ks[k], px[k], py[k] = v, o + k - 1, xs[v], ys[v]
			end
			if ok[t0] then
				local cls, own0 = byte(c, t0), pa[t0]
				while true do
					local best, bestLen, bu, bj, bw
					for k = 1, m do
						local key = ks[k]
						local u = nb[key + 1]
						if u then
							u = u + 1
							if not own[u] and ok[u] and byte(c, u) == cls and pa[u] == own0 then
								local n1 = k % m + 1
								-- the corner of u off the shared edge: the one after vs[n1] in u's order
								local uo, nv1 = u * 3 - 3, vs[n1] - 1
								local j = tri[uo + 1] == nv1 and 0 or tri[uo + 2] == nv1 and 1 or 2
								local w = tri[uo + (j + 2) % 3 + 1]
								local wx, wy = xs[w + 1], ys[w + 1]
								local p0, n2 = (k + m - 2) % m + 1, n1 % m + 1
								local x0, y0, xk, yk = px[p0], py[p0], px[k], py[k]
								local xn, yn = px[n1], py[n1]
								if
									(xk - x0) * (wy - y0) - (yk - y0) * (wx - x0) > 0
									and (xn - wx) * (py[n2] - wy) - (yn - wy) * (px[n2] - wx) > 0
								then
									local dx, dy = xn - xk, yn - yk
									local len = dx * dx + dy * dy
									if not best or len > bestLen then
										best, bestLen, bu, bj, bw = k, len, u, j, w
									end
								end
							end
						end
					end
					if not best then
						break
					end
					for k = m, best + 1, -1 do
						vs[k + 1], ks[k + 1], px[k + 1], py[k + 1] = vs[k], ks[k], px[k], py[k]
					end
					-- corner w goes in after corner best: edges best -> w and w -> next are u's other two
					local uo = bu * 3 - 3
					ks[best] = uo + (bj + 1) % 3
					vs[best + 1], ks[best + 1] = bw + 1, uo + (bj + 2) % 3
					px[best + 1], py[best + 1] = xs[bw + 1], ys[bw + 1]
					m = m + 1
					own[bu] = np
				end
			end
			ps[np + 1] = total
			for k = 1, m do
				local key = ks[k]
				local e = key % 3
				slots[total + k] = (key - e) / 3 + e * top
			end
			total = total + m
			np = np + 1
		end
		if t0 % 64 == 0 then
			Check()
		end
	end
	ps[np + 1] = total
	tile.np, tile.q = np, MeshTile.packWords(own, nt, iw)
	tile.slots, tile.ps = MeshTile.packWords(slots, total, iw + 1), MeshTile.packWords(ps, np + 1, 4)
end

---Decodes S1 into the tile's strings: v (6 bytes a vertex), t, a, c, p and comp. Adjacency comes from shared
---directed edges, found along the half-edge lists; each scratch list lives in the function that last reads it, so the
---decode holds the corners, the half-edge lists and the positions at most.
function MeshTile.Geometry(tile)
	-- S1 (and the sweep's flags) go only once all is stored: a search stopped at a Check decodes the tile again
	if not tile.s1 then
		return tile
	end
	local nv = tile.nv
	local xs, ys, zs, flag, out, shore, slope, tri, nb, pa = adjacency(tile)
	-- a swept tile's corners and shore are the sweep's below, which the pack stored (docs/nav-format.md 4.7)
	local swept = tile.swept
	MeshTile.FlagCorners(tile, xs, ys, out, flag, shore, swept)
	local verts, shores, slopes = Packer(), Packer(), Packer()
	local shoreBits, bit = 0, 1
	for i = 1, nv do
		assert(zs[i] >= 0 and zs[i] < CORNER, "mesh tile height out of range")
		verts.u16x3(xs[i], ys[i], zs[i] + ((swept and bitAt(swept, i - 1) or flag[i]) and CORNER or 0))
		if not swept and shore[i] then
			shoreBits = shoreBits + bit
		end
		if i % 64 == 0 then
			Check()
		end
		if bit == 128 or i == nv then
			shores.u8(shoreBits)
			slopes.u8(slope[floor((i - 1) / 8) + 1])
			shoreBits, bit = 0, 1
		else
			bit = bit * 2
		end
	end
	-- stored shore bits are already the packed ones
	tile.v, tile.shore, tile.slope = verts.done(), swept and swept:sub(-#swept / 2) or shores.done(), slopes.done()
	polygons(tile, xs, ys, tri, nb, pa)
	-- the open edges S2's portals choose from (Routing/MeshPortalDecode.lua), read here off the arrays: no triangle
	-- across, not joined and off the tile's sides, ascending key, with their ends (x, y and stored height of each)
	local joined, word, js, jw = {}, MeshTile.word, tile.joinKey, tile.jw
	for i = 0, tile.njoins * 2 - 1 do
		joined[word(js, jw, i)] = true
	end
	local K, ends, n = {}, Packer(), 0
	for i = 1, tile.nt * 3 do
		if not nb[i] and not joined[i - 1] then
			local k = (i - 1) % 3
			local a, b = tri[i] + 1, tri[i - k + (k + 1) % 3] + 1
			local ax, ay, bx, by = xs[a], ys[a], xs[b], ys[b]
			if not onLine(ax, ay, bx, by) then
				n = n + 1
				K[n] = i - 1
				ends.u16x3(ax, ay, zs[a])
				ends.u16x3(bx, by, zs[b])
			end
		end
		if i % 64 == 0 then
			Check()
		end
	end
	tile.opens, tile.s1, tile.swept = { K = K, E = ends.done(), n = n }, nil, nil
	return MeshTile.Grew(tile)
end
