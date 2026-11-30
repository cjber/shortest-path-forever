-- The Stranglethorn wall class (#1347, #1415): flat ground at one height on both sides of a wall that stands 4 yd
-- from a tile seam, as the in-game wall pair does beside the row 53/54 seam. A height check cannot see such a wall;
-- the mesh has no ground under it, so a walk across goes round its end, through the gate on the seam when it starts in
-- the next tile. The real pair runs in mesh_repros_spec.lua.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local repro = require("mesh_repro")
local ns = env.load()
local Mesh = ns.Mesh

local ROW, COL, S, Z = 40, 40, 60, 80
-- Tile a's border with tile b is its local y 16; the wall fills quad column j = 1 (4 to 8 yd from the seam) for
-- i < 45, so its end is at local x 16 + 45 * S.
local END = 16 + 45 * S
local a, b = build.tile(ROW, COL), build.tile(ROW, COL + 1)
local flat = function()
	return Z
end
build.grid(a, {
	x0 = 16,
	y0 = 16,
	n = 50,
	m = 50,
	s = S,
	z = flat,
	skip = function(i, j)
		return j == 1 and i < 45
	end,
})
build.grid(b, { x0 = 16, y0 = 8016 - 50 * S, n = 50, m = 50, s = S, z = flat })
local tiles = { [ROW * 100 + COL] = a, [ROW * 100 + COL + 1] = b }
build.gates(tiles)
build.install(env, 7, tiles)

local function at(col, ix, iy)
	local x, y = build.world(ROW, col, ix, iy)
	return { x = x, y = y, z = Z }
end
local function dist(p, q)
	return math.sqrt((p.x - q.x) ^ 2 + (p.y - q.y) ^ 2)
end
local wallA, wallB = at(COL, 16, 16 + 1.5 * S), at(COL, END, 16 + 1.5 * S)
local cornerIn, cornerOut = at(COL, END, 16 + S), at(COL, END, 16 + 2 * S)

-- Either side of the wall, 4 yd apart across it: the walk is the way round its end, exactly.
local seamSide, farSide = at(COL, 1000, 46), at(COL, 1000, 166)
local cases = {
	{ "across", seamSide, farSide },
	{ "back", farSide, seamSide },
	{ "from the next tile", at(COL + 1, 1000, 7800), farSide },
}
for _, case in ipairs(cases) do
	local name, p, q = case[1], case[2], case[3]
	local walk = assert(Mesh.Walk(7, p, q), name .. ": a walk round the wall")
	for i = 2, #walk.points do
		assert(not repro.crosses(walk.points[i - 1], walk.points[i], wallA, wallB), name .. ": crosses the wall")
	end
	local first, second = cornerIn, cornerOut
	if p.y < q.y then
		first, second = cornerOut, cornerIn
	end
	local want = dist(p, first) + dist(first, second) + dist(second, q)
	assert(math.abs(walk.length - want) < 1e-9, string.format("%s: %.9f vs %.9f", name, walk.length, want))
	print(string.format("wall %s: %.2f yd round the end, %.2f yd straight", name, walk.length, dist(p, q)))
end
