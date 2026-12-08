---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- Walking mesh tiles, section S2 (docs/nav-format.md): gate rows, joins and the border edges each gate binds. Each
-- decodes on first use, after Routing/MeshGeometry.lua's S1.
---@class SPFMeshTile
local MeshTile = ns.MeshTile
local T = MeshTile

local byte, concat, floor, min, max = string.byte, table.concat, math.floor, math.min, math.max
local varint, u16, onLine, Check = T.varint, T.u16, T.onLine, T.Check
local wordAt, word, width, Packer = T.wordAt, T.word, T.width, T.Packer
local cornerOf, class, piece = T.cornerOf, T.class, T.piece
local CORNER, TILE_STEPS, XY_BIAS = T.CORNER, T.TILE_STEPS, T.XY_BIAS
local BORDER_TOLERANCE, SEAM_OVERLAP = T.BORDER_TOLERANCE, T.SEAM_OVERLAP
local RISE = T.STEP_UP * 2 -- the player's step in stored heights, two a yard (mesh_in.py STEP_UP * Z_STEPS)

-- S2: gates and joins -----------------------------------------------------------------------------------------------

-- tests/mesh_build.lua writes built tiles' portals with these

---The gate rows of a tile whose S2 holds only its portals (gatesFar, docs/nav-format.md 4.7): its far copy's, decoded
---once and shared, as nothing changes a decoded row.
function MeshTile.FarGates(tile)
	local far = T.GetFar(floor(tile.id / T.MAP), tile.row, tile.col)
	if not far then
		error(string.format("mesh tile %d_%d keeps its gate rows in a far copy the pack lacks", tile.row, tile.col))
	end
	return MeshTile.Gates(far).gate
end

---Decodes S2: the gate rows (side, floor, lo, hi, z0, z1 and peers), or the far copy's when the pack moved them there
---(gatesFar), and the portals. The joins are derived with S1 (Routing/MeshGeometry.lua).
function MeshTile.Gates(tile)
	if tile.gate then
		return tile
	end
	local s, pos = tile.s2, 1
	local gate = tile.gatesFar and MeshTile.FarGates(tile) or {}
	for g = 1, tile.gatesFar and 0 or tile.ngates do
		local head
		head, pos = varint(s, pos)
		local row = {
			side = head % 4,
			floor = floor(head / (tile.gateDirections and 16 or 4)),
			direction = tile.gateDirections and floor(head / 4) % 4 or 0,
			peers = {},
		}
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
		if g % 32 == 0 then
			Check()
		end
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
	return MeshTile.Grew(tile)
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

-- The three key lookups run on every wall edge a search expands, so each tile keeps the answers it has given: a
-- lazy memo of edge key -> first * 65536 + count, at most one entry per key a search touched.
for _, name in ipairs({ "Joined", "Portals", "PortalsInto" }) do
	local raw, field = MeshTile[name], "memo" .. name
	MeshTile[name] = function(tile, k)
		local m = tile[field]
		if not m then
			m = {}
			tile[field] = m
		end
		local v = m[k]
		if not v then
			local first, n = raw(tile, k)
			v = first * 65536 + n
			m[k] = v
			tile.readBytes = (tile.readBytes or 0) + 40
		end
		return floor(v / 65536), v % 65536
	end
end

function MeshTile.PortalInto(tile, i)
	return word(tile.portalInto, tile.portalWidth, i)
end

---Portal row p (0-based) as a table: ledge and land (edge keys), both (walkable both ways), and the ends of the two
---edges { x, y, v }, global steps and the vertex: [1] and [2] the ledge's, [3] and [4] the landing's. A row stays with
---the tile once read, its bytes counted as kept (`readBytes`).
---@return { ledge: integer, land: integer, both: boolean, [integer]: { x: integer, y: integer, v: integer } }
function MeshTile.Portal(tile, p)
	local cache = tile.portal
	if not cache then
		cache = {}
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
		tile.readBytes = (tile.readBytes or 0) + 40 + MeshTile.Weigh(row, tile)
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

---Where the gate graph measures gate g from (needs Bind): its midpoint along the border, or the global position `at`
---along it, moved onto the nearest of its bound edges, { t, x, y, z } in global steps and yards; nil for a gate that
---binds no edge.
function MeshTile.GatePoint(tile, g, at)
	local edges = tile.gateEdges[g]
	if not edges then
		return nil
	end
	local mx, my = MeshTile.GateMid(tile, g)
	local alongY = tile.gate[g].side < 2
	local m = at or alongY and my or mx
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
	for i, k in ipairs(tile.border) do
		local t, e = floor(k / 3), k % 3
		local pa, pb = cornerOf(tile, t, e) * 6 + 1, cornerOf(tile, t, (e + 1) % 3) * 6 + 1
		local ax, ay, az = u16(s, pa), u16(s, pa + 2), u16(s, pa + 4) % CORNER
		local bx, by, bz = u16(s, pb), u16(s, pb + 2), u16(s, pb + 4) % CORNER
		local side = onLine(ax, ay, bx, by)
		local ua, ub = side < 2 and ay or ax, side < 2 and by or bx
		local lo, hi, z0, z1 = ua, ub, az, bz
		if ua > ub then
			lo, hi, z0, z1 = ub, ua, bz, az
		end
		if hi - lo >= 1 and (ub < ua) == (side % 3 == 0) then
			local list = bySide[side + 1]
			list[#list + 1] = { lo, hi, z0, z1, t, e }
		end
		if i % 64 == 0 then
			Check()
		end
	end
	local rowOf = {}
	for g, row in ipairs(tile.gate) do
		rowOf[concat({ row.side, row.floor, row.lo, row.hi, row.z0, row.z1 }, ",")] = g
	end
	local edgeGate, gateEdges, gatePiece = {}, {}, {}
	local work = 0 -- overlap tests since the last Check: a long border must not hold one frame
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
				work = work + 1
				if work % 256 == 0 then
					Check()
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
	-- the border list goes only with the binding stored: a search stopped at a Check above binds the tile again
	tile.edgeGate, tile.gateEdges, tile.gatePiece, tile.border = edgeGate, gateEdges, gatePiece, nil
	return MeshTile.Grew(tile)
end
