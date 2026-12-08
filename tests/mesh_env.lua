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

function env.inflate(raw)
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

-- The stored text of a blob, as tools/baker/mesh_blocks.py writes it.
env.store = env.deflate

function env.load_tiles(root, ...)
	local file = assert(io.open(root .. "/Mesh/Mesh.xml"))
	local manifest = file:read("*a")
	file:close()
	for path in manifest:gmatch('<Script file="([^"]+)"') do
		assert(loadfile(root .. "/Mesh/" .. path:gsub("\\", "/")))(...)
	end
end

-- Load the generated pack in the same order as the addon's TOC.
function env.unpack(root)
	ShortestPathForeverMesh, ShortestPathForeverMeshCoarse = nil, nil
	assert(loadfile(root .. "/Data/MeshIndex.lua"))()
	env.load_tiles(root)
	local coarse = loadfile(root .. "/Data/MeshCoarse.lua")
	if coarse then
		coarse()
	end
end

function env.load()
	local ns = {}
	for _, file in ipairs({
		"MeshTile",
		"MeshGeometry",
		"MeshPoly",
		"MeshPortalDecode",
		"MeshGates",
		"MeshGraph",
		"MeshFalls",
		"MeshRecords",
		"MeshEdges",
		"Mesh",
		"MeshQueue",
		"MeshCorridor",
		"MeshWalk",
		"MeshSight",
		"MeshPath",
		"MeshCoarse",
	}) do
		assert(loadfile("Routing/" .. file .. ".lua"))("SPF", ns)
	end
	ns.MeshTile.inflate = env.inflate
	return ns
end

-- The crop: the pack in MESH_CROP/lua unpacked, or nil when MESH_CROP is unset.
function env.crop()
	local dir = os.getenv("MESH_CROP")
	if dir then
		env.unpack(dir .. "/lua")
	end
	return dir
end

return env
