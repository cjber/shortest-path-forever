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
local floor, ceil, sqrt, log, exp, max, abs = math.floor, math.ceil, math.sqrt, math.log, math.exp, math.max, math.abs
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

---The code of cost c (steps) between two kept points, ESCAPE when no code reaches it.
function Coarse.Code(c, x0, y0, x1, y1)
	local b = base(x0, y0, x1, y1)
	if c <= b then
		return 1
	end
	local q = 1 + floor(log(c / b) / LOG_RATIO + 0.5)
	return q < ESCAPE and q or ESCAPE
end

---A fixed place's point as the layer matches it: tenths of a yard, offset so both stay positive.
function Coarse.PlaceKey(p)
	return floor(p.x * 10 + 0.5) + 1000000, floor(p.y * 10 + 0.5) + 1000000
end

-- Decoding ------------------------------------------------------------------------------------------------------------

local factor = {}
for q = 1, ESCAPE - 1 do
	factor[q] = exp((q - 1) * LOG_RATIO)
end

local maps = {}
-- Between the two directions this caps cached inner rows at about 3 MiB per map,
-- including the array growth overhead. Keep an oversized active square by itself.
local INNER_CACHE_EDGES = 125000

-- Map `map`'s layer indexed: entrances 1..n with ex, ey (global steps), node (gate-graph state, tile key * KEY +
-- node) and sq (square); first[s] and last[s], the entrances of square s; the ways out of entrance i at
-- lazy inner rows followed by the eager cross rows at crossAt[i] .. crossAt[i + 1] - 1; places by key.
local setBits = {}
for value = 0, 255 do
	local offsets, bits = {}, value
	for offset = 0, 7 do
		if bits % 2 == 1 then
			offsets[#offsets + 1] = offset
		end
		bits = floor(bits / 2)
	end
	setBits[value] = offsets
end

local function componentRoot(components, i)
	while components[i] ~= i do
		components[i] = components[components[i]]
		i = components[i]
	end
	return i
end

local function decode(map)
	local text = ShortestPathForeverMeshCoarse and ShortestPathForeverMeshCoarse[map]
	if not text then
		return nil
	end
	local s = T.inflate(text)
	local pos = 1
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
	local total, bitBytes = 0, 0
	for i = 1, #squares do
		total, bitBytes = total + counts[i], bitBytes + counts[i] * ceil(counts[i] / 8)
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
	-- inner ways, square by square: every entrance row's bits (one for each entrance it reaches), then every row's
	-- codes, one per way. Index the byte ranges and union the topology without decoding any costs.
	local bitPos = base0 + 6 * total + 1
	pos = bitPos + bitBytes
	local components, descriptors = {}, {}
	for i = 1, n do
		components[i] = i
	end
	local innerCounts = {}
	for _, sk in ipairs(squares) do
		local a, b = first[sk], last[sk]
		descriptors[sk] = { bitPos, pos }
		for i = a, b do
			local root = componentRoot(components, i)
			local count = 0
			for start = a, b, 8 do
				local offsets = setBits[byte(s, bitPos)]
				bitPos = bitPos + 1
				for ii = 1, #offsets do
					local j = start + offsets[ii]
					if j > b then
						break
					end
					local q = u8()
					if q == ESCAPE then
						varint()
					end
					count = count + 1
					components[componentRoot(components, j)] = root
				end
			end
			innerCounts[i] = count
			Check()
		end
	end
	d.innerCounts = innerCounts
	d.innerSource, d.innerDescriptors = s, descriptors
	d.squareCache, d.squareEdges, d.squareClock = {}, 0, 0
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
		components[componentRoot(components, j)] = componentRoot(components, a)
		crossTo[m] = j
		pos = at[3]
		local q = u8()
		crossCost[m] = q == ESCAPE and varint() / 4 * STEPS or base(ex[a], ey[a], ex[j], ey[j]) * factor[q]
		at[3] = pos
		if edge % 128 == 0 then
			Check()
		end
	end
	pos = after
	for i = a + 1, n + 1 do
		crossAt[i] = m + 1
	end
	for i = 1, n do
		components[i] = componentRoot(components, i)
		Check()
	end
	d.components = components
	d.crossTo, d.crossCost, d.crossAt = crossTo, crossCost, crossAt
	-- places: key, point, square, then the cost to and from each entrance of the square (quarter yards plus one, 0 for
	-- none)
	for _ = 1, varint() do
		local len = u8()
		local key = s:sub(pos, pos + len - 1)
		pos = pos + len
		local qx, qy = varint(), varint()
		local sk = u16()
		local to, from = {}, {}
		for i = first[sk], last[sk] do
			local c = varint()
			to[i] = c > 0 and (c - 1) / 4 * STEPS or nil
			c = varint()
			from[i] = c > 0 and (c - 1) / 4 * STEPS or nil
		end
		d.places[key] = { qx = qx, qy = qy, square = sk, to = to, from = from }
		Check()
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
		d = decode(map) or false
		maps[map] = d
	end
	return d or nil
end

---The layer's entry for a batch target ({ kind, id, x, y } as Routing/Planner.lua Places gives it): its costs to and
---from its square's entrances, or nil when it is not a place the layer baked.
function Coarse.PlaceOf(d, target)
	local place = target.kind and d.places[target.kind .. tostring(target.id)]
	if place then
		local qx, qy = Coarse.PlaceKey(target)
		if place.qx == qx and place.qy == qy then
			return place
		end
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
	local components = d.components
	local starts = {}
	for i in pairs(seeds) do
		starts[components[i]] = true
	end
	for i in pairs(want) do
		if starts[components[i]] then
			return true
		end
	end
	return false
end

-- A cache entry stores the outgoing square rows and, when requested, their transpose.
-- A weight is decoded once, from the original directional code and source.
local function squareRows(d, sk, back)
	local cache = d.squareCache
	local rows = cache[sk]
	d.squareClock = d.squareClock + 1
	if not rows then
		local s, descriptor = d.innerSource, d.innerDescriptors[sk]
		local bitPos, pos = descriptor[1], descriptor[2]
		local ex, ey, counts = d.ex, d.ey, d.innerCounts
		local a, b = d.first[sk], d.last[sk]
		local to, cost, at = {}, {}, {}
		local k = 0
		for i = a, b do
			at[i - a + 1] = k + 1
			local x, y = ex[i], ey[i]
			local left = counts[i]
			for start = a, b, 8 do
				if left == 0 then
					bitPos = bitPos + floor((b - start) / 8) + 1
					break
				end
				local offsets = setBits[byte(s, bitPos)]
				bitPos = bitPos + 1
				for ii = 1, #offsets do
					local j = start + offsets[ii]
					if j > b then
						break
					end
					local q = byte(s, pos)
					local w
					pos = pos + 1
					if q == ESCAPE then
						local v, m = 0, 1
						repeat
							q = byte(s, pos)
							pos = pos + 1
							v, m = v + q % 128 * m, m * 128
						until q < 128
						w = v / 4 * STEPS
					else
						w = base(x, y, ex[j], ey[j]) * factor[q]
					end
					k = k + 1
					to[k], cost[k] = j, w
					left = left - 1
				end
			end
			Check()
		end
		at[b - a + 2] = k + 1
		rows = { to = to, cost = cost, at = at, a = a, b = b, edges = k, weight = k }
		cache[sk] = rows
		d.squareEdges = d.squareEdges + k
	end
	rows.touched = d.squareClock
	if back and not rows.backAt then
		local a, b, count = rows.a, rows.b, {}
		local n = b - a + 1
		for i = 1, n do
			count[i] = 0
		end
		for k = 1, rows.edges do
			local j = rows.to[k] - a + 1
			count[j] = count[j] + 1
		end
		local to, cost, at, fill = {}, {}, {}, {}
		local k = 1
		for i = 1, n do
			at[i], fill[i] = k, k
			k = k + count[i]
		end
		at[n + 1] = k
		for i = 1, n do
			for e = rows.at[i], rows.at[i + 1] - 1 do
				local j = rows.to[e] - a + 1
				to[fill[j]], cost[fill[j]] = i + a - 1, rows.cost[e]
				fill[j] = fill[j] + 1
			end
			Check()
		end
		rows.backTo, rows.backCost, rows.backAt = to, cost, at
		rows.weight = rows.weight + rows.edges
		d.squareEdges = d.squareEdges + rows.edges
	end
	while d.squareEdges > INNER_CACHE_EDGES do
		local oldest, stamp
		for key, entry in pairs(cache) do
			if key ~= sk and (not stamp or entry.touched < stamp) then
				oldest, stamp = key, entry.touched
			end
		end
		if not oldest then
			break
		end
		d.squareEdges = d.squareEdges - cache[oldest].weight
		cache[oldest] = nil
	end
	if back then
		return rows.backTo, rows.backCost, rows.backAt
	end
	return rows.to, rows.cost, rows.at
end

---Dijkstra over the layer of `map` from seeds { [entrance] = cost (steps) }, lengths { [entrance] = steps } the seeds'
---walks with no hazard charged, the ways charged by the hazard profile `hz` (nil for none), a walk backwards to the
---seeds when `back`. Returns st: st.run(want, first) settles entrances until every entrance in `want` is settled (with
---`first`, one of them, returned) or none is left, answering "halt" when st.halt() says stop (run it again to carry
---on); st.done[i] is entrance i's settled cost and st.real[i] that walk's length with no hazard charged.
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
	local best, done, real = {}, {}, {}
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
	local function relax(j, c, r)
		if not done[j] and (not best[j] or c < best[j]) then
			best[j], real[j] = c, r
			push(c, j)
		end
	end
	for i, c in pairs(seeds) do
		relax(i, c, lengths[i])
	end
	---@class SPFCoarseSearch
	---@field halt fun(): boolean?
	local st = { done = done, real = real }
	function st.top()
		return hn > 0 and hc[1] or nil
	end
	function st.run(want, first)
		local lastSquare, innerTo, innerCost, innerAt, firstRow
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
					innerTo, innerCost, innerAt = squareRows(d, sk, back)
					lastSquare, firstRow = sk, d.first[sk]
				end
				local row = i - firstRow + 1
				for k = innerAt[row], innerAt[row + 1] - 1 do
					local j, w = innerTo[k], innerCost[k]
					if not done[j] then
						relax(j, c + (f or segment(i, j)) * w, r + w)
					end
				end
				for k = crossAt[i], crossAt[i + 1] - 1 do
					local j, w = crossTo[k], crossCost[k]
					if not done[j] then
						relax(j, c + (hz and segment(i, j) or 1) * w, r + w)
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
