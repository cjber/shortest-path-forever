---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- Walking mesh tiles, section S3 (docs/nav-format.md): falls and the gate graph. Each decodes on first use, after
-- Routing/MeshGates.lua's S2.
---@class SPFMeshTile
local MeshTile = ns.MeshTile
local T = MeshTile

local byte, floor, min, max = string.byte, math.floor, math.min, math.max
local char, concat = string.char, table.concat
local varint, zigzag, Check = T.varint, T.zigzag, T.Check
local wordAt, width, Packer = T.wordAt, T.width, T.Packer
local across, cornerOf = T.across, T.cornerOf
local OPEN, XY_STEPS, TILE_STEPS, XY_BIAS = T.OPEN, T.STEPS, T.TILE_STEPS, T.XY_BIAS

-- S3: falls and the gate graph --------------------------------------------------------------------------------------

-- A record of another tile by that tile's key and the record's index: the key of tile.landingNode.
local RECORDS = 2 ^ 24
T.RECORDS = RECORDS

---The key in tile.landingNode of record f (1-based) of tile `key` (row * MeshTile.ROW + col).
function MeshTile.RecordKey(key, f)
	return key * RECORDS + f
end

-- The cost of a swum step against a run one: the rate of liquid ground (triangle class 2 and up) when the player swims,
-- which the router (Routing/MeshPath.lua) searches by and the bake costs the swim edges at (MeshTile.Edges).
T.SWIM = 3.0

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
-- leaving that edge starts unless its record stores another ledge (mesh_in.ledge_point).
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
T.REACH = REACH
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

-- Buffers the landing derive reuses (one runs at a time, and it yields only between candidates): a tile's derive
-- meets every triangle near a ledge, and a table each would make one long edge's derive a GC pause.
local nqx, nqy, nds = {}, {}, {}
local cOut, cPx, cPy, cNX, cNY, cD, cNear, cTm = {}, {}, {}, {}, {}, {}, {}, {}
local CX, CY, CZ = {}, {}, {}
-- landingTriangle's own corners and candidate lists, reused: it runs once per derived record and keeps none of them
local LX, LY, LZ, LU, LZS, LDS = {}, {}, {}, {}, {}, {}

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
	local qx, qy, ds = nqx, nqy, nds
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
	local out, past = cOut, false
	for k = 1, 3 do
		out[k] = (by - ay) * (X[k] - ax) - (bx - ax) * (Y[k] - ay)
		past = past or out[k] > 0
	end
	if not past then
		return nil
	end
	local px, py, n = cPx, cPy, 0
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
	local NX, NY, D = cNX, cNY, cD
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
	local near, tm, m = cNear, cTm, 0
	for i = 1, 2 * n + 2 do
		if D[i] <= lo + EPS then
			m = m + 1
			near[m], tm[m] = i, (NX[i] - mx) * (NX[i] - mx) + (NY[i] - my) * (NY[i] - my)
		end
	end
	local i = near[least(tm, m)]
	return NX[i], NY[i], D[i]
end

-- Triangle u's corners in the tile's own frame, into X, Y, Z or new tables.
local function localCorners(tile, u, X, Y, Z)
	local a, b, c = T.corners(tile, u)
	X, Y, Z = X or {}, Y or {}, Z or {}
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
	local X, Y, Z = localCorners(tile, t, LX, LY, LZ)
	local i, j = e + 1, (e + 1) % 3 + 1
	local ax, ay, bx, by = X[i], Y[i], X[j], Y[j]
	local mx, my, mz = (ax + bx) / 2, (ay + by) / 2, (Z[i] + Z[j]) / 2
	local U, ZS, DS, n = LU, LZS, LDS, 0
	-- A long edge's box holds many triangles: one wholly farther than REACH from the edge's line, or past either end
	-- along it, has no contact within reach, and is passed over before contactOn. The bound is widened by a margin
	-- far over the rounding of its few operations, so it drops only what contactOn would drop.
	local ex, ey = bx - ax, by - ay
	local len2 = ex * ex + ey * ey
	local far = (REACH + 1e-6) * math.sqrt(len2)
	T.Near(tile, min(ax, bx) - REACH, min(ay, by) - REACH, max(ax, bx) + REACH, max(ay, by) + REACH, function(u)
		-- a long edge's box meets thousands of triangles: no count of them bounds a slice
		Check()
		localCorners(tile, u, CX, CY, CZ)
		local o1 = ey * (CX[1] - ax) - ex * (CY[1] - ay)
		local o2 = ey * (CX[2] - ax) - ex * (CY[2] - ay)
		local o3 = ey * (CX[3] - ax) - ex * (CY[3] - ay)
		if min(o1, o2, o3) > far then
			return
		end
		local s1 = ex * (CX[1] - ax) + ey * (CY[1] - ay)
		local s2 = ex * (CX[2] - ax) + ey * (CY[2] - ay)
		local s3 = ex * (CX[3] - ax) + ey * (CY[3] - ay)
		if max(s1, s2, s3) < -far or min(s1, s2, s3) > len2 + far then
			return
		end
		-- the contact lies in the triangle, so its height lies within the corners': one wholly above a step over the
		-- midpoint, or wholly on the wrong side of a step below it for the record's kind, is passed over too
		local zlo, zhi = min(CZ[1], CZ[2], CZ[3]), max(CZ[1], CZ[2], CZ[3])
		if
			zlo > mz + STEP_UP + 1e-6
			or (step and zhi < mz - STEP_UP - 1e-6)
			or (not step and zlo > mz - STEP_UP + 1e-6)
		then
			return
		end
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

-- What a record derives from the tile's geometry on first read: the ledge (qx, qy), the ledge point of its edge plus
-- the record's stored ledge delta (ldx, ldy), and
-- the landing (lx, ly), the ledge plus the stored delta or else landingPoint's, in global steps; for a record within
-- the tile also both ends' plane heights (qz, lz, yards), the height it falls and its cost in steps of running: the
-- walk from ledge to landing, and for a fall the time it falls at the client's gravity, run (player.drop_cost).
local function readOf(tile)
	local read = tile.read
	if not read then
		read = { finish = {}, dx = {}, dy = {} }
		tile.read, tile.readBytes = read, tile.readBytes or 0
	end
	return read
end
-- rec's landing triangle, derived when the bake left it to the runtime; true when it derived one
local function landing(rec, allowMissing)
	if rawget(rec, "finish") then
		return false
	end
	-- The bake marks a landing derived only where its own rule finds this triangle (mesh_landing.py), so none here
	-- means baker and runtime disagree: fail naming the record, before reading finish re-enters this function.
	local tile = rec.tile
	local finish = landingTriangle(tile, rec.start, rec.edge, rec.step)
	if not finish then
		if allowMissing then
			return nil
		end
		local what = rec.step and "step" or "fall"
		local msg = "mesh tile %d_%d: no landing for the derived %s from triangle %d edge %d"
		error(msg:format(tile.row, tile.col, what, rec.start, rec.edge))
	end
	rec.finish, readOf(tile).finish[rec.index] = finish, finish
	return true
end
local function derive(rec)
	local tile = rec.tile
	local qx, qy = ledgePoint(tile, rec.start, rec.edge)
	qx, qy = qx + (rawget(rec, "ldx") or 0), qy + (rawget(rec, "ldy") or 0)
	local read = readOf(tile)
	local kept = landing(rec)
	if not rawget(rec, "dx") then
		local lx, ly = landingPoint(tile, rec.start, rec.edge, rec.finish)
		rec.dx, rec.dy = lx - qx, ly - qy
		read.dx[rec.index], read.dy[rec.index], kept = rec.dx, rec.dy, true
	end
	rec.qx, rec.qy, rec.lx, rec.ly = qx, qy, qx + rec.dx, qy + rec.dy
	if rec.here then
		local qz, lz = T.Height(tile, rec.start, qx, qy), T.Height(tile, rec.finish, rec.lx, rec.ly)
		local run = math.sqrt(rec.dx * rec.dx + rec.dy * rec.dy)
		rec.qz, rec.lz, rec.height = qz, lz, qz - lz
		rec.cost = rec.step and run or run + RUN * math.sqrt(2 * (qz - lz) / GRAVITY) * XY_STEPS
	end
	-- What it derived is kept with the tile by record (tile.read), as tile.fall holds records weakly: a record nothing
	-- reads is freed, and one a search comes back to takes its landing (a search of the ledge's neighbourhood) from
	-- there. The rest is plain arithmetic on the record's triangles, done again. Three numbers a record, against a
	-- record table of some twenty fields, so a search that reads every record of a tile keeps a few MB, not its
	-- records.
	if kept then
		tile.readBytes = tile.readBytes + 3 * 40
		T.Grew(tile)
	end
end

-- The S3 columns in stored order (docs/nav-format.md 4.4, mesh_sections.S3_COLUMNS), each after its byte length.
local KEYS, COUNTS, FLAGS, FIRST, CODES, ESCAPES, FAR, LAND_DERIVED, DX, DY = 1, 2, 3, 4, 5, 6, 7, 8, 9, 10
local INC_TILE, INC_REF, INC_LAND, NODE_KIND, NODE_REF = 11, 12, 13, 14, 15
local EDGE_ENDS, EDGE_COST, EDGE_FLAG, ARC_ENDS, ARC_FLAG = 16, 17, 18, 19, 20
local COLUMNS = 20
local FAR_COLUMNS = EDGE_FLAG - INC_TILE + 1 + 3 -- graph columns plus the three ledge columns

local function encodeVarint(n)
	if n < 128 then
		return char(n)
	end
	return char(n % 128 + 128) .. encodeVarint(floor(n / 128))
end

-- Far-group field layout (docs/nav-format.md 3): index the field lengths once per inflated group.
function MeshTile.FarFieldOffsets(data, slots)
	local offsets, pos, bodyOffset = {}, 2, 0
	for i = 1, slots * (3 + FAR_COLUMNS) do
		local len
		len, pos = varint(data, pos)
		offsets[i] = bodyOffset
		bodyOffset = bodyOffset + len
	end
	offsets[#offsets + 1] = bodyOffset
	for i = 1, #offsets do
		offsets[i] = offsets[i] + pos
	end
	return offsets
end

local function farField(group, fields, i)
	return group:sub(fields[i], fields[i + 1] - 1)
end

---Rebuild the requested far tile blob from its fields in the cached group.
function MeshTile.TransposedFarTile(group, fields, slots, slot)
	local i = slot + 1
	local prefix = farField(group, fields, i)
	if #prefix == 0 then
		return nil
	end
	local s1, s2 = farField(group, fields, i + slots), farField(group, fields, i + 2 * slots)
	local sizes, columns = {}, {}
	for col = 1, FAR_COLUMNS do
		local value = farField(group, fields, i + (col + 2) * slots)
		sizes[col], columns[col] = encodeVarint(#value), value
	end
	local s3 = concat(sizes) .. concat(columns)
	local counts = prefix:sub(12)
	return prefix:sub(1, 11)
		.. encodeVarint(#counts)
		.. encodeVarint(#s1)
		.. encodeVarint(#s2)
		.. encodeVarint(#s3)
		.. counts
		.. s1
		.. s2
		.. s3
end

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
-- derive: bit 0 its landing point, bit 1 its landing triangle; bit 2 says it stores its ledge, as a delta from its
-- edge's ledge point ahead of the landing's. The first stored triangle is FIRST, each later one a
-- code from the one stored before it.
local function decodeRow(tile, s, start, r, n, key, first, at, fall)
	local flags = byte(s, start[FLAGS] + r - 1)
	local step, drow, dcol = flags % 2 == 1, floor(flags / 2) % 4 - 1, floor(flags / 8) % 4 - 1
	local here = drow == 0 and dcol == 0
	---@type integer?, integer?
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
		if bits >= 4 then
			rec.ldx, xp = zigzag(s, xp)
			rec.ldy, yp = zigzag(s, yp)
			bits = bits - 4
		end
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
		local g, read = first + i - 1, tile.read
		if read and read.finish[g] then
			rec.finish = read.finish[g]
		end
		if read and read.dx[g] then
			rec.dx, rec.dy = read.dx[g], read.dy[g]
		end
		rec.start, rec.edge, rec.index = t, e, g
		fall[g] = rec
		Check()
	end
end

-- Each gate's side, lo and hi: the decoded rows, the far copy's where the pack moved them there (gatesFar), or S2's
-- gate rows, which come first in a full tile's S2 and a far copy's alike.
local function gateSpans(tile)
	if tile.gate then
		return tile.gate
	elseif tile.gatesFar then
		return T.FarGates(tile)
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
-- between their nearest points, floor(isqrt(400 * D2) / 21). A ledge node has no place (nil). Returns the places,
-- { X0, X1, Y0, Y1 } by node (1-based), which `bound` reads.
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
	return { X0, X1, Y0, Y1 }
end

-- The bound under the cost of an edge from node a to node b (1-based) of `places` (nodePlaces), or nil.
local function bound(places, a, b)
	local X0, X1, Y0, Y1 = places[1], places[2], places[3], places[4]
	if not X0[a] or not X0[b] then
		return nil
	end
	local dx = max(0, X0[a] - X1[b], X0[b] - X1[a])
	local dy = max(0, Y0[a] - Y1[b], Y0[b] - Y1[a])
	return floor(isqrt(400 * (dx * dx + dy * dy)) / 21)
end

-- Decodes the edges from node `from` (0-based) of the S3 edge columns of s, its first at edge index i and column
-- positions ap and cp, k of them, into to, cost and flag (1 .. k). Coding 1 (mesh_sections.edge_order): a from node's
-- run of edges between placed nodes, then its run with a ledge end; a run's first stores its excess over the bound
-- (zigzag) or its cost, each later one its increment. Returns the positions after them.
local function decodeEdges(s, from, i, k, ap, cp, flagAt, places, to, cost, flag)
	local runPlaced, last = nil, 0
	for j = 1, k do
		local _, cs
		_, ap = varint(s, ap)
		to[j], ap = varint(s, ap)
		local floorCs = places and bound(places, from + 1, to[j] + 1)
		if places and j > 1 and runPlaced == (floorCs ~= nil) then
			cs, cp = varint(s, cp)
			last = last + cs
		elseif floorCs then
			last, cp = zigzag(s, cp)
		else
			last, cp = varint(s, cp)
		end
		runPlaced = floorCs ~= nil
		cost[j] = (last + (floorCs or 0)) * 7 / 100 * XY_STEPS
		flag[j] = byte(s, flagAt + i + j - 1)
	end
	return ap, cp
end

-- Edges i .. last of the S3 edge columns of s, from column positions ap and cp, sorted by from node (0-based) from 0,
-- as CSR: node n's run from edge first[n + 1] to first[n + 2] - 1, its ends from column position at[n + 1] and its
-- costs from costAt[n + 1], decoded when read (MeshTile.Edges). Returns those and the positions after the edges.
local function csr(s, ap, cp, i, last, nnodes)
	local first, at, costAt, from = {}, {}, {}, 0
	while i <= last do
		local d = varint(s, ap)
		from = from + d
		-- the run of `from`: up to the next edge whose from delta (a one-byte varint when 0) is not 0; each edge holds
		-- two varints in the ends column and one in the costs
		local k, p = 1, skip(s, ap, 2)
		while i + k <= last and byte(s, p) == 0 do
			k, p = k + 1, skip(s, p, 2)
		end
		first[from + 1], at[from + 1], costAt[from + 1] = i, ap, cp
		ap, cp, i = p, skip(s, cp, k), i + k
		if i % 64 < k then
			Check()
		end
	end
	local nextFirst = last + 1
	for n = nnodes, 1, -1 do
		first[n] = first[n] or nextFirst
		nextFirst = first[n]
	end
	first[nnodes + 1] = last + 1
	return first, at, costAt, ap, cp
end

-- S3's incoming list, nodes and edges (columns INC_TILE to EDGE_FLAG of s, from start[c]), which a full tile and a
-- far copy store alike: tile.incoming, tile.landingNode, tile.node and tile.ref by node, and the edges as CSR,
-- tile.first by from node, left packed in s (tile.edges) and read through MeshTile.Edges. A dense tile has hundreds of
-- edges a node, so tables by edge would hold tens of MB where the packed columns hold a few hundred KB. A tile with
-- swim edges stores them after the edges in the same columns, their from deltas starting again at node 0:
-- tile.swimFirst and tile.swimEdges, nil on a tile without them.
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
			landingNode[MeshTile.RecordKey(inc.row * MeshTile.ROW + inc.col, inc.f)] = n - 1
		end
	end
	-- the edges, then the swim edges (Edges), the swim count being what the flag column holds past tile.nedges
	local ap, cp, flagAt = start[EDGE_ENDS], start[EDGE_COST], start[EDGE_FLAG] - 1
	local places = tile.coding == 1 and nodePlaces(tile, kind, ref, incoming) or false
	local nall = start[EDGE_FLAG + 1] - start[EDGE_FLAG]
	local first, edgeAt, costAt, swimFirst, swimAt, swimCostAt
	first, edgeAt, costAt, ap, cp = csr(s, ap, cp, 1, tile.nedges, tile.nnodes)
	if nall > tile.nedges then
		swimFirst, swimAt, swimCostAt, ap, cp = csr(s, ap, cp, tile.nedges + 1, nall, tile.nnodes)
	end
	assert(
		tp == start[INC_REF]
			and rp == start[INC_LAND]
			and lp == start[NODE_KIND]
			and kindAt + tile.nnodes + 1 == start[NODE_REF]
			and np2 == start[EDGE_ENDS]
			and ap == start[EDGE_COST]
			and cp == start[EDGE_FLAG]
			and nall >= tile.nedges,
		"S3 graph columns disagree"
	)
	tile.incoming, tile.landingNode = incoming, landingNode
	tile.node, tile.ref, tile.first = kind, ref, first
	tile.edges = { s = s, at = edgeAt, costAt = costAt, flagAt = flagAt, places = places }
	tile.swimFirst = swimFirst
	tile.swimEdges = swimFirst and { s = s, at = swimAt, costAt = swimCostAt, flagAt = flagAt, places = places }
end

---The edges out of node n (0-based) of a tile whose graph is decoded (Graph): their count k, with their ends in
---to[1 .. k], their costs (lattice steps of running) in cost and their flags in flag, the caller's tables, which it
---reuses. The graph stays packed in S3 and a node's edges decode when read, so a tile holds a few numbers per node.
---With `swim` the edges are the swim set: the same graph costed by a swimmer, each liquid polygon's steps at
---MeshTile.SWIM (Routing/Mesh.lua run() under opts.rate, which bends at shore vertices and splits a walk where the
---rate changes). Only a tile where some swum cost differs from its plain cost stores them (tile.swimEdges, nil
---elsewhere); on any other tile the plain edges are the swimmer's, so `swim` reads those.
function MeshTile.Edges(tile, n, to, cost, flag, swim)
	local first, e = tile.first, tile.edges
	if swim and tile.swimEdges then
		first, e = tile.swimFirst, tile.swimEdges
	end
	local i = first[n + 1]
	local k = first[n + 2] - i
	if k > 0 then
		decodeEdges(e.s, n, i, k, e.at[n + 1], e.costAt[n + 1], e.flagAt, e.places, to, cost, flag)
	end
	return k
end
MeshTile.graphTables, MeshTile.INC_TILE, MeshTile.EDGE_FLAG = graphTables, INC_TILE, EDGE_FLAG
MeshTile.COLUMNS, MeshTile.COLUMN = COLUMNS, { KEYS, COUNTS, FLAGS, FIRST, CODES, ESCAPES, FAR, LAND_DERIVED, DX, DY }

---Decodes S3's step and fall records, left in their link rows: MeshTile.Row(tile, f) (1-based) decodes record f's row
---into tile.fall, where its row's records stay with the tile, counted as kept (`readBytes`) when decoded. A walk reads
---the records alone; the gate graph (Graph) is the corridor's. tile.s3 becomes the plain S3 and
---tile.s3start its column starts.
function MeshTile.Records(tile)
	if tile.fall then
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
			local moved = bits >= 4 and 1 or 0 -- a stored ledge's delta (bit 2), in the same columns
			bits = bits % 4
			points, ends = points + 1 - bits % 2 + moved, ends + (bits < 2 and 1 or 0)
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
		if r % 64 == 0 then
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
	local records, nrows = s, r
	local fw, kw, ow = width(nfalls), width(tile.nt * 3), width(start[INC_TILE])
	local packer = Packer()
	for q = 1, nrows do
		packer.put(firstOf[q], fw)
		packer.put(keyOf[q], kw)
		for c = 1, #CURSORS do
			packer.put(cur[c][q], ow)
		end
	end
	local rows = packer.done()
	local stride = fw + kw + #CURSORS * ow
	-- the S3 it reads is tile.s3, counted there
	-- decoded rows stay with the tile (freed with it): a warm plan reads them again
	local fall = setmetatable({}, { held = rows })
	-- Decodes the row holding record f. A plain call, not a metamethod, so it and a derive may yield (Check).
	tile.decodeRow = function(f)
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
			fall[g] = rec
		end
		tile.readBytes = (tile.readBytes or 0) + T.Weigh(row, tile)
		return row[f]
	end
	-- Calls fn(f, t) with each record's start triangle, read from the row keys and the outline walk alone: an index
	-- over every record (FallFrom) builds no record tables.
	tile.eachStart = function(fn)
		for q = 0, nrows - 1 do
			local o = q * stride + 1
			local first, k = wordAt(rows, o, fw), wordAt(rows, o + fw, kw)
			local nxt = q + 1 < nrows and wordAt(rows, o + stride, fw) or nfalls + 1
			---@type integer?, integer?
			local t, e = floor(k / 3), k % 3
			for f = first, nxt - 1 do
				if f > first then
					t, e = outlineNext(tile, t, e)
				end
				fn(f, t)
			end
			Check()
		end
	end
	tile.fall, tile.s3, tile.s3start = fall, s, start
	return T.Grew(tile)
end

---Record f (1-based) of a tile whose Records are read, decoded but not derived: its start, edge, step, row, col and
---here, and what its row stores. A far copy's records are whole.
function MeshTile.Row(tile, f)
	return tile.fall[f] or tile.decodeRow(f)
end

---The landing for a reachability probe, or nil if geometry cannot resolve it.
function MeshTile.ProbeFinish(rec)
	return rawget(rec, "finish") or landingTriangle(rec.tile, rec.start, rec.edge, rec.step)
end

---Record f's landing triangle, derived alone when the bake left it to the runtime: an index over every landing
---(LandInto) reads no ledge or landing points. With allowMissing it returns nil for an unresolvable derived record.
function MeshTile.Finish(tile, f, allowMissing)
	local rec = T.Row(tile, f)
	if landing(rec, allowMissing) then
		tile.readBytes = tile.readBytes + 40
		T.Grew(tile)
	end
	return rawget(rec, "finish")
end

---Record f's ledge in global steps, without its landing: a search bounds a fall by it before deriving the landing.
function MeshTile.Ledge(tile, f)
	local rec = T.Row(tile, f)
	if rec.qx then
		return rec.qx, rec.qy
	end
	local qx, qy = ledgePoint(tile, rec.start, rec.edge)
	return qx + (rawget(rec, "ldx") or 0), qy + (rawget(rec, "ldy") or 0)
end

---Record f with what it derives from the tile's geometry (`derive`): its ledge and landing, and within the tile their
---heights and its cost. Reading a landing may search the ledge's neighbourhood, so a slice can yield inside it.
function MeshTile.Record(tile, f)
	local rec = T.Row(tile, f)
	if rec.qx == nil then
		derive(rec)
	end
	return rec
end

---Validates the packed reach arcs (nav-format 4.5), streaming them to emit when requested.
function MeshTile.ReadReachArcs(tile, emit)
	local s, start = tile.s3, tile.s3start
	local nverts, narcs, from = tile.ncomp + tile.nnodes, tile.narcs, 0
	local vp, arcFlagAt = start[ARC_ENDS], start[ARC_FLAG] - 1
	local sourceEnd, targetAt
	if tile.arcPacked then
		local sourceLength
		sourceLength, vp = varint(s, vp)
		sourceEnd = vp + sourceLength
		targetAt = sourceEnd
	end
	for k = 1, narcs do
		local delta, to
		delta, vp = varint(s, vp)
		if targetAt then
			to, targetAt = varint(s, targetAt)
		else
			to, vp = varint(s, vp)
		end
		if to < 1 or to > nverts then
			error("S3 arc vertex out of bounds")
		end
		if emit then
			from = from + delta
			emit(from, to, byte(s, arcFlagAt + k) % 2 == 1)
		end
	end
	assert(
		(not sourceEnd or vp == sourceEnd)
			and (targetAt or vp) == start[ARC_FLAG]
			and arcFlagAt + narcs + 1 == start[ARC_FLAG + 1],
		"S3 arc columns disagree"
	)
end

---Decodes the rest of S3 (Records first): the incoming list, the gate graph (CSR by from node) and the reach arcs,
---which the corridor reads (Routing/MeshCorridor.lua). tile.incoming[i] is { row, col, f, finish, lx, ly }: record f
---(1-based) of tile (row, col) landing on triangle finish at (lx, ly) in global steps; tile.landingNode[RecordKey(key,
---f)] its node (0-based).
function MeshTile.Graph(tile)
	if tile.node then
		return tile
	elseif tile.far then
		return T.FarGraph(tile)
	end
	MeshTile.Records(tile)
	local s, start = tile.s3, tile.s3start
	graphTables(tile, T.GraphSource(tile, s, start))
	MeshTile.ReadReachArcs(tile)
	return T.Grew(tile)
end
