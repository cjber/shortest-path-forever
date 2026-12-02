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
local across, cornerOf, class, piece = T.across, T.cornerOf, T.class, T.piece
local OPEN, CORNER, XY_STEPS, TILE_STEPS, XY_BIAS = T.OPEN, T.CORNER, T.STEPS, T.TILE_STEPS, T.XY_BIAS
local BORDER_TOLERANCE, SEAM_OVERLAP = T.BORDER_TOLERANCE, T.SEAM_OVERLAP
local RISE = T.STEP_UP * 2 -- the player's step in stored heights, two a yard (mesh_in.py STEP_UP * Z_STEPS)

-- S2: gates and joins -----------------------------------------------------------------------------------------------

-- tests/mesh_build.lua writes built tiles' portals with these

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
		pos = T.DecodePortals(tile, s, pos, np, jw, rows, lands, landOf)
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

---Binds the tile's open border edges facing out of it (mesh_in.faces_out) to its gate rows, by mesh_in.build_gates'
---rule: the edge's floor is the number of distinct pieces under it, a gate a run of one floor, piece and class, going
---on only to an edge starting within the player's step of its end's height, the nearest such run first.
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
					if hi - lo >= 1 and (ub < ua) == (side % 3 == 0) then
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
T.RECORDS = RECORDS

---The key in tile.landingNode of record f (1-based) of tile `key` (row * 100 + col).
function MeshTile.RecordKey(key, f)
	return key * RECORDS + f
end

-- The run speed (yd/s) and the client's gravity (yd/s^2): tools/baker/player.py RUN and GRAVITY, which price a fall.
local RUN, GRAVITY = 7.0, 19.2911

-- The lattice point inside the closed counter-clockwise triangle (x1, y1), (x2, y2), (x3, y3) nearest (tx, ty), ties to
-- the smaller (x, y); mesh_in.lattice_point. Exact: columns are visited outward from tx, each one's points are the
-- integers between the bounds its three edges give, and the nearest to ty is one of the two beside it. The sweep ends
-- at the first column farther than the best point (so the work is the distance to it, never a squared ring count) or at
-- the triangle's last column; the corners are lattice points, so a best exists.
local function nearestLattice(x1, y1, x2, y2, x3, y3, tx, ty)
	local best, bi, bj
	local function column(i)
		local dx = (i - tx) * (i - tx)
		if best and dx > best then
			return true
		end
		local lo, hi = -math.huge, math.huge
		for k = 1, 3 do
			local ax, ay, bx, by
			if k == 1 then
				ax, ay, bx, by = x1, y1, x2, y2
			elseif k == 2 then
				ax, ay, bx, by = x2, y2, x3, y3
			else
				ax, ay, bx, by = x3, y3, x1, y1
			end
			-- the edge's side test (bx - ax) * (j - ay) - (by - ay) * (i - ax) >= 0, solved for j
			local A, rhs = bx - ax, (by - ay) * (i - ax) + (bx - ax) * ay
			if A > 0 then
				lo = max(lo, -floor(-rhs / A))
			elseif A < 0 then
				hi = min(hi, floor(rhs / A))
			elseif rhs > 0 then
				return false
			end
		end
		local f = floor(ty)
		for j = max(lo, min(hi, f)), max(lo, min(hi, f + 1)) do
			if j >= lo and j <= hi then
				local d = dx + (j - ty) * (j - ty)
				if not best or d < best or d == best and (i < bi or i == bi and j < bj) then
					best, bi, bj = d, i, j
				end
			end
		end
		return false
	end
	local first = -floor(-tx)
	for i = first, max(x1, x2, x3) do
		if column(i) then
			break
		end
	end
	for i = first - 1, min(x1, x2, x3), -1 do
		if column(i) then
			break
		end
	end
	return bi, bj
end
MeshTile.NearestLattice = nearestLattice -- tests/mesh_lattice_spec.lua

-- The lattice point of triangle t nearest the midpoint of its edge e, ties to the smaller (x, y): where a step or fall
-- leaving that edge starts (mesh_in.ledge_point).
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
	return nearestLattice(ax, ay, bx, by, cx, cy, px / 2, py / 2)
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

-- The derived landings (tools/baker/mesh_landing.py, whose double operations these are, in the same order, in the
-- tile's own frame: steps from its origin, yards over its height base). Two values within EPS of each other count as
-- equal and the first, or the smaller triangle, wins, so the result does not depend on the order candidates are met.
-- The baker marks a landing derived only where no comparison it decided lies near a window's edge, so a runtime whose
-- doubles differ from the baker's in the last bits derives the same landing.
local EPS = 1e-6
-- mesh_landing.REACH2: the falls stage's reach in plan, squared steps (tools/mesh_gen_test.py checks the two agree)
local REACH2 = 59.752467551399185
local STEP_UP = T.STEP_UP
local REACH = math.sqrt(REACH2)
local LocalVertex = T.LocalVertex

-- The first index of v[1..n] within EPS of its least value.
local function least(v, n)
	local lo = v[1]
	for i = 2, n do
		if v[i] < lo then
			lo = v[i]
		end
	end
	for i = 1, n do
		if v[i] <= lo + EPS then
			return i
		end
	end
end

-- The point of the convex polygon px, py (n corners, counter-clockwise) nearest (x, y), and its squared distance.
local function nearestInPlan(px, py, n, x, y)
	local inside = true
	for i = 1, n do
		local ux, uy = px[i], py[i]
		local vx, vy = px[i % n + 1], py[i % n + 1]
		if (vx - ux) * (y - uy) - (vy - uy) * (x - ux) < 0 then
			inside = false
		end
	end
	if inside then
		return x, y, 0
	end
	local qx, qy, ds = {}, {}, {}
	for i = 1, n do
		local ux, uy = px[i], py[i]
		local ex, ey = px[i % n + 1] - ux, py[i % n + 1] - uy
		local l2 = ex * ex + ey * ey
		local k = l2 > 0 and ((x - ux) * ex + (y - uy) * ey) / l2 or 0
		k = min(max(k, 0), 1)
		qx[i], qy[i] = ux + k * ex, uy + k * ey
		ds[i] = (qx[i] - x) * (qx[i] - x) + (qy[i] - y) * (qy[i] - y)
	end
	local i = least(ds, n)
	return qx[i], qy[i], ds[i]
end

-- The point of the segment a b nearest (px, py).
local function onSegment(px, py, ax, ay, bx, by)
	local sx, sy = bx - ax, by - ay
	local l2 = sx * sx + sy * sy
	local k = l2 > 0 and ((px - ax) * sx + (py - ay) * sy) / l2 or 0
	k = min(max(k, 0), 1)
	return ax + k * sx, ay + k * sy
end

-- The contact on the triangle with plan corners X, Y of a body leaving the edge a -> b (mesh_landing.contact): the
-- point of its part strictly past the edge's line nearest the edge, of equally near ones the one nearest the edge's
-- midpoint (an end of the equally near stretch, or its side's point nearest the midpoint), and its squared distance
-- from the edge; nil when no corner lies past the line.
local function contactOn(ax, ay, bx, by, X, Y)
	local out, past = {}, false
	for k = 1, 3 do
		out[k] = (by - ay) * (X[k] - ax) - (bx - ax) * (Y[k] - ay)
		past = past or out[k] > 0
	end
	if not past then
		return nil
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
	local mx, my = (ax + bx) / 2, (ay + by) / 2
	local NX, NY, D = {}, {}, {}
	NX[1], NY[1], D[1] = nearestInPlan(px, py, n, ax, ay)
	NX[2], NY[2], D[2] = nearestInPlan(px, py, n, bx, by)
	for i = 1, n do
		NX[i + 2], NY[i + 2] = px[i], py[i]
		NX[i + n + 2], NY[i + n + 2] = onSegment(mx, my, px[i], py[i], px[i % n + 1], py[i % n + 1])
	end
	for i = 3, 2 * n + 2 do
		local qx, qy = onSegment(NX[i], NY[i], ax, ay, bx, by)
		D[i] = (NX[i] - qx) * (NX[i] - qx) + (NY[i] - qy) * (NY[i] - qy)
	end
	local lo = D[least(D, 2 * n + 2)]
	local near, tm, m = {}, {}, 0
	for i = 1, 2 * n + 2 do
		if D[i] <= lo + EPS then
			m = m + 1
			near[m], tm[m] = i, (NX[i] - mx) * (NX[i] - mx) + (NY[i] - my) * (NY[i] - my)
		end
	end
	local i = near[least(tm, m)]
	return NX[i], NY[i], D[i]
end

-- Triangle u's corners in the tile's own frame.
local function localCorners(tile, u)
	local a, b, c = T.corners(tile, u)
	local X, Y, Z = {}, {}, {}
	X[1], Y[1], Z[1] = LocalVertex(tile, a)
	X[2], Y[2], Z[2] = LocalVertex(tile, b)
	X[3], Y[3], Z[3] = LocalVertex(tile, c)
	return X, Y, Z
end

-- The triangle a step (step true) or fall from edge e of triangle t lands on within the tile (mesh_landing.
-- landing_triangle): of the triangles whose contact lies within reach and no higher than a step over the edge's
-- midpoint, those of the record's kind (a step within a step below), the highest contact, then the nearest the edge's
-- midpoint, then the smaller triangle.
local function landingTriangle(tile, t, e, step)
	local X, Y, Z = localCorners(tile, t)
	local i, j = e + 1, (e + 1) % 3 + 1
	local ax, ay, bx, by = X[i], Y[i], X[j], Y[j]
	local mx, my, mz = (ax + bx) / 2, (ay + by) / 2, (Z[i] + Z[j]) / 2
	local U, ZS, DS, n = {}, {}, {}, 0
	T.Near(tile, min(ax, bx) - REACH, min(ay, by) - REACH, max(ax, bx) + REACH, max(ay, by) + REACH, function(u)
		local CX, CY, CZ = localCorners(tile, u)
		local nx, ny, d = contactOn(ax, ay, bx, by, CX, CY)
		if not nx or d > REACH2 then
			return
		end
		-- MeshTile.Height's operations on the local corners
		local det = (CX[2] - CX[1]) * (CY[3] - CY[1]) - (CX[3] - CX[1]) * (CY[2] - CY[1])
		local p = ((nx - CX[1]) * (CY[3] - CY[1]) - (CX[3] - CX[1]) * (ny - CY[1])) / det
		local q = ((CX[2] - CX[1]) * (ny - CY[1]) - (nx - CX[1]) * (CY[2] - CY[1])) / det
		local z = CZ[1] + p * (CZ[2] - CZ[1]) + q * (CZ[3] - CZ[1])
		if z > mz + STEP_UP or (z >= mz - STEP_UP) ~= step then
			return
		end
		n = n + 1
		U[n], ZS[n], DS[n] = u, z, (nx - mx) * (nx - mx) + (ny - my) * (ny - my)
	end)
	if n == 0 then
		return nil
	end
	local hi = ZS[1]
	for k = 2, n do
		hi = max(hi, ZS[k])
	end
	local lo
	for k = 1, n do
		if ZS[k] >= hi - EPS and (not lo or DS[k] < lo) then
			lo = DS[k]
		end
	end
	local best
	for k = 1, n do
		if ZS[k] >= hi - EPS and DS[k] <= lo + EPS and (not best or U[k] < best) then
			best = U[k]
		end
	end
	return best
end

-- The landing of a step or fall within the tile from edge e of triangle t onto triangle u, in global steps: u's
-- lattice point nearest the contact (mesh_landing.nearest_two). The baker marks it derived only where that point
-- leads every other by mesh_landing.GAP, so ties need no rule here.
local function landingPoint(tile, t, e, u)
	local A, B = cornerOf(tile, t, e), cornerOf(tile, t, (e + 1) % 3)
	local ax, ay = LocalVertex(tile, A)
	local bx, by = LocalVertex(tile, B)
	local X, Y = localCorners(tile, u)
	local nx, ny = contactOn(ax, ay, bx, by, X, Y)
	local li, lj = nearestLattice(X[1], Y[1], X[2], Y[2], X[3], Y[3], nx, ny)
	return tile.gx + li, tile.gy + lj
end

-- What a record derives from the tile's geometry on first read: the ledge (qx, qy), the ledge point of its edge, and
-- the landing (lx, ly), the ledge plus the stored delta or else landingPoint's, in global steps; for a record within
-- the tile also both ends' plane heights (qz, lz, yards), the height it falls and its cost in steps of running: the
-- walk from ledge to landing, and for a fall the time it falls at the client's gravity, run (player.drop_cost).
local function derive(rec)
	local tile = rec.tile
	local qx, qy = ledgePoint(tile, rec.start, rec.edge)
	if not rawget(rec, "finish") then
		-- The bake marks a landing derived only where its own rule finds this triangle (mesh_landing.py), so none here
		-- means baker and runtime disagree: fail naming the record, before reading finish re-enters this function.
		local finish = landingTriangle(tile, rec.start, rec.edge, rec.step)
		if not finish then
			local what = rec.step and "step" or "fall"
			local msg = "mesh tile %d_%d: no landing for the derived %s from triangle %d edge %d"
			error(msg:format(tile.row, tile.col, what, rec.start, rec.edge))
		end
		rec.finish = finish
	end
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
	finish = true,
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
-- The cursors a link row keeps into the columns it reads, after its first record and key.
local CURSORS = { FIRST, ESCAPES, FAR, DX, DY, CODES }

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

-- Decodes the n records of link row r of the records string s, whose first ledge edge has key `key` and whose
-- column cursors are at[FIRST] ... at[CODES], into records first, first + 1, ... of fall (docs/nav-format.md 4.4). A
-- record into another tile stores its height (quarter yards) and cost (centi-seconds of running), so the corridor
-- reads it without the tile's geometry; its row holds it alone. A record's LAND_DERIVED byte says what it leaves to
-- derive: bit 0 its landing point, bit 1 its landing triangle. The first stored triangle is FIRST, each later one a
-- code from the one stored before it.
local function decodeRow(tile, s, start, r, n, key, first, at, fall)
	local flags = byte(s, start[FLAGS] + r - 1)
	local step, drow, dcol = flags % 2 == 1, floor(flags / 2) % 4 - 1, floor(flags / 8) % 4 - 1
	local here = drow == 0 and dcol == 0
	local t, e = floor(key / 3), key % 3
	local xp, yp, hp, ep, fp, cp = at[DX], at[DY], at[FAR], at[ESCAPES], at[FIRST], at[CODES]
	local derived, finish = start[LAND_DERIVED] + first - 2, nil
	for i = 1, n do
		if i > 1 then
			t, e = outlineNext(tile, t, e)
			assert(t, "a link row runs past its outline")
		end
		local bits = byte(s, derived + i)
		local rec = { tile = tile, step = step, row = tile.row + drow, col = tile.col + dcol, here = here }
		if bits % 2 == 0 then
			rec.dx, xp = zigzag(s, xp)
			rec.dy, yp = zigzag(s, yp)
		end
		if not here then
			local h, cs
			h, hp = varint(s, hp)
			cs, hp = varint(s, hp)
			rec.height, rec.cost = h / 4, cs * 7 / 100 * XY_STEPS -- lattice steps of running
		end
		if bits < 2 then
			if not finish then
				finish, fp = zigzag(s, fp)
				finish = finish + floor(key / 3)
			else
				local c = byte(s, cp)
				cp = cp + 1
				if c == 4 then
					local d
					d, ep = zigzag(s, ep)
					finish = finish + d
				elseif c > 0 then
					finish = across(tile, finish, c - 1)
				end
			end
			rec.finish = finish
		end
		rec.start, rec.edge = t, e
		rawset(fall, first + i - 1, setmetatable(rec, Derived))
	end
end

-- Each gate's side, lo and hi: the decoded rows, or S2's gate rows, which come first in a full tile's S2 and a far
-- copy's alike.
local function gateSpans(tile)
	if tile.gate then
		return tile.gate
	end
	local s, pos, rows = tile.s2, 1, {}
	for g = 1, tile.ngates do
		local head, n
		local row = {}
		head, pos = varint(s, pos)
		row.side = head % 4
		row.lo, pos = varint(s, pos)
		row.hi, pos = varint(s, pos)
		n, pos = varint(s, skip(s, pos, 2)) -- past z0 and z1
		pos = skip(s, pos, 3 * n)
		rows[g] = row
	end
	return rows
end

-- floor(sqrt(n)) for an integer n >= 0, corrected to exact where the double's root rounds across an integer
local function isqrt(n)
	local r = floor(math.sqrt(n))
	if r * r > n then
		r = r - 1
	elseif (r + 1) * (r + 1) <= n then
		r = r + 1
	end
	return r
end

-- Coding 1's floor under the cost of every edge between two placed nodes (mesh_sections.edge_bound): a gate is its span
-- on its side, an incoming its landing, in local steps; the bound is the centi-seconds of running the straight line
-- between their nearest points, floor(isqrt(400 * D2) / 21). A ledge node has no place here (nil).
local function nodePlaces(tile, kind, ref, incoming)
	local X0, X1, Y0, Y1, gates = {}, {}, {}, {}, gateSpans(tile)
	for n = 1, tile.nnodes do
		if kind[n] == 0 then
			local g = gates[ref[n] + 1]
			local line = XY_BIAS + (g.side % 2 == 1 and TILE_STEPS or 0)
			if g.side < 2 then
				X0[n], X1[n], Y0[n], Y1[n] = line, line, g.lo, g.hi
			else
				X0[n], X1[n], Y0[n], Y1[n] = g.lo, g.hi, line, line
			end
		elseif kind[n] == 3 then
			local inc = incoming[ref[n] + 1]
			X0[n], Y0[n] = inc.lx - tile.gx, inc.ly - tile.gy
			X1[n], Y1[n] = X0[n], Y0[n]
		end
	end
	return function(a, b)
		if not X0[a] or not X0[b] then
			return nil
		end
		local dx = max(0, X0[a] - X1[b], X0[b] - X1[a])
		local dy = max(0, Y0[a] - Y1[b], Y0[b] - Y1[a])
		return floor(isqrt(400 * (dx * dx + dy * dy)) / 21)
	end
end

-- S3's incoming list, nodes and edges (columns INC_TILE to EDGE_FLAG of s, from start[c]), which a full tile and a
-- far copy store alike: tile.incoming, tile.landingNode, tile.node and tile.ref by node, and the edges as CSR,
-- tile.first by from node and tile.to, tile.cost and tile.flag by edge.
local function graphTables(tile, s, start)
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
	-- coding 1 (mesh_sections.edge_order): a from node's run of edges between placed nodes, then its run with a ledge
	-- end; a run's first stores its excess over the bound (zigzag) or its cost, each later one its increment
	local bound = tile.coding == 1 and nodePlaces(tile, kind, ref, incoming)
	local runFrom, runPlaced, last = nil, nil, 0
	for i = 1, tile.nedges do
		local d, cs
		d, ap = varint(s, ap)
		from = from + d
		to[i], ap = varint(s, ap)
		local floorCs = bound and bound(from + 1, to[i] + 1)
		if bound and runFrom == from and runPlaced == (floorCs ~= nil) then
			cs, cp = varint(s, cp)
			last = last + cs
		elseif floorCs then
			last, cp = zigzag(s, cp)
		else
			last, cp = varint(s, cp)
		end
		runFrom, runPlaced = from, floorCs ~= nil
		cs = last + (floorCs or 0)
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
	assert(
		tp == start[INC_REF]
			and rp == start[INC_LAND]
			and lp == start[NODE_KIND]
			and kindAt + tile.nnodes + 1 == start[NODE_REF]
			and np2 == start[EDGE_ENDS]
			and ap == start[EDGE_COST]
			and cp == start[EDGE_FLAG]
			and flagAt + tile.nedges + 1 == start[EDGE_FLAG + 1],
		"S3 graph columns disagree"
	)
	tile.incoming, tile.landingNode = incoming, landingNode
	tile.node, tile.ref, tile.first, tile.to, tile.cost, tile.flag = kind, ref, first, to, cost, flag
end
MeshTile.graphTables, MeshTile.INC_TILE, MeshTile.EDGE_FLAG = graphTables, INC_TILE, EDGE_FLAG
MeshTile.COLUMNS, MeshTile.COLUMN = COLUMNS, { KEYS, COUNTS, FLAGS, FIRST, CODES, ESCAPES, FAR, LAND_DERIVED, DX, DY }

---Decodes S3: the incoming list, the gate graph (CSR by from node) and the reach arcs, with the step and fall records
---left in their link rows. tile.fall[f] (1-based) decodes record f's row when read and is weak: a record stays one
---table while a reader holds it, so a tile keeps no table a record. tile.incoming[i] is { row, col, f, finish, lx, ly
---}: record f (1-based) of tile (row, col) landing on triangle finish at (lx, ly) in global steps;
---tile.landingNode[RecordKey(key, f)] its node (0-based).
function MeshTile.Graph(tile)
	if tile.node then
		return tile
	elseif tile.far then
		return T.FarGraph(tile)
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
	if tile.coding == 1 then
		s, start = T.PlainRecords(tile, s, start)
	end
	-- link rows: each row's first record, first ledge edge key and its cursors into the per-record columns
	local nfalls, firstOf, keyOf, key, nextRec, r = tile.nfalls, {}, {}, 0, 1, 0
	local kp, np, codes, cur = start[KEYS], start[COUNTS], start[CODES], {}
	local fp, ep, hp, xp, yp = start[FIRST], start[ESCAPES], start[FAR], start[DX], start[DY]
	for c = 1, #CURSORS do
		cur[c] = {}
	end
	local cf, ce, ch, cx, cy, cc = cur[1], cur[2], cur[3], cur[4], cur[5], cur[6]
	while nextRec <= nfalls do
		local d, n
		d, kp = varint(s, kp)
		n, np = varint(s, np)
		key, r = key + d, r + 1
		firstOf[r], keyOf[r] = nextRec, key
		cf[r], ce[r], ch[r], cx[r], cy[r], cc[r] = fp, ep, hp, xp, yp, codes
		local points, ends = 0, 0
		for f = nextRec, nextRec + n - 1 do
			local bits = byte(s, start[LAND_DERIVED] + f - 1)
			points, ends = points + 1 - bits % 2, ends + (bits < 2 and 1 or 0)
		end
		xp, yp = skip(s, xp, points), skip(s, yp, points)
		if ends > 0 then
			fp = skip(s, fp, 1)
		end
		if floor(byte(s, start[FLAGS] + r - 1) / 2) ~= 5 then -- drow + 1 == 1 and dcol + 1 == 1 is a row in the tile
			hp = skip(s, hp, 2 * n)
		end
		for _ = 2, ends do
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
	graphTables(tile, T.GraphSource(tile, s, start))
	-- reach arcs (4.5) over vertices 1 .. ncomp + nnodes, sorted by from: arcFirst[v] .. arcFirst[v + 1] - 1 are v's
	-- arcs out, and backFirst[v] .. backFirst[v + 1] - 1 index (in backArc) its arcs in
	local nverts, narcs, from = tile.ncomp + tile.nnodes, tile.narcs, 0
	local arcFrom, arcTo, arcFalls, arcFirst, backFirst, backArc, into = {}, {}, {}, {}, {}, {}, {}
	for v = 1, nverts do
		into[v] = 0
	end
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
	assert(vp == start[ARC_FLAG] and arcFlagAt + narcs + 1 == start[ARC_FLAG + 1], "S3 arc columns disagree")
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
	tile.fall, tile.s3 = fall, nil
	return tile
end
