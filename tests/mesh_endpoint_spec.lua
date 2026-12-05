-- Where Mesh.Walk puts its ends (MeshTile.Locate and Mesh.lua's place) on a built tile: ground, with a shelf 10 yd up
-- over one corner of it and joined to it nowhere. An end with a height lands on the surface under it less than a safe
-- fall (14.57 yd) down or a step (2 yd) up, nearest in height: an end in the air just off the shelf's edge lands on the
-- ground, not the shelf it left; an end on or a little under the shelf stands on the shelf. An end further under a dry
-- floor than a step, with ground in reach below, takes whichever its height is nearer. With nothing under it in
-- that reach, it attaches to the triangle nearest it in space; an end with no triangle in its cell still attaches to
-- the nearest; an end with no height takes the floor at its spot that the player's height band (Band.lua) holds; and a
-- tie goes to the smaller triangle. Under a liquid's surface with nothing in reach below, an end swims: it stands on
-- the liquid over it when that is the lowest surface overhead, not on a nearer surface beside it.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()
ns.Init = function() end -- Band registers its ladder reset at login
assert(loadfile("Routing/Band.lua"))("SPF", ns)
local Mesh, T = ns.Mesh, ns.MeshTile

local MAP, ROW, COL, Q = 31, 40, 40, 75
local GROUND, SHELF = 0, 10 -- yd
local tile = build.tile(ROW, COL)
build.grid(tile, { x0 = 16, y0 = 16, n = 20, m = 20, s = Q }) -- local steps 16 to 1516, triangles 0 to 799
build.grid(tile, {
	x0 = 16,
	y0 = 16,
	n = 8,
	m = 8,
	s = Q,
	z = function()
		return SHELF
	end,
}) -- 16 to 616, triangles 800 to 927
local SHELF_FIRST = 800

-- A second tile, apart from the first, for swimming ends, heights in yd from the water's surface at SEA. Water at 0
-- over x 16 to 616 with a floor 70 yd down, beyond a safe fall from the ends in it; a lower pool at -36 from x 716 to
-- 866, beside the water and over no end; a lake over a cave from x 1066 to 1366: water at 0 over its dry bed at -10,
-- the cave's floor at -70; dry ground at 0 over x 16 to 316, y 766 to 1066, with nothing under it.
local SWIM_COL, WATER, SEA = COL + 4, 2, 80
local swim = build.tile(ROW, SWIM_COL)
local function flat(o, z, cls)
	local first = #swim.tris + 1
	o.s = Q
	o.z = function()
		return SEA + z
	end
	build.grid(swim, o)
	for i = first, #swim.tris do
		swim.cls[i] = cls
	end
	return first - 1, #swim.tris - 1 -- 0-based triangles
end
local sea0, sea1 = flat({ x0 = 16, y0 = 16, n = 8, m = 8 }, 0, WATER)
local pool0, pool1 = flat({ x0 = 716, y0 = 16, n = 2, m = 8 }, -36, WATER)
flat({ x0 = 16, y0 = 16, n = 20, m = 8 }, -70, 0)
local lake0, lake1 = flat({ x0 = 1066, y0 = 16, n = 4, m = 8 }, 0, WATER)
flat({ x0 = 1066, y0 = 16, n = 4, m = 8 }, -10, 0)
local land0, land1 = flat({ x0 = 16, y0 = 766, n = 4, m = 4 }, 0, 0)
-- A third tile holding only the kept ground at the low-y edge of its square, x 16 to 616, y 16 to 316: the bake
-- removed the island beside it, which filled the next tile, so that tile ships with no triangles.
local ISLE_COL = COL + 8
local isle = build.tile(ROW, ISLE_COL)
build.grid(isle, { x0 = 16, y0 = 16, n = 8, m = 4, s = Q })
build.install(
	env,
	MAP,
	{ [ROW * build.ROW + COL] = tile, [ROW * build.ROW + SWIM_COL] = swim, [ROW * build.ROW + ISLE_COL] = isle }
)

local function at(ix, iy, z, band)
	local x, y = build.world(ROW, COL, ix, iy)
	return { x = x, y = y, z = z, band = band }
end
local onShelf, onGround = at(300, 300, SHELF), at(1000, 700, GROUND)

local function near(a, b, what)
	assert(math.abs(a - b) <= 1e-9, string.format("%s: %.12f vs %.12f", what, a, b))
end

-- In the air just off the shelf's edge, where a player stepping off it falls: 2 yd out and 4 yd above the shelf, or one
-- step out and 3.5 yd above it, 14 and 13.5 yd over the ground. It lands on the ground, not the shelf it left.
do
	local g = T.Get(MAP, ROW, COL)
	T.Bind(g)
	for _, p in ipairs({ { 646, 14 }, { 617, SHELF + 3.5 } }) do
		local t, d = T.Locate(g, g.gx + p[1], g.gy + 300, p[2])
		assert(t < SHELF_FIRST and d == 0, "Locate names the ground under the end")
	end
	local air = at(646, 300, 14)
	local walk, why = Mesh.Walk(MAP, air, onGround)
	assert(walk, "an end falling off the shelf starts on the ground below: " .. tostring(why))
	near(walk.points[1].z, GROUND, "the walk starts on the ground")
	assert(not walk.startOff, "straight under the end")
	local _, why2 = Mesh.Walk(MAP, air, onShelf)
	assert(why2 == "unreachable", "so the shelf, which the ground never reaches, is not walked back to")
end

-- On the shelf: on its edge, a little under its surface (a stored height is within half a yard of the client's), or
-- over it with the ground further down, the end stands on the shelf.
do
	local g = T.Get(MAP, ROW, COL)
	T.Bind(g)
	for _, p in ipairs({ { 616, SHELF }, { 616, SHELF - 0.4 }, { 300, SHELF - 0.4 }, { 300, 14 } }) do
		local t, d = T.Locate(g, g.gx + p[1], g.gy + 300, p[2])
		assert(t >= SHELF_FIRST and d == 0, string.format("Locate names the shelf at %d, %.1f yd", p[1], p[2]))
	end
	local walk, why = Mesh.Walk(MAP, at(616, 300, SHELF), onShelf)
	assert(walk, "an end on the shelf's edge starts on the shelf: " .. tostring(why))
	assert(not walk.startOff, "on it")
	near(walk.length, 316 / 15, "and walks the shelf")
	local _, why2 = Mesh.Walk(MAP, at(616, 300, SHELF), onGround)
	assert(why2 == "unreachable", "so the ground, which the shelf never reaches, is not walked to")
end

-- Under the shelf by more than a step, with the ground in reach below: the end's height comes from a source with an
-- error of its own (a spawn, a model, low under a sloped floor), so it stands on the surface it is nearer, the
-- shelf 3 yd over it rather than the ground 7 yd under it, and the ground once it is nearer that. Every reader of an
-- end's floor takes it from here: Locate, a walk's start and goal, and the spawn-height bake (tools/mesh_heights.lua).
do
	local g = T.Get(MAP, ROW, COL)
	T.Bind(g)
	local X, Y = g.gx + 300, g.gy + 300
	for _, p in ipairs({ { SHELF - 3, true }, { SHELF - 4.9, true }, { SHELF - 5, false }, { SHELF - 6, false } }) do
		local t, d = T.Locate(g, X, Y, p[1])
		assert(
			d == 0 and (t >= SHELF_FIRST) == p[2],
			string.format("%.1f yd stands on the %s", p[1], p[2] and "shelf" or "ground")
		)
		assert(T.Stand(g, X, Y, p[1]) == t, "Stand gives Locate's triangle")
	end
	local under = at(300, 300, SHELF - 3)
	local walk, why = Mesh.Walk(MAP, under, onShelf)
	assert(walk, "a start 3 yd under the shelf starts on the shelf: " .. tostring(why))
	near(walk.points[1].z, SHELF, "on its surface")
	assert(not walk.startOff, "straight over the end")
	local back, why2 = Mesh.Walk(MAP, onShelf, under)
	assert(back, "a goal 3 yd under the shelf ends on the shelf: " .. tostring(why2))
	near(back.points[#back.points].z, SHELF, "on its surface")
	local _, why3 = Mesh.Walk(MAP, under, onGround)
	assert(why3 == "unreachable", "so the ground, which the shelf never reaches, is not walked to")
end

-- Nothing under the end less than a safe fall down: 2 yd out from the shelf's edge and 10 yd above it, or 14.57 yd over
-- the ground, a fall that hurts. The end attaches to the triangle nearest it in space, the shelf.
do
	local g = T.Get(MAP, ROW, COL)
	T.Bind(g)
	for _, z in ipairs({ 20, GROUND + 14.57 }) do
		local t, d = T.Locate(g, g.gx + 646, g.gy + 300, z)
		assert(t >= SHELF_FIRST, "Locate names a shelf triangle")
		near(d, 30, "and its distance in the plane, 2 yd")
	end
	local air = at(646, 300, 20)
	local walk, why = Mesh.Walk(MAP, air, onShelf)
	assert(walk, "an end high above the ground beside the shelf attaches to the shelf: " .. tostring(why))
	near(walk.points[1].z, SHELF, "the walk starts on the shelf")
	assert(walk.startOff, "from the shelf's edge")
	near(walk.length, 316 / 15, "and walks the shelf from its edge")
	local _, why2 = Mesh.Walk(MAP, air, onGround)
	assert(why2 == "unreachable", "so the ground, which the shelf never reaches, is not walked to")
end

-- Far off the ground's edge, in a cell no triangle reaches: attached to the nearest edge, not "offmesh".
do
	local walk, why = Mesh.Walk(MAP, at(1816, 700, GROUND), onGround)
	assert(walk, "an end over an empty cell attaches to the nearest triangle: " .. tostring(why))
	assert(walk.startOff, "off the mesh")
	near(walk.points[1].x, build.world(ROW, COL, 1516, 700), "from the ground's edge")
	near(walk.length, 516 / 15, "and walks on from there")
end

-- No height: the band picks the floor at the spot; a band holding none of them is no measurement, and with none
-- every floor at the spot is an end, so the walk starts on the one that reaches the goal.
do
	local function from(band)
		return Mesh.Walk(MAP, at(300, 300, nil, band), onShelf)
	end
	assert(from({ lo = 8, hi = 12 }), "a band around the shelf starts on the shelf")
	assert(not from({ lo = -2, hi = 2 }), "a band around the ground starts on the ground")
	for _, band in ipairs({ { lo = 50, hi = 60 }, false }) do
		local walk = from(band or nil)
		assert(walk, "a band holding neither, or none, takes every floor: the shelf reaches the goal")
		near(walk.points[1].z, SHELF, "the walk starts on the shelf")
	end
	local walk, why = Mesh.Walk(MAP, at(300, 300), onGround)
	assert(walk, "and the ground reaches the ground: " .. tostring(why))
	near(walk.points[1].z, GROUND, "from the ground")
end

-- A tie: the centre of a ground quad lies on the diagonal its two triangles share, so the smaller one is named.
do
	local g = T.Get(MAP, ROW, COL)
	local X, Y = g.gx + 16 + 12.5 * Q, g.gy + 16 + 2.5 * Q
	local holding = {}
	T.Stack(g, X, Y, function(t)
		holding[#holding + 1] = t
	end)
	assert(#holding == 2, "two triangles hold the centre")
	assert(T.Locate(g, X, Y, GROUND) == math.min(holding[1], holding[2]), "the smaller one wins")
	assert(T.Locate(g, X, Y) == math.min(holding[1], holding[2]), "with no height too")
end

-- Swimming: nothing in reach below, a liquid's surface overhead with nothing solid between, so the client has the
-- player in that liquid. 48 yd under the water with the pool 13 yd off in the plane and 12 yd up, nearer in space: the
-- end stands on the water over it, not the pool. 20 yd under open water with its floor 50 yd down: on the water too.
do
	local g = T.Get(MAP, ROW, SWIM_COL)
	T.Bind(g)
	for _, p in ipairs({ { 520, -48 }, { 300, -20 } }) do
		local t, d = T.Locate(g, g.gx + p[1], g.gy + 300, SEA + p[2])
		assert(t >= sea0 and t <= sea1 and d == 0, string.format("Locate names the water over the end at %d", p[1]))
		assert(not (t >= pool0 and t <= pool1), "not the pool beside it")
	end
	local dx, dy = build.world(ROW, SWIM_COL, 520, 300)
	local x, y = build.world(ROW, SWIM_COL, 300, 300)
	local walk, why = Mesh.Walk(MAP, { x = dx, y = dy, z = SEA - 48 }, { x = x, y = y, z = SEA })
	assert(walk, "a deep swimmer starts on the water over them: " .. tostring(why))
	near(walk.points[1].z, SEA, "on its surface")
	assert(not walk.startOff, "straight over the end")
end

-- Under a lake's water with its bed in reach below, nearer the water: the end stands on the bed, not the water, as a
-- liquid overhead never competes with ground in reach.
do
	local g = T.Get(MAP, ROW, SWIM_COL)
	T.Bind(g)
	local t, d = T.Locate(g, g.gx + 1216, g.gy + 300, SEA - 4)
	assert(T.class(g, t) == 0 and d == 0, "Locate names the lake's bed under the end")
end

-- The lowest surface overhead is dry: under a lake's bed in the cave below it, 20 yd under the bed, or 2.79 yd under
-- ground with nothing under it. Not in the water: the end attaches to the triangle nearest it in space, the dry one
-- over it.
do
	local g = T.Get(MAP, ROW, SWIM_COL)
	T.Bind(g)
	for _, p in ipairs({ { 1216, 300, -30 }, { 166, 916, -2.79 } }) do
		local t, d = T.Locate(g, g.gx + p[1], g.gy + p[2], SEA + p[3])
		assert(T.class(g, t) == 0 and d == 0, string.format("Locate names the dry surface over the end at %d", p[1]))
		assert(not (t >= lake0 and t <= lake1), "not the lake")
	end
	local t = T.Locate(g, g.gx + 166, g.gy + 916, SEA - 2.79)
	assert(t >= land0 and t <= land1, "the ground over the end")
end

-- Asked over a floor the bake removed. Over the ground where a roof stood 30 yd up, more than a safe fall: the end
-- snaps to the kept ground under it. On the removed island, in a tile that shipped with no triangles: the end snaps to
-- the kept ground beside it in the next tile, at that ground's edge, and walks on from there.
do
	local roof = at(1400, 1400, 30)
	local walk, why = Mesh.Walk(MAP, roof, onGround)
	assert(walk, "an end over a removed roof walks: " .. tostring(why))
	near(walk.points[1].z, GROUND, "from the kept ground under it")
	near(walk.points[1].x, roof.x, "straight under it")
	near(walk.points[1].y, roof.y, "straight under it, in y too")
	assert(T.Get(MAP, ROW, ISLE_COL + 1) == false, "the island's tile shipped with no triangles")
	local x, y = build.world(ROW, ISLE_COL, 300, -200)
	local to = { build.world(ROW, ISLE_COL, 300, 300) }
	walk, why = Mesh.Walk(MAP, { x = x, y = y, z = 12 }, { x = to[1], y = to[2], z = GROUND })
	assert(walk, "an end on the removed island walks: " .. tostring(why))
	assert(walk.startOff, "off the mesh")
	near(walk.points[1].x, x, "from the kept ground beside it")
	near(walk.points[1].y, select(2, build.world(ROW, ISLE_COL, 300, 16)), "at its edge")
	near(walk.length, 284 / 15, "and walks on from there")
end

print("mesh endpoint spec passed")
