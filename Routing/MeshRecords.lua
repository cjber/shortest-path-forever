---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- Walking mesh tiles, coding 1's record columns (docs/nav-format.md 4.4). Reads Routing/MeshGraph.lua's column numbers.
---@class SPFMeshTile
local MeshTile = ns.MeshTile
local T = MeshTile

local floor, concat = math.floor, table.concat
local Check, Packer, INC_TILE, COLUMNS = T.Check, T.Packer, T.INC_TILE, T.COLUMNS
local KEYS, COUNTS, FLAGS, FIRST, CODES, ESCAPES, FAR, LAND_DERIVED, DX, DY = unpack(T.COLUMN)

-- Coding 1's record columns (mesh_sections.RecordColumns): one range coded stream in KEYS, link row by link row, each
-- column under its own models with the previous value's slot as the context. Returns s with the stream replaced by
-- the coding 0 columns it codes, and their starts, so link rows decode alike in either coding.
local SIGNED = { [FIRST] = true, [ESCAPES] = true, [DX] = true, [DY] = true }
function MeshTile.PlainRecords(tile, s, start)
	local n, nfalls = start[KEYS + 1] - start[KEYS], tile.nfalls
	for c = COUNTS, DY do
		assert(start[c] == start[c + 1], "coding 1 stores the record columns in KEYS alone")
	end
	if nfalls == 0 then
		assert(n == 0, "a stream of no records")
		return s, start
	end
	local _, value = T.rangeCoder(s, start[KEYS], n)
	local out, models, ctx = {}, {}, {}
	for c = KEYS, DY do
		out[c], models[c], ctx[c] = Packer(), T.models(9, 192), 1 -- mesh_range: CAP + 1 contexts of MODEL each
	end
	local function get(c)
		local v, slot = value(models[c][ctx[c]])
		ctx[c] = slot + 1
		local w = out[c]
		if c == FLAGS or c == CODES or c == LAND_DERIVED then
			w.u8(v)
			return v
		end
		local u = SIGNED[c] and (v < 0 and -2 * v - 1 or 2 * v) or v
		while u >= 128 do
			w.u8(u % 128 + 128)
			u = floor(u / 128)
		end
		w.u8(u)
		return v
	end
	local f, r = 0, 0
	while f < nfalls do
		get(KEYS)
		local count = get(COUNTS)
		local here = floor(get(FLAGS) / 2) == 5 -- drow + 1 == 1 and dcol + 1 == 1: a row in the tile
		local ends = 0
		for _ = 1, count do
			local bits = get(LAND_DERIVED)
			if bits >= 4 then -- a stored ledge, ahead of the landing
				get(DX)
				get(DY)
				bits = bits - 4
			end
			if bits % 2 == 0 then
				get(DX)
				get(DY)
			end
			if not here then
				get(FAR)
				get(FAR)
			end
			if bits < 2 then
				ends = ends + 1
			end
		end
		if ends > 0 then
			get(FIRST)
		end
		for _ = 2, ends do
			if get(CODES) == 4 then
				get(ESCAPES)
			end
		end
		f, r = f + count, r + 1
		if r % 16 == 0 then -- a row codes several times the values of an S1 triangle, whose loops check every 64
			Check()
		end
	end
	local parts, fresh = {}, { 1 }
	for c = KEYS, DY do
		T.freeModels(models[c], 192)
		parts[c] = out[c].done()
		fresh[c + 1] = fresh[c] + #parts[c]
	end
	parts[DY + 1] = s:sub(start[INC_TILE])
	local shift = fresh[INC_TILE] - start[INC_TILE]
	for c = INC_TILE + 1, COLUMNS + 1 do
		fresh[c] = start[c] + shift
	end
	return concat(parts), fresh
end
