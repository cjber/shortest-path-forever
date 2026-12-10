-- tools/place_gates.lua on built tiles (tests/mesh_build.lua): Data/PlaceGates.lua's rows are the runtime's own end
-- spreads (Mesh.EndGates) for every fixed place, both directions and both water modes, exactly; the rows carry the
-- pack digest they were baked from, so a rebaked pack is detected rather than silently used.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()

-- The committed rows name the pack the checkout holds: a mesh rebake without a fresh place bake is caught here, not
-- silently used.
local committed = {}
assert(loadfile("Data/MeshIndex.lua"))()
assert(loadfile("Data/PlaceGates.lua"))("ShortestPathForever", committed)
for map, digest in pairs(committed.PlaceGateData.digest) do
	local pack = assert(ShortestPathForeverMesh[map], ("map %d: baked place rows but no pack"):format(map))
	assert(pack.digest == digest, ("map %d: place rows were baked from another pack"):format(map))
end
print("place gates: the committed rows name the checkout's pack")

-- Two joined tiles with a shared border, so each tile's gate graph has nodes an end spread reaches.
local ROW = 40
local tiles = {}
for col = 40, 41 do
	local tile = build.tile(ROW, col)
	build.grid(tile, { x0 = 16, y0 = 16, n = 20, m = 20, s = 75, piece = 0 })
	tiles[ROW * build.ROW + col] = tile
end
build.gates(tiles)
build.install(env, 21, tiles, build.gateEdges(tiles))

local function place(key, col, ix, iy)
	local x, y = build.world(ROW, col, ix, iy)
	return { key = key, point = { map = 21, x = x, y = y, z = 0 } }
end

local a, b, c, d =
	place("a", 40, 400, 1000), place("b", 40, 1800, 1800), place("c", 41, 200, 1000), place("d", 41, 1800, 200)
local places = { [21] = { a, b, c, d } }
local bake = assert(loadfile("tools/place_gates.lua"))
local text = bake(ns, places)
assert(load(text))("ShortestPathForever", ns)
assert(loadfile("Routing/PlaceGates.lua"))("ShortestPathForever", ns)

---@param waterWalking boolean
---@param back boolean
local function same(p, waterWalking, back)
	local live = assert(ns.Mesh.EndGates(21, p.point, waterWalking, nil, back), p.key .. ": no live rows")
	local baked = assert(ns.PlaceGates.Rows(21, p.key, waterWalking, back), p.key .. ": no baked rows")
	local reached = 0
	for node, row in pairs(live) do
		reached = reached + 1
		local got = baked[node]
		assert(got, ("%s node %d: not baked"):format(p.key, node))
		assert(got[1] == row[1], ("%s node %d: cost %.17g, baked %.17g"):format(p.key, node, row[1], got[1]))
		assert(got[2] == row[2], ("%s node %d: length %.17g, baked %.17g"):format(p.key, node, row[2], got[2]))
	end
	for node in pairs(baked) do
		assert(live[node], ("%s node %d: baked only"):format(p.key, node))
	end
	assert(reached > 0, p.key .. " reaches no gate node to check")
end

for _, p in ipairs(places[21]) do
	for _, back in ipairs({ false, true }) do
		for _, waterWalking in ipairs({ false, true }) do
			same(p, waterWalking, back)
		end
	end
end
print("place gates: baked rows equal the live end spreads, both directions and water modes")

-- The same bake writes the same text, so regenerating a pack's rows changes nothing else.
assert(bake(ns, places) == text, "the bake is not stable")
assert(ns.PlaceGates.Rows(21, "unbaked", false, false) == nil, "a place the bake left out has no rows")
print("place gates: the bake is stable and an unbaked place has no rows")

-- The rows name the pack they came from: another digest makes them stale.
assert(not ns.PlaceGates.Stale(21), "the rows' digest matches the pack")
local digest = ShortestPathForeverMesh[21].digest
ShortestPathForeverMesh[21].digest = "another"
assert(ns.PlaceGates.Stale(21), "a rebaked pack leaves the rows stale")
ShortestPathForeverMesh[21].digest = digest
print("place gates: rows record their pack digest, and another pack is stale")
