---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- The long-range walking layer (docs/nav-format.md 9), which tools/bake_mesh_coarse.lua bakes into
-- Data/MeshCoarse.lua: the entrances of every map square (an ADT, 4 x 4 tiles), what walking costs between each pair
-- inside a square and across each seam, and each fixed place's cost to and from its square's entrances. A batch
-- (Routing/MeshPath.lua FindMany) prices its far targets over it instead of searching the gate graph of every tile on
-- the way. Costs are a swimmer's with falls, in lattice steps, a hazard profile charging each way by the mean factor
-- on the straight line between its ends, as the planner charges any walk baked without hazards.
---@class SPFMeshCoarse
local Coarse = {}
ns.MeshCoarse = Coarse

local T = ns.MeshTile
local Check = T.Check
local floor, sqrt, log, exp, max, abs = math.floor, math.sqrt, math.log, math.exp, math.max, math.abs
local byte = string.byte
local STEPS, ROW, ORIGIN, TILE_STEPS = T.STEPS, T.ROW, T.ORIGIN, T.TILE_STEPS
-- A gate-graph state is tile key * Mesh.KEY + node (Routing/MeshCorridor.lua); the layer keeps an entrance's node
-- as its tile's place in the square times NODES plus the node.
local KEY, NODES = ns.Mesh.KEY, 4096
-- Squares are 4 tiles a side, keyed srow * SQUARE + scol.
local SIDE, SQUARE = 4, 64
-- An entrance's point is kept in units of QUANT steps from its square's low corner, MARGIN units added so a point a
-- tile's bias puts past the corner stays positive.
local QUANT, MARGIN = 8, 64
-- A cost inside a square is coded against the straight line between its entrances (no shorter than a yard): code q
-- is a cost of that line times RATIO ^ (q - 1). ESCAPE is a cost the codes cannot reach, kept in quarter yards.
local RATIO, ESCAPE = 1 + 1 / 32, 255
local LOG_RATIO = log(RATIO)
Coarse.ESCAPE, Coarse.NODES, Coarse.RATIO = ESCAPE, NODES, RATIO

---The square holding tile (row, col).
function Coarse.Square(row, col)
	return floor(row / SIDE) * SQUARE + floor(col / SIDE)
end

---Whether squares a and b are one square or touch, corners included.
function Coarse.Touching(a, b)
	return abs(floor(a / SQUARE) - floor(b / SQUARE)) <= 1 and abs(a % SQUARE - b % SQUARE) <= 1
end

---The tiles of square s, as (row, col) pairs.
function Coarse.Tiles(s)
	local r0, c0 = floor(s / SQUARE) * SIDE, s % SQUARE * SIDE
	local i = -1
	return function()
		i = i + 1
		if i < SIDE * SIDE then
			return r0 + floor(i / SIDE), c0 + i % SIDE
		end
	end
end

-- Square s's low corner in global steps: tile row r covers x from (ORIGIN - r) * TILE_STEPS up.
local function corner(s)
	local r0, c0 = floor(s / SQUARE) * SIDE, s % SQUARE * SIDE
	return (ORIGIN - r0 - SIDE + 1) * TILE_STEPS, (ORIGIN - c0 - SIDE + 1) * TILE_STEPS
end

---A point (global steps) of square s as the layer keeps it.
function Coarse.Quantize(s, x, y)
	local x0, y0 = corner(s)
	return floor((x - x0) / QUANT + 0.5) + MARGIN, floor((y - y0) / QUANT + 0.5) + MARGIN
end

---The point (global steps) a kept point of square s stands for.
function Coarse.Place(s, qx, qy)
	local x0, y0 = corner(s)
	return x0 + (qx - MARGIN) * QUANT, y0 + (qy - MARGIN) * QUANT
end

-- the length a cost between (x0, y0) and (x1, y1) is coded against
local function base(x0, y0, x1, y1)
	local dx, dy = x1 - x0, y1 - y0
	return max(sqrt(dx * dx + dy * dy), STEPS)
end

local function decodedEscape(weight, x0, y0, x1, y1)
	-- The baker rounds costs to the nearest quarter yard after coding against this base.
	assert(weight >= floor(base(x0, y0, x1, y1) / STEPS * 4 + 0.5), "invalid coarse escape weight")
	return weight / 4 * STEPS
end

---The code of cost c (steps) between two kept points, ESCAPE when no code reaches it.
function Coarse.Code(c, x0, y0, x1, y1)
	local b = base(x0, y0, x1, y1)
	if c <= b then
		return 1
	end
	local q = 1 + floor(log(c / b) / LOG_RATIO + 0.5)
	return q < ESCAPE and q or ESCAPE
end

---The place row stores XY in tenths of a yard, offset so both stay positive.
function Coarse.PlaceKey(p)
	return floor(p.x * 10 + 0.5) + 1000000, floor(p.y * 10 + 0.5) + 1000000
end

---The exact unbanded point used to bake a place's entrance costs.
function Coarse.PlaceIdentity(p)
	return string.format("%d:%.17g:%.17g:%s", p.map, p.x, p.y, p.z and string.format("%.17g", p.z) or "")
end

-- Decoding ------------------------------------------------------------------------------------------------------------

local factor = {}
for q = 1, ESCAPE - 1 do
	factor[q] = exp((q - 1) * LOG_RATIO)
end

local maps = {}
-- Each used map caches at most 2 MiB of inflated inner-row payload across both directions.
local INNER_CACHE_BYTES = 2 * 1024 * 1024

-- A map's entrance columns, its square streams, seam crossings and keyed fixed-place anchors.
local function decode(map)
	local packed = ShortestPathForeverMeshCoarse and ShortestPathForeverMeshCoarse[map]
	if not packed then
		return nil
	end
	local s = ns.MeshPhase.Whole("inflate", T.inflate, packed[1])
	assert(s:sub(1, 2) == "C3", "unsupported coarse mesh format")
	local pos = 3
	local function u8()
		pos = pos + 1
		return byte(s, pos - 1)
	end
	local function u16()
		local a, b = byte(s, pos, pos + 1)
		pos = pos + 2
		return a + b * 256
	end
	local function varint()
		local v, m = 0, 1
		while true do
			local b = byte(s, pos)
			pos = pos + 1
			if b < 128 then
				return v + b * m
			end
			v, m = v + (b - 128) * m, m * 128
		end
	end
	local d = { ex = {}, ey = {}, node = {}, sq = {}, first = {}, last = {}, places = {} }
	local ex, ey, node, sq, first, last = d.ex, d.ey, d.node, d.sq, d.first, d.last
	local squares, counts = {}, {}
	for i = 1, u16() do
		squares[i], counts[i] = u16(), u16()
	end
	local total = 0
	for i = 1, #squares do
		total = total + counts[i]
	end
	-- the entrances' node, x and y: u16 columns, all low bytes then all high bytes
	local base0 = pos - 1
	local function column(f, i)
		local at = base0 + 2 * f * total + i
		return byte(s, at) + byte(s, at + total) * 256
	end
	local n = 0
	for i, sk in ipairs(squares) do
		first[sk], last[sk] = n + 1, n + counts[i]
		local r0, c0 = floor(sk / SQUARE) * SIDE, sk % SQUARE * SIDE
		for _ = 1, counts[i] do
			n = n + 1
			local ref = column(0, n)
			local sub, nd = floor(ref / NODES), ref % NODES
			node[n] = ((r0 + floor(sub / SIDE)) * ROW + c0 + sub % SIDE) * KEY + nd
			ex[n], ey[n] = Coarse.Place(sk, column(1, n), column(2, n))
			sq[n] = sk
		end
		Check()
	end
	d.n = n
	pos = base0 + 6 * total + 1
	local componentWidth = u8()
	assert(componentWidth >= 1 and componentWidth <= 4, "invalid coarse component width")
	d.componentWidth = componentWidth
	d.components = s:sub(pos, pos + n * componentWidth - 1)
	pos = pos + n * componentWidth
	d.innerSquares = packed[2]
	d.squareCache, d.squareBytes, d.squareClock = {}, 0, 0
	-- crossings, by entrance from
	local crossTo, crossCost, crossAt = {}, {}, {}
	-- three columns, each after its length: the step in entrance from, entrance to against from, the coded cost
	local count = varint()
	local starts = {}
	for c = 1, 3 do
		local len = varint()
		starts[c] = pos
		pos = pos + len
	end
	local after = pos
	local at = { starts[1], starts[2], starts[3] }
	local function field(c)
		pos = at[c]
		local v = varint()
		at[c] = pos
		return v
	end
	local a, m = 0, 0
	for edge = 1, count do
		local na = a + field(1)
		for i = a + 1, na do
			crossAt[i] = m + 1
		end
		a = na
		local dd = field(2)
		m = m + 1
		local j = a + (dd % 2 == 0 and dd / 2 or -(dd + 1) / 2)
		crossTo[m] = j
		pos = at[3]
		local q = u8()
		crossCost[m] = q == ESCAPE and decodedEscape(varint(), ex[a], ey[a], ex[j], ey[j])
			or base(ex[a], ey[a], ex[j], ey[j]) * factor[q]
		at[3] = pos
		if edge % 128 == 0 then
			Check()
		end
	end
	pos = after
	for i = a + 1, n + 1 do
		crossAt[i] = m + 1
	end
	d.crossTo, d.crossCost, d.crossAt = crossTo, crossCost, crossAt
	-- places: key, point, square, then the cost to and from each entrance of the square (quarter yards plus one, 0 for
	-- none)
	for _ = 1, varint() do
		local len = u8()
		local key = s:sub(pos, pos + len - 1)
		pos = pos + len
		varint()
		varint()
		local sk = u16()
		local to, from = {}, {}
		for i = first[sk], last[sk] do
			local c = varint()
			to[i] = c > 0 and (c - 1) / 4 * STEPS or nil
			c = varint()
			from[i] = c > 0 and (c - 1) / 4 * STEPS or nil
		end
		d.places[key] = { square = sk, to = to, from = from }
		Check()
	end
	-- Legacy layers have no verified fixed-point identities.
	while pos <= #s do
		local keyLength = u8()
		local key = s:sub(pos, pos + keyLength - 1)
		pos = pos + keyLength
		local length = u8()
		assert(d.places[key] and pos + length - 1 <= #s, "invalid coarse place identity")
		d.places[key].identity = s:sub(pos, pos + length - 1)
		pos = pos + length
	end
	return d
end

---Whether map `map` has a layer, without decoding it.
function Coarse.Has(map)
	return ShortestPathForeverMeshCoarse ~= nil and ShortestPathForeverMeshCoarse[map] ~= nil
end

---Map `map`'s layer, indexed on first use (yielding at the slice deadline inside a job), or nil when the map has none.
function Coarse.Get(map)
	local d = maps[map]
	if d == nil then
		local was = ns.MeshPhase.Enter("tile load")
		d = decode(map) or false
		ns.MeshPhase.Enter(was)
		maps[map] = d
	end
	return d or nil
end

---The layer's entry for a batch target (as Routing/Planner.lua Places gives it): its costs to and
---from its square's entrances, or nil when it is not a place the layer baked.
function Coarse.PlaceOf(d, target)
	local place = target.kind and d.places[target.kind .. tostring(target.id)]
	if
		place
		and place.identity
		and target.map
		and not target.band
		and place.identity == Coarse.PlaceIdentity(target)
	then
		return place
	end
	return nil
end

-- Searching -----------------------------------------------------------------------------------------------------------

---Whether any seed and wanted entrance share an undirected component. A negative answer proves the directed search
---cannot reach any wanted entrance. A positive answer still needs the search.
function Coarse.Connected(d, seeds, want)
	if not next(seeds) or not next(want) then
		return false
	end
	local labels, width = d.components, d.componentWidth
	local function component(i)
		return labels:sub((i - 1) * width + 1, i * width)
	end
	local starts = {}
	for i in pairs(seeds) do
		starts[component(i)] = true
	end
	for i in pairs(want) do
		if starts[component(i)] then
			return true
		end
	end
	return false
end

local function u32(s, pos)
	local a, b, c, d = byte(s, pos, pos + 3)
	return a + 256 * b + 65536 * c + 16777216 * d
end

-- Rare escape weights stay in their sorted binary records, so the cache counts the whole payload.
local function escapeWeight(s, offset, edge)
	local lo, hi = 0, (#s + 1 - offset) / 8 - 1
	while lo <= hi do
		local mid = floor((lo + hi) / 2)
		local pos = offset + mid * 8
		local at = u32(s, pos)
		if at == edge then
			return u32(s, pos + 4)
		elseif at < edge then
			lo = mid + 1
		else
			hi = mid - 1
		end
	end
	error("missing coarse escape cost")
end

-- The inflated row index and fixed-width records share one string; rebuilding a table per edge would
-- materialize every row even when the search visits only a handful of entrances.
local function squareRows(d, sk, back)
	local packed = d.innerSquares[sk]
	if not packed then
		return
	end
	local direction = back and 2 or 1
	local key = 2 * sk + direction
	local cache = d.squareCache
	local rows = cache[key]
	if rows then
		d.squareClock = d.squareClock + 1
		rows.touched = d.squareClock
		return rows.bytes, rows.offset, rows.escapeStart
	end
	Check()
	local s = ns.MeshPhase.Whole("inflate", T.inflate, packed[direction])
	Check()
	local n = d.last[sk] - d.first[sk] + 1
	local offset = (n + 1) * 4 + 1
	assert(#s >= offset - 1 and u32(s, 1) == 0, "invalid coarse row index")
	local edgeCount = u32(s, n * 4 + 1)
	local escapeStart = offset + 3 * edgeCount
	assert(escapeStart <= #s + 1 and (#s + 1 - escapeStart) % 8 == 0, "invalid coarse row stream length")
	local previous = 0
	for pos = 5, n * 4 - 3, 4 do
		local at = u32(s, pos)
		assert(at >= previous and at <= edgeCount, "invalid coarse row offset")
		previous = at
		if pos % 256 == 1 then
			Check()
		end
	end
	previous = -1
	for pos = escapeStart, #s, 8 do
		local edge = u32(s, pos)
		assert(edge > previous and edge < edgeCount, "invalid coarse escape index")
		assert(byte(s, offset + 3 * edge + 2) == ESCAPE, "coarse escape cost on a regular edge")
		previous = edge
		if (pos - escapeStart) % 512 == 504 then
			Check()
		end
	end
	-- Another sliced search can finish preparing the same row while this one yields.
	rows = cache[key]
	if rows then
		d.squareClock = d.squareClock + 1
		rows.touched = d.squareClock
		return rows.bytes, rows.offset, rows.escapeStart
	end
	if #s > INNER_CACHE_BYTES then
		return s, offset, escapeStart
	end
	d.squareClock = d.squareClock + 1
	cache[key] = { bytes = s, offset = offset, escapeStart = escapeStart, touched = d.squareClock }
	d.squareBytes = d.squareBytes + #s
	while d.squareBytes > INNER_CACHE_BYTES do
		local oldest, stamp
		for k, entry in pairs(cache) do
			if k ~= key and (not stamp or entry.touched < stamp) then
				oldest, stamp = k, entry.touched
			end
		end
		if not oldest then
			break
		end
		d.squareBytes = d.squareBytes - #cache[oldest].bytes
		cache[oldest] = nil
	end
	Check()
	return s, offset, escapeStart
end

---Dijkstra over the layer of `map` from seeds { [entrance] = cost (steps) }, lengths { [entrance] = steps } the seeds'
---walks with no hazard charged, the ways charged by the hazard profile `hz` (nil for none), a walk backwards to the
---seeds when `back`. Returns st: st.run(want, first) settles entrances until every entrance in `want` is settled (with
---`first`, one of them, returned) or none is left, answering "halt" when st.halt() says stop (run it again to carry
---on); st.done[i] is entrance i's settled cost, st.real[i] that walk's length with no hazard charged and st.parent[i]
---the entrance its walk comes through last (nil for a seed).
function Coarse.Search(map, d, seeds, lengths, hz, back)
	local ex, ey = d.ex, d.ey
	local crossTo, crossCost, crossAt = d.crossTo, d.crossCost, d.crossAt
	if back then
		crossTo, crossCost, crossAt = d.backCrossTo, d.backCrossCost, d.backCrossAt
	end
	-- the factor over a square's whole ground, or false where it varies inside it
	local factors = {}
	local function factorOf(sk)
		local f = factors[sk]
		if f == nil then
			f = 1
			if hz then
				local x0, y0 = corner(sk)
				local span = SIDE * TILE_STEPS
				f = hz.Uniform(map, x0 / STEPS, y0 / STEPS, (x0 + span) / STEPS, (y0 + span) / STEPS) or false
			end
			factors[sk] = f
		end
		return f
	end
	local function segment(i, j)
		return hz.Segment(map, ex[i] / STEPS, ey[i] / STEPS, ex[j] / STEPS, ey[j] / STEPS)
	end
	local best, done, real, parent = {}, {}, {}, {}
	local hc, hi, hn = {}, {}, 0
	local function push(c, id)
		hn = hn + 1
		local j = hn
		while j > 1 do
			local p = floor(j / 2)
			if hc[p] <= c then
				break
			end
			hc[j], hi[j] = hc[p], hi[p]
			j = p
		end
		hc[j], hi[j] = c, id
	end
	local function pop()
		local c, id = hc[1], hi[1]
		local lc, li = hc[hn], hi[hn]
		hc[hn], hi[hn], hn = nil, nil, hn - 1
		if hn > 0 then
			local j = 1
			while true do
				local l, sm, sc = 2 * j, j, lc
				if l <= hn and hc[l] < sc then
					sm, sc = l, hc[l]
				end
				if l + 1 <= hn and hc[l + 1] < sc then
					sm = l + 1
				end
				if sm == j then
					break
				end
				hc[j], hi[j] = hc[sm], hi[sm]
				j = sm
			end
			hc[j], hi[j] = lc, li
		end
		return c, id
	end
	local function relax(j, c, r, from)
		if not done[j] and (not best[j] or c < best[j]) then
			best[j], real[j], parent[j] = c, r, from
			push(c, j)
		end
	end
	for i, c in pairs(seeds) do
		relax(i, c, lengths[i])
	end
	---@class SPFCoarseSearch
	---@field halt fun(): boolean?
	local st = { done = done, real = real, parent = parent }
	function st.top()
		return hn > 0 and hc[1] or nil
	end
	function st.run(want, first)
		local lastSquare, inner, offset, escapeStart, firstRow, lastRow
		local left = 0
		for i in pairs(want or {}) do
			if not done[i] then
				left = left + 1
			end
		end
		if want and left == 0 then
			return
		end
		while hn > 0 do
			local c, i = pop()
			if not done[i] and c <= best[i] then
				done[i] = c
				local r = real[i]
				local sk = d.sq[i]
				local f = factorOf(sk)
				if sk ~= lastSquare then
					inner, offset, escapeStart = squareRows(d, sk, back)
					lastSquare, firstRow, lastRow = sk, d.first[sk], d.last[sk]
				end
				if inner then
					local row = (i - firstRow) * 4 + 1
					local firstEdge, lastEdge = u32(inner, row), u32(inner, row + 4)
					local x, y = ex[i], ey[i]
					for k = offset + 3 * firstEdge, offset + 3 * (lastEdge - 1), 3 do
						local lo, high, code = byte(inner, k, k + 2)
						local j = firstRow + lo + 256 * high
						if j > lastRow or code == 0 then
							error("invalid coarse inner edge")
						end
						local escaped = code == ESCAPE
							and decodedEscape(escapeWeight(inner, escapeStart, (k - offset) / 3), x, y, ex[j], ey[j])
						if not done[j] then
							local w = escaped or base(x, y, ex[j], ey[j]) * factor[code]
							-- Segment only adds penalties, so even the uncharged way must improve the label.
							if f or not best[j] or c + w < best[j] then
								relax(j, c + (f or segment(i, j)) * w, r + w, i)
							end
						end
					end
				end
				for k = crossAt[i], crossAt[i + 1] - 1 do
					local j, w = crossTo[k], crossCost[k]
					if not done[j] and (not hz or not best[j] or c + w < best[j]) then
						relax(j, c + (hz and segment(i, j) or 1) * w, r + w, i)
					end
				end
				Check()
				if want and want[i] then
					left = left - 1
					if left == 0 or first then
						return i
					end
				end
				if st.halt and st.halt() then
					return "halt"
				end
			end
		end
	end
	return st
end

---The layer's crossings reversed once per map for searches backwards (a batch measuring to the goal).
function Coarse.Reverse(d)
	if d.backCrossAt then
		return
	end
	local function flip(to, cost, at)
		local count = {}
		for i = 1, d.n do
			count[i] = 0
		end
		for k = 1, #to do
			count[to[k]] = count[to[k]] + 1
		end
		local rAt, rTo, rCost, fill = {}, {}, {}, {}
		local k = 1
		for i = 1, d.n do
			rAt[i], fill[i] = k, k
			k = k + count[i]
		end
		rAt[d.n + 1] = k
		for i = 1, d.n do
			for e = at[i], at[i + 1] - 1 do
				local j = to[e]
				rTo[fill[j]], rCost[fill[j]] = i, cost[e]
				fill[j] = fill[j] + 1
			end
			Check()
		end
		return rTo, rCost, rAt
	end
	d.backCrossTo, d.backCrossCost, d.backCrossAt = flip(d.crossTo, d.crossCost, d.crossAt)
end
