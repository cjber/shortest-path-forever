-- tools/baker/mesh_seeds.lua: every point a route stands at seeds the prune, so its floor is kept. A dock's ship
-- berths on water and routes join it at its walk point, so that point is a seed too: a map whose only places are
-- docks (2991) otherwise keeps no floor at all.
local seeds = {}
local out = assert(io.popen("luajit tools/baker/mesh_seeds.lua"))
for map, x, y in out:read("*a"):gmatch("(%d+) (%S+) (%S+) %S+ %S+ %S+\n") do
	seeds[("%d %.1f %.1f"):format(map, tonumber(x), tonumber(y))] = true
end
assert(out:close())

local ns = {}
assert(loadfile("Data/Routes.lua"))("ShortestPathForever", ns)
local walks = 0
for id, dock in pairs(ns.Docks) do
	if dock.walk then
		walks = walks + 1
		local w = dock.walk
		local key = ("%d %.1f %.1f"):format(w.map, w.x, w.y)
		assert(seeds[key], ("dock %d's walk point %s is no seed"):format(id, key))
	end
end
assert(walks > 0, "no dock has a walk point")
print("mesh_seeds_spec: ok")
