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
local across, cornerOf, class, piece, polyOf = T.across, T.cornerOf, T.class, T.piece, T.polyOf
local OPEN, CORNER, XY_STEPS, TILE_STEPS, XY_BIAS = T.OPEN, T.CORNER, T.STEPS, T.TILE_STEPS, T.XY_BIAS
local BORDER_TOLERANCE, SEAM_OVERLAP = T.BORDER_TOLERANCE, T.SEAM_OVERLAP
local RISE = T.STEP_UP * 2 -- the player's step in stored heights, two a yard (mesh_in.py STEP_UP * Z_STEPS)

-- S2: gates and joins -----------------------------------------------------------------------------------------------

---Decodes S2: the gate rows (side, floor, lo, hi, z0, z1 and peers) and the joins, keyed by triangle edge.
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
	-- joins: edge keys t * 3 + e, key_a as a delta on the previous join's, then key_b - key_a. Each is held both ways,
	-- sorted by key and then by stream order, as two strings of words: joinKey (the key) and joinTo (the key it meets).
	local n, order, to, ka = tile.njoins * 2, {}, {}, 0
	for j = 1, tile.njoins do
		local d, gap
		d, pos = varint(s, pos)
		gap, pos = varint(s, pos)
		ka = ka + d
		local kb = ka + gap
		order[j * 2 - 1], to[j * 2 - 1] = ka * n + j * 2 - 2, kb
		order[j * 2], to[j * 2] = kb * n + j * 2 - 1, ka
	end
	table.sort(order)
	local jw, keys, tos = width(tile.nt * 3), Packer(), Packer()
	for i = 1, n do
		local k = order[i]
		keys.put(floor(k / n), jw)
		tos.put(to[k % n + 1], jw)
	end
	-- portals: rows in stream order, which is by ledge key, packed as (ledge key, landing key, flags), and the row
	-- indexes sorted by landing key. An edge pair is stored once, so a crossing has one row: a pair stored both ways
	-- would cross each step twice, and the search would fork at every one.
	local np, rows, lands, landOf, lk = tile.nportals, Packer(), {}, {}, 0
	for p = 1, np do
		local d, kb
		d, pos = varint(s, pos)
		lk = lk + d
		rows.put(lk, jw)
		kb, pos = varint(s, pos)
		rows.put(kb, jw)
		rows.u8(byte(s, pos))
		pos = pos + 1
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
	table.sort(lands)
	local iw, into = width(np), Packer()
	for i = 1, np do
		into.put(lands[i] % np, iw)
	end
	tile.portalRows, tile.portalInto, tile.portalWidth = rows.done(), into.done(), iw
	tile.gate, tile.joinKey, tile.joinTo, tile.jw, tile.s2 = gate, keys.done(), tos.done(), jw, nil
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

-- Step and fall record f's fields from its bytes at pos of the records string (docs/nav-format.md S3).
local function record(tile, s, pos)
	local kc = byte(s, pos)
	local rec = { jump = kc % 2 == 1, class = floor(kc / 2) % 4, step = floor(kc / 8) % 2 == 1 }
	local lx, ly, drow, dcol, ex, ey, h, cs
	rec.start, pos = varint(s, pos + 1)
	lx, pos = varint(s, pos)
	ly, pos = varint(s, pos)
	drow, pos = zigzag(s, pos)
	dcol, pos = zigzag(s, pos)
	rec.finish, pos = varint(s, pos)
	ex, pos = varint(s, pos)
	ey, pos = varint(s, pos)
	h, pos = varint(s, pos)
	cs = varint(s, pos)
	-- the landing tile, and both ends in global steps (Mesh.FallEnds adds their heights)
	rec.row, rec.col, rec.here = tile.row + drow, tile.col + dcol, drow == 0 and dcol == 0
	rec.qx, rec.qy = tile.gx + lx, tile.gy + ly
	rec.lx = (31 - rec.row) * TILE_STEPS - XY_BIAS + ex
	rec.ly = (31 - rec.col) * TILE_STEPS - XY_BIAS + ey
	rec.height, rec.cost = h / 4, cs * 7 / 100 * XY_STEPS -- lattice steps of running
	return rec
end

-- Fields after a record's kind byte: start, lx, ly, drow, dcol, finish, ex, ey, height, cost, each one varint.
local RECORD_VARINTS = 10

---Decodes S3: the incoming list, the gate graph (CSR by from node) and the reach arcs, with the step and fall records
---left in their bytes. tile.fall[f] (1-based) decodes record f when read and is weak: a record stays one table while a
---reader holds it, so a tile keeps no table a record. tile.incoming[i] is { row, col, f, finish, lx, ly }: record f
---(1-based) of tile (row, col) landing on triangle finish at (lx, ly) in global steps; tile.landingNode[RecordKey(key,
---f)] its node (0-based).
function MeshTile.Graph(tile)
	if tile.node then
		return tile
	end
	local s, pos = tile.s3, 1
	local at = {}
	for f = 1, tile.nfalls do
		at[f] = pos - 1
		pos = pos + 1
		for _ = 1, RECORD_VARINTS do
			_, pos = varint(s, pos)
		end
		if f % 4096 == 0 then
			Check()
		end
	end
	assert(pos - 1 < 2 ^ 24, "a records string too long for 3-byte offsets")
	local records, ow = s:sub(1, pos - 1), width(pos - 1)
	local offsets = Packer()
	for f = 1, tile.nfalls do
		offsets.put(at[f], ow)
	end
	offsets = offsets.done()
	local nfalls = tile.nfalls
	local fall = setmetatable({}, {
		__mode = "v",
		__index = function(fall, f)
			if f >= 1 and f <= nfalls then
				local rec = record(tile, records, wordAt(offsets, (f - 1) * ow + 1, ow) + 1)
				rawset(fall, f, rec)
				return rec
			end
		end,
	})
	local incoming = {}
	for i = 1, tile.nincoming do
		local drow, dcol, f, ex, ey
		local inc = {}
		drow, pos = zigzag(s, pos)
		dcol, pos = zigzag(s, pos)
		f, pos = varint(s, pos)
		inc.finish, pos = varint(s, pos)
		ex, pos = varint(s, pos)
		ey, pos = varint(s, pos)
		inc.row, inc.col, inc.f = tile.row + drow, tile.col + dcol, f + 1
		inc.lx, inc.ly = tile.gx + ex, tile.gy + ey
		incoming[i] = inc
	end
	local kind, ref, landingNode = {}, {}, {}
	for n = 1, tile.nnodes do
		kind[n] = byte(s, pos)
		ref[n], pos = varint(s, pos + 1)
		if kind[n] == 3 then
			local inc = incoming[ref[n] + 1]
			landingNode[MeshTile.RecordKey(inc.row * 100 + inc.col, inc.f)] = n - 1
		end
	end
	local first, to, cost, flag = {}, {}, {}, {}
	local from = 0
	for i = 1, tile.nedges do
		local d
		d, pos = varint(s, pos)
		from = from + d
		to[i], pos = varint(s, pos)
		local cs
		cs, pos = varint(s, pos)
		cost[i] = cs * 7 / 100 * XY_STEPS
		flag[i] = byte(s, pos)
		pos = pos + 1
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
	for k = 1, narcs do
		local d
		d, pos = varint(s, pos)
		from = from + d
		arcFrom[k] = from
		arcTo[k], pos = varint(s, pos)
		arcFalls[k] = byte(s, pos) % 2 == 1
		pos = pos + 1
		into[arcTo[k]] = into[arcTo[k]] + 1
	end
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
