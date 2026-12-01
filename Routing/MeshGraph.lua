---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- Walking mesh tiles, sections S2 and S3 (docs/nav-format.md): gate rows, joins and the border edges each gate binds,
-- then falls and the gate graph. Each decodes on first use, after Routing/MeshGeometry.lua's S1.
local MeshTile = ns.MeshTile
local T = MeshTile

local byte, concat, floor, min, max = string.byte, table.concat, math.floor, math.min, math.max
local varint, zigzag, u16, onLine, Check = T.varint, T.zigzag, T.u16, T.onLine, T.Check
local wordAt, word, width, Packer = T.wordAt, T.word, T.width, T.Packer
local vertex, abs, STEP_UP = T.vertex, math.abs, T.STEP_UP
local across, cornerOf, class, piece, polyOf = T.across, T.cornerOf, T.class, T.piece, T.polyOf
local OPEN, CORNER, XY_STEPS, TILE_STEPS, XY_BIAS = T.OPEN, T.CORNER, T.STEPS, T.TILE_STEPS, T.XY_BIAS
local BORDER_TOLERANCE, SEAM_OVERLAP = T.BORDER_TOLERANCE, T.SEAM_OVERLAP
local RISE = T.STEP_UP * 2 -- the player's step in stored heights, two a yard (mesh_in.py STEP_UP * Z_STEPS)

-- S2: gates and joins -----------------------------------------------------------------------------------------------

local PORTAL_REACH = 8 -- steps a landing edge may lie from its ledge's ends (mesh_sections.PORTAL_REACH)
local PORTAL_CELL = 64 -- steps: the side of the landing search's cells, which change only its speed

-- The edges a portal may use, ascending key (mesh_sections.open_edges): no triangle across, off the tile's sides and
-- not joined. Returns their keys and their ends in tile steps (x, y and the stored height in yards), by place.
local function openEdges(tile)
	local Joined, gx, gy = T.Joined, tile.gx, tile.gy
	local K, X1, Y1, Z1, X2, Y2, Z2, n = {}, {}, {}, {}, {}, {}, {}, 0
	for t = 0, tile.nt - 1 do
		for e = 0, 2 do
			if across(tile, t, e) == OPEN then
				local k = t * 3 + e
				local ax, ay, az = vertex(tile, cornerOf(tile, t, e))
				local bx, by, bz = vertex(tile, cornerOf(tile, t, (e + 1) % 3))
				ax, ay, bx, by = ax - gx, ay - gy, bx - gx, by - gy
				local _, joined = Joined(tile, k)
				if joined == 0 and not onLine(ax, ay, bx, by) then
					n = n + 1
					K[n], X1[n], Y1[n], Z1[n], X2[n], Y2[n], Z2[n] = k, ax, ay, az, bx, by, bz
				end
			end
		end
		if t % 4096 == 0 then
			Check()
		end
	end
	return { K = K, X1 = X1, Y1 = Y1, Z1 = Z1, X2 = X2, Y2 = Y2, Z2 = Z2, n = n }
end

-- The ledges: the places of the open edges whose bit is set, in key order; there are np.
local function ledgesOf(tile, s, pos, opens, np)
	local ledges, n = {}, opens.n
	for i = 0, n - 1 do
		local b = byte(s, pos + floor(i / 8))
		if floor(b / 2 ^ (i % 8)) % 2 == 1 then
			ledges[#ledges + 1] = i + 1
		end
	end
	if #ledges ~= np then
		error(string.format("mesh tile %d_%d marks %d ledges, S0 counts %d portals", tile.row, tile.col, #ledges, np))
	end
	return ledges, pos + floor((n + 7) / 8)
end

-- The landings of the ledge at place l, nearest first, as places (mesh_sections.portal_landings): of the open edges
-- facing the ledge, every pair of ends one from each edge within the player's step in height and both ledge ends within
-- PORTAL_REACH of the edge's box, by the doubled midpoints' squared distance, then key. cells holds each open edge
-- in every cell its grown box meets, for the cells a ledge's first end lies in.
local function landings(o, cells, l)
	local R, C, X1, Y1, Z1, X2, Y2, Z2 = PORTAL_REACH, PORTAL_CELL, o.X1, o.Y1, o.Z1, o.X2, o.Y2, o.Z2
	local ax, ay, az, bx, by, bz = X1[l], Y1[l], Z1[l], X2[l], Y2[l], Z2[l]
	local found, dist, n = {}, {}, 0
	for _, i in ipairs(cells[floor(ax / C) * 4096 + floor(ay / C)]) do
		local cx, cy, cz, dx, dy, dz = X1[i], Y1[i], Z1[i], X2[i], Y2[i], Z2[i]
		local x0, x1, y0, y1 = min(cx, dx) - R, max(cx, dx) + R, min(cy, dy) - R, max(cy, dy) + R
		if
			i ~= l
			and ax >= x0
			and ax <= x1
			and bx >= x0
			and bx <= x1
			and ay >= y0
			and ay <= y1
			and by >= y0
			and by <= y1
			and abs(az - cz) <= STEP_UP
			and abs(az - dz) <= STEP_UP
			and abs(bz - cz) <= STEP_UP
			and abs(bz - dz) <= STEP_UP
		then
			local s1 = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)
			local s2 = (bx - ax) * (dy - ay) - (by - ay) * (dx - ax)
			local u1 = (dx - cx) * (ay - cy) - (dy - cy) * (ax - cx)
			local u2 = (dx - cx) * (by - cy) - (dy - cy) * (bx - cx)
			if max(s1, s2) <= 0 and max(u1, u2) <= 0 and min(s1, s2) < 0 and min(u1, u2) < 0 then
				local ex, ey = cx + dx - ax - bx, cy + dy - ay - by
				-- insertion by (distance, key); places ascend with keys
				local d, q = ex * ex + ey * ey, n
				while q > 0 and (dist[q] > d or dist[q] == d and found[q] > i) do
					found[q + 1], dist[q + 1], q = found[q], dist[q], q - 1
				end
				found[q + 1], dist[q + 1], n = i, d, n + 1
			end
		end
	end
	return found
end

-- The cells landings reads: each open edge in every cell of PORTAL_CELL steps its box grown by PORTAL_REACH meets,
-- for the cells some ledge's first end lies in.
local function landingCells(o, ledges)
	local R, C, X1, Y1, X2, Y2 = PORTAL_REACH, PORTAL_CELL, o.X1, o.Y1, o.X2, o.Y2
	local cells = {}
	for p = 1, #ledges do
		local l = ledges[p]
		cells[floor(X1[l] / C) * 4096 + floor(Y1[l] / C)] = {}
	end
	for i = 1, o.n do
		local cx, cy, dx, dy = X1[i], Y1[i], X2[i], Y2[i]
		for x = floor((min(cx, dx) - R) / C), floor((max(cx, dx) + R) / C) do
			for y = floor((min(cy, dy) - R) / C), floor((max(cy, dy) + R) / C) do
				local list = cells[x * 4096 + y]
				if list then
					list[#list + 1] = i
				end
			end
		end
	end
	return cells
end

-- The np portals from S2 at pos (docs/nav-format.md 4.3): a bit per open edge on each ledge, each landing as its
-- place among the ledge's landings, then the flags. Puts each row, in stream order (by ledge key), into rows as
-- (ledge key, landing key, flags), and fills lands and landOf. Returns the position past them.
local function portals(tile, s, pos, np, jw, rows, lands, landOf)
	MeshTile.Geometry(tile) -- the portals' edges are read off S1, past its joins
	local opens = openEdges(tile)
	local ledges
	ledges, pos = ledgesOf(tile, s, pos, opens, np)
	local fpos = pos
	for _ = 1, np do
		_, fpos = varint(s, fpos)
	end
	local cells = landingCells(opens, ledges)
	for p = 1, np do
		local lk = opens.K[ledges[p]]
		local rank
		rank, pos = varint(s, pos)
		local kb = opens.K[landings(opens, cells, ledges[p])[rank + 1] or 0]
		if not kb then
			error(string.format("mesh tile %d_%d portal %d has no landing %d", tile.row, tile.col, lk, rank))
		end
		rows.put(lk, jw)
		rows.put(kb, jw)
		local bits = byte(s, fpos + floor((p - 1) / 8))
		rows.u8(floor(bits / 2 ^ ((p - 1) % 8)) % 2)
		lands[p], landOf[lk] = kb * np + p - 1, kb
		if landOf[kb] == lk then
			error(
				string.format(
					"mesh tile %d_%d stores the portal between edges %d and %d twice",
					tile.row,
					tile.col,
					kb,
					lk
				)
			)
		end
	end
	return fpos + floor((np + 7) / 8)
end

-- tests/mesh_build.lua writes built tiles' portals with these
MeshTile.PortalEdges, MeshTile.PortalCells, MeshTile.PortalLandings = openEdges, landingCells, landings

---Decodes S2: the gate rows (side, floor, lo, hi, z0, z1 and peers) and the portals. The joins are derived with S1
---(Routing/MeshGeometry.lua).
function MeshTile.Gates(tile)
	if tile.gate then
		return tile
	end
	local s, pos = tile.s2, 1
	local gate = {}
	for g = 1, tile.ngates do
		local head
		head, pos = varint(s, pos)
		local row = { side = head % 4, floor = floor(head / 4), peers = {} }
		row.lo, pos = varint(s, pos)
		row.hi, pos = varint(s, pos)
		row.z0, pos = varint(s, pos)
		row.z1, pos = varint(s, pos)
		local n
		n, pos = varint(s, pos)
		for i = 1, n * 3 do
			row.peers[i], pos = varint(s, pos)
		end
		gate[g] = row
	end
	local jw = width(tile.nt * 3)
	-- portal rows, with the row indexes sorted by landing key. An edge pair is stored once, so a crossing has one row:
	-- a pair stored both ways would cross each step twice, and the search would fork at every one.
	local np, rows, lands, landOf = tile.nportals, Packer(), {}, {}
	if np > 0 then
		pos = portals(tile, s, pos, np, jw, rows, lands, landOf)
	end
	if pos ~= #s + 1 then
		error(string.format("mesh tile %d_%d S2 ends at %d of %d", tile.row, tile.col, pos - 1, #s))
	end
	table.sort(lands)
	local iw, into = width(np), Packer()
	for i = 1, np do
		into.put(lands[i] % np, iw)
	end
	tile.portalRows, tile.portalInto, tile.portalWidth = rows.done(), into.done(), iw
	tile.gate, tile.jw, tile.s2 = gate, jw, nil
	return tile
end

---The joins on edge key k: the index of the first in joinKey and joinTo (0-based) and their count.
function MeshTile.Joined(tile, k)
	local s, w, n = tile.joinKey, tile.jw, tile.njoins * 2
	local lo, hi = 0, n
	while lo < hi do
		local mid = floor((lo + hi) / 2)
		if word(s, w, mid) < k then
			lo = mid + 1
		else
			hi = mid
		end
	end
	while hi < n and word(s, w, hi) == k do
		hi = hi + 1
	end
	return lo, hi - lo
end

---The edge key join i meets.
function MeshTile.JoinTo(tile, i)
	return word(tile.joinTo, tile.jw, i)
end

-- Portal rows (docs/nav-format.md 4.3): the bytes of a row, and the first of the n sorted rows (0-based) whose key,
-- `key(i)` for row index i, is k, with their count.
local function portalBytes(tile)
	return tile.jw * 2 + 1
end

local function keyRun(n, k, key)
	local lo, hi = 0, n
	while lo < hi do
		local mid = floor((lo + hi) / 2)
		if key(mid) < k then
			lo = mid + 1
		else
			hi = mid
		end
	end
	local first = lo
	while hi < n and key(hi) == k do
		hi = hi + 1
	end
	return first, hi - first
end

---The portals whose ledge is edge key k: the first row (0-based) and the count.
function MeshTile.Portals(tile, k)
	local s, w, st = tile.portalRows, tile.jw, portalBytes(tile)
	return keyRun(tile.nportals, k, function(i)
		return wordAt(s, i * st + 1, w)
	end)
end

---The portals whose landing is edge key k: the first index (0-based) into the landing order and the count; PortalInto
---gives the row at an index.
function MeshTile.PortalsInto(tile, k)
	local s, w, st, iw = tile.portalRows, tile.jw, portalBytes(tile), tile.portalWidth
	return keyRun(tile.nportals, k, function(i)
		return wordAt(s, word(tile.portalInto, iw, i) * st + w + 1, w)
	end)
end

function MeshTile.PortalInto(tile, i)
	return word(tile.portalInto, tile.portalWidth, i)
end

---Portal row p (0-based) as a table: ledge and land (edge keys), both (walkable both ways), and the ends of the two
---edges { x, y, v }, global steps and the vertex: [1] and [2] the ledge's, [3] and [4] the landing's. Weak: a row stays
---one table while a reader holds it.
function MeshTile.Portal(tile, p)
	local cache = tile.portal
	if not cache then
		cache = setmetatable({}, { __mode = "v" })
		tile.portal = cache
	end
	local row = cache[p]
	if not row then
		local s, w = tile.portalRows, tile.jw
		local o = p * portalBytes(tile) + 1
		local ledge, land = wordAt(s, o, w), wordAt(s, o + w, w)
		row = { ledge = ledge, land = land, both = byte(s, o + w * 2) % 2 == 1 }
		for i, k in ipairs({ ledge, land }) do
			local t, e = floor(k / 3), k % 3
			for j = 0, 1 do
				local v = cornerOf(tile, t, (e + j) % 3)
				local x, y = T.vertex(tile, v)
				row[2 * i - 1 + j] = { x = x, y = y, v = v }
			end
		end
		cache[p] = row
	end
	return row
end

---The gate row's midpoint: global x, y in steps and z in yards.
function MeshTile.GateMid(tile, g)
	local row = tile.gate[g]
	local mid = (row.lo + row.hi) / 2
	local z = tile.zb + (row.z0 + row.z1) / 4
	local line = (row.side % 2 == 0) and XY_BIAS or XY_BIAS + TILE_STEPS
	if row.side < 2 then
		return tile.gx + line, tile.gy + mid, z
	end
	return tile.gx + mid, tile.gy + line, z
end

---Where the gate graph measures gate g from (needs Bind): its midpoint along the border moved onto the nearest of its
---bound edges, { t, x, y, z } in global steps and yards; nil for a gate that binds no edge.
function MeshTile.GatePoint(tile, g)
	local edges = tile.gateEdges[g]
	if not edges then
		return nil
	end
	local mx, my = MeshTile.GateMid(tile, g)
	local alongY = tile.gate[g].side < 2
	local m = alongY and my or mx
	local best, bd
	for _, k in ipairs(edges) do
		local t, e = floor(k / 3), k % 3
		local ax, ay, az = T.vertex(tile, cornerOf(tile, t, e))
		local bx, by, bz = T.vertex(tile, cornerOf(tile, t, (e + 1) % 3))
		local ua, ub = alongY and ay or ax, alongY and by or bx
		local s = max(0, min(1, (m - ua) / (ub - ua)))
		local d = math.abs(ua + s * (ub - ua) - m)
		if not bd or d < bd then
			best, bd = { t = t, x = ax + s * (bx - ax), y = ay + s * (by - ay), z = az + s * (bz - az) }, d
		end
	end
	return best
end

---Binds the tile's open border edges to its gate rows, by the rule the encoder groups them with (mesh_in.build_gates:
---the edge's floor is the number of distinct pieces under it, a gate a run of one floor, piece and class, going on
---only to an edge starting within the player's step of its end's height, the nearest such run first).
---Fills tile.edgeGate[t * 3 + e] = gate, tile.gateEdges[g] = { t * 3 + e, ... } and tile.gatePiece[g].
function MeshTile.Bind(tile)
	if tile.edgeGate then
		return tile
	end
	MeshTile.Polygons(tile)
	MeshTile.Gates(tile)
	local bySide = { {}, {}, {}, {} }
	local s = tile.v
	for t = 0, tile.nt - 1 do
		for e = 0, 2 do
			if across(tile, t, e) == OPEN then
				local pa, pb = cornerOf(tile, t, e) * 6 + 1, cornerOf(tile, t, (e + 1) % 3) * 6 + 1
				local ax, ay, az = u16(s, pa), u16(s, pa + 2), u16(s, pa + 4) % CORNER
				local bx, by, bz = u16(s, pb), u16(s, pb + 2), u16(s, pb + 4) % CORNER
				local side = onLine(ax, ay, bx, by)
				if side then
					local ua, ub = side < 2 and ay or ax, side < 2 and by or bx
					local lo, hi, z0, z1 = ua, ub, az, bz
					if ua > ub then
						lo, hi, z0, z1 = ub, ua, bz, az
					end
					if hi - lo >= 1 then
						local list = bySide[side + 1]
						list[#list + 1] = { lo, hi, z0, z1, t, e }
					end
				end
			end
		end
		if t % 4096 == 0 then
			Check()
		end
	end
	local rowOf = {}
	for g, row in ipairs(tile.gate) do
		rowOf[concat({ row.side, row.floor, row.lo, row.hi, row.z0, row.z1 }, ",")] = g
	end
	local edgeGate, gateEdges, gatePiece = {}, {}, {}
	for side = 0, 3 do
		local edges = bySide[side + 1]
		table.sort(edges, function(p, q)
			for i = 1, 6 do
				if p[i] ~= q[i] then
					return p[i] < q[i]
				end
			end
			return false
		end)
		local runs, list, first, longest = {}, {}, 1, 0
		for _, ed in ipairs(edges) do
			longest = max(longest, ed[2] - ed[1])
		end
		for _, ed in ipairs(edges) do
			local lo, hi, z0, z1 = ed[1], ed[2], ed[3], ed[4]
			-- the floor: distinct pieces with an edge overlapping this one by SEAM_OVERLAP and lower at the overlap's
			-- middle, each height scaled by twice its edge's length so the test is exact (mesh_in.floors)
			while edges[first][1] < lo - longest do
				first = first + 1
			end
			local below, under = 0, {}
			for j = first, #edges do
				local o = edges[j]
				if o[1] >= hi then
					break
				end
				local l, r = max(lo, o[1]), min(hi, o[2])
				if r - l >= SEAM_OVERLAP then
					local mine = 2 * z0 * (hi - lo) + (l + r - 2 * lo) * (z1 - z0)
					local theirs = 2 * o[3] * (o[2] - o[1]) + (l + r - 2 * o[1]) * (o[4] - o[3])
					local p = piece(tile, o[5])
					if theirs * (hi - lo) < mine * (o[2] - o[1]) and not under[p] then
						under[p], below = true, below + 1
					end
				end
			end
			local key = below .. "," .. piece(tile, ed[5]) .. "," .. class(tile, ed[5])
			local open = runs[key]
			if not open then
				open = {}
				runs[key] = open
			end
			local run, rise
			for _, r in ipairs(open) do
				local d = math.abs(z0 - r.z1)
				if
					math.abs(lo - r.hi) <= BORDER_TOLERANCE + 1
					and d <= RISE
					and (not run or d < rise or d == rise and r.lo < run.lo)
				then
					run, rise = r, d
				end
			end
			if run then
				run.hi, run.z1 = hi, z1
				run.edges[#run.edges + 1] = ed[5] * 3 + ed[6]
			else
				run = {
					floor = below,
					lo = lo,
					hi = hi,
					z0 = z0,
					z1 = z1,
					piece = piece(tile, ed[5]),
					edges = { ed[5] * 3 + ed[6] },
				}
				open[#open + 1] = run
				list[#list + 1] = run
			end
		end
		for _, run in ipairs(list) do
			local g = rowOf[concat({ side, run.floor, run.lo, run.hi, run.z0, run.z1 }, ",")]
			if g then
				gateEdges[g], gatePiece[g] = run.edges, run.piece
				for _, k in ipairs(run.edges) do
					edgeGate[k] = g
				end
			end
		end
		Check()
	end
	tile.edgeGate, tile.gateEdges, tile.gatePiece = edgeGate, gateEdges, gatePiece
	return tile
end

-- S3: falls and the gate graph --------------------------------------------------------------------------------------

-- A record of another tile by that tile's key and the record's index: the key of tile.landingNode.
local RECORDS = 2 ^ 24

---The key in tile.landingNode of record f (1-based) of tile `key` (row * 100 + col).
function MeshTile.RecordKey(key, f)
	return key * RECORDS + f
end

-- The run speed (yd/s) and the client's gravity (yd/s^2): tools/baker/player.py RUN and GRAVITY, which price a fall.
local RUN, GRAVITY = 7.0, 19.2911

-- The lattice point of triangle t nearest the midpoint of its edge e, ties to the smaller (x, y): where a step or fall
-- leaving that edge starts (mesh_in.ledge_point). Distances are kept doubled, so every one is an integer and the search
-- exact: squares of growing radius r about a lattice point within half a step of the midpoint, until a point outside
-- the last square (at least r - 0.5 steps away) can no longer be as near as the best, a tie included.
local function ledgePoint(tile, t, e)
	local a, b, c = T.corners(tile, t)
	local ax, ay = T.vertex(tile, a)
	local bx, by = T.vertex(tile, b)
	local cx, cy = T.vertex(tile, c)
	local px, py
	if e == 0 then
		px, py = ax + bx, ay + by
	elseif e == 1 then
		px, py = bx + cx, by + cy
	else
		px, py = cx + ax, cy + ay
	end
	local ox, oy = floor(px / 2), floor(py / 2)
	local best, qx, qy, r = nil, nil, nil, 0
	while not best or (2 * r - 1) * (2 * r - 1) <= best do
		for i = ox - r, ox + r do
			for j = oy - r, oy + r, (i == ox - r or i == ox + r) and 1 or 2 * r do
				if
					(bx - ax) * (j - ay) - (by - ay) * (i - ax) >= 0
					and (cx - bx) * (j - by) - (cy - by) * (i - bx) >= 0
					and (ax - cx) * (j - cy) - (ay - cy) * (i - cx) >= 0
				then
					local dx, dy = 2 * i - px, 2 * j - py
					local d = dx * dx + dy * dy
					if not best or d < best or d == best and (i < qx or i == qx and j < qy) then
						best, qx, qy = d, i, j
					end
				end
			end
		end
		r = r + 1
	end
	return qx, qy
end

-- The outline edge after edge e of triangle t (mesh_layout.outline_next): turning about the edge's end v through the
-- triangles that share an edge at v, the first edge leaving v with no triangle across it, as t, e. Nil when that edge
-- is joined, or when the turn comes back to t.
local function outlineNext(tile, t, e)
	local k = (e + 1) % 3
	local v, w = cornerOf(tile, t, k), t
	repeat
		local n = across(tile, w, k)
		if n == OPEN then
			local _, joins = MeshTile.Joined(tile, w * 3 + k)
			if joins > 0 then
				return nil
			end
			return w, k
		end
		w = n
		k = cornerOf(tile, n, 0) == v and 0 or cornerOf(tile, n, 1) == v and 1 or 2
	until w == t
	return nil
end

-- The landing of a step or fall within the tile from edge e of triangle t onto triangle u, in global steps
-- (tools/baker/mesh_landing.py, whose double operations these are, in the same order, on tile-local steps): the
-- contact is the point of u past the edge's line nearest the edge's midpoint, the landing u's lattice point nearest
-- the contact. The baker marks a landing derived only where its nearest point leads every other by a margin that
-- rounding cannot cross, so ties need no rule here.
local function landingPoint(tile, t, e, u)
	local gx, gy = tile.gx, tile.gy
	local ax, ay = vertex(tile, cornerOf(tile, t, e))
	local bx, by = vertex(tile, cornerOf(tile, t, (e + 1) % 3))
	ax, ay, bx, by = ax - gx, ay - gy, bx - gx, by - gy
	local mx, my = (ax + bx) / 2, (ay + by) / 2
	local X, Y, out = {}, {}, {}
	local c = { T.corners(tile, u) }
	for k = 1, 3 do
		local x, y = vertex(tile, c[k])
		x, y = x - gx, y - gy
		X[k], Y[k], out[k] = x, y, (by - ay) * (x - ax) - (bx - ax) * (y - ay)
	end
	local px, py, n = {}, {}, 0
	for k = 1, 3 do
		local j = k % 3 + 1
		if out[k] >= 0 then
			n = n + 1
			px[n], py[n] = X[k], Y[k]
		end
		if out[k] > 0 and out[j] < 0 or out[k] < 0 and out[j] > 0 then
			local f = out[k] / (out[k] - out[j])
			n = n + 1
			px[n], py[n] = X[k] + f * (X[j] - X[k]), Y[k] + f * (Y[j] - Y[k])
		end
	end
	local inside, best, nx, ny = true, nil, nil, nil
	for i = 1, n do
		local ux, uy = px[i], py[i]
		local ex, ey = px[i % n + 1] - ux, py[i % n + 1] - uy
		if ex * (my - uy) - ey * (mx - ux) < 0 then
			inside = false
		end
		local l2 = ex * ex + ey * ey
		local k = l2 > 0 and ((mx - ux) * ex + (my - uy) * ey) / l2 or 0
		k = min(max(k, 0), 1)
		local qx, qy = ux + k * ex, uy + k * ey
		local d = (qx - mx) * (qx - mx) + (qy - my) * (qy - my)
		if not best or d < best then
			best, nx, ny = d, qx, qy
		end
	end
	if inside then
		nx, ny = mx, my
	end
	-- squares of growing radius about the lattice point nearest the contact, until a point outside the last square
	-- (at least r - 0.5 away) can no longer be nearer than the best
	local x1, y1, x2, y2, x3, y3 = X[1], Y[1], X[2], Y[2], X[3], Y[3]
	local ox, oy, r, li, lj = floor(nx + 0.5), floor(ny + 0.5), 0, nil, nil
	best = nil
	while not best or (r - 0.5) * (r - 0.5) <= best do
		for i = ox - r, ox + r do
			for j = oy - r, oy + r, (i == ox - r or i == ox + r) and 1 or 2 * r do
				if
					(x2 - x1) * (j - y1) - (y2 - y1) * (i - x1) >= 0
					and (x3 - x2) * (j - y2) - (y3 - y2) * (i - x2) >= 0
					and (x1 - x3) * (j - y3) - (y1 - y3) * (i - x3) >= 0
				then
					local d = (i - nx) * (i - nx) + (j - ny) * (j - ny)
					if not best or d < best then
						best, li, lj = d, i, j
					end
				end
			end
		end
		r = r + 1
	end
	return gx + li, gy + lj
end

-- What a record derives from the tile's geometry on first read: the ledge (qx, qy), the ledge point of its edge, and
-- the landing (lx, ly), the ledge plus the stored delta or else landingPoint's, in global steps; for a record within
-- the tile also both ends' plane heights (qz, lz, yards), the height it falls and its cost in steps of running: the
-- walk from ledge to landing, and for a fall the time it falls at the client's gravity, run (player.drop_cost).
local function derive(rec)
	local tile = rec.tile
	local qx, qy = ledgePoint(tile, rec.start, rec.edge)
	if not rawget(rec, "dx") then
		local lx, ly = landingPoint(tile, rec.start, rec.edge, rec.finish)
		rec.dx, rec.dy = lx - qx, ly - qy
	end
	rec.qx, rec.qy, rec.lx, rec.ly = qx, qy, qx + rec.dx, qy + rec.dy
	if rec.here then
		local qz, lz = T.Height(tile, rec.start, qx, qy), T.Height(tile, rec.finish, rec.lx, rec.ly)
		local run = math.sqrt(rec.dx * rec.dx + rec.dy * rec.dy)
		rec.qz, rec.lz, rec.height = qz, lz, qz - lz
		rec.cost = rec.step and run or run + RUN * math.sqrt(2 * (qz - lz) / GRAVITY) * XY_STEPS
	end
end

local DERIVED = { qx = true, qy = true, lx = true, ly = true }
local DERIVED_HERE = {
	qx = true,
	qy = true,
	lx = true,
	ly = true,
	dx = true,
	dy = true,
	qz = true,
	lz = true,
	height = true,
	cost = true,
}
local Derived = {
	__index = function(rec, k)
		if (rawget(rec, "here") and DERIVED_HERE or DERIVED)[k] then
			derive(rec)
			return rawget(rec, k)
		end
	end,
}

-- The S3 columns in stored order (docs/nav-format.md 4.4, mesh_sections.S3_COLUMNS), each after its byte length.
local KEYS, COUNTS, FLAGS, FIRST, CODES, ESCAPES, FAR, LAND_DERIVED, DX, DY = 1, 2, 3, 4, 5, 6, 7, 8, 9, 10
local INC_TILE, INC_REF, INC_LAND, NODE_KIND, NODE_REF = 11, 12, 13, 14, 15
local EDGE_ENDS, EDGE_COST, EDGE_FLAG, ARC_ENDS, ARC_FLAG = 16, 17, 18, 19, 20
local COLUMNS = 20
-- The cursors a link row keeps into the columns with a varint per row or per record, after its first record and key.
local CURSORS = { FIRST, ESCAPES, FAR, DX, DY }

-- The position after the next k varints of s from pos.
local function skip(s, pos, k)
	while k > 0 do
		if byte(s, pos) < 128 then
			k = k - 1
		end
		pos = pos + 1
	end
	return pos
end

-- Decodes the n records of link row r of the records string s, whose first ledge edge has key `key` and whose column
-- cursors are at[FIRST] ... at[DY], into records first, first + 1, ... of fall (docs/nav-format.md 4.4). A record into
-- another tile stores its height (quarter yards) and cost (centi-seconds of running), so the corridor reads it without
-- the tile's geometry; its row holds it alone. A record whose LAND_DERIVED byte is 1 stores no landing: derive finds
-- it.
local function decodeRow(tile, s, start, r, n, key, first, at, fall)
	local flags = byte(s, start[FLAGS] + r - 1)
	local step, drow, dcol = flags % 2 == 1, floor(flags / 2) % 4 - 1, floor(flags / 8) % 4 - 1
	local here = drow == 0 and dcol == 0
	local t, e = floor(key / 3), key % 3
	local finish = zigzag(s, at[FIRST]) + t
	local xp, yp, hp, ep = at[DX], at[DY], at[FAR], at[ESCAPES]
	local codes = start[CODES] + first - r - 1 -- a code per record after each earlier row's first
	local recs, derived = {}, start[LAND_DERIVED] + first - 2
	for i = 1, n do
		local rec = { tile = tile, step = step, row = tile.row + drow, col = tile.col + dcol, here = here }
		if byte(s, derived + i) == 0 then
			rec.dx, xp = zigzag(s, xp)
			rec.dy, yp = zigzag(s, yp)
		end
		if not here then
			local h, cs
			h, hp = varint(s, hp)
			cs, hp = varint(s, hp)
			rec.height, rec.cost = h / 4, cs * 7 / 100 * XY_STEPS -- lattice steps of running
		end
		recs[i] = setmetatable(rec, Derived)
	end
	for i = 1, n do
		if i > 1 then
			local c = byte(s, codes + i - 1)
			if c == 4 then
				local d
				d, ep = zigzag(s, ep)
				finish = finish + d
			elseif c > 0 then
				finish = across(tile, finish, c - 1)
			end
			t, e = outlineNext(tile, t, e)
			assert(t, "a link row runs past its outline")
		end
		local rec = recs[i]
		rec.start, rec.edge, rec.finish = t, e, finish
		rawset(fall, first + i - 1, rec)
	end
end

---Decodes S3: the incoming list, the gate graph (CSR by from node) and the reach arcs, with the step and fall records
---left in their link rows. tile.fall[f] (1-based) decodes record f's row when read and is weak: a record stays one
---table while a reader holds it, so a tile keeps no table a record. tile.incoming[i] is { row, col, f, finish, lx, ly
---}: record f (1-based) of tile (row, col) landing on triangle finish at (lx, ly) in global steps;
---tile.landingNode[RecordKey(key, f)] its node (0-based).
function MeshTile.Graph(tile)
	if tile.node then
		return tile
	end
	local s, pos, start = tile.s3, 1, {}
	for c = 1, COLUMNS do
		start[c], pos = varint(s, pos)
	end
	for c = 1, COLUMNS do
		start[c], pos = pos, pos + start[c]
	end
	start[COLUMNS + 1] = pos
	assert(pos == #s + 1, "S3 columns do not fill the section")
	-- link rows: each row's first record, first ledge edge key and its cursors into the per-record columns
	local nfalls, firstOf, keyOf, key, nextRec, r = tile.nfalls, {}, {}, 0, 1, 0
	local kp, np, codes, cur = start[KEYS], start[COUNTS], start[CODES], {}
	local fp, ep, hp, xp, yp = start[FIRST], start[ESCAPES], start[FAR], start[DX], start[DY]
	for c = 1, #CURSORS do
		cur[c] = {}
	end
	local cf, ce, ch, cx, cy = cur[1], cur[2], cur[3], cur[4], cur[5]
	while nextRec <= nfalls do
		local d, n
		d, kp = varint(s, kp)
		n, np = varint(s, np)
		key, r = key + d, r + 1
		firstOf[r], keyOf[r] = nextRec, key
		cf[r], ce[r], ch[r], cx[r], cy[r] = fp, ep, hp, xp, yp
		local stored = n
		for f = nextRec, nextRec + n - 1 do
			stored = stored - byte(s, start[LAND_DERIVED] + f - 1)
		end
		fp, xp, yp = skip(s, fp, 1), skip(s, xp, stored), skip(s, yp, stored)
		if floor(byte(s, start[FLAGS] + r - 1) / 2) ~= 5 then -- drow + 1 == 1 and dcol + 1 == 1 is a row in the tile
			hp = skip(s, hp, 2 * n)
		end
		for _ = 2, n do
			if byte(s, codes) == 4 then
				ep = skip(s, ep, 1)
			end
			codes = codes + 1
		end
		nextRec = nextRec + n
		if r % 4096 == 0 then
			Check()
		end
	end
	assert(nextRec == nfalls + 1, "link rows hold more records than the tile counts")
	assert(
		kp == start[KEYS + 1]
			and np == start[COUNTS + 1]
			and start[FLAGS] + r == start[FLAGS + 1]
			and fp == start[FIRST + 1]
			and codes == start[CODES + 1]
			and ep == start[ESCAPES + 1]
			and hp == start[FAR + 1]
			and start[LAND_DERIVED] + nfalls == start[LAND_DERIVED + 1]
			and xp == start[DX + 1]
			and yp == start[DY + 1],
		"S3 link row columns disagree"
	)
	local records, nrows = s:sub(1, start[INC_TILE] - 1), r
	local fw, kw, ow = width(nfalls), width(tile.nt * 3), width(start[INC_TILE])
	local rows = Packer()
	for q = 1, nrows do
		rows.put(firstOf[q], fw)
		rows.put(keyOf[q], kw)
		for c = 1, #CURSORS do
			rows.put(cur[c][q], ow)
		end
	end
	rows = rows.done()
	local stride = fw + kw + #CURSORS * ow
	local fall = setmetatable({}, {
		__mode = "v",
		__index = function(fall, f)
			if f >= 1 and f <= nfalls then
				-- the last row whose first record is at most f
				local lo, hi = 0, nrows - 1
				while lo < hi do
					local mid = floor((lo + hi + 1) / 2)
					if wordAt(rows, mid * stride + 1, fw) <= f then
						lo = mid
					else
						hi = mid - 1
					end
				end
				local o = lo * stride + 1
				local first, k = wordAt(rows, o, fw), wordAt(rows, o + fw, kw)
				local nxt = lo + 1 < nrows and wordAt(rows, o + stride, fw) or nfalls + 1
				local at = {}
				for c = 1, #CURSORS do
					at[CURSORS[c]] = wordAt(rows, o + fw + kw + (c - 1) * ow, ow)
				end
				local row = {}
				decodeRow(tile, records, start, lo + 1, nxt - first, k, first, at, row)
				for g, rec in pairs(row) do
					rawset(fall, g, rec)
				end
				return row[f]
			end
		end,
	})
	local incoming = {}
	local tp, rp, lp = start[INC_TILE], start[INC_REF], start[INC_LAND]
	for i = 1, tile.nincoming do
		local drow, dcol, f, ex, ey
		local inc = {}
		drow, tp = zigzag(s, tp)
		dcol, tp = zigzag(s, tp)
		f, rp = varint(s, rp)
		inc.finish, rp = varint(s, rp)
		ex, lp = varint(s, lp)
		ey, lp = varint(s, lp)
		inc.row, inc.col, inc.f = tile.row + drow, tile.col + dcol, f + 1
		inc.lx, inc.ly = tile.gx + ex, tile.gy + ey
		incoming[i] = inc
	end
	local kind, ref, landingNode = {}, {}, {}
	local kindAt, np2 = start[NODE_KIND] - 1, start[NODE_REF]
	for n = 1, tile.nnodes do
		kind[n] = byte(s, kindAt + n)
		ref[n], np2 = varint(s, np2)
		if kind[n] == 3 then
			local inc = incoming[ref[n] + 1]
			landingNode[MeshTile.RecordKey(inc.row * 100 + inc.col, inc.f)] = n - 1
		end
	end
	local first, to, cost, flag = {}, {}, {}, {}
	local from, ap, cp, flagAt = 0, start[EDGE_ENDS], start[EDGE_COST], start[EDGE_FLAG] - 1
	for i = 1, tile.nedges do
		local d, cs
		d, ap = varint(s, ap)
		from = from + d
		to[i], ap = varint(s, ap)
		cs, cp = varint(s, cp)
		cost[i] = cs * 7 / 100 * XY_STEPS
		flag[i] = byte(s, flagAt + i)
		first[from + 1] = first[from + 1] or i
	end
	-- CSR: edges of node n (0-based) run from first[n + 1] to the next node's first
	local nextFirst = tile.nedges + 1
	for n = tile.nnodes, 1, -1 do
		first[n] = first[n] or nextFirst
		nextFirst = first[n]
	end
	first[tile.nnodes + 1] = tile.nedges + 1
	-- reach arcs (4.5) over vertices 1 .. ncomp + nnodes, sorted by from: arcFirst[v] .. arcFirst[v + 1] - 1 are v's
	-- arcs out, and backFirst[v] .. backFirst[v + 1] - 1 index (in backArc) its arcs in
	local nverts, narcs = tile.ncomp + tile.nnodes, tile.narcs
	local arcFrom, arcTo, arcFalls, arcFirst, backFirst, backArc, into = {}, {}, {}, {}, {}, {}, {}
	for v = 1, nverts do
		into[v] = 0
	end
	from = 0
	local vp, arcFlagAt = start[ARC_ENDS], start[ARC_FLAG] - 1
	for k = 1, narcs do
		local d
		d, vp = varint(s, vp)
		from = from + d
		arcFrom[k] = from
		arcTo[k], vp = varint(s, vp)
		arcFalls[k] = byte(s, arcFlagAt + k) % 2 == 1
		into[arcTo[k]] = into[arcTo[k]] + 1
	end
	assert(
		tp == start[INC_REF]
			and rp == start[INC_LAND]
			and lp == start[NODE_KIND]
			and kindAt + tile.nnodes + 1 == start[NODE_REF]
			and np2 == start[EDGE_ENDS]
			and ap == start[EDGE_COST]
			and cp == start[EDGE_FLAG]
			and flagAt + tile.nedges + 1 == start[ARC_ENDS]
			and vp == start[ARC_FLAG]
			and arcFlagAt + narcs + 1 == start[ARC_FLAG + 1],
		"S3 table columns disagree"
	)
	local k, next = 1, 1
	for v = 1, nverts + 1 do
		while k <= narcs and arcFrom[k] < v do
			k = k + 1
		end
		arcFirst[v], backFirst[v] = k, next
		if v <= nverts then
			next, into[v] = next + into[v], next
		end
	end
	for j = 1, narcs do
		local v = arcTo[j]
		backArc[into[v]], into[v] = j, into[v] + 1
	end
	tile.arcFrom, tile.arcTo, tile.arcFalls, tile.arcFirst = arcFrom, arcTo, arcFalls, arcFirst
	tile.backFirst, tile.backArc = backFirst, backArc
	tile.fall, tile.incoming, tile.landingNode = fall, incoming, landingNode
	tile.node, tile.ref, tile.first, tile.to, tile.cost, tile.flag = kind, ref, first, to, cost, flag
	tile.s3 = nil
	return tile
end

-- Record indexes by polygon from keys P * RECORDS + f: the keys sorted and packed as (P, f) words, and a weak table
-- whose list for P, { f, ... } or nil for none, is found by binary search when read.
local function byPolygon(tile, keys)
	table.sort(keys)
	local pw, fw = width(tile.np), width(tile.nfalls)
	local stride, n = pw + fw, #keys
	local packed = Packer()
	for _, k in ipairs(keys) do
		packed.put(floor(k / RECORDS), pw)
		packed.put(k % RECORDS, fw)
	end
	local s = packed.done()
	return setmetatable({}, {
		__mode = "v",
		__index = function(lists, P)
			local lo, hi = 0, n
			while lo < hi do
				local mid = floor((lo + hi) / 2)
				if wordAt(s, mid * stride + 1, pw) < P then
					lo = mid + 1
				else
					hi = mid
				end
			end
			local list
			while lo < n and wordAt(s, lo * stride + 1, pw) == P do
				list = list or {}
				list[#list + 1] = wordAt(s, lo * stride + 1 + pw, fw)
				lo = lo + 1
			end
			if list then
				rawset(lists, P, list)
			end
			return list
		end,
	})
end

---The steps and falls leaving each polygon, fallFrom[P], and those landing in each polygon within the tile,
---landInto[P], as lists of record indexes found when read (byPolygon), nil for none. Needs Polygons and Graph.
function MeshTile.FallFrom(tile)
	if not tile.fallFrom then
		local from, into = {}, {}
		for f = 1, tile.nfalls do
			local rec = tile.fall[f]
			from[#from + 1] = polyOf(tile, rec.start) * RECORDS + f
			if rec.here then
				into[#into + 1] = polyOf(tile, rec.finish) * RECORDS + f
			end
			if f % 4096 == 0 then
				Check()
			end
		end
		tile.fallFrom, tile.landInto = byPolygon(tile, from), byPolygon(tile, into)
	end
	return tile.fallFrom
end

-- Neighbouring tiles by side: 0 = -X (row + 1), 1 = +X (row - 1), 2 = -Y (col + 1), 3 = +Y (col - 1).
function MeshTile.Beside(row, col, side)
	if side == 0 then
		return row + 1, col
	elseif side == 1 then
		return row - 1, col
	elseif side == 2 then
		return row, col + 1
	end
	return row, col - 1
end

-- Fall policy, mesh_in.fall_fraction: a fall below FALL_SAFE yards takes nothing; from there the damage as a share of
-- maximum health is FALL_RATE * height - FALL_OFFSET.
local FALL_SAFE = MeshTile.FALL_SAFE
local FALL_RATE, FALL_OFFSET = 0.018, 0.2426

function MeshTile.Damage(height)
	if height < FALL_SAFE then
		return 0
	end
	return max(0, FALL_RATE * height - FALL_OFFSET)
end

---Whether a fall of `height` yards is allowed: a ghost or a slow-falling player takes no damage; otherwise the damage
---must stay below the health share the plan may spend.
function MeshTile.Allowed(policy, height)
	if policy.ghost or policy.slowFall then
		return true
	end
	return MeshTile.Damage(height) < (policy.health or 1)
end
