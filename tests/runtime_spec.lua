-- Cache reuse must agree with a fresh topology after every dynamic input change.
local ns = {}
for _, file in ipairs({
	"Transport/Model.lua",
	"Routing/Savings.lua",
	"Routing/PlanBounds.lua",
	"Routing/LabelHeap.lua",
	"Routing/PlannerWalks.lua",
	"Routing/Planner.lua",
	"Routing/LegPoints.lua",
	"Data/Routes.lua",
	"Data/Transports.lua",
	"Data/Taxi.lua",
	"Data/Portals.lua",
	"Data/Walks.lua",
}) do
	assert(loadfile(file))("ShortestPathForever", ns)
end
local cache = {}
local options = {
	cache = cache,
	from = ns.TaxiNodes[26],
	to = ns.TaxiNodes[39],
	now = 123456,
	docks = ns.Docks,
	routes = ns.Routes,
	taxiNodes = ns.TaxiNodes,
	taxiPaths = ns.TaxiPaths,
	portals = ns.Portals,
	landmasses = ns.Landmasses,
	baked = ns.Walks,
	faction = "Alliance",
	walkSpeed = 7,
	taxiKnown = {},
	anchors = {},
}
local function compare()
	options.cache = cache
	local cached = ns.Planner.Plan(options)
	options.cache = nil
	local fresh = ns.Planner.Plan(options)
	assert((cached ~= nil) == (fresh ~= nil))
	if cached then
		assert(math.abs(cached.arrive - fresh.arrive) < 1e-6)
	end
	return cached
end
local original = compare()
local origin = original.legs[1].from
local originX = origin.x
local topology = cache.topology
options.now = options.now + 7000
compare()
assert(cache.topology == topology, "timing changes reuse fixed topology")
options.from = { map = origin.map, x = origin.x + 100, y = origin.y }
compare()
assert(original.legs[1].from.x == originX, "cached plans must not move previously returned endpoints")
for id in pairs(ns.TaxiNodes) do
	options.taxiKnown[id] = true
end
compare()
options.faction = "Horde"
compare()
options.waterWalking, options.walkSpeed = true, 14
compare()
options.baked = {}
compare()
print("planner topology: timings, endpoints, taxi discovery, faction, water, speed: ok")

-- Cold decoding cannot happen in HasData/LowerBound or be poisoned by cancellation; walks and plain work slice over
-- frames, and a cancelled job does no more work.
package.path = "tests/?.lua;" .. package.path
local meshEnv = require("mesh_env")
local build = require("mesh_build")
local decoded, frames, fakeTime = 0, {}, 0
local env = setmetatable({
	Enum = {},
	C_AddOns = {
		LoadAddOn = function()
			error("terrain must not load a helper addon")
		end,
	},
}, { __index = _G })
for _, file in ipairs({
	"MeshPhase",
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
	"MeshEnds",
	"MeshPath",
	"MeshCoarse",
	"Path",
}) do
	setfenv(assert(loadfile("Routing/" .. file .. ".lua")), env)("ShortestPathForever", ns)
end
local tile = build.tile(127, 127)
build.grid(tile, { x0 = 16, y0 = 16, n = 10, m = 10, s = 199 })
build.install(meshEnv, 0, { [127 * build.ROW + 127] = tile })
ns.MeshTile.inflate = function(text)
	decoded = decoded + 1
	return meshEnv.inflate(text)
end
local path = ns.Path
path.after = function(fn)
	frames[#frames + 1] = fn
end
ns.Mesh.after = path.after
local function clock()
	fakeTime = fakeTime + 0.02
	return fakeTime
end
path.clock, ns.MeshTile.clock = clock, clock
ns.Mesh.limit = 0.01
local function pump(stop)
	local count = 0
	while #frames > 0 and not (stop and stop()) do
		table.remove(frames, 1)()
		count = count + 1
		assert(count < 20000)
	end
	return count
end
local from, to = { x = 20, y = 20 }, { x = 500, y = 480 }
assert(path.HasData(0) and not path.HasData(1))
assert(path.LowerBound(0, from, to) > 0 and decoded == 0)
local cancelled = path.Find(0, from, to, function()
	error("cancelled callback")
end)
path.Cancel(cancelled)
pump()
assert(cancelled.cancelled and decoded == 0, "a walk cancelled before its frame decodes nothing")
local callbacks = 0
path.Find(0, from, to, function(points)
	assert(points)
	callbacks = callbacks + 1
end)
local walked = pump()
assert(decoded > 0 and walked > 1 and callbacks == 1, "a walk decodes and searches over many frames")
local checkpoints = 0
local job = path.Run(function()
	for _ = 1, 10 do
		checkpoints = checkpoints + 1
		path.Checkpoint()
	end
end)
assert(pump() >= 10 and checkpoints == 10)
assert(job.co == nil, "finished handles must release coroutine locals")
-- Cancelling plain work while it is suspended must prevent its remaining work.
local began, ended = false, false
job = path.Run(function()
	began = true
	path.Checkpoint()
	ended = true
end)
pump(function()
	return began
end)
assert(began and not ended)
path.Cancel(job)
pump()
assert(not ended)
print("resumable decoding and work, cold-decode cancellation and released coroutine state: ok")
