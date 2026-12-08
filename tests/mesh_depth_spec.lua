-- Walks under the terrain on the shipped pack: a cave's floor has the mountain's terrain above it, so the walk's
-- underground cue (Routing/Path.lua Path.Depth and Path.Entrance) marks the covered points and where the walk comes
-- out from under the cover. The cave fixtures of mesh_repros.lua are the walks.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local repro = require("mesh_repro")
local ns = env.load()
local Mesh = ns.Mesh

local source = repro.pack()
if not source then
	print("mesh depth: no walking pack, waits on the bake")
	return
end

assert(loadfile("Routing/Path.lua"))("ShortestPathForever", ns)
local Path = ns.Path
local pending
Mesh.after = function(fn)
	pending = fn
end
Path.after = Mesh.after

local function find(map, a, b)
	local got
	Path.Find(map, a, b, function(points, cost)
		got = { points = points, cost = cost }
	end)
	while pending do
		local fn = pending
		pending = nil
		fn()
	end
	return got
end

-- Westfall's Defias Digger: the walk starts on the surface and ends in the mine.
local got = assert(find(0, { x = -11108.1, y = 1485.3, z = 34.1 }, { x = -11131.7, y = 1489.3, z = 34.6 }))
local points = got.points
assert(not points[1].depth, "the walk starts in the open")
local covered, cuts = 0, 0
for i = 2, #points do
	local a, b = points[i - 1], points[i]
	if b.depth then
		covered = covered + 1
	end
	if (a.depth == nil) ~= (b.depth == nil) then
		cuts = cuts + 1
		assert(a.depthCut and a.depthCut > 0 and a.depthCut <= 1, "the entrance lies on the segment")
	end
end
assert(covered > 0 and points[#points].depth, "the walk ends under the mountain")
assert(cuts >= 1, "the walk crosses the cover")

-- Stormwind's canal bank: open ground, never underground.
got = assert(find(0, { x = -8800, y = 601, z = 98 }, { x = -8760.2, y = 601, z = 98 }))
for _, p in ipairs(got.points) do
	assert(not p.depth, "an open walk is no cave")
end
print(string.format("mesh depth: %d of %d cave points covered, %d entrances; open walk clear", covered, #points, cuts))
