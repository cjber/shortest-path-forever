-- tools/mesh_walks.lua on built tiles (tests/mesh_build.lua): Data/Walks.lua's text from the runtime's own searches.
-- A pair on one landmass gets its rounded running yards each way, the reverse only when it differs, false where no walk
-- joins them; a pair across landmasses gets no entry; a place on a map with no ground fails the bake.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()

local ROW, COL = 40, 40
local function place(key, ix, iy, z)
	local x, y = build.world(ROW, COL, ix, iy)
	return { key = key, point = { map = 21, x = x, y = y, z = z } }
end

-- High ground (40 yd) west of quad column 10, low ground (0) east of column 14, and between them a steep band falling
-- east, walked only downhill: east is reached from the west, never the west from the east.
local tile = build.tile(ROW, COL)
build.grid(tile, {
	x0 = 16,
	y0 = 16,
	n = 26,
	m = 26,
	s = 75,
	z = function(i)
		return math.max(0, math.min(40, 40 - (i - 10) * 10))
	end,
	steep = function(i)
		return i >= 10 and i < 14
	end,
})
build.install(env, 21, { [ROW * build.ROW + COL] = tile })

local a, b, c, d =
	place("a", 316, 516, 40), place("b", 1816, 516, 0), place("c", 316, 1516, 40), place("d", 1816, 1516, 0)
local function landmass(point)
	return point == d.point and 2 or 1
end
local bake = assert(loadfile("tools/mesh_walks.lua"))
local text = bake(ns, { [21] = { a, b, c, d } }, landmass)
local out = {}
assert(load(text))("ShortestPathForever", out)

local walks = out.Walks[21]
assert(
	out.WalkPlaces[21].a[1] == math.floor(a.point.x + 0.5) and out.WalkPlaces[21].a[2] == math.floor(a.point.y + 0.5)
)
local level = walks["a c"]
assert(level[1] == 67 and level[2] == 67 and level[3] == nil, "a level walk costs its yards both ways, once")
local down = walks["a b"]
assert(down[1] == 100 and down[2] == 100, "down the steep band costs the straight yards")
assert(down[3] == false and down[4] == false, "and the way back up is no walk, written as the reverse")
local up = walks["b c"]
assert(up[1] == false and up[2] == false and up[3] and up[3] == up[4], "a pair starting low is no walk forward")
assert(not walks["a d"] and not walks["b d"] and not walks["c d"], "a pair across landmasses has no entry")
print("mesh walks: costs each way, false for no walk, no pair across landmasses")

-- Split over processes, each shard's rows taken together write the same text.
local places = { [21] = { a, b, c, d } }
local rows = bake(ns, places, landmass, { k = 0, n = 3 })
	.. bake(ns, places, landmass, { k = 1, n = 3 })
	.. bake(ns, places, landmass, { k = 2, n = 3 })
assert(bake(ns, places, landmass, { rows = rows }) == text, "the shards' rows write the whole bake's text")
print("mesh walks: shards' rows write the whole bake")

-- A place on a map with no ground to stand on is never written as false.
build.install(env, 22, {})
local function lost(key, ix)
	local p = place(key, ix, 1516, 0)
	p.point.map = 22
	return p
end
local ok, err = pcall(bake, ns, { [22] = { lost("e", 316), lost("f", 1816) } }, landmass)
assert(not ok and err:find("offmesh"), "a place off the mesh fails the bake: " .. tostring(err))
print("mesh walks: a place off the mesh fails the bake")
