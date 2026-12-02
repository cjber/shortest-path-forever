-- A tile's fall index lists the records leaving each polygon from their ledges alone: it derives no landing, so a walk
-- pays for the records it reads, not for every record of every tile it enters. A record whose derived landing has none
-- in reach (a plateau and a floor 30 yd apart, joined by one fall far beyond the body's reach) lies away from a walk
-- along the plateau; that walk never reads it, so it finds its route, and the reverse index, which needs the
-- landings, is built only when a reverse search reads it.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()
local Mesh, T = ns.Mesh, ns.MeshTile

local ROW, COL, MAP = 40, 40, 8

local tile = build.tile(ROW, COL)
build.grid(tile, {
	x0 = 16,
	y0 = 16,
	n = 10,
	m = 10,
	s = 75,
	piece = 0,
	z = function()
		return 30
	end,
})
local first = #tile.tris
build.grid(tile, { x0 = 1216, y0 = 16, n = 10, m = 10, s = 75, piece = 1 })
local start, edge, finish
for t = 1, #tile.tris do
	local tri = tile.tris[t]
	for c = 1, 3 do
		local a, b = tile.verts[tri[c]], tile.verts[tri[c % 3 + 1]]
		if t <= first and a[1] == 766 and a[2] == 391 and b[1] == 766 then
			start, edge = t, c - 1
		elseif t > first and a[1] == 1216 and a[2] == 391 then
			finish = finish or t
		end
	end
end
tile.falls[1] = {
	height = 30,
	cs = 150,
	start = build.tri(start),
	edge = edge,
	drow = 0,
	dcol = 0,
	finish = build.tri(finish),
	landing = { 1216, 391 },
	derived = 3,
}
T.Clear()
build.install(env, MAP, { [ROW * 100 + COL] = tile })

local ax, ay = build.world(ROW, COL, 300, 400)
local bx, by = build.world(ROW, COL, 400, 400)
local ok, walk = pcall(Mesh.Walk, MAP, { x = ax, y = ay, z = 30 }, { x = bx, y = by, z = 30 }, {})
assert(ok and walk, "a walk along the plateau reads no fall, so the unreadable one is no error: " .. tostring(walk))
print("fall index: a walk that never reads a record does not derive it")
