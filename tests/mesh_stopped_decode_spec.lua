-- A tile's lazy decodes (geometry, gates, bindings, buckets, graph, records) run inside a search's slices, and a search
-- can stop at any slice's yield, cancelled or failed, while its decoded tiles stay cached. Stopped at every yield in
-- turn, the decode a later search finishes on the cached tile must equal one never stopped.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()
local T = ns.MeshTile

local ROW, COL = 40, 40
local tiles = {}
for col = COL, COL + 1 do
	local tile = build.tile(ROW, col)
	build.grid(tile, {
		x0 = 16,
		y0 = 16,
		n = 12,
		m = 12,
		s = 150,
		z = function(i)
			return math.max(0, math.min(60, (i - 4) * 15))
		end,
		steep = function(i)
			return i >= 4 and i < 8
		end,
		skip = function(i, j)
			return i == 9 and j == 3
		end,
	})
	build.grid(tile, {
		x0 = 316,
		y0 = 316,
		n = 3,
		m = 3,
		s = 150,
		piece = 1,
		z = function()
			return 200
		end,
	})
	tiles[ROW * build.ROW + col] = tile
end
build.gates(tiles)
build.install(env, 6, tiles, build.gateEdges(tiles))

local function decode(tile)
	T.Prepare(tile)
	T.Graph(tile)
	T.Records(tile)
end

-- the decoded tile as text: every field but functions and the cache's own bookkeeping, tables by sorted key
local function dump(v, seen)
	local kind = type(v)
	if kind ~= "table" then
		return kind == "function" and "fn" or tostring(v)
	end
	if seen[v] then
		return "<seen>"
	end
	seen[v] = true
	local keys = {}
	for k, x in pairs(v) do
		if type(x) ~= "function" and k ~= "readBytes" then
			keys[#keys + 1] = k
		end
	end
	table.sort(keys, function(a, b)
		return tostring(a) < tostring(b)
	end)
	local out = {}
	for _, k in ipairs(keys) do
		out[#out + 1] = tostring(k) .. "=" .. dump(v[k], seen)
	end
	return "{" .. table.concat(out, ",") .. "}"
end

T.Clear()
local fresh = T.Get(6, ROW, COL)
decode(fresh)
local clean = dump(fresh, {})

local stops = 0
for k = 1, 100000 do
	T.Clear()
	T.Deadline(-math.huge) -- every Check yields
	local co = coroutine.create(function()
		decode(T.Get(6, ROW, COL))
	end)
	local finished
	for _ = 1, k do
		local ok, err = coroutine.resume(co)
		assert(ok, err)
		if coroutine.status(co) == "dead" then
			finished = true
			break
		end
	end
	T.Deadline(math.huge)
	if finished then
		break
	end
	-- the search stopped here; a later one finishes the decode on the cached tile
	local tile = T.Get(6, ROW, COL)
	decode(tile)
	assert(dump(tile, {}) == clean, "a decode stopped at yield " .. k .. " left the tile unlike a clean one")
	stops = k
end
assert(stops > 10, "the decode yields at its checks, got " .. stops)
print(("mesh_stopped_decode_spec: ok (%d stops)"):format(stops))
