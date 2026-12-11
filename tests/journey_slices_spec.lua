-- Slow slices must never publish unmeasured walking guidance. The search still settles to a reachable route.
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns = driver.ns
for _, file in ipairs({
	"Data/Routes.lua",
	"Data/Transports.lua",
	"Data/Taxi.lua",
	"Data/Portals.lua",
	"Data/Walks.lua",
	"Routing/MeshPhase.lua",
	"Routing/MeshTile.lua",
	"Routing/MeshGeometry.lua",
	"Routing/MeshPoly.lua",
	"Routing/MeshPortalDecode.lua",
	"Routing/MeshGates.lua",
	"Routing/MeshGraph.lua",
	"Routing/MeshFalls.lua",
	"Routing/MeshRecords.lua",
	"Routing/MeshEdges.lua",
	"Routing/Mesh.lua",
	"Routing/MeshQueue.lua",
	"Routing/MeshCorridor.lua",
	"Routing/MeshWalk.lua",
	"Routing/MeshSight.lua",
	"Routing/MeshEnds.lua",
	"Routing/MeshPath.lua",
	"Routing/MeshBatch.lua",
	"Routing/MeshCoarse.lua",
	"Routing/Path.lua",
}) do
	driver.load(file)
end
-- Built tiles from the Crossroads to Thunder Bluff, one plane rising between the two flight masters: the walk is
-- searched on the mesh, sliced as the client slices it.
package.path = "tests/?.lua;" .. package.path
local env, build = require("mesh_env"), require("mesh_build")
ns.MeshTile.inflate = env.inflate
local low, high = ns.TaxiNodes[25], ns.TaxiNodes[22]
local function rowCol(node)
	return ns.MeshTile.At(node.x, node.y)
end
local function height(x)
	return low.z + (high.z - low.z) * (x - low.x) / (high.x - low.x)
end
local tiles = {}
local r1, c1 = rowCol(low)
local r2, c2 = rowCol(high)
for row = math.min(r1, r2), math.max(r1, r2) do
	for col = math.min(c1, c2), math.max(c1, c2) do
		local tile = build.tile(row, col)
		build.grid(tile, {
			x0 = 16,
			y0 = 16,
			n = 10,
			m = 10,
			s = 200,
			z = function(i, j)
				return height((build.world(row, col, 16 + i * 200, 16 + j * 200)))
			end,
		})
		tiles[row * build.ROW + col] = tile
	end
end
build.gates(tiles)
local edges = build.gateEdges(tiles)
build.install(env, 1, tiles, edges)
driver.env.ShortestPathForeverMesh = ShortestPathForeverMesh
ns.faction, ns.db.debug = "Horde", true
ns.Print = function(message)
	error(message)
end
-- Every clock read costs a tenth of the drawn-route allowance, so walks and plans slice often, whatever the machine.
local now = 0
ns.Path.clock = function()
	now = now + ns.Mesh.shown / 10
	return now
end
ns.MeshTile.clock = ns.Path.clock
-- Plain jobs and walks each schedule their next slice here.
local due = {}
ns.Path.after = function(fn)
	due[#due + 1] = fn
end
ns.Mesh.after = ns.Path.after
local commit = ns.SetJourneyRoute
ns.SetJourneyRoute = function(g, route)
	local first = route and route.legs[1]
	-- A rough route is only drawn, its walks as straight hints; what is followed has measured walks.
	assert(not first or first.mode ~= "walk" or first.measured or route.rough, "guidance requires measured geometry")
	commit(g, route)
end
driver.begin(ns.TaxiNodes[25], ns.TaxiNodes[22])
local frames = 0
while #due > 0 do
	local slices = due
	due = {}
	for _, fn in ipairs(slices) do
		fn()
	end
	frames = frames + 1
	driver.update(1 / 60)
	assert(frames < 20000, "journey did not settle")
end
assert(not ns.JourneyStatus())
local route = assert(driver.shown(), "expected a reachable journey")
for _, leg in ipairs(route.legs) do
	assert(
		leg.mode ~= "walk" or (leg.measured or leg.walkDeferred or leg.walkPlaceholder) and not leg.walkError,
		"the committed route's walks are measured or drawn as hints"
	)
end
print("journey_slices_spec: ok")
