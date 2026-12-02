---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- Walking mesh tiles, the fall index and fall policy: which steps and falls leave or
-- land in each polygon, the neighbouring tile by side, and what a fall costs the player. Reads Routing/MeshGraph.lua.
local MeshTile = ns.MeshTile
local T = MeshTile

local floor, max = math.floor, math.max
local Check, wordAt, width, Packer, polyOf, RECORDS = T.Check, T.wordAt, T.width, T.Packer, T.polyOf, T.RECORDS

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
	local far = T.Parse(T.inflate(T.source(floor(tile.id / 10000), tile.key, true)), tile.row, tile.col)
	return far.s3, farColumns(far.s3)
end

---Decodes a far copy's S3 (docs/nav-format.md 4.6): the graph columns as a full tile's, then for each ledge node in
---node order its record's flags, ledge point (local lattice steps) and stored height and cost. tile.fall[f] holds
---record f for every ledge node, f being the node's ref + 1 as in the full tile, with what Routing/MeshCorridor.lua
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
