-- A layer route is kept by its ends' ground and floors. Two walks to the same x/y at different heights are different
-- pairs: a place and a map click at the same spot can stand on different floors, and the click must not reuse the
-- place's coarse route (the drawn walk then comes out on the wrong floor).
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local ns = env.load()
local Mesh = ns.Mesh

local from = { map = 0, x = -4821.78, y = -1155.44 }
local goal = { map = 0, x = -3792.26, y = -783.29 }
local same = { map = 0, x = -3792.26, y = -783.29, z = 9.06 }
local other = { map = 0, x = -3792.26, y = -783.29, z = 30 }
assert(Mesh.RouteKey(0, from, goal) == Mesh.RouteKey(0, { x = -4821.78, y = -1155.44 }, { x = -3792.26, y = -783.29 }))
assert(Mesh.RouteKey(0, from, same) ~= Mesh.RouteKey(0, from, other), "different floors are different route ends")
assert(Mesh.RouteKey(0, from, goal) ~= Mesh.RouteKey(0, from, same), "a known floor differs from no floor")
assert(Mesh.RouteKey(0, from, goal) ~= Mesh.RouteKey(0, from, { map = 0, x = -3792.26, y = -783.29, z = 0 }))
local lower = { map = 0, x = 1, y = 2, band = { lo = -1, hi = 1 } }
local upper = { map = 0, x = 1, y = 2, band = { lo = 5, hi = 7 } }
assert(Mesh.RouteKey(0, lower, goal) ~= Mesh.RouteKey(0, upper, goal), "different bands are different route ends")
assert(Mesh.LayerRoute(0, from, same) == nil and Mesh.LayerRoute(0, from, other) == nil, "nothing kept yet")
print("mesh route key: a layer route's ends carry their floors and bands")
