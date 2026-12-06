-- The Stranglethorn wall class (#1347, #1415): flat ground at one height on both sides of a wall that stands 4 yd
-- from a tile seam, as the in-game wall pair does beside the row 53/54 seam. A height check cannot see such a wall;
-- the mesh has no ground under it, so a walk across goes round its end, through the gate on the seam when it starts in
-- the next tile. The exact search (Mesh.Run) takes the way round the end exactly; the planned walk (Mesh.Walk) goes
-- round it too, never shorter. The real pair runs in mesh_repros_spec.lua.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local repro = require("mesh_repro")
local ns = env.load()
local Mesh, T = ns.Mesh, ns.MeshTile

local ROW, COL, S, Z = 40, 40, 60, 80
-- Tile a's border with tile b is its local y 16; the wall fills quad column j = 1 (4 to 8 yd from the seam) for
-- i < 28, so its end is at local x 16 + 28 * S.
local END = 16 + 28 * S
local a, b = build.tile(ROW, COL), build.tile(ROW, COL + 1)
local flat = function()
	return Z
end
build.grid(a, {
	x0 = 16,
	y0 = 16,
	n = 32,
	m = 32,
	s = S,
	z = flat,
	skip = function(i, j)
		return j == 1 and i < 28
	end,
})
build.grid(b, { x0 = 16, y0 = 2016 - 32 * S, n = 32, m = 32, s = S, z = flat })
local tiles = { [ROW * build.ROW + COL] = a, [ROW * build.ROW + COL + 1] = b }
build.gates(tiles)
build.install(env, 7, tiles)

local function at(col, ix, iy)
	local x, y = build.world(ROW, col, ix, iy)
	return { x = x, y = y, z = Z }
end
local function dist(p, q)
	return math.sqrt((p.x - q.x) ^ 2 + (p.y - q.y) ^ 2)
end
-- The exact search's walk from world point p to q over both tiles: its points and length in yards, or nil.
local function exact(p, q)
	Mesh.Begin(7, { falls = true })
	local function placed(w)
		local tile = Mesh.Use(T.At(w.x, w.y))
		local X, Y = w.x * T.STEPS, w.y * T.STEPS
		return { tile = tile, t = T.Locate(tile, X, Y, w.z), x = X, y = Y, z = w.z }
	end
	local from, to = placed(p), placed(q)
	Mesh.Run({ from }, { to }, true)
	local points, length
	if to.g then
		points, length = Mesh.Trace(to)
	end
	Mesh.Release()
	return points, length
end
local wallA, wallB = at(COL, 16, 16 + 1.5 * S), at(COL, END, 16 + 1.5 * S)
local cornerIn, cornerOut = at(COL, END, 16 + S), at(COL, END, 16 + 2 * S)

-- Either side of the wall, 4 yd apart across it: the walk is the way round its end, exactly.
local seamSide, farSide = at(COL, 1000, 46), at(COL, 1000, 166)
local cases = {
	{ "across", seamSide, farSide },
	{ "back", farSide, seamSide },
	{ "from the next tile", at(COL + 1, 1000, 1800), farSide },
}
for _, case in ipairs(cases) do
	local name, p, q = case[1], case[2], case[3]
	local first, second = cornerIn, cornerOut
	if p.y > q.y then
		first, second = cornerOut, cornerIn
	end
	local want = dist(p, first) + dist(first, second) + dist(second, q)
	local points, length = exact(p, q)
	assert(points, name .. ": an exact walk round the wall")
	for i = 2, #points do
		assert(not repro.crosses(points[i - 1], points[i], wallA, wallB), name .. ": the exact walk crosses the wall")
	end
	assert(math.abs(length - want) < 1e-9, string.format("%s: %.9f vs %.9f", name, length, want))
	local walk = assert(Mesh.Walk(7, p, q), name .. ": a walk round the wall")
	for i = 2, #walk.points do
		assert(not repro.crosses(walk.points[i - 1], walk.points[i], wallA, wallB), name .. ": crosses the wall")
	end
	assert(walk.length >= want - 1e-9, string.format("%s: %.9f, under %.9f", name, walk.length, want))
	print(
		string.format(
			"wall %s: %.2f yd round the end exactly, planned %.2f yd, %.2f yd straight",
			name,
			length,
			walk.length,
			dist(p, q)
		)
	)
end

-- A short walk in open ground mid-tile: any walk leaving the tile costs more than the one inside it, so the planned
-- walk is the near search's and reads no tile's gate graph. The cases above, whose walk round the wall costs more than
-- a trip to the seam, still read it.
local getFar, reads = T.GetFar, 0
T.GetFar = function(...)
	reads = reads + 1
	return getFar(...)
end
local p, q = at(COL, 1000, 1000), at(COL, 1040, 1000)
local walk = assert(Mesh.Walk(7, p, q), "a short walk")
T.GetFar = getFar
assert(math.abs(walk.length - dist(p, q)) < 1e-6, string.format("short walk %.6f vs %.6f", walk.length, dist(p, q)))
assert(reads == 0, "a short walk inside one tile read " .. reads .. " gate graphs")
print("short walk: no gate graph read")
