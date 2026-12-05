-- A record on steep ground stores its ledge where the body leaves the edge, which may not be the edge's ledge point
-- (docs/nav-format.md 4.4, LAND_DERIVED bit 2): the runtime reads that ledge, in either coding, and measures the
-- record's landing delta, height and cost from it, so a route stands no higher on the ledge's triangle than the fall
-- leaves from.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()
local T = ns.MeshTile

local ROW, COL, MAP = 40, 40, 8

-- A plateau 10 yd up and a floor beside it, joined by one fall off the plateau's edge at x 766; `ledge` stores the
-- fall's ledge, nil leaves it at the edge's ledge point.
local function record(ledge)
	local tile = build.tile(ROW, COL)
	build.grid(tile, {
		x0 = 16,
		y0 = 16,
		n = 10,
		m = 10,
		s = 75,
		piece = 0,
		z = function()
			return 20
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
		start = build.tri(start),
		edge = edge,
		drow = 0,
		dcol = 0,
		finish = build.tri(finish),
		landing = { 1216, 391 },
		derived = 0,
		ledge = ledge and ledge(tile, start, edge),
	}
	T.Clear()
	build.install(env, MAP, { [ROW * build.ROW + COL] = tile })
	tile = T.Get(MAP, ROW, COL)
	T.Bind(tile)
	T.Records(tile)
	return T.Record(tile, 1)
end

local mid = record(nil)
-- the edge's first end: a corner of the ledge's triangle, not the edge's ledge point
local ddx, ddy
local moved = record(function(tile, start, edge)
	local corner = tile.verts[tile.tris[start][edge + 1]]
	local point = build.ledge(tile, start, edge)
	ddx, ddy = corner[1] - point[1], corner[2] - point[2]
	assert(ddx ~= 0 or ddy ~= 0, "the corner is not the edge's ledge point")
	return { corner[1], corner[2] }
end)
assert(moved.lx == mid.lx and moved.ly == mid.ly, "a stored ledge moves no landing")
assert(moved.qx - mid.qx == ddx and moved.qy - mid.qy == ddy, "the record reads the ledge it stores")
local run = math.sqrt((moved.lx - moved.qx) ^ 2 + (moved.ly - moved.qy) ^ 2)
assert(
	moved.dx == moved.lx - moved.qx and moved.dy == moved.ly - moved.qy,
	"the landing delta is from the stored ledge"
)
assert(math.abs(moved.height - mid.height) < 1e-9, "the plateau is level, so the height holds")
assert(math.abs((moved.cost - run) - (mid.cost - math.sqrt(mid.dx ^ 2 + mid.dy ^ 2))) < 1e-9, "the run is from it")
print("stored ledge: a record reads the ledge it stores and measures its landing, height and cost from it")
