---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- Walking mesh tiles (docs/nav-format.md): the blob decoder, the tile cache and the per-tile indexes the search reads.
-- A tile keeps its geometry in binary strings read with string.byte, so a dense tile costs a few hundred kilobytes
-- instead of a table slot per number. Sections decode on first use: S1 to enter a tile, S2 to cross its border, S3
-- for the gate graph (S2 and S3 in Routing/MeshGraph.lua).
---@class SPFMeshTile
local MeshTile = {}
ns.MeshTile = MeshTile

local byte, char, concat, floor, unpack = string.byte, string.char, table.concat, math.floor, unpack
local min, max, sqrt, huge = math.min, math.max, math.sqrt, math.huge
local yield = coroutine.yield

local TILE_STEPS, XY_BIAS, XY_STEPS = 8000, 16, 15
local BORDER_TOLERANCE, SEAM_OVERLAP = 1, 2 -- steps, the format's border line and overlap rules (4.3)
local OPEN = 16777215 -- an adjacency slot with no neighbour
local CORNER = 32768 -- bit 15 of a vertex's height word: a walk may bend there (MeshTile.Geometry)
local STEEP = 1
local LIQUID = 2 -- classes 2 (water) and 3 (ocean) are swum unless the player walks on water
local STEP_UP = 2 -- yd, the player's step (tools/baker/mesh_in.py STEP_UP)
local FALL_SAFE = 14.57 -- yd, a fall shorter than this takes nothing (Player::HandleFall ignores it)

MeshTile.TILE = 1600 / 3
MeshTile.STEPS = XY_STEPS
MeshTile.OPEN = OPEN
MeshTile.CORNER = CORNER
MeshTile.TILE_STEPS, MeshTile.XY_BIAS = TILE_STEPS, XY_BIAS
MeshTile.BORDER_TOLERANCE, MeshTile.SEAM_OVERLAP = BORDER_TOLERANCE, SEAM_OVERLAP
MeshTile.FALL_SAFE = FALL_SAFE
-- yd, E of nav-format 2.2: a stored height on a ground or steep floor is within this of the client's surface, the
-- vertex bound plus the simplify bound (tools/baker/surface_gen.py simplify_bound); the larger, ground's, serves both
MeshTile.HEIGHT_ERROR = 0.76321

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
		for _ = 1, w do
			n = n + 1
			buf[n] = v % 256
			v = floor(v / 256)
		end
		if n >= 4000 then
			parts[#parts + 1] = char(unpack(buf, 1, n))
			n = 0
		end
	end
	function self.u16(v)
		self.put(v, 2)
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

local function word(s, w, k)
	return wordAt(s, k * w + 1, w)
end
MeshTile.word = word

-- Bytes a word needs to hold 0 to n.
local function width(n)
	return n <= 255 and 1 or n <= 65535 and 2 or 3
end

-- Inflating a stored tile, one zlib block, with the client's own decoder. Specs replace it.
function MeshTile.inflate(text)
	return C_EncodingUtil.DecompressString(text, Enum.CompressionMethod.Zlib)
end

---The LoadOnDemand addon holding tile `key` (row * 100 + col) of `map` when blocks are `side` tiles square
---(tools/pack_mesh.py names them).
function MeshTile.Block(map, key, side)
	local row, col = floor(key / 100), key % 100
	return string.format("ShortestPathForeverMesh%d_%02d_%02d", map, floor(row / side), floor(col / side))
end

-- The stored text of tile `key` on `map`, or nil when the map has no such tile. Data/MeshIndex.lua lists the tiles;
-- a tile's block addon loads on its first read and fills `tiles` with every tile of the block.
function MeshTile.source(map, key)
	local data = ShortestPathForeverMesh and ShortestPathForeverMesh[map]
	if not (data and data.index[key]) then
		return nil
	end
	if data.tiles[key] == nil then
		C_AddOns.LoadAddOn(MeshTile.Block(map, key, data.side))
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
	assert(version == 3, "unknown mesh tile version " .. version)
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
		coding = coding,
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
	tile.nincoming, p = varint(s0, p)
	tile.nnodes, p = varint(s0, p)
	tile.nedges = varint(s0, p)
	-- index strings hold w bytes an index, and 256^w - 1 stands for OPEN in them
	tile.w = max(2, width(max(tile.nv, tile.nt)))
	tile.open = 256 ^ tile.w - 1
	tile.pw = width(tile.npieces - 1)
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
MeshTile.onLine = onLine

-- S1 vertices and triangles in coding 0: vertex deltas, then high-water corners. Returns the vertices' x, y, z
-- (1-based lists), the corners (flat, 1-based), no entry list, and the position after them.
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
	local tri, high = {}, -1
	for i = 1, tile.nt * 3 do
		local k
		k, pos = varint(s, pos)
		if k == 0 then
			high = high + 1
			tri[i] = high
		else
			tri[i] = high - k + 1
		end
		if i % 6144 == 0 then
			Check()
		end
	end
	return xs, ys, zs, tri, nil, pos
end

-- The triangles of S1 coding 1 (mesh_gen.encode_s1): replays the encoder's depth-first walk over shared edges,
-- reading a decision only where the placed triangles do not settle it. Returns the flat corners, entry[t + 1] the
-- triangle the walk came from (false for a walk's first), basis[v * 3 + 1..3] the corners a, b, d that predict a
-- new vertex v as a + b - d, and the position after the walk.
local function walk(tile)
	local s, pos = tile.s1, 1
	local nv, nt = tile.nv, tile.nt
	local tri, entry, basis = {}, {}, {}
	local placed, left, right = {}, {}, {} -- placed[a * nv + b]: a placed directed edge; the rim (mesh_gen.Rim)
	local stack, top, n, high = {}, 0, 0, -1
	local function place(a, b, c, from)
		if b < a and b < c then
			a, b, c = b, c, a
		elseif c < a and c < b then
			a, b, c = c, a, b
		end
		local o = n * 3
		tri[o + 1], tri[o + 2], tri[o + 3] = a, b, c
		placed[a * nv + b], placed[b * nv + c], placed[c * nv + a] = true, true, true
		if not placed[b * nv + a] then
			left[b], right[a] = a, b
		end
		if not placed[c * nv + b] then
			left[c], right[b] = b, c
		end
		if not placed[a * nv + c] then
			left[a], right[c] = c, a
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
			if not placed[b * nv + a] then
				local d
				d, pos = varint(s, pos)
				if d > 0 then
					local c
					if d == 1 then
						high = high + 1
						c = high
						basis[c * 3 + 1], basis[c * 3 + 2], basis[c * 3 + 3] = a, b, tri[p * 3 + (e + 2) % 3 + 1]
					elseif d == 2 then
						c = left[a]
					elseif d == 3 then
						c = right[b]
					else
						c = high - d + 4
					end
					place(b, a, c, p)
				end
			end
		end
	end
	return tri, entry, basis, pos
end

-- S1 vertices and triangles in coding 1: the walk, then the position residuals against the parallelogram
-- prediction. Returns as plainS1, with the walk's entry.
local function walkedS1(tile)
	local s, nv = tile.s1, tile.nv
	local tri, entry, basis, pos = walk(tile)
	-- residuals: x and y as zigzag(r >> 2), then a byte (x & 3) + (y & 3) * 4 per vertex, z as zigzag
	local xs, ys, zs = {}, {}, {}
	for i = 1, nv do
		xs[i], pos = zigzag(s, pos)
	end
	for i = 1, nv do
		ys[i], pos = zigzag(s, pos)
	end
	for i = 1, nv do
		local lo = byte(s, pos)
		xs[i] = xs[i] * 4 + lo % 4
		ys[i] = ys[i] * 4 + floor(lo / 4)
		pos = pos + 1
	end
	local px, py, pz = 0, 0, 0
	for v = 0, nv - 1 do
		local dz
		dz, pos = zigzag(s, pos)
		local a = basis[v * 3 + 1]
		if a then
			local b, d = basis[v * 3 + 2] + 1, basis[v * 3 + 3] + 1
			a = a + 1
			px, py, pz = xs[a] + xs[b] - xs[d], ys[a] + ys[b] - ys[d], zs[a] + zs[b] - zs[d]
		end
		px, py, pz = px + xs[v + 1], py + ys[v + 1], pz + dz
		xs[v + 1], ys[v + 1], zs[v + 1] = px, py, pz
		if v % 4096 == 0 then
			Check()
		end
	end
	return xs, ys, zs, tri, entry, pos
end

---Decodes S1 into the tile's strings: v (6 bytes a vertex), t (three corners), a (three neighbours), c (attribute
---byte), p (piece). Adjacency comes from shared directed edges; the edge hash is scratch.
function MeshTile.Geometry(tile)
	if tile.t then
		return tile
	end
	local nv, nt, w = tile.nv, tile.nt, tile.w
	local xs, ys, zs
	local edge = {} -- edge[a * nv + b]: the directed edge a -> b as t * 3 + e, false when two triangles hold it
	do -- scoped so the decoder's flat arrays are garbage once packed
		local tri, entry, pos
		xs, ys, zs, tri, entry, pos = (tile.coding == 1 and walkedS1 or plainS1)(tile)
		local s = tile.s1
		local tris = Packer()
		for i = 1, nt * 3 do
			tris.put(tri[i], w)
		end
		tile.t = tris.done()
		tile.c = s:sub(pos, pos + nt - 1)
		pos = pos + nt
		-- pieces: coding 1 stores 0 for the piece of the triangle the walk came from, else piece + 1
		local pieces, own = Packer(), {}
		for t = 1, nt do
			local p
			p, pos = varint(s, pos)
			if entry then
				p = p == 0 and own[entry[t] + 1] or p - 1
				own[t] = p
			end
			pieces.put(p, tile.pw)
		end
		tile.p = pieces.done()
		-- the above stream (heights of the next surface over has_above triangles) is not read by the router

		-- adjacency: triangles join across an edge one holds a -> b and the other b -> a. A directed edge two triangles
		-- hold (folded ground the bake left in one piece) is ambiguous, so it joins nothing and stays a wall on both.
		local function hold(key, o)
			edge[key] = edge[key] == nil and o
		end
		for t = 0, nt - 1 do
			local o = t * 3
			local a, b, c = tri[o + 1], tri[o + 2], tri[o + 3]
			hold(a * nv + b, o)
			hold(b * nv + c, o + 1)
			hold(c * nv + a, o + 2)
			if t % 4096 == 0 then
				Check()
			end
		end
	end
	local adj = Packer()
	local flag, out, shore, slope = {}, {}, {}, {} -- out[v]: the open edge leaving v (t * 3 + e), false for more than one
	for t = 0, nt - 1 do
		local p = { corners(tile, t) }
		local steep, liquid = class(tile, t) == STEEP, class(tile, t) >= LIQUID
		for e = 0, 2 do
			local a, b = p[e + 1], p[(e + 1) % 3 + 1]
			local other = edge[a * nv + b] and edge[b * nv + a]
			if other then
				adj.put(floor(other / 3), w)
				if (class(tile, floor(other / 3)) >= LIQUID) ~= liquid then
					shore[a], shore[b] = true, true
				end
			else
				adj.put(tile.open, w)
				out[a] = out[a] == nil and t * 3 + e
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
	MeshTile.Gates(tile)
	local join = tile.join
	-- a join carries a cone across on its edges' common line (Routing/Mesh.lua pass); with an end off that line the cone
	-- can turn inside out and re-cover the tile without end, so the encoder refuses such a join (mesh_gen.join_keys)
	for ka, list in pairs(join) do
		for _, kb in ipairs(list) do
			local t, e, u, f = floor(ka / 3), ka % 3, floor(kb / 3), kb % 3
			local a, b = cornerOf(tile, t, e) + 1, cornerOf(tile, t, (e + 1) % 3) + 1
			local c, d = cornerOf(tile, u, f) + 1, cornerOf(tile, u, (f + 1) % 3) + 1
			local ux, uy = xs[b] - xs[a], ys[b] - ys[a]
			for _, p in ipairs({ c, d }) do
				if ux * (ys[p] - ys[a]) - uy * (xs[p] - xs[a]) ~= 0 then
					error(
						string.format("mesh tile %d_%d joins edges %d and %d off one line", tile.row, tile.col, ka, kb)
					)
				end
			end
		end
	end
	-- Corners, where a shortest walk can bend: the vertices of steep ground (walked one way only), the ends of open edges
	-- on a tile border (a walk goes on into the next tile), and the obstacle corners that jut into the walkable ground.
	-- A vertex's ground is its fan in plan, followed across shared edges and across the joins that cover the point (a
	-- join carries a cone across, so ground joined to ground is one floor to a walk). With ground all round the point
	-- once, nothing blocks a walk there; a fan that closes only after turning more than once (ground overlapping itself
	-- round the point) is a corner, as is any fan holding steep ground. Otherwise the fan runs from a wall out to a wall
	-- in, and the corner juts when it turns through more than half a circle between them; a walk only touches the
	-- others. The turn is followed edge by edge, not read from the two walls, as the fan can pass a whole circle. A
	-- vertex on two open edges out keeps its flag, as the search cannot pass between its fans, and so does one whose fan
	-- meets two joins over the same ground. The shore's vertices are kept apart in tile.shore: only a weighted walk bends
	-- there (a swum yard costs more than a run one, Routing/MeshPath.lua); a walk whose cost is its length bends only
	-- where something blocks it. The vertices of steep ground are kept in tile.slope as well: the search roots each
	-- one it reaches (Routing/Mesh.lua rootSlope).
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
				for _, kb in ipairs(join[u * 3 + g] or {}) do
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
	local verts = Packer()
	for i = 1, nv do
		assert(zs[i] >= 0 and zs[i] < CORNER, "mesh tile height out of range")
		verts.u16(xs[i])
		verts.u16(ys[i])
		verts.u16(zs[i] + (flag[i - 1] and CORNER or 0))
	end
	tile.v = verts.done()
	tile.shore = shore
	tile.slope = slope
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
		local a, b, c = corners(tile, t)
		local s = tile.v
		local pa, pb, pc = a * 6 + 1, b * 6 + 1, c * 6 + 1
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
		list.put(slots[i], tile.w)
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

-- The squared distance in steps from (x, y, z) to the segment from corner a (vertex ia) to corner b (vertex ib),
-- measured from the smaller vertex, so both triangles sharing an edge give it the same distance bit for bit.
local function toEdge(ia, ax, ay, az, ib, bx, by, bz, x, y, z)
	if ib < ia then
		ax, ay, az, bx, by, bz = bx, by, bz, ax, ay, az
	end
	local ex, ey, ez = bx - ax, by - ay, bz - az
	local s = max(0, min(1, ((x - ax) * ex + (y - ay) * ey + (z - az) * ez) / (ex * ex + ey * ey + ez * ez)))
	return (ax + s * ex - x) ^ 2 + (ay + s * ey - y) ^ 2 + (az + s * ez - z) ^ 2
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

---The triangle of `tile` an end at global (x, y) steps and height z yards (nil: unknown) stands on, and its distance
---in the plane from (x, y) in steps; nil for a tile with no triangles. An end in the air lands where it would fall:
---on the triangle holding (x, y) whose surface there is nearest in height among those less than FALL_SAFE below z and
---at most STEP_UP above it, so a falling player lands on the ground under them, not the ledge they left. A stored
---height is within half a yard of the client's surface (docs/nav-format.md), so an end standing on its floor may lie
---under it; the player's step lifts them onto it, the bound off-mesh ends attach within. With no such triangle, an end
---whose lowest surface overhead is a liquid's is in that liquid, swimming, and stands on its surface above it (the
---client's liquid status: a point under a liquid's surface with nothing solid between is submerged in it); a dry
---surface lower than any liquid over it, the bed of a lake over a cave, keeps the end out of the water. Otherwise the
---triangle nearest in space (heights in steps, as tools/baker/mesh_in.py snap ranks a fall's ends); with no height,
---the nearest in the plane. An exact tie goes to the smaller triangle.
function MeshTile.Locate(tile, x, y, z)
	local bi, bo = buckets(tile)
	local best, bestD = nil, huge
	local function consider(t, d)
		if d < bestD or d == bestD and t < best then
			best, bestD = t, d
		end
	end
	if z then
		local over, overH, wet -- the lowest triangle overhead, its height there, and whether a liquid's lies that low
		MeshTile.Stack(tile, x, y, function(t)
			local h = MeshTile.Height(tile, t, x, y)
			if h <= z + STEP_UP and z - h < FALL_SAFE then
				consider(t, (h - z) ^ 2)
			elseif h > z + STEP_UP then
				local liquid = class(tile, t) >= LIQUID
				if not over or h < overH then
					over, overH, wet = liquid and t or nil, h, liquid
				elseif h == overH and liquid then
					over, wet = (not wet or t < over) and t or over, true
				end
			end
		end)
		if best then
			return best, 0
		elseif wet then
			return over, 0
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
				if scanned % 2048 == 0 then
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
	-- least `gap` from the point in the plane, and no nearer in space.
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
		local gap = huge
		if i0 > 0 then
			gap = min(gap, lx - i0 * CELL)
		end
		if i1 < CELLS - 1 then
			gap = min(gap, (i1 + 1) * CELL - lx)
		end
		if j0 > 0 then
			gap = min(gap, ly - j0 * CELL)
		end
		if j1 < CELLS - 1 then
			gap = min(gap, (j1 + 1) * CELL - ly)
		end
		if gap == huge or best and bestD < gap * gap then
			break
		end
	end
	if not best then
		return nil
	end
	local _, _, d = nearest(tile, best, x, y)
	return best, d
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
	local list = tile.join[t * 3 + e]
	if list then
		for _, kb in ipairs(list) do
			fn(tile, floor(kb / 3))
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
