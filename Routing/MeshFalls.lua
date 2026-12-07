---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- Walking mesh tiles, the fall index and fall policy: which steps and falls leave or
-- land in each polygon, the neighbouring tile by side, and what a fall costs the player. Reads Routing/MeshGraph.lua.
---@class SPFMeshTile
local MeshTile = ns.MeshTile
local T = MeshTile

local floor = math.floor
local Check, wordAt, width, Packer, polyOf, RECORDS = T.Check, T.wordAt, T.width, T.Packer, T.polyOf, T.RECORDS

-- Record indexes by start polygon or triangle. Sorted (start, record) words back a weak cache of record lists.
local function byStart(tile, keys, maxStart, cacheMissing)
	table.sort(keys)
	local pw, fw = width(maxStart), width(tile.nfalls)
	local stride, n = pw + fw, #keys
	local packed = Packer()
	for _, k in ipairs(keys) do
		packed.put(floor(k / RECORDS), pw)
		packed.put(k % RECORDS, fw)
	end
	local s = packed.done()
	return setmetatable({}, {
		__mode = "v",
		held = s,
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
			-- Only polygon lookups cache misses. Reverse triangle lookups check a packed bitmap first.
			if list or cacheMissing then
				rawset(lists, P, list or false)
			end
			return list
		end,
	})
end

---The steps and falls leaving each polygon, fallFrom[P], as lists of record indexes found when read, nil
---for none. Needs Polygons and Records. It reads each record's ledge triangle only: a landing is derived from the
---tile's geometry (Routing/MeshGraph.lua `derive`), so the index leaves it to the records a walk reads.
function MeshTile.FallFrom(tile)
	if not tile.fallFrom then
		local from = {}
		tile.eachStart(function(f, t)
			from[#from + 1] = polyOf(tile, t) * RECORDS + f
		end)
		tile.fallFrom = byStart(tile, from, tile.np, true)
		T.Grew(tile)
	end
	return tile.fallFrom
end

-- Only reverse search needs this index. The bitmap skips the binary search for triangles with no ledge records.
local function byTriangle(tile)
	if not tile.fallByTriangle then
		local starts, maxStart, bits, marked = {}, 0, {}, {}
		tile.eachStart(function(f, t)
			starts[#starts + 1] = t * RECORDS + f
			maxStart = math.max(maxStart, t)
			if not marked[t] then
				marked[t] = true
				local i = floor(t / 8) + 1
				bits[i] = (bits[i] or 0) + 2 ^ (t % 8)
			end
		end)
		local packed = Packer()
		for i = 1, floor(maxStart / 8) + 1 do
			packed.put(bits[i] or 0, 1)
		end
		tile.fallByTriangle =
			{ records = byStart(tile, starts, maxStart, false), present = packed.done(), last = maxStart }
		T.Grew(tile)
	end
	return tile.fallByTriangle
end

local EMPTY = {}
---The steps and falls landing in polygon P within the tile, as a FallFrom list (nil for none). A reverse search reads
---it; it finds every landing, which a forward walk never does. Needs Polygons and Records. Only the landings that can
---reach P are derived: a landing's contact lies in its triangle and within REACH of the ledge edge (Routing/
---MeshGraph.lua `landingTriangle`), so the ledge triangle meets P's box widened by REACH. A function, not an indexed
---table: deriving a landing may yield the slice, which no metamethod can.
function MeshTile.LandInto(tile, P)
	local lists = tile.landInto
	if not lists then
		lists = setmetatable({}, { __mode = "v" })
		tile.landInto = lists
	end
	local list = lists[P]
	if list ~= nil then
		return list or nil
	end
	local fallAt, REACH = byTriangle(tile), T.REACH + 1e-6
	local first, m = T.polygon(tile, P)
	local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
	for k = 0, m - 1 do
		local x, y = T.LocalVertex(tile, T.cornerOf(tile, T.slot(tile, first + k)))
		x0, y0, x1, y1 = math.min(x0, x), math.min(y0, y), math.max(x1, x), math.max(y1, y)
	end
	-- Finish may yield, so collect the records before resolving landings.
	local cands = {}
	local records, present, last = fallAt.records, fallAt.present, fallAt.last
	T.Near(tile, x0 - REACH, y0 - REACH, x1 + REACH, y1 + REACH, function(t)
		if t <= last and T.bitAt(present, t) then
			for _, f in ipairs(records[t] or EMPTY) do
				cands[#cands + 1] = f
			end
		end
	end)
	for _, f in ipairs(cands) do
		if T.Row(tile, f).here and polyOf(tile, T.Finish(tile, f)) == P then
			list = list or {}
			list[#list + 1] = f
		end
		Check()
	end
	if list then
		table.sort(list)
	end
	-- a polygon with none is kept too (false outlives the weak table's collections): a search asks for every polygon
	-- it expands
	lists[P] = list or false
	return list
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

-- Far copies -------------------------------------------------------------------------------------------------------

local AT, FAR = T.EDGE_FLAG + 2, T.EDGE_FLAG + 3 -- the ledge columns after the graph's; ledge flags come first

-- Where each column of a far copy's S3 starts, by its index among a full tile's columns.
local function farColumns(s)
	local pos, start, varint, base = 1, {}, T.varint, T.INC_TILE - 1
	for c = 1, FAR - base do
		start[base + c], pos = varint(s, pos)
	end
	for c = base + 1, FAR do
		start[c], pos = pos, pos + start[c]
	end
	start[FAR + 1] = pos
	assert(pos == #s + 1, "far copy columns do not fill the section")
	return start
end

---The S3 and column starts a full tile's graph columns are read from (docs/nav-format.md 4.7): its own, or its far
---copy's when the pack emptied them (graphFar), as the far copy holds the same bytes.
function MeshTile.GraphSource(tile, s, start)
	if not tile.graphFar then
		return s, start
	end
	local blob = T.FarBlob(floor(tile.id / T.MAP), tile.row, tile.col)
	if not blob then
		error(string.format("mesh tile %d_%d keeps its graph columns in a far copy the pack lacks", tile.row, tile.col))
	end
	local far = T.Parse(blob, tile.row, tile.col)
	return far.s3, farColumns(far.s3)
end

---Decodes a far copy's S3 (docs/nav-format.md 4.6): the graph columns as a full tile's, then for each ledge node in
---node order its record's flags, ledge point (local lattice steps) and stored height and cost. tile.fall[f] holds
---record f for every ledge node, f being the node's ref + 1 as in the full tile, with what Routing/MeshWalk.lua
---reads of it; a far copy holds no other record.
function MeshTile.FarGraph(tile)
	local s, varint = tile.s3, T.varint
	local start = farColumns(s)
	T.graphTables(tile, s, start)
	local fall, flagAt, ap, hp, steps = {}, start[AT - 1] - 1, start[AT], start[FAR], T.STEPS
	for n = 1, tile.nnodes do
		if tile.node[n] == 1 then
			local x, y, h, cs
			local flags = string.byte(s, flagAt + 1)
			flagAt = flagAt + 1
			x, ap = varint(s, ap)
			y, ap = varint(s, ap)
			h, hp = varint(s, hp)
			cs, hp = varint(s, hp)
			fall[tile.ref[n] + 1] = {
				tile = tile,
				step = flags % 2 == 1,
				row = tile.row + floor(flags / 2) % 4 - 1,
				col = tile.col + floor(flags / 8) % 4 - 1,
				here = false,
				qx = tile.gx + x,
				qy = tile.gy + y,
				height = h / 4,
				cost = cs * 7 / 100 * steps, -- lattice steps of running, as decodeRow
			}
		end
	end
	assert(flagAt + 1 == start[AT] and ap == start[FAR] and hp == start[FAR + 1], "far copy ledge columns disagree")
	tile.fall, tile.s3 = fall, nil
	return tile
end
