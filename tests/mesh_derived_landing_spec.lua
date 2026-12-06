-- A record whose landing the bake marks derived but whose ledge has no landing within reach: a walk that reads it fails
-- with an error naming the tile and the record's ledge, where it used to recurse until the stack overflowed. The same
-- record with its landing stored reads as baked. A plateau and a floor 30 yd apart, joined by one fall far beyond the
-- body's reach, so the runtime's rule (Routing/MeshGraph.lua landingTriangle) finds no landing for it.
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
	return build.tri(start)
end

-- a walk from the plateau to the floor, which reads the record
local function read()
	local ax, ay = build.world(ROW, COL, 300, 400)
	local bx, by = build.world(ROW, COL, 2000, 400)
	return pcall(Mesh.Walk, MAP, { x = ax, y = ay, z = 30 }, { x = bx, y = by, z = 0 }, {})
end

install(0)
local ok, err = read()
assert(ok and err, "a stored landing reads as baked and the walk takes it: " .. tostring(err))

-- the edge named is the stored one, which the build rotates with the triangle's stored corner order
local start = install(3)
ok, err = read()
assert(not ok, "a derived landing the runtime cannot find is an error")
local want =
	string.format("mesh tile %d_%d: no landing for the derived fall from triangle %d edge %%d", ROW, COL, start)
assert(tostring(err):find(want), "the error names the tile and the record: " .. tostring(err))
print("derived landing with none in reach: " .. tostring(err))
