-- Decode timing and heap per tile on the encoded crop: luajit tools/mesh_proto/bench.lua DIR [native]
-- native decodes the 16 KiB base64 zlib blocks through tools/nav_encoding.lua, as the client's encoding API would.
local dir, mode = arg[1], arg[2]
local ns = {}
assert(loadfile("Routing/Mesh.lua"))("SPF", ns)
local Mesh = ns.Mesh
local ffi = require("ffi")
ffi.cdef("int uncompress(unsigned char *dest, unsigned long *destLen, const unsigned char *source, unsigned long sourceLen);")
local zlib = ffi.load("z")
local encoding = assert(loadfile("tools/nav_encoding.lua"))()

local function slurp(path)
	local f = assert(io.open(path, "rb"))
	local s = f:read("*a")
	f:close()
	return s
end

local function whole(packed, size)
	local buffer, n = ffi.new("unsigned char[?]", size), ffi.new("unsigned long[1]", size)
	assert(zlib.uncompress(buffer, n, packed, #packed) == 0)
	return ffi.string(buffer, tonumber(n[0]))
end

local tiles = {}
for line in io.lines(dir .. "/index.txt") do
	local r, c, raw = line:match("^(%d+) (%d+) (%d+)")
	tiles[#tiles + 1] = { r = tonumber(r), c = tonumber(c), raw = tonumber(raw) }
end
local totalms, totalkb, totalinflate, n = 0, 0, 0, 0
for _, t in ipairs(tiles) do
	local blocks, packed
	if mode == "native" then
		blocks = {}
		for line in io.lines(string.format("%s/0_%d_%d.b64", dir, t.r, t.c)) do
			blocks[#blocks + 1] = line
		end
	else
		packed = slurp(string.format("%s/0_%d_%d.mesh", dir, t.r, t.c))
	end
	collectgarbage()
	collectgarbage()
	local before = collectgarbage("count")
	local t0 = os.clock()
	local raw
	if mode == "native" then
		local parts = {}
		for i, b in ipairs(blocks) do
			parts[i] = assert(encoding.DecompressString(assert(encoding.DecodeBase64(b))))
		end
		raw = table.concat(parts)
	else
		raw = whole(packed, t.raw)
	end
	local t1 = os.clock()
	local tile = Mesh.Decode(raw, t.r, t.c)
	local t2 = os.clock()
	raw, blocks, packed = nil, nil, nil
	collectgarbage()
	collectgarbage()
	local kb = collectgarbage("count") - before
	totalinflate, totalms, totalkb, n = totalinflate + (t1 - t0) * 1000, totalms + (t2 - t1) * 1000, totalkb + kb, n + 1
	print(string.format("%d_%d tris=%d verts=%d inflate=%.1fms parse=%.1fms heap=%.0fKB", t.r, t.c, tile.nt, tile.nv, (t1 - t0) * 1000, (t2 - t1) * 1000, kb))
	tile = nil
end
print(string.format("mean inflate %.1f ms, parse %.1f ms, heap %.0f KB/tile; tiles in 50 MB: %.0f", totalinflate / n, totalms / n, totalkb / n, 50 * 1024 / (totalkb / n)))
