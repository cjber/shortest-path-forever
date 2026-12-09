-- A continent's tiles load behind the loading screen into it, once; until then its walks have no tiles, and a failed
-- load leaves them so.
package.path = "tests/?.lua;" .. package.path
local ns = require("mesh_env").load()
local Mesh = ns.Mesh

local instance, loads = 0, {}
ns.PlayerPosition = function()
	return 0, 0, nil, instance
end
_G.C_AddOns = {
	LoadAddOn = function(name)
		loads[#loads + 1] = name
		return name ~= "ShortestPathForeverMesh1", name == "ShortestPathForeverMesh1" and "MISSING" or nil
	end,
}
ShortestPathForeverMesh = {
	[0] = { index = {}, tiles = {}, far = { index = {}, tiles = {} } },
	[1] = { index = {}, tiles = {}, far = { index = {}, tiles = {} } },
}

assert(not Mesh.Has(0) and Mesh.Away(0) and Mesh.Away(1), "no continent's tiles before the world is entered")
assert(not Mesh.Away(2), "a map with no mesh is not waiting for one")
Mesh.Arrive()
assert(Mesh.Has(0) and not Mesh.Away(0), "entering a continent loads its tiles")
assert(Mesh.Away(1), "and no other's")
Mesh.Arrive()
assert(#loads == 1 and loads[1] == "ShortestPathForeverMesh0", "a continent loads once")
instance = 1
Mesh.Arrive()
assert(not Mesh.Has(1) and Mesh.Away(1) and #loads == 2, "a failed load leaves the continent without tiles")
instance = 33
Mesh.Arrive()
assert(#loads == 2, "an instance with no mesh loads nothing")
print("mesh arrive: one load per continent entered, none in the world")
