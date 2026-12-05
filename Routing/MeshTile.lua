---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- Walking mesh tiles (docs/nav-format.md): the blob decoder, the tile cache and the per-tile indexes the search reads.
-- A tile keeps its geometry in binary strings read with string.byte, so a dense tile costs a few hundred kilobytes
-- instead of a table slot per number. Sections decode on first use: S1 to enter a tile, S2 to cross its border, S3
-- for the gate graph (S2 in Routing/MeshGates.lua, S3 in Routing/MeshGraph.lua).
---@class SPFMeshTile
local MeshTile = {}
ns.MeshTile = MeshTile

local byte, char, concat, floor, unpack = string.byte, string.char, table.concat, math.floor, unpack
local min, max, sqrt, huge = math.min, math.max, math.sqrt, math.huge
local yield = coroutine.yield

local TILE_STEPS, XY_BIAS, XY_STEPS = 2000, 16, 15
local BORDER_TOLERANCE, SEAM_OVERLAP = 1, 2 -- steps, the format's border line and overlap rules (4.3)
local OPEN = 16777215 -- an adjacency slot with no neighbour
local CORNER = 32768 -- bit 15 of a vertex's height word: a walk may bend there (MeshTile.Geometry)
local LIQUID = 2 -- classes 2 (water) and 3 (ocean) are swum unless the player walks on water
local STEP_UP = 2 -- yd, the player's step (tools/baker/mesh_in.py STEP_UP)
local FALL_SAFE = 14.57 -- yd, a fall shorter than this takes nothing (Player::HandleFall ignores it)

-- The grid (docs/nav-format.md): each ADT tile cut 4 x 4, GRID tiles a side, tile (row, col) covering world yards
-- x from (ORIGIN - row) * TILE up. A tile's key is row * ROW + col, its id map * MAP + key.
local GRID, ROW, MAP = 256, 1000, 1000000
local ORIGIN = GRID / 2 - 1
MeshTile.TILE = 1600 / 12
MeshTile.GRID, MeshTile.ORIGIN, MeshTile.ROW, MeshTile.MAP = GRID, ORIGIN, ROW, MAP

---The tile (row, col) holding world point (x, y), in yards.
function MeshTile.At(x, y)
	return ORIGIN - floor(x / MeshTile.TILE), ORIGIN - floor(y / MeshTile.TILE)
end
MeshTile.STEPS = XY_STEPS
MeshTile.OPEN = OPEN
MeshTile.CORNER = CORNER
MeshTile.TILE_STEPS, MeshTile.XY_BIAS = TILE_STEPS, XY_BIAS
MeshTile.BORDER_TOLERANCE, MeshTile.SEAM_OVERLAP = BORDER_TOLERANCE, SEAM_OVERLAP
MeshTile.FALL_SAFE, MeshTile.STEP_UP = FALL_SAFE, STEP_UP
-- yd, E of nav-format 2.2: a stored height on a ground or steep floor is within this of the client's surface, the
-- vertex bound plus the simplify bound (tools/baker/surface_gen.py simplify_bound); the larger, ground's, serves both
MeshTile.HEIGHT_ERROR = 1.01321

-- Slicing: decoding and searching yield at the shared deadline.
-- Nothing yields while the deadline is infinite, so the same code runs to completion outside a coroutine.
MeshTile.clock = debugprofilestop or function()
	return os.clock() * 1000
end
local deadline = huge

function MeshTile.Deadline(limit)
	deadline = limit
end

-- A slice yields when the work up to the next check, timed as long as the longest stretch between checks so far in
-- this slice, would pass the deadline, so the slice ends inside its budget rather than one check's work over it.
local last, gap = nil, 0
local function Check()
	if deadline < huge then
		local now = MeshTile.clock()
		local d = now - (last or now)
		if d > gap then
			gap = d
		end
		if now + gap > deadline then
			gap = 0
			yield()
			now = MeshTile.clock()
		end
		last = now
	end
end
MeshTile.Check = Check

-- Ends the slice now when slicing: the next step is one call that cannot yield (a block load), so it starts a slice of
-- its own instead of adding to this one's work.
local function Break()
	if deadline < huge then
		gap = 0
		yield()
		last = MeshTile.clock()
	end
end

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
MeshTile.varint = varint

local function zigzag(s, pos)
	local v
	v, pos = varint(s, pos)
	if v % 2 == 0 then
		return v / 2, pos
	end
	return -(v + 1) / 2, pos
end
MeshTile.zigzag = zigzag

-- Little endian words packed into a string, built a few thousand bytes at a time so no table holds a whole tile.
local function Packer()
	local buf, parts, n = {}, {}, 0
	local self = {}
	-- v as a w-byte word
	function self.put(v, w)
		if w == 2 then
			local h = floor(v / 256)
			buf[n + 1], buf[n + 2] = v - h * 256, h % 256
			n = n + 2
		elseif w == 3 then
			local h = floor(v / 256)
			local hh = floor(h / 256)
			buf[n + 1], buf[n + 2], buf[n + 3] = v - h * 256, h - hh * 256, hh % 256
			n = n + 3
		elseif w == 1 then
			n = n + 1
			buf[n] = v % 256
		else
			for _ = 1, w do
				n = n + 1
				buf[n] = v % 256
				v = floor(v / 256)
			end
		end
		if n >= 4000 then
			parts[#parts + 1] = char(unpack(buf, 1, n))
			n = 0
		end
	end
	function self.u16(v)
		self.put(v, 2)
	end
	-- three 16-bit words at once, as a vertex is packed
	function self.u16x3(a, b, c)
		local ha, hb, hc = floor(a / 256), floor(b / 256), floor(c / 256)
		buf[n + 1], buf[n + 2], buf[n + 3], buf[n + 4], buf[n + 5], buf[n + 6] =
			a - ha * 256, ha, b - hb * 256, hb, c - hc * 256, hc
		n = n + 6
		if n >= 4000 then
			parts[#parts + 1] = char(unpack(buf, 1, n))
			n = 0
		end
	end
	function self.u8(v)
		self.put(v, 1)
	end
	function self.done()
		if n > 0 then
			parts[#parts + 1] = char(unpack(buf, 1, n))
		end
		return concat(parts)
	end
	return self
end
MeshTile.Packer = Packer

-- Words 1 to n of list (false or nil read as `none`) as w-byte little endian words (w 1 to 4), in one pass: Packer's
-- put a word at a time costs a call each, which the decode's large columns cannot afford.
local function packWords(list, n, w, none)
	local parts, buf, k = {}, {}, 0
	local i = 1
	while i <= n do
		local stop = min(n, i + 1023)
		if w == 2 then
			for j = i, stop do
				local v = list[j] or none
				local b0 = v % 256
				buf[k + 1], buf[k + 2] = b0, (v - b0) / 256
				k = k + 2
			end
		elseif w == 3 then
			for j = i, stop do
				local v = list[j] or none
				local b0 = v % 256
				local h = (v - b0) / 256
				local b1 = h % 256
				buf[k + 1], buf[k + 2], buf[k + 3] = b0, b1, (h - b1) / 256
				k = k + 3
			end
		elseif w == 4 then
			for j = i, stop do
				local v = list[j] or none
				local b0 = v % 256
				local h = (v - b0) / 256
				local b1 = h % 256
				local hh = (h - b1) / 256
				local b2 = hh % 256
				buf[k + 1], buf[k + 2], buf[k + 3], buf[k + 4] = b0, b1, b2, (hh - b2) / 256
				k = k + 4
			end
		else
			for j = i, stop do
				k = k + 1
				buf[k] = list[j] or none
			end
		end
		parts[#parts + 1] = char(unpack(buf, 1, k))
		k = 0
		i = stop + 1
		Check()
	end
	return concat(parts)
end
MeshTile.packWords = packWords

local function u16(s, i)
	local a, b = byte(s, i, i + 1)
	return a + b * 256
end
MeshTile.u16 = u16

-- The w-byte word (w 1 to 3) at byte o of s, and word k (0-based) of a string of w-byte words.
local function wordAt(s, o, w)
	local a, b, c = byte(s, o, o + w - 1)
	return a + (b or 0) * 256 + (c or 0) * 65536
end
MeshTile.wordAt = wordAt

-- wordAt written out: word reads run on every search step, and the call costs as much as the read
local function word(s, w, k)
	local o = k * w + 1
	local a, b, c = byte(s, o, o + w - 1)
	return a + (b or 0) * 256 + (c or 0) * 65536
end
MeshTile.word = word

-- Bit k (0-based) of a string of bits, eight a byte from the lowest.
local function bitAt(s, k)
	return floor(byte(s, floor(k / 8) + 1) / 2 ^ (k % 8)) % 2 == 1
end
MeshTile.bitAt = bitAt

-- Bytes a word needs to hold 0 to n.
local function width(n)
	return n <= 255 and 1 or n <= 65535 and 2 or 3
end
MeshTile.width = width

-- Inflating a stored tile, one zlib block, with the client's own decoder. Specs replace it.
function MeshTile.inflate(text)
	return C_EncodingUtil.DecompressString(text, Enum.CompressionMethod.Zlib)
end

---The LoadOnDemand addon holding block `n` of `map`, or of its far copies with `far` (tools/baker/mesh_blocks.py
---names them).
function MeshTile.Block(map, n, far)
	return string.format("ShortestPathForeverMesh%s%d_%03d", far and "Far" or "", map, n)
end

-- The stored text of tile `key` on `map`, or with `far` the far group `key` is the first tile of, or nil when the map
-- has none.
-- Data/MeshIndex.lua maps each tile to its block; the block addon loads on the tile's first read and fills `tiles`
-- with every tile of the block. A block that fails to load is an error (the caller reports it and the next read tries
-- again), never a tile the map lacks.
function MeshTile.source(map, key, far)
	local data = ShortestPathForeverMesh and ShortestPathForeverMesh[map]
	data = data and far and data.far or data
	local n = data and data.index[key]
	if not n then
		return nil
	end
	if data.tiles[key] == nil then
		local name = MeshTile.Block(map, n, far)
		Break()
		local loaded, reason = C_AddOns.LoadAddOn(name)
		if not loaded then
			error(string.format("mesh block %s did not load: %s", name, tostring(reason)), 0)
		end
	end
	return data.tiles[key]
end

-- Header and S0 ---------------------------------------------------------------------------------------------------

---Parses a blob's header and counts; the sections stay as substrings until first use.
---@param blob string the inflated blob
---@param row integer
---@param col integer
function MeshTile.Parse(blob, row, col)
	assert(blob:sub(1, 4) == "SPM1", "not a mesh tile")
	local version, coding, flags = byte(blob, 5, 7)
	assert(version == 10, "unknown mesh tile version " .. version)
	assert(coding == 0 or coding == 1, "unknown mesh tile coding " .. coding)
	local a, b, c, d = byte(blob, 8, 11)
	local zb = a + b * 256 + c * 65536 + d * 16777216
	if zb >= 2147483648 then
		zb = zb - 4294967296
	end
	local pos, sizes = 12, {}
	for i = 1, 4 do
		sizes[i], pos = varint(blob, pos)
	end
	-- a finished blob's S1 ends in the corner and shore bits the pack stored (4.7), which Geometry reads in place of its
	-- sweep: they are cut off as S1 is, so each byte is copied once. S0 opens with nv.
	local swept
	if floor(flags / 8) % 2 == 1 then
		local n = 2 * floor((varint(blob, pos) + 7) / 8)
		sizes[2] = sizes[2] - n
		swept = blob:sub(pos + sizes[1] + sizes[2], pos + sizes[1] + sizes[2] + n - 1)
	end
	local sections = {}
	for i = 1, 4 do
		sections[i] = blob:sub(pos, pos + sizes[i] - 1)
		pos = pos + sizes[i]
		if i == 2 and swept then
			pos = pos + #swept
		end
	end
	local tile = {
		row = row,
		col = col,
		key = row * ROW + col,
		-- global lattice steps of the tile's vertex (0, 0): world yards are these over XY_STEPS
		gx = (ORIGIN - row) * TILE_STEPS - XY_BIAS,
		gy = (ORIGIN - col) * TILE_STEPS - XY_BIAS,
		zb = zb / 256,
		coding = coding,
		falls = flags % 2 == 1,
		-- a far copy (docs/nav-format.md 4.6): the gate graph alone, which Graph decodes as MeshFalls.lua FarGraph
		far = floor(flags / 2) % 2 == 1,
		-- S3's graph columns are empty and the far copy holds them (4.7), which Graph reads as MeshFalls.lua GraphSource
		graphFar = floor(flags / 4) % 2 == 1,
		-- S2 holds only the portals and the far copy the gate rows (4.7), which Gates reads as MeshGates.lua FarGates
		gatesFar = floor(flags / 16) % 2 == 1,
		s1 = sections[2],
		s2 = sections[3],
		s3 = sections[4],
	}
	local s0, p = sections[1], 1
	tile.nv, p = varint(s0, p)
	tile.nt, p = varint(s0, p)
	tile.npieces, p = varint(s0, p)
	tile.ngates, p = varint(s0, p)
	tile.nfalls, p = varint(s0, p)
	tile.nincoming, p = varint(s0, p)
	tile.nnodes, p = varint(s0, p)
	tile.nedges, p = varint(s0, p)
	tile.ncomp, p = varint(s0, p)
	tile.narcs, p = varint(s0, p)
	tile.nportals = varint(s0, p)
	tile.swept = swept
	-- index strings hold w bytes an index, and 256^w - 1 stands for OPEN in them
	tile.w = max(2, width(max(tile.nv, tile.nt)))
	tile.open = 256 ^ tile.w - 1
	tile.pw = width(tile.npieces - 1)
	tile.cw = width(tile.ncomp)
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

---Vertex v (0-based) in the tile's own frame: x, y in lattice steps from the tile's origin as stored, z in yards over
---the tile's height base. The derived landings (Routing/MeshGraph.lua) compute in this frame, as the baker does.
function MeshTile.LocalVertex(tile, v)
	local a, b, c, d, e, f = byte(tile.v, v * 6 + 1, v * 6 + 6)
	return a + b * 256, c + d * 256, (e + f * 256) % CORNER / 2
end

local function corner(tile, v)
	return byte(tile.v, v * 6 + 6) >= 128
end
MeshTile.corner = corner

-- Corner k (0, 1 or 2) of triangle t, a vertex index.
local function cornerOf(tile, t, k)
	return word(tile.t, tile.w, t * 3 + k)
end
MeshTile.cornerOf = cornerOf

local function corners(tile, t)
	local s, o = tile.t, t * 3 * tile.w + 1
	if tile.w == 2 then
		local a, b, c, d, e, f = byte(s, o, o + 5)
		return a + b * 256, c + d * 256, e + f * 256
	end
	local a, b, c, d, e, f, g, h, i = byte(s, o, o + 8)
	return a + b * 256 + c * 65536, d + e * 256 + f * 65536, g + h * 256 + i * 65536
end
MeshTile.corners = corners

-- The triangle across edge e of t (corner e to corner e + 1), or OPEN.
local function across(tile, t, e)
	local u = word(tile.a, tile.w, t * 3 + e)
	return u == tile.open and OPEN or u
end
MeshTile.across = across

local function class(tile, t)
	return byte(tile.c, t + 1) % 4
end
MeshTile.class = class

local function piece(tile, t)
	return word(tile.p, tile.pw, t)
end
MeshTile.piece = piece

-- Triangle t's ground component (docs/nav-format.md 4.5), 0 on steep ground.
local function comp(tile, t)
	return word(tile.comp, tile.cw, t)
end
MeshTile.comp = comp

-- The tile side an edge lies on, or nil: both ends within BORDER_TOLERANCE of one border line (mesh_in.on_line).
-- The bands are the border lines XY_BIAS (low 0) and XY_BIAS + TILE_STEPS (low 1), widened by the tolerance.
local LOW0, HIGH0 = XY_BIAS - BORDER_TOLERANCE, XY_BIAS + BORDER_TOLERANCE
local LOW1, HIGH1 = LOW0 + TILE_STEPS, HIGH0 + TILE_STEPS
local function onLine(ax, ay, bx, by)
	if ax >= LOW0 and ax <= HIGH0 and bx >= LOW0 and bx <= HIGH0 then
		return 0
	elseif ax >= LOW1 and ax <= HIGH1 and bx >= LOW1 and bx <= HIGH1 then
		return 1
	elseif ay >= LOW0 and ay <= HIGH0 and by >= LOW0 and by <= HIGH0 then
		return 2
	elseif ay >= LOW1 and ay <= HIGH1 and by >= LOW1 and by <= HIGH1 then
		return 3
	end
end
MeshTile.onLine = onLine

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
-- ends in. 32 by 32 cells of 62.5 steps (4 yards).
local CELLS, CELL = 32, TILE_STEPS / 32

local function cellOf(v)
	return min(CELLS - 1, max(0, floor((v - XY_BIAS) / CELL)))
end

-- Builds the index from the packed geometry, the first time a search locates a point in the tile: a tile the draw or a
-- far search only walks through never needs it.
local function build(tile)
	local count, nt = {}, tile.nt
	for i = 1, CELLS * CELLS do
		count[i] = 0
	end
	-- the cells (columns i0 to i1, rows j0 to j1, 0-based) each triangle's box meets, four a triangle
	-- each vertex's cell column and row once: cellOf is monotone, so a box's cells are its corners' extreme cells
	local vs, ci, cj = tile.v, {}, {}
	for v = 0, tile.nv - 1 do
		local o = v * 6 + 1
		local a, b, c, d = byte(vs, o, o + 3)
		ci[v], cj[v] = cellOf(a + b * 256), cellOf(c + d * 256)
		if v % 256 == 0 then
			Check()
		end
	end
	local ts, w = tile.t, tile.w
	local span = {}
	for t = 0, nt - 1 do
		local a, b, c
		local o = t * 3 * w + 1
		if w == 2 then
			local p1, p2, p3, p4, p5, p6 = byte(ts, o, o + 5)
			a, b, c = p1 + p2 * 256, p3 + p4 * 256, p5 + p6 * 256
		else
			a, b, c = corners(tile, t)
		end
		local ia, ib, ic, ja, jb, jc = ci[a], ci[b], ci[c], cj[a], cj[b], cj[c]
		local i0, i1, j0, j1 = ia, ia, ja, ja
		if ib < i0 then
			i0 = ib
		elseif ib > i1 then
			i1 = ib
		end
		if ic < i0 then
			i0 = ic
		elseif ic > i1 then
			i1 = ic
		end
		if jb < j0 then
			j0 = jb
		elseif jb > j1 then
			j1 = jb
		end
		if jc < j0 then
			j0 = jc
		elseif jc > j1 then
			j1 = jc
		end
		local q = t * 4
		span[q + 1], span[q + 2], span[q + 3], span[q + 4] = i0, i1, j0, j1
		for i = i0, i1 do
			for j = j0, j1 do
				local k = i * CELLS + j + 1
				count[k] = count[k] + 1
			end
		end
		if t % 64 == 0 then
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
	local slots = count -- reused: every count is read
	for i = 1, total do
		slots[i] = 0
	end
	for t = 0, nt - 1 do
		local q = t * 4
		for i = span[q + 1], span[q + 2] do
			for j = span[q + 3], span[q + 4] do
				local k = i * CELLS + j + 1
				at[k] = at[k] + 1
				slots[at[k]] = t
			end
		end
		if t % 64 == 0 then
			Check()
		end
	end
	tile.bi, tile.bo = packWords(slots, total, tile.w), offsets.done()
end

local function buckets(tile)
	if not tile.bi then
		MeshTile.Geometry(tile)
		build(tile)
		MeshTile.Grew(tile)
	end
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
		local dx, dy = qx - x, qy - y
		local d = dx * dx + dy * dy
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

-- The squared distance in steps from (x, y, z) to the segment from corner a (vertex ia) to corner b (vertex ib),
-- measured from the smaller vertex, so both triangles sharing an edge give it the same distance bit for bit.
local function toEdge(ia, ax, ay, az, ib, bx, by, bz, x, y, z)
	if ib < ia then
		ax, ay, az, bx, by, bz = bx, by, bz, ax, ay, az
	end
	local ex, ey, ez = bx - ax, by - ay, bz - az
	local s = max(0, min(1, ((x - ax) * ex + (y - ay) * ey + (z - az) * ez) / (ex * ex + ey * ey + ez * ez)))
	local dx, dy, dz = ax + s * ex - x, ay + s * ey - y, az + s * ez - z
	return dx * dx + dy * dy + dz * dz
end

-- Whether the foot (fx, fy, fz) lies strictly left of corner a to corner b, seen along normal (nx, ny, nz).
local function leftOf(ax, ay, az, bx, by, bz, fx, fy, fz, nx, ny, nz)
	local ex, ey, ez = bx - ax, by - ay, bz - az
	local qx, qy, qz = fx - ax, fy - ay, fz - az
	return (ey * qz - ez * qy) * nx + (ez * qx - ex * qz) * ny + (ex * qy - ey * qx) * nz > 0
end

-- The squared distance in steps from (x, y, z), z in steps, to triangle t: to its face where the point's foot on the
-- face's plane falls strictly inside it, else to its nearest edge. A foot on a shared edge is measured to that edge
-- in both triangles, so they tie exactly; where rounding puts it inside one, both hold the same nearest point.
local function apart(tile, t, x, y, z)
	local ia, ib, ic = corners(tile, t)
	local ax, ay, az = vertex(tile, ia)
	local bx, by, bz = vertex(tile, ib)
	local cx, cy, cz = vertex(tile, ic)
	az, bz, cz = az * XY_STEPS, bz * XY_STEPS, cz * XY_STEPS
	local ux, uy, uz, vx, vy, vz = bx - ax, by - ay, bz - az, cx - ax, cy - ay, cz - az
	local nx, ny, nz = uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx
	local nn = nx * nx + ny * ny + nz * nz
	local h = ((x - ax) * nx + (y - ay) * ny + (z - az) * nz) / nn
	local fx, fy, fz = x - h * nx, y - h * ny, z - h * nz
	if
		leftOf(ax, ay, az, bx, by, bz, fx, fy, fz, nx, ny, nz)
		and leftOf(bx, by, bz, cx, cy, cz, fx, fy, fz, nx, ny, nz)
		and leftOf(cx, cy, cz, ax, ay, az, fx, fy, fz, nx, ny, nz)
	then
		return h * h * nn
	end
	return min(
		toEdge(ia, ax, ay, az, ib, bx, by, bz, x, y, z),
		toEdge(ib, bx, by, bz, ic, cx, cy, cz, x, y, z),
		toEdge(ic, cx, cy, cz, ia, ax, ay, az, x, y, z)
	)
end

---The triangle of `tile` an end at global (x, y) steps and height z yards stands on, or nil when it stands on none. An
---end in the air lands where it would fall: on the triangle holding (x, y) whose surface there is nearest in height
---among those less than FALL_SAFE below z and at most STEP_UP above it, so a falling player lands on the ground under
---them, not the ledge they left. A stored height is within HEIGHT_ERROR of the client's surface (docs/nav-format.md
---2.2), so an end standing on its floor may lie under it; the player's step lifts them onto it, the bound off-mesh
---ends attach within. An end's height has an error of its own besides: a spawn's or another navmesh's height stands
---off the client's surface by its source's bounds, under a sloped floor most, and nothing here knows which source gave
---it. So where the lowest surface overhead is dry, the end is either in the air under that floor or on it with its
---height low, and it takes whichever surface, that floor or the one it would land on, its height is nearer: the one
---that needs the smaller error to explain it. With nothing in reach below, an end whose lowest surface overhead is a
---liquid's is in that liquid, swimming, and stands on its surface above it (the client's liquid status: a point under
---a liquid's surface with nothing solid between is submerged in it); under a liquid with ground in reach below, it
---stands on that ground; a dry surface lower than any liquid over it, the bed of a lake over a cave, keeps the end out
---of the water. An exact tie goes to the smaller triangle.
function MeshTile.Stand(tile, x, y, z)
	local best, bestD
	local over, overH, wet -- the lowest triangle overhead, its height there, and whether a liquid's lies that low
	MeshTile.Stack(tile, x, y, function(t)
		local h = MeshTile.Height(tile, t, x, y)
		if h <= z + STEP_UP and z - h < FALL_SAFE then
			local d = (h - z) * (h - z)
			if not best or d < bestD or d == bestD and t < best then
				best, bestD = t, d
			end
		elseif h > z + STEP_UP then
			local liquid = class(tile, t) >= LIQUID
			if not over or h < overH or h == overH and (liquid and not wet or liquid == wet and t < over) then
				over, overH, wet = t, h, liquid
			end
		end
	end)
	if best then
		local d = over and not wet and (overH - z) * (overH - z)
		if d and (d < bestD or d == bestD and over < best) then
			return over
		end
		return best
	elseif wet then
		return over
	end
end

---The triangle of `tile` an end at global (x, y) steps and height z yards (nil: unknown) stands on, its distance in
---the plane from (x, y) in steps, and the squared distance it was ranked by; nil for a tile with no triangles. With a
---height, the triangle MeshTile.Stand gives, at distance 0; otherwise, or where it gives none, the triangle nearest in
---space (heights in steps, as tools/baker/mesh_in.py snap ranks a fall's ends); with no height, the nearest in the
---plane. The point may lie outside the tile. An exact tie goes to the smaller triangle.
function MeshTile.Locate(tile, x, y, z)
	if z then
		local t = MeshTile.Stand(tile, x, y, z)
		if t then
			return t, 0, 0
		end
	end
	local bi, bo = buckets(tile)
	local best, bestD = nil, huge
	local function consider(t, d)
		if d < bestD or d == bestD and t < best then
			best, bestD = t, d
		end
	end
	local ci, cj = cellOf(x - tile.gx), cellOf(y - tile.gy)
	local lx, ly = x - tile.gx - XY_BIAS, y - tile.gy - XY_BIAS
	local zs = z and z * XY_STEPS
	local seen, scanned = {}, 0
	local function visit(i, j)
		if i < 0 or i >= CELLS or j < 0 or j >= CELLS then
			return
		end
		local k = i * CELLS + j + 1
		for s = offset(bo, k), offset(bo, k + 1) - 1 do
			local t = word(bi, tile.w, s)
			if not seen[t] then
				seen[t] = true
				scanned = scanned + 1
				if scanned % 64 == 0 then
					Check()
				end
				if zs then
					consider(t, apart(tile, t, x, y, zs))
				else
					local _, _, plan = nearest(tile, t, x, y)
					consider(t, plan * plan)
				end
			end
		end
	end
	-- Rings of cells around the point's own: a triangle in no cell within ring r lies wholly beyond those cells, so at
	-- least `room` from the point in the plane, and no nearer in space.
	for r = 0, CELLS - 1 do
		local i0, i1, j0, j1 = ci - r, ci + r, cj - r, cj + r
		for i = i0, i1 do
			visit(i, j0)
			if r > 0 then
				visit(i, j1)
			end
		end
		for j = j0 + 1, j1 - 1 do
			visit(i0, j)
			visit(i1, j)
		end
		local room = huge
		if i0 > 0 then
			room = min(room, lx - i0 * CELL)
		end
		if i1 < CELLS - 1 then
			room = min(room, (i1 + 1) * CELL - lx)
		end
		if j0 > 0 then
			room = min(room, ly - j0 * CELL)
		end
		if j1 < CELLS - 1 then
			room = min(room, (j1 + 1) * CELL - ly)
		end
		if room == huge or best and bestD < room * room then
			break
		end
	end
	if not best then
		return nil
	end
	local _, _, d = nearest(tile, best, x, y)
	return best, d, bestD
end

-- The cache --------------------------------------------------------------------------------------------------------

-- Decoded tiles by map and key, least recently used evicted once their bytes pass `budget` unless a running search pins
-- them. The budget is the heap the walking map may hold in decoded tiles (the whole mesh stays near 50 MB with the
-- block strings, which the client cannot unload).
MeshTile.budget = 50 * 1024 * 1024
-- charged[id] is what tile id last weighed (MeshTile.Bytes) and total their sum, so a cache hit costs no weighing.
local cache, order, pins, charged, total = {}, {}, {}, {}, 0

local function weigh(value, seen)
	local kind = type(value)
	if kind == "string" then
		return #value
	elseif kind ~= "table" or seen[value] then
		return 0
	end
	seen[value] = true
	-- A weak-valued table (a lazy decode: tile.fall, FallFrom's lists) holds no value a collection keeps, as its
	-- values live only while a reader holds them and what a tile keeps of them is counted where it keeps them
	-- (`readBytes`). What it holds is the packed data it decodes from, kept in its metatable's `held`.
	local meta = getmetatable(value)
	if meta and type(meta.__mode) == "string" and meta.__mode:find("v", 1, true) then
		return 40 + weigh(meta.held, seen)
	end
	local bytes, n = 40, 0 -- the table
	for k, v in pairs(value) do
		bytes = bytes + 40 + weigh(k, seen) + weigh(v, seen)
		n = n + 1
		if n % 256 == 0 then
			Check()
		end
	end
	return bytes
end

---The bytes a decoded tile holds: its strings and tables, as Lua 5.1 lays them out. A tile gains fields as its
---sections decode, and each field is weighed when it is set or replaced. What grows inside a field (decoded record
---rows, derived landings, the key memos, portal rows) is added as it is kept (`readBytes`).
-- tile fields Bytes leaves out: its own accounting and the kept records, counted as kept
local UNWEIGHED = { weighedAs = true, weighedBytes = true, bytes = true, read = true, readBytes = true }

function MeshTile.Bytes(tile)
	local was, wb = tile.weighedAs, tile.weighedBytes
	if not was then
		-- weak: a field's replaced value is not kept for the comparison; one collected reads as changed
		was, wb = setmetatable({}, { __mode = "v" }), {}
		tile.weighedAs, tile.weighedBytes, tile.bytes = was, wb, 0
	end
	local bytes = tile.bytes
	for k, v in pairs(tile) do
		if not UNWEIGHED[k] and was[k] ~= v then
			local b = 40 + weigh(v, { [tile] = true })
			bytes = bytes + b - (wb[k] or 0)
			was[k], wb[k] = v, b
		end
	end
	for k, b in pairs(wb) do
		if tile[k] == nil then
			bytes = bytes - b
			was[k], wb[k] = nil, nil
		end
	end
	tile.bytes = bytes
	return bytes + (tile.readBytes or 0)
end

---The bytes table `value` holds (Bytes' measure), counting the tables it reaches once and `skip`'s not at all.
function MeshTile.Weigh(value, skip)
	return weigh(value, { [skip] = true })
end

-- Weighs tile `id` again and moves the running total by what it gained.
local function charge(id)
	local bytes = MeshTile.Bytes(cache[id])
	total = total + bytes - (charged[id] or 0)
	charged[id] = bytes
end

local function drop(i)
	local id = table.remove(order, i)
	total = total - (charged[id] or 0)
	cache[id], charged[id] = nil, nil
end

-- Evicts least recently used unpinned tiles until the budget holds. The tile just touched (last in order) stays: its
-- caller is about to use it. Returns false when pins alone keep the cache over the budget.
local function evict()
	while total > MeshTile.budget do
		local victim
		for i = 1, #order - 1 do
			if not pins[order[i]] then
				victim = i
				break
			end
		end
		if not victim then
			return #order <= 1
		end
		drop(victim)
	end
	return true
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

-- Far copies come FAR_GROUP x FAR_GROUP tiles to a stream keyed by the group's first tile (docs/nav-format.md 3): a
-- varint length per tile in row-major order (0 for none), then the copies. The last group inflated is kept, as a
-- walk reads the far copies of neighbouring tiles together.
local FAR_GROUP = 4
local groupId, group

---Tile (row, col)'s inflated far copy, or nil when its group has none.
function MeshTile.FarBlob(map, row, col)
	local row0, col0 = row - row % FAR_GROUP, col - col % FAR_GROUP
	local id = map * MAP + row0 * ROW + col0
	if groupId ~= id then
		local text = MeshTile.source(map, row0 * ROW + col0, true)
		if not text then
			return nil
		end
		group, groupId = MeshTile.inflate(text), id
	end
	local slot, pos, at, len = row % FAR_GROUP * FAR_GROUP + col % FAR_GROUP, 1, 0, 0
	for i = 0, FAR_GROUP * FAR_GROUP - 1 do
		local n
		n, pos = varint(group, pos)
		if i < slot then
			at = at + n
		elseif i == slot then
			len = n
		end
	end
	return len > 0 and group:sub(pos + at, pos + at + len - 1) or nil
end

-- Tile (row, col) of `map`, or its far copy, from `into` (a cache by id) or else parsed into it; false when the map
-- has none. A miss is not kept: the index answers it again without parsing.
local function load(into, map, row, col, far)
	if row < 0 or row >= GRID or col < 0 or col >= GRID then
		return false
	end
	local id = map * MAP + row * ROW + col
	local tile = into[id]
	if not tile then
		local blob
		if far then
			blob = MeshTile.FarBlob(map, row, col)
		else
			local text = MeshTile.source(map, row * ROW + col)
			blob = text and MeshTile.inflate(text)
		end
		if not blob then
			return false
		end
		tile = MeshTile.Parse(blob, row, col)
		tile.id = id
		into[id] = tile
	end
	return tile
end

local OVER = "the mesh tiles a search holds pass the heap budget"

---Tile (row, col) of `map` with its header parsed (sections decode on first use), or false when the map has none.
function MeshTile.Get(map, row, col)
	local tile = load(cache, map, row, col)
	if tile then
		touch(tile.id)
		if not charged[tile.id] then
			charge(tile.id)
		end
		if not evict() then
			drop(#order)
			error(OVER, 0)
		end
	end
	return tile
end

---Holds the budget after `tile` grew: every lazy decode and every record a tile keeps calls it, as Get weighs a tile
---by its header alone. A decoded tile is the one in use, so it stays; a search whose pinned tiles have grown past the
---budget fails as Get does. A far copy (its own weak cache) is left alone.
function MeshTile.Grew(tile)
	if cache[tile.id] == tile then
		touch(tile.id)
		charge(tile.id)
		if not evict() then
			error(OVER, 0)
		end
	end
	return tile
end

---Tile (row, col) of `map` when it is already decoded and prepared (MeshTile.Prepare), else nil: never decodes.
---Whether `map` has tile (row, col), from its index alone: never loads or parses.
function MeshTile.Has(map, row, col)
	local data = ShortestPathForeverMesh and ShortestPathForeverMesh[map]
	return row >= 0 and row < GRID and col >= 0 and col < GRID and data and data.index[row * ROW + col] ~= nil or false
end

function MeshTile.Ready(map, row, col)
	local tile = cache[map * MAP + row * ROW + col]
	return tile and tile.bi and tile or nil
end

-- Far copies by id. Weak: a corridor search holds the far copies it reads until it ends, so they take no place among
-- the `limit` decoded tiles, and the collector frees them after.
local WEAK = { __mode = "v" }
local farCache = setmetatable({}, WEAK)

---The far copy of tile (row, col) of `map` (docs/nav-format.md 4.6): its header and gate graph, which a route that
---only crosses the tile reads (Routing/MeshWalk.lua); its id is the tile's. False when the map has none.
function MeshTile.GetFar(map, row, col)
	return load(farCache, map, row, col, true)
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
	cache, order, pins, charged, total = {}, {}, {}, {}, 0
	farCache = setmetatable({}, WEAK)
	groupId, group = nil, nil
end

function MeshTile.Resident()
	return #order
end

---Whether any tile of `map` is decoded.
function MeshTile.Loaded(map)
	for _, id in ipairs(order) do
		if floor(id / MAP) == map then
			return true
		end
	end
	return false
end

-- Floors ------------------------------------------------------------------------------------------------------------

---Builds what a reader outside a walk needs: geometry, gate bindings and the bucket index. Yields under the deadline.
function MeshTile.Prepare(tile)
	MeshTile.Bind(tile)
	buckets(tile)
	return tile
end

---Whether triangle t of `tile` meets the box [x0, x1] by [y0, y1] in global steps, edges included: the boxes overlap
---and no edge has the whole box outside it (exact; a point is a box with x0 = x1 and y0 = y1).
function MeshTile.Touches(tile, t, x0, y0, x1, y1)
	local a, b, c = corners(tile, t)
	local ax, ay = vertex(tile, a)
	local bx, by = vertex(tile, b)
	local cx, cy = vertex(tile, c)
	if max(ax, bx, cx) < x0 or min(ax, bx, cx) > x1 or max(ay, by, cy) < y0 or min(ay, by, cy) > y1 then
		return false
	end
	for k = 1, 3 do
		local px, py, qx, qy = ax, ay, bx, by
		if k == 2 then
			px, py, qx, qy = bx, by, cx, cy
		elseif k == 3 then
			px, py, qx, qy = cx, cy, ax, ay
		end
		if
			cross(px, py, qx, qy, x0, y0) < 0
			and cross(px, py, qx, qy, x1, y0) < 0
			and cross(px, py, qx, qy, x0, y1) < 0
			and cross(px, py, qx, qy, x1, y1) < 0
		then
			return false
		end
	end
	return true
end

---Calls fn(t) for each triangle of `tile` holding global (x, y) steps, edges and corners included.
---Calls fn(t) for each triangle whose bucket cells meet the box x0..x1, y0..y1 (the tile's own frame, steps), once
---each: a superset of the triangles that meet the box.
-- Near's visited marks: seen[t] == stamp for a triangle this call has passed, so no call allocates its own set.
local seen, stamp = {}, 0
function MeshTile.Near(tile, x0, y0, x1, y1, fn)
	local bi, bo = buckets(tile)
	stamp = stamp + 1
	local mine = stamp
	for i = cellOf(x0), cellOf(x1) do
		for j = cellOf(y0), cellOf(y1) do
			local k = i * CELLS + j + 1
			for o = offset(bo, k), offset(bo, k + 1) - 1 do
				local t = word(bi, tile.w, o)
				if seen[t] ~= mine then
					seen[t] = mine
					fn(t)
				end
			end
		end
	end
end

function MeshTile.Stack(tile, x, y, fn)
	local bi, bo = buckets(tile)
	local k = cellOf(x - tile.gx) * CELLS + cellOf(y - tile.gy) + 1
	for i = offset(bo, k), offset(bo, k + 1) - 1 do
		local t = word(bi, tile.w, i)
		if MeshTile.Touches(tile, t, x, y, x, y) then
			fn(t)
		end
	end
end

---Calls fn(other, u) for each triangle across edge e of t: the one sharing the edge, the triangles a join meets there,
---or on a border gate every triangle on its peer gates' edges in the tile get(row, col) gives (nil: not entered).
function MeshTile.Beyond(tile, t, e, get, fn)
	local u = across(tile, t, e)
	if u ~= OPEN then
		return fn(tile, u)
	end
	local first, n = MeshTile.Joined(tile, t * 3 + e)
	if n > 0 then
		for j = first, first + n - 1 do
			fn(tile, floor(MeshTile.JoinTo(tile, j) / 3))
		end
		return
	end
	local g = tile.edgeGate[t * 3 + e]
	local other = g and get(MeshTile.Beside(tile.row, tile.col, tile.gate[g].side))
	if not other then
		return
	end
	local peers = tile.gate[g].peers
	for i = 1, #peers, 3 do
		for _, kb in ipairs(other.gateEdges[peers[i] + 1] or {}) do
			fn(other, floor(kb / 3))
		end
	end
end
