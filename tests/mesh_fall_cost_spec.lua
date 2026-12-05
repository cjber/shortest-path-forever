-- A walk down a baked fall costs what the search charged: the run to the landing plus the time falling, at running pace
-- (Mesh.Find's cost, which the transport planner compares). A 12 yd drop adds 7 * sqrt(2 * 12 / 19.2911) = 7.81 yd to
-- the walk's length in the plane.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()
local Mesh, T = ns.Mesh, ns.MeshTile

local ROW, COL, MAP = 40, 40, 8
local function world(ix, iy, z)
	local x, y = build.world(ROW, COL, ix, iy)
	return { x = x, y = y, z = z }
end

-- The plateau at `height` (pieces 0) and the floor at 0 (piece 1), 450 yd apart in x, joined by one fall from the
-- plateau's corner nearest the floor to the floor's corner nearest the plateau.
local function install(height)
	local tile = build.tile(ROW, COL)
	build.grid(tile, {
		x0 = 16,
		y0 = 16,
		n = 10,
		m = 10,
		s = 75,
		piece = 0,
		z = function()
			return height
		end,
	})
	local first = #tile.tris
	build.grid(tile, { x0 = 1216, y0 = 16, n = 10, m = 10, s = 75, piece = 1 })
	local function at(lo, hi, x, y)
		for t = lo, hi do
			for _, v in ipairs(tile.tris[t]) do
				if tile.verts[v][1] == x and tile.verts[v][2] == y then
					return t
				end
			end
		end
	end
	-- the ledge: the high ground's outline edge at x = 766 that leaves (766, 391)
	local start, edge
	for t = 1, first do
		local tri = tile.tris[t]
		for c = 1, 3 do
			local a, b = tile.verts[tri[c]], tile.verts[tri[c % 3 + 1]]
			if a[1] == 766 and a[2] == 391 and b[1] == 766 then
				start, edge = t, c - 1
			end
		end
	end
	local landing = { 1216, 391 }
	tile.falls[1] = {
		height = height,
		cs = 150,
		start = build.tri(start),
		edge = edge,
		drow = 0,
		dcol = 0,
		finish = build.tri(at(first + 1, #tile.tris, landing[1], landing[2])),
		landing = landing,
	}
	T.Clear()
	build.install(env, MAP, { [ROW * build.ROW + COL] = tile })
end

local HEIGHT = 12
install(HEIGHT)
local pending
Mesh.after = function(fn)
	pending = fn
end
local points, cost
Mesh.Find(MAP, world(300, 400, HEIGHT), world(2000, 400, 0), function(p, c)
	points, cost = p, c
end)
while pending do
	local fn = pending
	pending = nil
	fn()
end
assert(points, "a walk down the fall")
local planar = 0
for i = 2, #points do
	planar = planar + math.sqrt((points[i].x - points[i - 1].x) ^ 2 + (points[i].y - points[i - 1].y) ^ 2)
end
local want = planar + 7 * math.sqrt(2 * HEIGHT / 19.2911)
assert(math.abs(cost - want) < 0.01, string.format("cost %.3f, want %.3f (planar %.3f)", cost, want, planar))
print(string.format("mesh fall cost: %.3f yd, the fall's %.2f yd of time included", cost, cost - planar))
