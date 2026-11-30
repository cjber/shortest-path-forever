-- Polygon merge (Routing/MeshPoly.lua) is exact: the search over merged polygons gives every walk the same length as
-- the search over one polygon per triangle, on built tiles (tests/mesh_build.lua) with walls and steep ground, and
-- expands fewer nodes.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()
local Mesh, T = ns.Mesh, ns.MeshTile

local seed = 11
local function rng(lo, hi)
	seed = (seed * 1103515245 + 12345) % 2147483648
	return lo + seed % (hi - lo + 1)
end

local ROW, COL, S, N = 40, 40, 75, 40

-- Two ramps rising 50 yd over five quads, one along each axis, are steep ground; the rest is flat at their feet and
-- tops. Scattered quads are left out as walls.
local function ramp(k, lo)
	return math.max(0, math.min(50, (k - lo) * 10))
end
local function height(i, j)
	return ramp(i, 12) + ramp(j, 26)
end
local function steep(i, j)
	return i >= 12 and i < 17 or j >= 26 and j < 31
end

-- Polygons that are each one triangle, the layout the merge replaces: slots (t, 0), (t, 1), (t, 2) for triangle t.
local merge, single = T.Polygons, false
function T.Polygons(tile)
	if not single or tile.q then
		return merge(tile)
	end
	T.Geometry(tile)
	local slots, ps, q = T.Packer(), T.Packer(), T.Packer()
	for t = 0, tile.nt - 1 do
		for e = 0, 2 do
			slots.put(t, tile.w)
			slots.u8(e)
		end
		q.put(t, tile.w)
	end
	for P = 0, tile.nt do
		ps.u16(P * 3 % 65536)
		ps.u16(math.floor(P * 3 / 65536))
	end
	tile.np, tile.slots, tile.ps, tile.q = tile.nt, slots.done(), ps.done(), q.done()
	return tile
end

local tile = build.tile(ROW, COL)
build.grid(tile, {
	x0 = 16,
	y0 = 16,
	n = N,
	m = N,
	s = S,
	jitter = 30,
	rng = rng,
	z = height,
	steep = steep,
	skip = function(i, j)
		return not steep(i, j) and rng(1, 12) == 1
	end,
})
build.install(env, 1, { [ROW * 100 + COL] = tile })
build.install(env, 2, { [ROW * 100 + COL] = tile })

local ends = {}
for k = 1, 300 do
	local ix, iy = rng(30, N * S - 30), rng(30, N * S - 30)
	local x, y = build.world(ROW, COL, ix, iy)
	ends[k] = { x = x, y = y, z = height(ix / S, iy / S) }
end

local function walks(map)
	local out, expanded = {}, 0
	for k = 1, #ends, 2 do
		local w = Mesh.Walk(map, ends[k], ends[k + 1])
		out[#out + 1] = w and w.length or false
		expanded = expanded + (w and w.stats.expanded or 0)
	end
	return out, expanded
end

local merged, mergedExpanded = walks(1)
single = true
local split, splitExpanded = walks(2)
single = false

local found = 0
for k, length in ipairs(merged) do
	assert(length == split[k], string.format("walk %d: merged %s, one triangle each %s", k, length, split[k]))
	found = found + (length and 1 or 0)
end
assert(found >= #merged / 2, "most walks found")
local polys, tris = T.Get(1, ROW, COL).np, T.Get(2, ROW, COL).np
assert(polys < tris, "the merge joins triangles")
assert(mergedExpanded < splitExpanded, "merged polygons expand fewer nodes")
print(
	string.format(
		"poly merge: %d walks (%d found) identical; %d polygons for %d triangles; %d expansions against %d",
		#merged,
		found,
		polys,
		tris,
		mergedExpanded,
		splitExpanded
	)
)
