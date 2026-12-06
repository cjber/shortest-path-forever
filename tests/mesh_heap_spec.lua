-- The walking mesh's Lua heap on the crop tiles (tools/baker/mesh_gen.py bake): the modules, the index and every tile
-- and search a run of walks leaves, under BOUND while routing the crop's pairs and once idle after them, at the tile
-- cache's own limit. Needs MESH_CROP, the bake's output directory; without it the spec says so and skips.
-- luajit -joff tests/mesh_heap_spec.lua
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")

local BOUND = 50 * 1024 -- KB

local function heap()
	collectgarbage("collect")
	collectgarbage("collect")
	return collectgarbage("count")
end

local base = heap()
local ns = env.load()
local Mesh, T = ns.Mesh, ns.MeshTile
local dir = env.crop()
if not dir then
	print("mesh heap: MESH_CROP is not set, skipped")
	return
end

local peak, walks = 0, 0
for line in io.lines(dir .. "/pairs.tsv") do
	local v = {}
	for w in line:gmatch("%S+") do
		v[#v + 1] = w
	end
	local a = { x = tonumber(v[1]), y = tonumber(v[2]), z = tonumber(v[3]) }
	local b = { x = tonumber(v[4]), y = tonumber(v[5]), z = tonumber(v[6]) }
	-- the heap as the collector leaves it mid-walk, garbage included: what the client holds at that moment
	debug.sethook(function()
		peak = math.max(peak, collectgarbage("count"))
	end, "", 100000)
	if Mesh.Walk(0, a, b) then
		walks = walks + 1
	end
	debug.sethook()
end
local idle = heap()
print(
	string.format(
		"mesh heap: %d walks, %d tiles resident, peak %.1f MB, idle %.1f MB (bound %.0f MB)",
		walks,
		T.Resident(),
		(peak - base) / 1024,
		(idle - base) / 1024,
		BOUND / 1024
	)
)
assert(walks > 0, "no crop pair walked")
assert(peak - base < BOUND, "the mesh heap passed its bound while routing")
assert(idle - base < BOUND, "the mesh heap passed its bound idle")
