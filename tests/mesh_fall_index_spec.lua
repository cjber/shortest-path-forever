-- A tile's fall index lists the records leaving each polygon from their ledges alone: it derives no landing, so a walk
-- pays for the records it reads, not for every record of every tile it enters. A record whose derived landing has none
-- in reach (a plateau and a floor 30 yd apart, joined by one fall far beyond the body's reach) lies away from a walk
-- along the plateau; that walk never reads it, so it finds its route, and the reverse index, which needs the
-- landings, is built only when a reverse search reads it. A record a walk has read keeps what it derived: the collector
-- frees the records nothing reads, but a read one is not derived again, however often the search comes back to it.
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
	build.install(env, MAP, { [ROW * 100 + COL] = tile })
end

install(3)

local ax, ay = build.world(ROW, COL, 300, 400)
local bx, by = build.world(ROW, COL, 400, 400)
local ok, walk = pcall(Mesh.Walk, MAP, { x = ax, y = ay, z = 30 }, { x = bx, y = by, z = 30 }, {})
assert(ok and walk, "a walk along the plateau reads no fall, so the unreadable one is no error: " .. tostring(walk))
print("fall index: a walk that never reads a record does not derive it")

-- the record a search reads at a ledge it passes again and again, with the collector running between the reads
install(0)
local tile = T.Get(MAP, ROW, COL)
T.Bind(tile)
T.Graph(tile)
local heights, height = 0, T.Height
T.Height = function(...)
	heights = heights + 1
	return height(...)
end
local cost = tile.fall[1].cost
local derived = heights
assert(derived > 0, "the first read derives the record's heights")
for _ = 1, 3 do
	collectgarbage("collect")
	assert(tile.fall[1].cost == cost, "a record reads the same each time")
end
T.Height = height
assert(heights == derived, "a record read before is not derived again: " .. (heights - derived) .. " more derivations")
-- and the tile's bytes count it
local before = T.Bytes(tile)
tile.read, tile.readBytes = nil, nil
assert(before > T.Bytes(tile), "the tile's bytes include the records it keeps")
print("fall index: a record read once is derived once")
