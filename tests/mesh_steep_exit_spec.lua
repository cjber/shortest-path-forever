-- A walk leaving steep ground turns at a point strictly downhill of where it entered. Spread pins that point to the
-- exit edge's nearest; when the nearest lies on the level line through the entry, the strict rule refuses it and the
-- walk turns at the nearest of Run's turn points inside the range. Without that, Spread from a goal on Lakeshire's
-- hillside settled two steep triangles and stopped, and every end search there fell back to Run.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local ns = env.load()
env.unpack(".", 0)
local Mesh, W = ns.Mesh, ns.MeshWalk

Mesh.Begin(0, { falls = true })
local goal = assert(W.place(0, { map = 0, x = -9226.6, y = -2267.2 }))[1]
local start = assert(W.place(0, { map = 0, x = -9231.2, y = -2287.5 }))[1]
assert(goal.tile == start.tile, "both ends in one tile")
local result = Mesh.Spread({ goal }, { start }, { reverse = true, allow = { [goal.tile.key] = true } })
Mesh.Release()
assert(result.cost[1], "the reverse search leaves the goal's steep ground")
print(string.format("mesh steep exit: Lakeshire hillside to the road, %.1f", result.cost[1] / ns.MeshTile.STEPS))
