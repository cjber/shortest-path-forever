-- A walk whose gate-graph middle takes a fall into the next tile: a plateau in tile A, short of every border, falls into
-- tile B's floor, which a gate joins to tile C. The walk from the plateau to C can only take the fall, as a ledge
-- record's step in the middle, and the drawn line carries the fall.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()
local Mesh = ns.Mesh

local ROW, COL, MAP, HEIGHT = 40, 40, 11, 20
local a, b, c = build.tile(ROW, COL), build.tile(ROW, COL + 1), build.tile(ROW, COL + 2)
build.grid(a, {
	x0 = 16,
	y0 = 40,
	n = 10,
	m = 10,
	s = 75,
	z = function()
		return HEIGHT
	end,
})
build.grid(b, { x0 = 16, y0 = 16, n = 20, m = 20, s = 100 })
build.grid(c, { x0 = 16, y0 = 1016, n = 20, m = 10, s = 100 })

local function edgeAt(tile, x, y)
	for t, tri in ipairs(tile.tris) do
		for e = 1, 3 do
			local p, q = tile.verts[tri[e]], tile.verts[tri[e % 3 + 1]]
			if p[1] == x and p[2] == y and q[2] == y then
				return t, e - 1
			end
		end
	end
end
local function triAt(tile, x, y)
	for t, tri in ipairs(tile.tris) do
		for _, v in ipairs(tri) do
			if tile.verts[v][1] == x and tile.verts[v][2] == y then
				return t
			end
		end
	end
end

-- the ledge: the plateau's outline edge along y = 40 leaving (391, 40); B lies across A's low-y border, where A's y = 40
-- is B's y = 2040, so the landing (416, 1916) is some 8 yd out
local start, edge = edgeAt(a, 391, 40)
assert(start, "the plateau's ledge edge")
a.falls[1] = {
	height = HEIGHT,
	cs = 200,
	start = build.tri(start),
	edge = edge,
	drow = 0,
	dcol = 1,
	finish = build.tri(assert(triAt(b, 416, 1916), "the landing's triangle")),
	landing = { 416, 1916 },
}
local tiles = { [ROW * build.ROW + COL] = a, [ROW * build.ROW + COL + 1] = b, [ROW * build.ROW + COL + 2] = c }
build.gates(tiles)
build.install(env, MAP, tiles)

local function world(col, ix, iy, z)
	local x, y = build.world(ROW, col, ix, iy)
	return { x = x, y = y, z = z }
end
local w =
	assert(Mesh.Walk(MAP, world(COL, 400, 400, HEIGHT), world(COL + 2, 1000, 1500, 0)), "the walk off the plateau")
assert(w.stats.mode == "gates", "the walk crosses the gate graph, got " .. tostring(w.stats.mode))
local fell = false
for _, p in ipairs(w.points) do
	fell = fell or p.fall
end
assert(fell, "the drawn line carries the fall")
print(string.format("mesh fall gates: %.1f yd across three tiles, down the fall", w.length))
