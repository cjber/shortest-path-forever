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
	Check()
	keys = T.SortNumbers(keys)
	Check()
	local pw, fw = width(maxStart), width(tile.nfalls)
	local stride, n = pw + fw, #keys
	local packed = Packer()
	for i, k in ipairs(keys) do
		packed.put(floor(k / RECORDS), pw)
		packed.put(k % RECORDS, fw)
		if i % 128 == 0 then
			Check()
		end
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

local min, max = math.min, math.max
local SECTOR_CELLS = 4
local SECTORS = T.CELLS / SECTOR_CELLS
local function sector(x)
	return floor(T.cellOf(x) / SECTOR_CELLS)
end

-- A record is indexed in every sector its source triangle's box touches. A landing point is in its
-- destination polygon and within REACH of the source edge; a lookup can therefore skip the other sectors.
local function sourceSectors(tile)
	local builders, stored, fw = {}, {}, width(tile.nfalls)
	tile.eachStart(function(f, t, u)
		if u then
			stored[#stored + 1] = polyOf(tile, u) * RECORDS + f
			return
		end
		local a, b, c = T.corners(tile, t)
		local ax, ay = T.LocalVertex(tile, a)
		local bx, by = T.LocalVertex(tile, b)
		local cx, cy = T.LocalVertex(tile, c)
		for i = sector(min(ax, bx, cx)), sector(max(ax, bx, cx)) do
			for j = sector(min(ay, by, cy)), sector(max(ay, by, cy)) do
				local k = i * SECTORS + j
				local out = builders[k]
				if not out then
					out = Packer()
					builders[k] = out
				end
				out.put(f, fw)
			end
		end
		Check()
	end, true)
	for k, out in pairs(builders) do
		builders[k] = out.done()
		Check()
	end
	local direct = byStart(tile, stored, tile.np, false)
	if tile.landingSectors then
		return tile.landingSectors
	end
	local index = { sources = builders, direct = direct, fw = fw, outcomes = {}, sectors = {} }
	tile.landingSectors = index
	T.Grew(tile)
	return index
end

local function resolveSector(tile, index, k)
	local source, fw = index.sources[k], index.fw
	local into, bad, found, row = {}, {}, {}, {}
	for at = 1, #source, fw do
		local f = wordAt(source, at, fw)
		local u = index.outcomes[f]
		if not u then
			local rec = tile.fall[f] or row[f]
			if not rec then
				row = tile.previewRow(f)
				rec = row[f]
			end
			u = T.ProbeFinish(rec) or -rec.start - 1
			found[f] = u
		end
		if u >= 0 then
			into[#into + 1] = polyOf(tile, u) * RECORDS + f
		else
			bad[-u - 1] = bad[-u - 1] or f
		end
		Check()
	end
	local chunk = { into = byStart(tile, into, tile.np, false), bad = next(bad) and bad or nil }
	local bytes = T.Weigh(chunk, tile)
	-- A cancelled slice leaves neither partial outcomes nor a partial index visible to the next search.
	if index.sectors[k] then
		return index.sectors[k]
	end
	local added = 0
	for f, u in pairs(found) do
		if index.outcomes[f] == nil then
			index.outcomes[f], added = u, added + 1
		end
	end
	tile.readBytes = (tile.readBytes or 0) + added * 40 + 40 + bytes
	index.sectors[k] = chunk
	T.Grew(tile)
	return chunk
end

---The same-tile steps and falls landing in polygon P, in record order or nil for none. Only lookups
---near a failed record's source triangle raise its original error.
function MeshTile.LandInto(tile, P)
	local index = tile.landingSectors or sourceSectors(tile)
	local first, m = T.polygon(tile, P)
	local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
	for k = 0, m - 1 do
		local x, y = T.LocalVertex(tile, T.cornerOf(tile, T.slot(tile, first + k)))
		x0, y0, x1, y1 = min(x0, x), min(y0, y), max(x1, x), max(y1, y)
	end
	local reach = T.REACH + 1e-6
	x0, y0, x1, y1 = x0 - reach, y0 - reach, x1 + reach, y1 + reach
	local merged, unresolved, firstHits = nil, nil, index.direct[P]
	for i = sector(x0), sector(x1) do
		for j = sector(y0), sector(y1) do
			local k = i * SECTORS + j
			if index.sources[k] then
				local chunk = index.sectors[k] or resolveSector(tile, index, k)
				local hits = chunk.into[P]
				if hits then
					if not firstHits then
						firstHits = hits
					else
						if not merged then
							merged = { items = {}, seen = {} }
							for n, f in ipairs(firstHits) do
								merged.items[n], merged.seen[f] = f, true
								if n % 128 == 0 then
									Check()
								end
							end
						end
						local into, seen = merged.items, merged.seen
						for n, f in ipairs(hits) do
							if not seen[f] then
								into[#into + 1], seen[f] = f, true
							end
							if n % 128 == 0 then
								Check()
							end
						end
					end
				end
				if chunk.bad then
					unresolved = unresolved or {}
					unresolved[#unresolved + 1] = chunk.bad
				end
			end
		end
	end
	if unresolved then
		local failed
		T.Near(tile, x0, y0, x1, y1, function(t)
			for _, bad in ipairs(unresolved) do
				failed = failed or bad[t]
			end
		end)
		if failed then
			T.Finish(tile, failed)
		end
	end
	if merged then
		Check()
		return T.SortNumbers(merged.items)
	end
	return firstHits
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
