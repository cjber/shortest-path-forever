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

-- The far blocks the main addon's Mesh/Mesh.xml lists, loaded as the client loads that manifest.
function env.load_far(root, ...)
	local file = assert(io.open(root .. "/Mesh/Mesh.xml"))
	local manifest = file:read("*a")
	file:close()
	for path in manifest:gmatch('<Script file="([^"]+)"') do
		assert(loadfile(root .. "/Mesh/" .. path:gsub("\\", "/")))(...)
	end
end

-- The files a child addon's TOC lists, in order, as a function that loads them with `...`; nil when `dir` holds no
-- TOC named `name`.
local function toc_loader(dir, name)
	local file = io.open(dir .. "/" .. name .. ".toc")
	if not file then
		return nil
	end
	local files = {}
	for line in file:lines() do
		line = line:gsub("\r$", "")
		if line ~= "" and line:sub(1, 2) ~= "##" then
			files[#files + 1] = line
		end
	end
	file:close()
	return function(...)
		for _, path in ipairs(files) do
			assert(loadfile(dir .. "/" .. path:gsub("\\", "/")))(...)
		end
	end
end

-- Map `map`'s LoadOnDemand walking-map addon (Mesh/ShortestPathForeverMesh<map>/), its TOC's files in order.
function env.load_pack(root, map, ...)
	local name = "ShortestPathForeverMesh" .. map
	local load = assert(toc_loader(root .. "/Mesh/" .. name, name), "no walking-map addon " .. name)
	load(...)
end

-- The far blocks, then every indexed map's walking-map addon. Returns the maps whose tiles it loaded.
function env.load_tiles(root, ...)
	env.load_far(root, ...)
	local maps = {}
	for map in pairs(ShortestPathForeverMesh) do
		env.load_pack(root, map, ...)
		maps[#maps + 1] = map
	end
	return maps
end

-- A stand-in for C_AddOns.LoadAddOn: loads the child addon `name` from the checkout's Mesh/<name>/ or, in the package,
-- from beside the main addon (../<name>/), and returns true; false, "MISSING" when neither holds it.
function env.loadAddOn(root)
	return function(name)
		local load = toc_loader(root .. "/Mesh/" .. name, name) or toc_loader(root .. "/../" .. name, name)
		if not load then
			return false, "MISSING"
		end
		load()
		return true
	end
end

-- Load the generated pack in the same order as the addon's TOC, with every map's tiles marked loaded.
function env.unpack(root)
	ShortestPathForeverMesh, ShortestPathForeverMeshCoarse = nil, nil
	assert(loadfile(root .. "/Data/MeshIndex.lua"))()
	for _, map in ipairs(env.load_tiles(root)) do
		ShortestPathForeverMesh[map].loaded = true
	end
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
