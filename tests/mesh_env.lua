-- Shared setup for the mesh specs: loads the Routing/Mesh*.lua search modules into a namespace with a zlib inflate
-- (LuaJIT ffi), and the crop tiles (tools/baker/mesh_gen.py bake) when MESH_CROP names its directory.
local ffi = require("ffi")
ffi.cdef([[
int uncompress(uint8_t *dest, unsigned long *destLen, const uint8_t *source, unsigned long sourceLen);
int compress2(uint8_t *dest, unsigned long *destLen, const uint8_t *source, unsigned long sourceLen, int level);
]])
local z = ffi.load("z")

local env = {}

function env.deflate(s)
	local n = ffi.new("unsigned long[1]", #s + 1024)
	local buf = ffi.new("uint8_t[?]", n[0])
	assert(z.compress2(buf, n, s, #s, 9) == 0)
	return ffi.string(buf, n[0])
end

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local unb64 = {}
for i = 1, 64 do
	unb64[B64:byte(i)] = i - 1
end

local function decode64(text)
	local out, n = {}, 0
	for i = 1, #text, 4 do
		local a, b, c, d = text:byte(i, i + 3)
		local v = unb64[a] * 262144 + unb64[b] * 4096 + (unb64[c] or 0) * 64 + (unb64[d] or 0)
		n = n + 1
		out[n] = string.char(math.floor(v / 65536), math.floor(v / 256) % 256, v % 256)
		if d == 61 then
			out[n] = out[n]:sub(1, c == 61 and 1 or 2)
		end
	end
	return table.concat(out)
end

local function encode64(s)
	local out = {}
	for i = 1, #s, 3 do
		local a, b, c = s:byte(i, i + 2)
		local v = a * 65536 + (b or 0) * 256 + (c or 0)
		local q = {
			B64:sub(math.floor(v / 262144) + 1, math.floor(v / 262144) + 1),
			B64:sub(math.floor(v / 4096) % 64 + 1, math.floor(v / 4096) % 64 + 1),
			b and B64:sub(math.floor(v / 64) % 64 + 1, math.floor(v / 64) % 64 + 1) or "=",
			c and B64:sub(v % 64 + 1, v % 64 + 1) or "=",
		}
		out[#out + 1] = table.concat(q)
	end
	return table.concat(out)
end

function env.inflate(text)
	local raw = decode64(text)
	local cap = math.max(65536, #raw * 16)
	while true do
		local n = ffi.new("unsigned long[1]", cap)
		local buf = ffi.new("uint8_t[?]", cap)
		local rc = z.uncompress(buf, n, raw, #raw)
		if rc == 0 then
			return ffi.string(buf, n[0])
		end
		assert(rc == -5, "inflate failed " .. rc)
		cap = cap * 4
	end
end

-- The stored text of a blob, as pack_mesh writes it.
function env.store(blob)
	return encode64(env.deflate(blob))
end

function env.load()
	local ns = {}
	for _, file in ipairs({ "MeshTile", "MeshGraph", "Mesh", "MeshCorridor" }) do
		assert(loadfile("Routing/" .. file .. ".lua"))("SPF", ns)
	end
	ns.MeshTile.inflate = env.inflate
	return ns
end

-- The crop: ShortestPathForeverMesh filled from MESH_CROP/lua, or nil when MESH_CROP is unset.
function env.crop()
	local dir = os.getenv("MESH_CROP")
	if not dir then
		return nil
	end
	ShortestPathForeverMesh = {}
	assert(loadfile(dir .. "/lua/Mesh0.lua"))()
	for i = 1, 64 do
		local f = loadfile(dir .. "/lua/Mesh0_" .. i .. ".lua")
		if not f then
			break
		end
		f()
	end
	return dir
end

return env
