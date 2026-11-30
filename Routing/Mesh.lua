---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- Triangle-mesh walking maps (format 2): one shared-vertex triangle mesh per 533-yard tile, decoded on demand and
-- evicted least recently used. This file holds the tile decoder, the tile cache and the in-tile search; it runs beside
-- the cell-grid planner until the format is switched on.
---@class SPFMesh
local Mesh = {}
ns.Mesh = Mesh

local byte, floor, sqrt, abs, huge = string.byte, math.floor, math.sqrt, math.abs, math.huge
local P16, P32, P48, P28 = 65536, 4294967296, 281474976710656, 268435456
local yield = coroutine.yield

-- Quantisation of the encoded vertices: 1/QXY yard in x and y, 1/QZ yard in z, each biased to stay unsigned. A tile
-- keeps each vertex as one number, x + 2^16 y + 2^32 z, each triangle's corners as another and its neighbours as a
-- third: a double holds 48 bits exactly, and a table slot costs as much as the number in it, so a tile is about a
-- fifth of the memory of one array per field.
local QXY, QZ = 32, 16
local BIAS_XY, BIAS_Z = 512, 1024 * 16
local TILE = 1600 / 3

Mesh.TILE = TILE

-- Slicing: a job yields at the shared deadline, the way Routing/PathJobs.lua does for the cell grid. Nothing yields
-- while the deadline is infinite, so the same code runs to completion outside a coroutine.
Mesh.clock = debugprofilestop or function()
	return os.clock() * 1000
end
local deadline = huge

function Mesh.Deadline(limit)
	deadline = limit
end

function Mesh.Check()
	if deadline < huge and Mesh.clock() > deadline then
		yield()
	end
end
local Check = Mesh.Check

local function u32(raw, pos)
	local a, b, c, d = byte(raw, pos, pos + 3)
	return a + b * 256 + c * 65536 + d * 16777216
end

-- The plane of n unsigned 16-bit values at pos (n low bytes then n high bytes) starts at the returned offsets.
local function u16(raw, lo, hi, i)
	return byte(raw, lo + i) + byte(raw, hi + i) * 256
end

---Decodes one tile's bytes into the tables the search reads.
---@param raw string
---@param row integer tile row
---@param col integer tile column
function Mesh.Decode(raw, row, col)
	local nv, nt, nx, nb, nd = u32(raw, 1), u32(raw, 5), u32(raw, 9), u32(raw, 13), u32(raw, 17)
	local tile = {
		row = row,
		col = col,
		nv = nv,
		nt = nt,
		nb = nb,
		ox = (31 - row) * TILE - BIAS_XY / QXY,
		oy = (31 - col) * TILE - BIAS_XY / QXY,
		v = {},
		tri = {},
		nbr = {},
		xa = {},
		xb = {},
		xp = {},
		bt = {},
		bk = {},
		drops = {},
	}
	local pos = 25
	-- Vertices: three delta-coded planes.
	local v = tile.v
	local xl, xh, yl, yh, zl, zh = pos, pos + nv, pos + 2 * nv, pos + 3 * nv, pos + 4 * nv, pos + 5 * nv
	local px, py, pz = 0, 0, 0
	for i = 0, nv - 1 do
		if i % 4096 == 4095 then
			Mesh.Check()
		end
		px = (px + byte(raw, xl + i) + byte(raw, xh + i) * 256) % P16
		py = (py + byte(raw, yl + i) + byte(raw, yh + i) * 256) % P16
		pz = (pz + byte(raw, zl + i) + byte(raw, zh + i) * 256) % P16
		v[i + 1] = px + py * P16 + pz * P32
	end
	pos = pos + 6 * nv
	-- Triangles: corner a is delta coded, b and c plain, then the steep flags below. Corners are vertex numbers from 0.
	local tri, nbr = tile.tri, tile.nbr
	local al, ah, bl, bh, cl, ch = pos, pos + nt, pos + 2 * nt, pos + 3 * nt, pos + 4 * nt, pos + 5 * nt
	local sl = pos + 12 * nt
	local pa = 0
	for i = 0, nt - 1 do
		if i % 4096 == 4095 then
			Mesh.Check()
		end
		pa = (pa + byte(raw, al + i) + byte(raw, ah + i) * 256) % P16
		tri[i + 1] = (pa + 1) + (u16(raw, bl, bh, i) + 1) * P16 + (u16(raw, cl, ch, i) + 1) * P32 + byte(raw, sl + i) * P48
	end
	pos = pos + 6 * nt
	-- Neighbours are the signed offset from the triangle's own number, modulo 65536, so none (0) is minus its number.
	local nl1, nh1, nl2, nh2, nl3, nh3 = pos, pos + nt, pos + 2 * nt, pos + 3 * nt, pos + 4 * nt, pos + 5 * nt
	for i = 0, nt - 1 do
		if i % 4096 == 4095 then
			Mesh.Check()
		end
		nbr[i + 1] = (u16(raw, nl1, nh1, i) + i + 1) % P16
			+ ((u16(raw, nl2, nh2, i) + i + 1) % P16) * P16
			+ ((u16(raw, nl3, nh3, i) + i + 1) % P16) * P32
	end
	pos = pos + 6 * nt + nt
	-- Extra links: triangle pair and the portal's two points, plain.
	local base = pos
	for i = 0, nx - 1 do
		tile.xa[i + 1] = u16(raw, base, base + nx, i) + 1
		tile.xb[i + 1] = u16(raw, base + 2 * nx, base + 3 * nx, i) + 1
		local p = base + 4 * nx
		tile.xp[i + 1] = {
			u16(raw, p, p + nx, i),
			u16(raw, p + 2 * nx, p + 3 * nx, i),
			u16(raw, p + 4 * nx, p + 5 * nx, i),
			u16(raw, p + 6 * nx, p + 7 * nx, i),
		}
	end
	pos = base + 12 * nx
	for i = 0, nb - 1 do
		tile.bt[i + 1] = u16(raw, pos, pos + nb, i) + 1
		tile.bk[i + 1] = byte(raw, pos + 2 * nb + i)
	end
	pos = pos + 3 * nb
	-- Drops: start triangle, end tile row and column, end triangle, then the start and end points, plain; the end
	-- point is relative to its own tile.
	for _ = 1, nd do
		local st, er, ec, et = byte(raw, pos) + byte(raw, pos + 1) * 256 + 1, byte(raw, pos + 2), byte(raw, pos + 3), byte(raw, pos + 4) + byte(raw, pos + 5) * 256 + 1
		pos = pos + 6
		local q = {}
		for k = 1, 6 do
			q[k] = byte(raw, pos) + byte(raw, pos + 1) * 256
			pos = pos + 2
		end
		local eox, eoy = (31 - er) * TILE - BIAS_XY / QXY, (31 - ec) * TILE - BIAS_XY / QXY
		local list = tile.drops[st]
		if not list then
			list = {}
			tile.drops[st] = list
		end
		-- start x, y, z, end tile key, end triangle, end x, y, z
		list[#list + 1] = {
			tile.ox + q[1] / QXY, tile.oy + q[2] / QXY, (q[3] - BIAS_Z) / QZ,
			er * 64 + ec, et,
			eox + q[4] / QXY, eoy + q[5] / QXY, (q[6] - BIAS_Z) / QZ,
		}
	end
	return tile
end

-- Resident tiles, least recently used out first. A tile a running search holds (pins) stays; a search over more
-- tiles than the limit holds them all until it ends. source(row, col) returns a tile's bytes, or nil for no tile.
local cache, loading, resident, stamp = {}, {}, 0, 0
Mesh.limit = 40
Mesh.source = nil

local function evict()
	while resident > Mesh.limit do
		local oldest, at
		for k, tile in pairs(cache) do
			if tile and (tile.pins or 0) == 0 and (not oldest or tile.used < oldest.used) then
				oldest, at = tile, k
			end
		end
		if not oldest then
			return
		end
		cache[at] = nil
		resident = resident - 1
		-- Crossings found against the evicted tile pointed into it.
		for _, tile in pairs(cache) do
			if tile then
				tile.cross = nil
			end
		end
	end
end

---The tile at row, col, decoded on first use, or nil when the map has none. May yield while decoding.
function Mesh.Tile(row, col)
	if row < 0 or col < 0 or row > 63 or col > 63 then
		return nil
	end
	local k = row * 64 + col
	stamp = stamp + 1
	while loading[k] do
		yield() -- another job is decoding it
	end
	local tile = cache[k]
	if tile == nil then
		local raw = Mesh.source and Mesh.source(row, col)
		if not raw then
			cache[k] = false
			return nil
		end
		-- No pcall: the decode yields, and Lua 5.1 cannot yield across one. A decode that throws leaves its flag up
		-- until pump clears them.
		loading[k] = true
		tile = Mesh.Decode(raw, row, col)
		loading[k] = nil
		tile.num = k
		if not cache[k] then
			resident = resident + 1
		end
		cache[k] = tile
		tile.used = stamp
		tile.pins = 1 -- held by the caller until it unpins; evict skips it
		evict()
		tile.pins = 0
	end
	if tile then
		tile.used = stamp
	end
	return tile or nil
end

---Forgets every tile, as when the map changes.
function Mesh.Clear()
	cache, resident = {}, 0
end

function Mesh.Resident()
	return resident
end

-- Geometry. A triangle's corners and a vertex's coordinates come out of their packed numbers.
local function vertex(tile, i)
	local v = tile.v[i]
	return tile.ox + (v % P16) / QXY, tile.oy + (floor(v / P16) % P16) / QXY, (floor(v / P32) - BIAS_Z) / QZ
end

local function corners(tile, t)
	local p = tile.tri[t]
	return p % P16, floor(p / P16) % P16, floor(p / P32) % P16, floor(p / P48) == 1
end

local function tri2(ax, ay, bx, by, cx, cy)
	return (cx - ax) * (by - ay) - (bx - ax) * (cy - ay)
end

-- The triangle's height at (x, y): its plane, held within its corners' heights as a sliver's plane can be near
-- vertical.
local function height(x1, y1, z1, x2, y2, z2, x3, y3, z3, x, y)
	local det = (y2 - y3) * (x1 - x3) + (x3 - x2) * (y1 - y3)
	local lo, hi = math.min(z1, z2, z3), math.max(z1, z2, z3)
	if abs(det) < 1e-9 then
		return (z1 + z2 + z3) / 3
	end
	local l1 = ((y2 - y3) * (x - x3) + (x3 - x2) * (y - y3)) / det
	local l2 = ((y3 - y1) * (x - x3) + (x1 - x3) * (y - y3)) / det
	local z = l1 * z1 + l2 * z2 + (1 - l1 - l2) * z3
	return z < lo and lo or z > hi and hi or z
end

local function triangle(tile, t)
	local a, b, c, steep = corners(tile, t)
	local x1, y1, z1 = vertex(tile, a)
	local x2, y2, z2 = vertex(tile, b)
	local x3, y3, z3 = vertex(tile, c)
	return x1, y1, z1, x2, y2, z2, x3, y3, z3, steep
end

local function segment(px, py, pz, ax, ay, az, bx, by, bz)
	local dx, dy, dz = bx - ax, by - ay, bz - az
	local n = dx * dx + dy * dy + dz * dz
	local u = 0
	if n > 0 then
		u = ((px - ax) * dx + (py - ay) * dy + (pz - az) * dz) / n
		u = u < 0 and 0 or u > 1 and 1 or u
	end
	local ex, ey, ez = px - ax - u * dx, py - ay - u * dy, pz - az - u * dz
	return sqrt(ex * ex + ey * ey + ez * ez)
end

local function inside(x1, y1, x2, y2, x3, y3, x, y)
	local d1, d2, d3 = tri2(x1, y1, x2, y2, x, y), tri2(x2, y2, x3, y3, x, y), tri2(x3, y3, x1, y1, x, y)
	return not ((d1 < -1e-9 or d2 < -1e-9 or d3 < -1e-9) and (d1 > 1e-9 or d2 > 1e-9 or d3 > 1e-9))
end

-- The triangle a point stands on: the one containing it whose surface is nearest its height, else the nearest
-- within 24 yards of a stand-in distance (50 added, so a containing triangle always wins). Searches the point's tile
-- and the neighbours it is within 24 yards of.
local function locate(x, y, z, pin)
	local row, col = floor(32 - x / TILE), floor(32 - y / TILE)
	local lx, ly = x - (31 - row) * TILE, y - (31 - col) * TILE
	local best, bt, bn = huge
	for dr = (lx > TILE - 24 and -1 or 0), (lx < 24 and 1 or 0) do
		for dc = (ly > TILE - 24 and -1 or 0), (ly < 24 and 1 or 0) do
			local tile = Mesh.Tile(row + dr, col + dc)
			if tile then
				pin(tile)
				for t = 1, tile.nt do
					if t % 512 == 0 then
						Check()
					end
					local x1, y1, z1, x2, y2, z2, x3, y3, z3 = triangle(tile, t)
					local d
					if inside(x1, y1, x2, y2, x3, y3, x, y) then
						d = abs(height(x1, y1, z1, x2, y2, z2, x3, y3, z3, x, y) - z)
					elseif
						x > math.min(x1, x2, x3) - 24
						and x < math.max(x1, x2, x3) + 24
						and y > math.min(y1, y2, y3) - 24
						and y < math.max(y1, y2, y3) + 24
					then
						d = math.min(
							segment(x, y, z, x1, y1, z1, x2, y2, z2),
							segment(x, y, z, x2, y2, z2, x3, y3, z3),
							segment(x, y, z, x3, y3, z3, x1, y1, z1)
						) + 50
					end
					if d and d < best then
						best, bt, bn = d, tile, t
					end
				end
			end
		end
	end
	if best > 74 then
		return nil
	end
	return bt, bn
end

-- The funnel of a corridor (the simple stupid funnel): portals are { left x, y, z, right x, y, z } seen walking from
-- the start to the goal. Appends the straight path's points, each { x, y, z }, to out.
local function funnel(sx, sy, sz, gx, gy, gz, portals, out)
	local n = #portals
	local function left(i)
		if i == 0 then
			return sx, sy, sz
		elseif i > n then
			return gx, gy, gz
		end
		local p = portals[i]
		return p[1], p[2], p[3]
	end
	local function right(i)
		if i == 0 then
			return sx, sy, sz
		elseif i > n then
			return gx, gy, gz
		end
		local p = portals[i]
		return p[4], p[5], p[6]
	end
	local ax, ay, az = sx, sy, sz
	local lax, lay, laz, rax, ray, raz = sx, sy, sz, sx, sy, sz
	local li, ri = 0, 0
	out[#out + 1] = { sx, sy, sz }
	local i = 1
	while i <= n + 1 do
		local plx, ply, plz = left(i)
		local prx, pry, prz = right(i)
		local restart
		if tri2(ax, ay, rax, ray, prx, pry) <= 0 then
			if (ax == rax and ay == ray) or tri2(ax, ay, lax, lay, prx, pry) > 0 then
				rax, ray, raz, ri = prx, pry, prz, i
			else
				out[#out + 1] = { lax, lay, laz }
				ax, ay, az = lax, lay, laz
				restart = li
			end
		end
		if not restart and tri2(ax, ay, lax, lay, plx, ply) >= 0 then
			if (ax == lax and ay == lay) or tri2(ax, ay, rax, ray, plx, ply) < 0 then
				lax, lay, laz, li = plx, ply, plz, i
			else
				out[#out + 1] = { rax, ray, raz }
				ax, ay, az = rax, ray, raz
				restart = ri
			end
		end
		if restart then
			lax, lay, laz, rax, ray, raz = ax, ay, az, ax, ay, az
			li, ri = restart, restart
			i = restart + 1
		else
			i = i + 1
		end
	end
	local last = out[#out]
	if last[1] ~= gx or last[2] ~= gy then
		out[#out + 1] = { gx, gy, gz }
	end
end

-- A search's hold on tiles: pinned tiles are not evicted until it ends, and a search stops at Mesh.limit of them.
local function holder()
	local job = { held = {}, count = 0 }
	job.pin = function(tile)
		if not job.held[tile] then
			job.held[tile] = true
			job.count = job.count + 1
			tile.pins = (tile.pins or 0) + 1
		end
	end
	job.release = function()
		for tile in pairs(job.held) do
			tile.pins = tile.pins - 1
		end
		job.held, job.count = {}, 0
	end
	return job
end

local function indexed(tile, field, keys)
	local index = tile[field]
	if not index then
		index = {}
		for i = 1, #keys do
			local list = index[keys[i]]
			if not list then
				list = {}
				index[keys[i]] = list
			end
			list[#list + 1] = i
		end
		tile[field] = index
	end
	return index
end

-- The edges across a tile border that lead into the next tile: for border edge i of tile, the neighbour tile's
-- triangles whose border edge lies on the same line, overlaps it and is within 4 yards of its height, each with the
-- overlap as the portal: { tile, triangle, x1, y1, z1, x2, y2, z2 }.
local function crossings(tile, i, job)
	local cross = tile.cross
	if not cross then
		cross = {}
		tile.cross = cross
	end
	local list = cross[i]
	if list then
		return list
	end
	local t, k = tile.bt[i], tile.bk[i]
	local a, b, c = corners(tile, t)
	local from, to
	if k == 0 then
		from, to = a, b
	elseif k == 1 then
		from, to = b, c
	else
		from, to = c, a
	end
	local px, py, pz = vertex(tile, from)
	local qx, qy, qz = vertex(tile, to)
	local alongX = abs(px - qx) < 0.05 -- constant x: runs along y
	local row, col = tile.row, tile.col
	local rows, cols = row, col
	if alongX then
		rows = (px - (31 - row) * TILE < 8) and row + 1 or row - 1
	else
		cols = (py - (31 - col) * TILE < 8) and col + 1 or col - 1
	end
	local other = Mesh.Tile(rows, cols)
	if other and not job.held[other] and job.count >= Mesh.limit then
		return {}
	end
	list = {}
	cross[i] = list
	if not other then
		return list
	end
	job.pin(other)
	local line = alongX and px or py
	local lo, hi = alongX and math.min(py, qy) or math.min(px, qx), alongX and math.max(py, qy) or math.max(px, qx)
	local z0 = (pz + qz) / 2
	for j = 1, other.nb do
		local ot, ok = other.bt[j], other.bk[j]
		local oa, ob, oc = corners(other, ot)
		local f, g
		if ok == 0 then
			f, g = oa, ob
		elseif ok == 1 then
			f, g = ob, oc
		else
			f, g = oc, oa
		end
		local ux, uy, uz = vertex(other, f)
		local vx, vy, vz = vertex(other, g)
		local ol, oh
		if alongX then
			if abs(ux - line) < 0.06 and abs(vx - line) < 0.06 then
				ol, oh = math.min(uy, vy), math.max(uy, vy)
			end
		elseif abs(uy - line) < 0.06 and abs(vy - line) < 0.06 then
			ol, oh = math.min(ux, vx), math.max(ux, vx)
		end
		if ol then
			local l, h = math.max(lo, ol), math.min(hi, oh)
			if h - l > 0.05 and abs((uz + vz) / 2 - z0) < 4 then
				local span = alongX and (qy - py) or (qx - px)
				local function at(v)
					local f2 = span == 0 and 0 or (v - (alongX and py or px)) / span
					return pz + f2 * (qz - pz)
				end
				if alongX then
					list[#list + 1] = { other, ot, line, l, at(l), line, h, at(h) }
				else
					list[#list + 1] = { other, ot, l, line, at(l), h, line, at(h) }
				end
			end
		end
	end
	return list
end

local function dist(ax, ay, bx, by)
	local dx, dy = ax - bx, ay - by
	return sqrt(dx * dx + dy * dy)
end

local function search(a, b, job)
	do
		local st, s = locate(a[1], a[2], a[3], job.pin)
		local tt, t = locate(b[1], b[2], b[3], job.pin)
		if not st or not tt then
			return nil
		end
		local goalKey = tt.num * P16 + t
		local gx, gy = b[1], b[2]
		local dists, prev, atx, aty, entry, via = {}, {}, {}, {}, {}, {}
		local hf, hs, hg, hn = {}, {}, {}, 0
		local function push(f, state, g)
			hn = hn + 1
			local i = hn
			while i > 1 do
				local parent = floor(i / 2)
				if hf[parent] <= f then
					break
				end
				hf[i], hs[i], hg[i] = hf[parent], hs[parent], hg[parent]
				i = parent
			end
			hf[i], hs[i], hg[i] = f, state, g
		end
		local function pop()
			local g, state = hg[1], hs[1]
			local lf, ls, lg = hf[hn], hs[hn], hg[hn]
			hf[hn], hs[hn], hg[hn] = nil, nil, nil
			hn = hn - 1
			if hn > 0 then
				local i = 1
				while true do
					local child = i * 2
					if child > hn then
						break
					end
					if child < hn and hf[child + 1] < hf[child] then
						child = child + 1
					end
					if hf[child] >= lf then
						break
					end
					hf[i], hs[i], hg[i] = hf[child], hs[child], hg[child]
					i = child
				end
				hf[i], hs[i], hg[i] = lf, ls, lg
			end
			return g, state
		end
		-- A steep triangle is a state per height the walk came onto it at: it is left only below that.
		local function stateOf(tile, t2, z)
			local base = tile.num * P16 + t2
			if floor(tile.tri[t2] / P48) == 1 then
				return base + P28 * (floor(z * 100 + 0.5) + 100000)
			end
			return base
		end
		job.pin(st)
		local s0 = stateOf(st, s, a[3])
		dists[s0], atx[s0], aty[s0], entry[s0] = 0, a[1], a[2], a[3]
		push(dist(a[1], a[2], gx, gy), s0, 0)
		local endState
		-- The expansion in progress, read by relax: one closure for the whole search, not one a triangle.
		local ux, uy, x1, y1, z1, x2, y2, z2, x3, y3, z3, steep, cx, cy, cd, csu
		-- Relaxes the step to triangle w of wtile through the portal p1-p2; code is the edge number for a shared edge
		-- in the tile, which rebuilds its portal later, else the portal's points are kept.
		local function relax(wtile, w, p1x, p1y, p1z, p2x, p2y, p2z, code)
			local mx, my = (p1x + p2x) / 2, (p1y + p2y) / 2
			if steep and height(x1, y1, z1, x2, y2, z2, x3, y3, z3, mx, my) > entry[csu] + 0.01 then
				return
			end
			local nd = cd + dist(ux, uy, mx, my)
			local z = 0
			if floor(wtile.tri[w] / P48) == 1 then
				local w1, w2, w3, w4, w5, w6, w7, w8, w9 = triangle(wtile, w)
				z = height(w1, w2, w3, w4, w5, w6, w7, w8, w9, mx, my)
			end
			local sw = stateOf(wtile, w, z)
			if nd < (dists[sw] or huge) then
				dists[sw], prev[sw], atx[sw], aty[sw], entry[sw] = nd, csu, mx, my, z
				if code then
					via[sw] = code
				elseif tri2(cx, cy, (p1x + p2x) / 2, (p1y + p2y) / 2, p1x, p1y) < 0 then
					via[sw] = { p1x, p1y, p1z, p2x, p2y, p2z }
				else
					via[sw] = { p2x, p2y, p2z, p1x, p1y, p1z }
				end
				push(nd + dist(mx, my, gx, gy), sw, nd)
			end
		end
		local expansions = 0
		while hn > 0 do
			local d, su = pop()
			while d > dists[su] and hn > 0 do
				d, su = pop() -- a stale entry: the state was reached cheaper since
			end
			if d > dists[su] then
				break
			end
			local base = su % P28
			local tnum = floor(base / P16)
			local tile, u = cache[tnum], base % P16
			if base == goalKey then
				endState = su
				break
			end
			expansions = expansions + 1
			if expansions % 64 == 0 then
				Check()
			end
			ux, uy = atx[su], aty[su]
			x1, y1, z1, x2, y2, z2, x3, y3, z3, steep = triangle(tile, u)
			cx, cy, cd, csu = (x1 + x2 + x3) / 3, (y1 + y2 + y3) / 3, d, su
			-- Shared edges in the tile, then links across subtile seams, then edges across the tile border.
			local nb = tile.nbr[u]
			local w = nb % P16
			if w > 0 then
				relax(tile, w, x1, y1, z1, x2, y2, z2, 1)
			end
			w = floor(nb / P16) % P16
			if w > 0 then
				relax(tile, w, x2, y2, z2, x3, y3, z3, 2)
			end
			w = floor(nb / P32) % P16
			if w > 0 then
				relax(tile, w, x3, y3, z3, x1, y1, z1, 3)
			end
			local xs = indexed(tile, "xindex", tile.xa)[u]
			if xs then
				for _, i in ipairs(xs) do
					local w = tile.xb[i]
					local q = tile.xp[i]
					local px_, py_ = tile.ox + q[1] / QXY, tile.oy + q[2] / QXY
					local qx_, qy_ = tile.ox + q[3] / QXY, tile.oy + q[4] / QXY
					local hz = height(x1, y1, z1, x2, y2, z2, x3, y3, z3, px_, py_)
					local hz2 = height(x1, y1, z1, x2, y2, z2, x3, y3, z3, qx_, qy_)
					relax(tile, w, px_, py_, hz, qx_, qy_, hz2)
				end
			end
			local bs = indexed(tile, "bindex", tile.bt)[u]
			if bs then
				for _, i in ipairs(bs) do
					for _, x in ipairs(crossings(tile, i, job)) do
						relax(x[1], x[2], x[3], x[4], x[5], x[6], x[7], x[8])
					end
				end
			end
			local drops = tile.drops[u]
			if drops then
				for _, dr in ipairs(drops) do
					local wtile = Mesh.Tile(floor(dr[4] / 64), dr[4] % 64)
					if wtile then
						job.pin(wtile)
						local mx, my, mz = dr[6], dr[7], dr[8]
						local nd = d + dist(ux, uy, dr[1], dr[2]) + dist(dr[1], dr[2], mx, my)
						local sw = stateOf(wtile, dr[5], mz)
						if nd < (dists[sw] or huge) then
							dists[sw], prev[sw], atx[sw], aty[sw], entry[sw], via[sw] = nd, su, mx, my, mz, dr
							push(nd + dist(mx, my, gx, gy), sw, nd)
						end
					end
				end
			end
		end
		if not endState then
			return nil
		end
		local chain = { endState }
		while prev[chain[#chain]] do
			chain[#chain + 1] = prev[chain[#chain]]
		end
		local points, portals = {}, {}
		local sx, sy, sz = a[1], a[2], a[3]
		for n = #chain - 1, 1, -1 do
			local link = via[chain[n]]
			if type(link) == "number" then
				local base = chain[n + 1] % P28
				local x1, y1, z1, x2, y2, z2, x3, y3, z3 = triangle(cache[floor(base / P16)], base % P16)
				local p1x, p1y, p1z, p2x, p2y, p2z = x1, y1, z1, x2, y2, z2
				if link == 2 then
					p1x, p1y, p1z, p2x, p2y, p2z = x2, y2, z2, x3, y3, z3
				elseif link == 3 then
					p1x, p1y, p1z, p2x, p2y, p2z = x3, y3, z3, x1, y1, z1
				end
				-- left and right as seen from the triangle's centre through the portal's middle
				if tri2((x1 + x2 + x3) / 3, (y1 + y2 + y3) / 3, (p1x + p2x) / 2, (p1y + p2y) / 2, p1x, p1y) < 0 then
					link = { p1x, p1y, p1z, p2x, p2y, p2z }
				else
					link = { p2x, p2y, p2z, p1x, p1y, p1z }
				end
			end
			if #link == 8 then
				-- a drop: pull the string to its ledge, then on from its landing
				funnel(sx, sy, sz, link[1], link[2], link[3], portals, points)
				portals = {}
				sx, sy, sz = link[6], link[7], link[8]
			else
				portals[#portals + 1] = link
			end
		end
		funnel(sx, sy, sz, b[1], b[2], b[3], portals, points)
		points[#points] = { b[1], b[2], b[3] }
		local flat, deep = 0, 0
		for i = 2, #points do
			local p, q = points[i - 1], points[i]
			if p[1] ~= q[1] or p[2] ~= q[2] then
				flat = flat + dist(p[1], p[2], q[1], q[2])
			end
			local dz = p[3] - q[3]
			deep = deep + sqrt((p[1] - q[1]) ^ 2 + (p[2] - q[2]) ^ 2 + dz * dz)
		end
		return { length = flat, length3d = deep, points = points, triangles = #chain }
	end
end

---The walk from a to b, each { x, y, z }: { length (horizontal yards), length3d, points, triangles } or nil when
---the map has none. Without a hold it runs to completion; a queued request passes its own, which yields at the
---deadline (never across a pcall, which Lua 5.1 refuses) and which Cancel and the pump release.
function Mesh.Walk(a, b, hold)
	if hold then
		local walk = search(a, b, hold)
		hold.release()
		return walk
	end
	local own = holder()
	local ok, walk = pcall(search, a, b, own)
	own.release()
	if not ok then
		error(walk, 0)
	end
	return walk
end

-- Sliced searches: a request runs as a coroutine in a frame budget, as Routing/PathJobs.lua runs the cell grid's.
local queue, scheduled = {}, false
Mesh.budget = 3 -- milliseconds a frame

Mesh.after = function(fn)
	C_Timer.After(0, fn)
end

local pump
local function schedule()
	if not scheduled and #queue > 0 then
		scheduled = true
		Mesh.after(pump)
	end
end

pump = function()
	scheduled = false
	local finish = Mesh.clock() + Mesh.budget
	repeat
		local job = table.remove(queue, 1)
		if not job then
			break
		end
		Mesh.Deadline(math.min(finish, Mesh.clock() + (#queue > 0 and Mesh.budget / 2 or Mesh.budget)))
		local ok, err = coroutine.resume(job.co)
		Mesh.Deadline(huge)
		if coroutine.status(job.co) == "dead" then
			job.done = true
			job.hold.release()
			if not ok then
				for k in pairs(loading) do
					loading[k] = nil -- a decode that threw would otherwise hold its tile for good
				end
				job.callback(nil, err)
			end
		elseif not job.cancelled then
			queue[#queue + 1] = job
		end
	until Mesh.clock() >= finish
	schedule()
end

---Queues a walk from a to b; callback(walk) gets the answer (nil for none, or nil and an error message).
function Mesh.Request(a, b, callback)
	local job = { callback = callback, hold = holder() }
	job.co = coroutine.create(function()
		callback(Mesh.Walk(a, b, job.hold))
	end)
	queue[#queue + 1] = job
	schedule()
	return job
end

function Mesh.Cancel(job)
	job.cancelled = true
	job.hold.release()
	for i = #queue, 1, -1 do
		if queue[i] == job then
			table.remove(queue, i)
		end
	end
end

Mesh.Pump = pump
