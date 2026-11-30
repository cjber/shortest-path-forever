-- Where Mesh.Walk puts its ends (MeshTile.Locate and Mesh.lua's place) on a built tile: ground, with a shelf 10 yd up
-- over one corner of it and joined to it nowhere. An end with a height lands on the surface under it less than a safe
-- fall (14.57 yd) down or a step (2 yd) up, nearest in height: an end in the air just off the shelf's edge lands on the
-- ground, not the shelf it left; an end on or a little under the shelf stands on the shelf. With nothing under it in
-- that reach, it attaches to the triangle nearest it in space; an end with no triangle in its cell still attaches to
-- the nearest; an end with no height takes the floor at its spot that the player's height band (Band.lua) holds; and a
-- tie goes to the smaller triangle.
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
build.install(env, MAP, { [ROW * 100 + COL] = tile })
local SHELF_FIRST = 800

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

-- No height: the band picks the floor at the spot; a band holding none of them is no measurement.
do
	local function from(band)
		return Mesh.Walk(MAP, at(300, 300, nil, band), onShelf)
	end
	assert(from({ lo = 8, hi = 12 }), "a band around the shelf starts on the shelf")
	assert(not from({ lo = -2, hi = 2 }), "a band around the ground starts on the ground")
	assert(not from({ lo = 50, hi = 60 }), "a band holding neither leaves the smaller triangle, the ground")
	assert(not from(nil), "as no band does")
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

print("mesh endpoint spec passed")
