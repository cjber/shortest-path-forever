---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- Walking mesh tiles (docs/nav-format.md): the blob decoder, the tile cache and the per-tile indexes the search reads.
-- A tile keeps its geometry in binary strings read with string.byte, so a dense tile costs a few hundred kilobytes
-- instead of a table slot per number. Sections decode on first use: S1 to enter a tile, S2 to cross its border, S3
-- for the gate graph.
---@class SPFMeshTile
local MeshTile = {}
ns.MeshTile = MeshTile

local byte, char, concat, floor, unpack = string.byte, string.char, table.concat, math.floor, unpack
local min, max, sqrt, huge = math.min, math.max, math.sqrt, math.huge
local yield = coroutine.yield

local TILE_STEPS, XY_BIAS, XY_STEPS = 8000, 16, 15
local BORDER_TOLERANCE, SEAM_OVERLAP = 1, 2 -- steps, the format's border line and overlap rules (4.3)
local OPEN = 65535 -- an adjacency slot with no neighbour
local CORNER = 32768 -- bit 15 of a vertex's height word: a walk may bend there (MeshTile.Geometry)
local STEEP = 1

MeshTile.TILE = 1600 / 3
MeshTile.STEPS = XY_STEPS
MeshTile.OPEN = OPEN

-- Slicing: decoding and searching yield at the shared deadline, as Routing/PathJobs.lua does for the cell grid.
-- Nothing yields while the deadline is infinite, so the same code runs to completion outside a coroutine.
MeshTile.clock = debugprofilestop or function()
	return os.clock() * 1000
end
local deadline = huge

function MeshTile.Deadline(limit)
	deadline = limit
end

local function Check()
	if deadline < huge and MeshTile.clock() > deadline then
		yield()
	end
end
MeshTile.Check = Check

-- Reads -----------------------------------------------------------------------------------------------------------

local function varint(s, pos)
	local value, scale = 0, 1
	while true do
		local b = byte(s, pos)
		pos = pos + 1
		if b < 128 then
			return value + b * scale, pos
		end
		value, scale = value + (b - 128) * scale, scale * 128
	end
end

local function zigzag(s, pos)
	local v
	v, pos = varint(s, pos)
	if v % 2 == 0 then
		return v / 2, pos
	end
	return -(v + 1) / 2, pos
end

-- Little endian words packed into a string, built a few thousand bytes at a time so no table holds a whole tile.
local function Packer()
	local buf, parts, n = {}, {}, 0
	local self = {}
	function self.u16(v)
		buf[n + 1], buf[n + 2] = v % 256, floor(v / 256)
		n = n + 2
		if n >= 4000 then
			parts[#parts + 1] = char(unpack(buf, 1, n))
			n = 0
		end
	end
	function self.u8(v)
		n = n + 1
		buf[n] = v
		if n >= 4000 then
			parts[#parts + 1] = char(unpack(buf, 1, n))
			n = 0
		end
	end
	function self.done()
		if n > 0 then
			parts[#parts + 1] = char(unpack(buf, 1, n))
		end
		return concat(parts)
	end
	return self
end

local function u16(s, i)
	local a, b = byte(s, i, i + 1)
	return a + b * 256
end

-- Inflating a stored tile: base64 of one zlib block, with the client's own decoders. Specs replace it.
function MeshTile.inflate(text)
	local raw = C_EncodingUtil.DecodeBase64(text)
	return raw and C_EncodingUtil.DecompressString(raw, Enum.CompressionMethod.Zlib)
end

-- The stored text of tile `key` (row * 100 + col) on `map`, or nil when the map has no such tile.
function MeshTile.source(map, key)
	local data = ShortestPathForeverMesh and ShortestPathForeverMesh[map]
	return data and data.tiles[key]
end

-- Header and S0 ---------------------------------------------------------------------------------------------------

---Parses a blob's header and counts; the sections stay as substrings until first use.
---@param blob string the inflated blob
---@param row integer
---@param col integer
function MeshTile.Parse(blob, row, col)
	assert(blob:sub(1, 4) == "SPM1", "not a mesh tile")
	local version, coding, flags = byte(blob, 5, 7)
	assert(version == 1, "unknown mesh tile version " .. version)
	assert(coding == 0, "unknown mesh tile coding " .. coding)
	local a, b, c, d = byte(blob, 8, 11)
	local zb = a + b * 256 + c * 65536 + d * 16777216
	if zb >= 2147483648 then
		zb = zb - 4294967296
	end
	local pos, sizes = 12, {}
	for i = 1, 4 do
		sizes[i], pos = varint(blob, pos)
	end
	local sections = {}
	for i = 1, 4 do
		sections[i] = blob:sub(pos, pos + sizes[i] - 1)
		pos = pos + sizes[i]
	end
	local tile = {
		row = row,
		col = col,
		key = row * 100 + col,
		-- global lattice steps of the tile's vertex (0, 0): world yards are these over XY_STEPS
		gx = (31 - row) * TILE_STEPS - XY_BIAS,
		gy = (31 - col) * TILE_STEPS - XY_BIAS,
		zb = zb / 256,
		falls = flags % 2 == 1,
		s1 = sections[2],
		s2 = sections[3],
		s3 = sections[4],
	}
	local s0, p = sections[1], 1
	tile.nv, p = varint(s0, p)
	tile.nt, p = varint(s0, p)
	tile.npieces, p = varint(s0, p)
	tile.njoins, p = varint(s0, p)
	tile.ngates, p = varint(s0, p)
	tile.nfalls, p = varint(s0, p)
	tile.nnodes, p = varint(s0, p)
	tile.nedges = varint(s0, p)
	assert(tile.nv < OPEN and tile.nt < OPEN, "mesh tile too large for 16-bit indexes")
	return tile
end

-- S1: geometry ------------------------------------------------------------------------------------------------------

-- Vertex v (0-based): global x, y in lattice steps and z in yards. Bit 15 of the stored height is the corner flag.
local function vertex(tile, v)
	local s, o = tile.v, v * 6 + 1
	local a, b, c, d, e, f = byte(s, o, o + 5)
	local iz = (e + f * 256) % CORNER
	return tile.gx + a + b * 256, tile.gy + c + d * 256, tile.zb + iz / 2
end
MeshTile.vertex = vertex

local function corner(tile, v)
	return byte(tile.v, v * 6 + 6) >= 128
end
MeshTile.corner = corner

-- Corner k (0, 1 or 2) of triangle t, a vertex index.
local function cornerOf(tile, t, k)
	return u16(tile.t, t * 6 + k * 2 + 1)
end
MeshTile.cornerOf = cornerOf

local function corners(tile, t)
	local a, b, c, d, e, f = byte(tile.t, t * 6 + 1, t * 6 + 6)
	return a + b * 256, c + d * 256, e + f * 256
end
MeshTile.corners = corners

-- The triangle across edge e of t (corner e to corner e + 1), or OPEN.
local function across(tile, t, e)
	return u16(tile.a, t * 6 + e * 2 + 1)
end
MeshTile.across = across

local function class(tile, t)
	return byte(tile.c, t + 1) % 4
end
MeshTile.class = class

local function piece(tile, t)
	if tile.pw == 1 then
		return byte(tile.p, t + 1)
	end
	return u16(tile.p, t * 2 + 1)
end
MeshTile.piece = piece

-- The tile side an edge lies on, or nil: both ends within BORDER_TOLERANCE of one border line (mesh_in.on_line).
local function onLine(ax, ay, bx, by)
	for axis = 0, 1 do
		local u, w = axis == 0 and ax or ay, axis == 0 and bx or by
		for low = 0, 1 do
			local line = XY_BIAS + low * TILE_STEPS
			if math.abs(u - line) <= BORDER_TOLERANCE and math.abs(w - line) <= BORDER_TOLERANCE then
				return axis * 2 + low
			end
		end
	end
end

---Decodes S1 into the tile's strings: v (6 bytes a vertex), t (three corners), a (three neighbours), c (attribute
---byte), p (piece). Adjacency comes from shared directed edges; the edge hash is scratch.
function MeshTile.Geometry(tile)
	if tile.t then
		return tile
	end
	local s, pos = tile.s1, 1
	local nv, nt = tile.nv, tile.nt
	local xs, ys, zs = {}, {}, {}
	local ix, iy, iz = 0, 0, 0
	for i = 1, nv do
		local dx, dy, dz
		dx, pos = zigzag(s, pos)
		dy, pos = zigzag(s, pos)
		dz, pos = zigzag(s, pos)
		ix, iy, iz = ix + dx, iy + dy, iz + dz
		assert(iz >= 0 and iz < CORNER, "mesh tile height out of range")
		xs[i], ys[i], zs[i] = ix, iy, iz
		if i % 4096 == 0 then
			Check()
		end
	end
	local tris = Packer()
	local high = -1
	for i = 1, nt * 3 do
		local k
		k, pos = varint(s, pos)
		local v
		if k == 0 then
			high = high + 1
			v = high
		else
			v = high - k + 1
		end
		tris.u16(v)
		if i % 6144 == 0 then
			Check()
		end
	end
	tile.t = tris.done()
	tile.c = s:sub(pos, pos + nt - 1)
	pos = pos + nt
	local pieces = Packer()
	local wide = tile.npieces > 256
	tile.pw = wide and 2 or 1
	for _ = 1, nt do
		local p
		p, pos = varint(s, pos)
		if wide then
			pieces.u16(p)
		else
			pieces.u8(p)
		end
	end
	tile.p = pieces.done()
	-- the above stream (heights of the next surface over has_above triangles) is not read by the router

	-- adjacency
	local edge = {}
	for t = 0, nt - 1 do
		local a, b, c = corners(tile, t)
		edge[a * 65536 + b], edge[b * 65536 + c], edge[c * 65536 + a] = t * 3, t * 3 + 1, t * 3 + 2
		if t % 4096 == 0 then
			Check()
		end
	end
	local adj = Packer()
	local flag, out = {}, {} -- out[v]: the open edge leaving v (t * 3 + e), false for more than one
	for t = 0, nt - 1 do
		local p = { corners(tile, t) }
		local steep = class(tile, t) == STEEP
		for e = 0, 2 do
			local a, b = p[e + 1], p[(e + 1) % 3 + 1]
			local other = edge[b * 65536 + a]
			if other then
				adj.u16(floor(other / 3))
			else
				adj.u16(OPEN)
				out[a] = out[a] == nil and t * 3 + e
			end
			if steep then
				flag[a] = true
			end
		end
		if t % 4096 == 0 then
			Check()
		end
	end
	tile.a = adj.done()
	-- Corners, where a shortest walk can bend: the vertices of steep ground (walked one way only), the ends of open
	-- edges a walk goes on across (joins, tile borders), and the obstacle corners that jut into the walkable ground. An
	-- obstacle corner juts when its walkable fan, swept counter-clockwise from its open edge out to its open edge in,
	-- turns through more than half a circle; a walk only touches the others. A vertex on two open edges out keeps its
	-- flag, as the search cannot pass between its fans.
	MeshTile.Gates(tile)
	local join = tile.join
	for a, k in pairs(out) do
		if not k then
			flag[a] = true
		elseif not flag[a] then
			local t, e = floor(k / 3), k % 3
			local b = cornerOf(tile, t, (e + 1) % 3)
			local ax, ay, bx, by = xs[a + 1], ys[a + 1], xs[b + 1], ys[b + 1]
			local x
			local u, j = t, e
			for _ = 1, nt do
				local back = (j + 2) % 3
				local w = across(tile, u, back)
				if w == OPEN then
					x = cornerOf(tile, u, back)
					if join[u * 3 + back] or onLine(xs[x + 1], ys[x + 1], ax, ay) then
						x = nil
					end
					break
				end
				u = w
				j = cornerOf(tile, u, 0) == a and 0 or cornerOf(tile, u, 1) == a and 1 or 2
			end
			if join[k] or onLine(ax, ay, bx, by) or not x then
				flag[a] = true
			else
				local ux, uy, wx, wy = bx - ax, by - ay, xs[x + 1] - ax, ys[x + 1] - ay
				local turn = ux * wy - uy * wx
				flag[a] = turn < 0 or (turn == 0 and ux * wx + uy * wy > 0)
			end
		end
	end
	local verts = Packer()
	for i = 1, nv do
		verts.u16(xs[i])
		verts.u16(ys[i])
		verts.u16(zs[i] + (flag[i - 1] and CORNER or 0))
	end
	tile.v = verts.done()
	tile.s1 = nil
	return tile
end

---Height in yards of the plane of triangle t at global (x, y) steps.
function MeshTile.Height(tile, t, x, y)
	local a, b, c = corners(tile, t)
	local ax, ay, az = vertex(tile, a)
	local bx, by, bz = vertex(tile, b)
	local cx, cy, cz = vertex(tile, c)
	local det = (bx - ax) * (cy - ay) - (cx - ax) * (by - ay)
	local u = ((x - ax) * (cy - ay) - (cx - ax) * (y - ay)) / det
	local w = ((bx - ax) * (y - ay) - (x - ax) * (by - ay)) / det
	return az + u * (bz - az) + w * (cz - az)
end

-- Locate: a lazy bucket index of triangles by bounding box, CSR in strings, built for the tiles a walk starts or
-- ends in. 64 by 64 cells of 125 steps.
local CELLS, CELL = 64, 125

local function cellOf(v)
	return min(CELLS - 1, max(0, floor((v - XY_BIAS) / CELL)))
end

local function buckets(tile)
	if tile.bi then
		return tile.bi, tile.bo
	end
	local count, nt = {}, tile.nt
	for i = 1, CELLS * CELLS do
		count[i] = 0
	end
	local function each(t, fn)
		local a, b, c, d, e, f = byte(tile.t, t * 6 + 1, t * 6 + 6)
		local s = tile.v
		local pa, pb, pc = (a + b * 256) * 6 + 1, (c + d * 256) * 6 + 1, (e + f * 256) * 6 + 1
		local x1, x2, y1, y2 = byte(s, pa, pa + 3)
		local xa, ya = x1 + x2 * 256, y1 + y2 * 256
		x1, x2, y1, y2 = byte(s, pb, pb + 3)
		local xb, yb = x1 + x2 * 256, y1 + y2 * 256
		x1, x2, y1, y2 = byte(s, pc, pc + 3)
		local xc, yc = x1 + x2 * 256, y1 + y2 * 256
		for i = cellOf(min(xa, xb, xc)), cellOf(max(xa, xb, xc)) do
			for j = cellOf(min(ya, yb, yc)), cellOf(max(ya, yb, yc)) do
				fn(i * CELLS + j + 1)
			end
		end
	end
	for t = 0, nt - 1 do
		each(t, function(k)
			count[k] = count[k] + 1
		end)
		if t % 2048 == 0 then
			Check()
		end
	end
	local offsets, at = Packer(), {}
	local total = 0
	for k = 1, CELLS * CELLS do
		at[k] = total
		offsets.u16(total % 65536)
		offsets.u16(floor(total / 65536))
		total = total + count[k]
	end
	offsets.u16(total % 65536)
	offsets.u16(floor(total / 65536))
	local slots = {}
	for t = 0, nt - 1 do
		each(t, function(k)
			at[k] = at[k] + 1
			slots[at[k]] = t
		end)
		if t % 2048 == 0 then
			Check()
		end
	end
	local list = Packer()
	for i = 1, total do
		list.u16(slots[i])
	end
	tile.bi, tile.bo = list.done(), offsets.done()
	return tile.bi, tile.bo
end

local function offset(bo, k)
	local o = (k - 1) * 4 + 1
	return u16(bo, o) + u16(bo, o + 2) * 65536
end

local function cross(ox, oy, ax, ay, bx, by)
	return (ax - ox) * (by - oy) - (ay - oy) * (bx - ox)
end
MeshTile.cross = cross

---The point of triangle t nearest global (x, y), in steps.
local function nearest(tile, t, x, y)
	local a, b, c = corners(tile, t)
	local p = { a, b, c }
	local inside = true
	local bx_, by_, bd = nil, nil, huge
	for k = 1, 3 do
		local ux, uy = vertex(tile, p[k])
		local vx, vy = vertex(tile, p[k % 3 + 1])
		if cross(ux, uy, vx, vy, x, y) < 0 then
			inside = false
		end
		local ex, ey = vx - ux, vy - uy
		local s = max(0, min(1, ((x - ux) * ex + (y - uy) * ey) / (ex * ex + ey * ey)))
		local qx, qy = ux + s * ex, uy + s * ey
		local d = (qx - x) ^ 2 + (qy - y) ^ 2
		if d < bd then
			bx_, by_, bd = qx, qy, d
		end
	end
	if inside then
		return x, y, 0
	end
	return bx_, by_, sqrt(bd)
end
MeshTile.Nearest = nearest

---The triangle of `tile` under global (x, y) steps whose surface is nearest height z (yards; nil takes any):
---containing triangles first, else the nearest one in the point's own cell. Returns t, or nil.
function MeshTile.Locate(tile, x, y, z)
	local bi, bo = buckets(tile)
	local k = cellOf(x - tile.gx) * CELLS + cellOf(y - tile.gy) + 1
	local best, bestD, bestZ = nil, huge, huge
	for i = offset(bo, k), offset(bo, k + 1) - 1 do
		local t = u16(bi, i * 2 + 1)
		local qx, qy, d = nearest(tile, t, x, y)
		local dz = z and math.abs(MeshTile.Height(tile, t, qx, qy) - z) or 0
		if d < bestD or (d == bestD and dz < bestZ) then
			best, bestD, bestZ = t, d, dz
		end
	end
	return best, bestD
end

-- S2: gates and joins -----------------------------------------------------------------------------------------------

---Decodes S2: the gate rows (side, floor, lo, hi, z0, z1 and peers) and the joins, keyed by triangle edge.
function MeshTile.Gates(tile)
	if tile.gate then
		return tile
	end
	local s, pos = tile.s2, 1
	local gate = {}
	for g = 1, tile.ngates do
		local head = byte(s, pos)
		pos = pos + 1
		local row = { side = head % 4, floor = floor(head / 4) % 16, peers = {} }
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
	local joins = {}
	for _ = 1, tile.njoins do
		local ta, ea, tb, eb
		ta, pos = varint(s, pos)
		ea = byte(s, pos) % 4
		tb, pos = varint(s, pos + 1)
		eb = byte(s, pos) % 4
		pos = pos + 1
		local ka, kb = ta * 3 + ea, tb * 3 + eb
		joins[ka] = joins[ka] or {}
		joins[kb] = joins[kb] or {}
		joins[ka][#joins[ka] + 1] = kb
		joins[kb][#joins[kb] + 1] = ka
	end
	tile.gate, tile.join, tile.s2 = gate, joins, nil
	return tile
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

---Binds the tile's open border edges to its gate rows, by the rule the encoder groups them with (mesh_in.build_gates:
---the edge's floor is its rank among the overlapping edges below it, a gate a run of one floor, piece and class).
---Fills tile.edgeGate[t * 3 + e] = gate, tile.gateEdges[g] = { t * 3 + e, ... } and tile.gatePiece[g].
function MeshTile.Bind(tile)
	if tile.edgeGate then
		return tile
	end
	MeshTile.Geometry(tile)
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
		local runs, list = {}, {}
		for _, ed in ipairs(edges) do
			local lo, hi, z0, z1 = ed[1], ed[2], ed[3], ed[4]
			local below = 0
			for _, o in ipairs(edges) do
				if min(hi, o[2]) - max(lo, o[1]) >= SEAM_OVERLAP and (o[3] + o[4]) / 2 < (z0 + z1) / 2 - 0.5 then
					below = below + 1
				end
			end
			local key = below .. "," .. piece(tile, ed[5]) .. "," .. class(tile, ed[5])
			local run = runs[key]
			if run and math.abs(lo - run.hi) <= BORDER_TOLERANCE + 1 then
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
				runs[key] = run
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

---Decodes S3: fall records (CSR by start triangle) and the gate graph (CSR by from node).
function MeshTile.Graph(tile)
	if tile.node then
		return tile
	end
	local s, pos = tile.s3, 1
	local fall = {}
	local fallFrom = {}
	for f = 1, tile.nfalls do
		local kc = byte(s, pos)
		local rec = { jump = kc % 2 == 1, class = floor(kc / 2) % 4 }
		rec.start, pos = varint(s, pos + 1)
		rec.side = byte(s, pos)
		rec.finish, pos = varint(s, pos + 1)
		local h, cs
		h, pos = varint(s, pos)
		cs, pos = varint(s, pos)
		rec.height, rec.cost = h / 4, cs * 7 / 100 * XY_STEPS -- lattice steps of running
		fall[f] = rec
		local list = fallFrom[rec.start]
		if not list then
			list = {}
			fallFrom[rec.start] = list
		end
		list[#list + 1] = f
	end
	local kind, ref = {}, {}
	for n = 1, tile.nnodes do
		kind[n] = byte(s, pos)
		ref[n], pos = varint(s, pos + 1)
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
	tile.fall, tile.fallFrom = fall, fallFrom
	tile.node, tile.ref, tile.first, tile.to, tile.cost, tile.flag = kind, ref, first, to, cost, flag
	tile.s3 = nil
	return tile
end

-- Neighbouring tiles by side: 0 = -X (row + 1), 1 = +X (row - 1), 2 = -Y (col + 1), 3 = +Y (col - 1); 7 is the tile.
function MeshTile.Beside(row, col, side)
	if side == 0 then
		return row + 1, col
	elseif side == 1 then
		return row - 1, col
	elseif side == 2 then
		return row, col + 1
	elseif side == 3 then
		return row, col - 1
	end
	return row, col
end

-- Fall policy: damage as a share of maximum health from the fall height (mesh_in.FALL_PERCENT, from 14.57 yd up).
function MeshTile.Damage(height)
	return 0.018 * height - 0.2426
end

---Whether a fall of `height` yards is allowed: a ghost or a slow-falling player takes no damage; otherwise the damage
---must stay below the health share the plan may spend.
function MeshTile.Allowed(policy, height)
	if policy.ghost or policy.slowFall then
		return true
	end
	return MeshTile.Damage(height) < (policy.health or 1)
end

-- The cache --------------------------------------------------------------------------------------------------------

-- Decoded tiles by map and key, least recently used evicted past `limit` unless a running search pins them.
-- `limit` follows the measured resident size of a tile with every index built under Lua 5.1: 0.8 MB median and 1.6 MB
-- the densest on the crop, so 24 tiles stay near 20 MB.
MeshTile.limit = 24
local cache, order, pins = {}, {}, {}

-- The tile just touched (last in order) stays: its caller is about to use it.
local function evict()
	while #order > MeshTile.limit do
		local victim
		for i = 1, #order - 1 do
			if not pins[order[i]] then
				victim = i
				break
			end
		end
		if not victim then
			return
		end
		cache[table.remove(order, victim)] = nil
	end
end

local function touch(id)
	for i = #order, 1, -1 do
		if order[i] == id then
			table.remove(order, i)
			break
		end
	end
	order[#order + 1] = id
end

---Tile (row, col) of `map` with its header parsed (sections decode on first use), or false when the map has none.
function MeshTile.Get(map, row, col)
	if row < 0 or row > 63 or col < 0 or col > 63 then
		return false
	end
	local id = map * 10000 + row * 100 + col
	local tile = cache[id]
	if tile == nil then
		local text = MeshTile.source(map, row * 100 + col)
		tile = text and MeshTile.Parse(MeshTile.inflate(text), row, col) or false
		if tile then
			tile.id = id
		end
		cache[id] = tile
	end
	if tile then
		touch(id)
		evict()
	end
	return tile
end

---Pins a tile against eviction until Unpin; pins count.
function MeshTile.Pin(tile)
	pins[tile.id] = (pins[tile.id] or 0) + 1
end

function MeshTile.Unpin(tile)
	local n = (pins[tile.id] or 1) - 1
	pins[tile.id] = n > 0 and n or nil
	evict()
end

function MeshTile.Clear()
	cache, order, pins = {}, {}, {}
end

function MeshTile.Resident()
	return #order
end
