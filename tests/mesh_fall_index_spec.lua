-- A tile's fall index lists the records leaving each polygon from their ledges alone: it derives no landing, so a walk
-- pays for the records it reads, not for every record of every tile it enters. A record whose derived landing has none
-- in reach (a plateau and a floor 30 yd apart, joined by one fall far beyond the body's reach) lies away from a walk
-- along the plateau; that walk never reads it, so it finds its route, and the reverse index, which needs the
-- landings, is built only when a reverse search reads it. A record a walk has read keeps the landing it derived: the
-- collector frees the records, but a read one's landing is not derived again, however often the search comes back.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()
local Mesh, T = ns.Mesh, ns.MeshTile

local ROW, COL, MAP = 40, 40, 8

local function install(derived)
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
		derived = derived,
	}
	T.Clear()
	build.install(env, MAP, { [ROW * build.ROW + COL] = tile })
end

install(3)

local ax, ay = build.world(ROW, COL, 300, 400)
local bx, by = build.world(ROW, COL, 400, 400)
local ok, walk = pcall(Mesh.Walk, MAP, { x = ax, y = ay, z = 30 }, { x = bx, y = by, z = 30 }, {})
assert(ok and walk, "a walk along the plateau reads no fall, so the unreadable one is no error: " .. tostring(walk))
print("fall index: a walk that never reads a record does not derive it")

-- The topology prepass must leave an unproven landing for exact search, even when it visits the ledge.
local function placed(x, y, z)
	local wx, wy = build.world(ROW, COL, x, y)
	local tile = Mesh.Use(ROW, COL)
	local X, Y = wx * T.STEPS, wy * T.STEPS
	return { tile = tile, t = assert(T.Locate(tile, X, Y, z)), x = X, y = Y, z = z }
end
Mesh.Begin(MAP, { falls = true })
local start, goal = placed(300, 400, 30), placed(1300, 400, 0)
local checked, reached = pcall(Mesh.MayReach, { start }, { goal })
Mesh.Release()
assert(
	checked and reached,
	"the topology probe must leave lazy landing derivation to exact search: " .. tostring(reached)
)

-- A reverse lookup away from the bad ledge still succeeds. One that could use it keeps the strict error.
local tile = T.Get(MAP, ROW, COL)
T.Bind(tile)
T.Records(tile)
local function polygon(x, y, z)
	local wx, wy = build.world(ROW, COL, x, y)
	return T.polyOf(tile, assert(T.Locate(tile, wx * T.STEPS, wy * T.STEPS, z)))
end
local away, result = pcall(T.LandInto, tile, polygon(1300, 400, 0))
assert(away and result == nil, "an unrelated invalid landing cannot fail a reverse lookup")
local atLedge, err = pcall(T.LandInto, tile, T.polyOf(tile, T.Row(tile, 1).start))
assert(not atLedge and err:find("no landing for the derived fall", 1, true), "reverse lookup at the invalid ledge")

-- the record a search reads at a ledge it passes again and again, with the collector running between the reads: its
-- landing point is derived (LAND_DERIVED bit 0), its triangle stored
install(1)
tile = T.Get(MAP, ROW, COL)
T.Bind(tile)
T.Records(tile)
local lx, ly = T.Record(tile, 1).lx, T.Record(tile, 1).ly
assert(tile.read and tile.read.dx[1] and tile.read.dy[1], "the first read keeps the landing it derived")
local kept = T.Bytes(tile)
for _ = 1, 3 do
	collectgarbage("collect")
	assert(T.Record(tile, 1).lx == lx and T.Record(tile, 1).ly == ly, "a record reads the same each time")
	assert(T.Row(tile, 1).dx == tile.read.dx[1], "a record decoded again takes the landing kept, not derived")
end
assert(T.Bytes(tile) == kept, "a record read again keeps nothing more")
-- and the tile's bytes count it
tile.read, tile.readBytes = nil, nil
assert(kept > T.Bytes(tile), "the tile's bytes include the landings it keeps")
print("fall index: a record read once derives its landing once")

-- The reverse index visits each valid record once, including when nearby polygons share its candidate buckets.
local Finish, reads = T.Finish, 0
T.Finish = function(...)
	reads = reads + 1
	return Finish(...)
end
local landing = T.polyOf(tile, T.Row(tile, 1).finish)
for p = 0, tile.np - 1 do
	local records = T.LandInto(tile, p)
	assert(p == landing and records and #records == 1 and records[1] == 1 or p ~= landing and not records)
end
T.Finish = Finish
assert(reads == 1, ("one reverse index read per record, got %d"):format(reads))
