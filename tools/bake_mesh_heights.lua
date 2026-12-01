-- The rows of Data/Heights.lua and Data/IdleSpawns.lua from the walking mesh, for tools/gen_heights.py: reads
-- "map id x y z idle" lines on stdin (classic-db spawns, world yards; id the creature's ID, 0 for a quest object;
-- idle 1 for a creature that stands at its spawn) and writes "H map x y z" for each spot Data/Heights.lua keeps and
-- "I map id x y z" for each Data/IdleSpawns.lua keeps, by tools/mesh_heights.lua's rules. Run from the repo root on
-- a pack tools/baker/mesh_blocks.py wrote: luajit tools/bake_mesh_heights.lua PACK < spawns.tsv
-- Data/Heights.lua files its rows by mesh tile (row * 100 + col, a 1600/3-yard square), and the reader
-- (Journey/JourneyInput.lua ns.SpawnHeight) looks them up by it.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")

local pack = assert(arg[1], "usage: luajit tools/bake_mesh_heights.lua PACK < spawns.tsv")
local ns = env.load()
env.unpack(pack)

local spawns = {}
for line in io.lines() do
	local map, npc, x, y, z, idle = line:match("^(%d+)\t(%d+)\t(%S+)\t(%S+)\t(%S+)\t(%d+)$")
	assert(map, "a spawn line is map, id, x, y, z, idle: " .. line)
	spawns[#spawns + 1] = { tonumber(map), tonumber(npc), tonumber(x), tonumber(y), tonumber(z), idle == "1" }
end
local kept, idle, report = assert(loadfile("tools/mesh_heights.lua"))(ns, spawns)
for _, row in ipairs(kept) do
	io.write("H\t", table.concat(row, "\t"), "\n")
end
for _, row in ipairs(idle) do
	io.write("I\t", table.concat(row, "\t"), "\n")
end
local summary = "%d spawns: %d on no tile of the pack, %d standing on no surface, %d moved by rounding; "
	.. "%d heights, %d idle\n"
io.stderr:write(summary:format(#spawns, report.offTiles, report.standing, report.rounding, #kept, #idle))
