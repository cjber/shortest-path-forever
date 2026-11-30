-- Routing/WalkSwitch.lua: the walkMesh setting sends every walk and line of sight to the mesh with all its arguments,
-- and Cancel reaches the module that owns the job.
local calls = {}
local function stub(name)
	return function(...)
		local job = { by = name, args = { ... } }
		calls[#calls + 1] = job
		return job
	end
end
local ns = {
	db = { walkMesh = true },
	Path = { Find = stub("grid"), FindCost = stub("gridCost"), Cancel = stub("gridCancel"), Sight = stub("gridSight") },
	Mesh = { Find = stub("mesh"), FindCost = stub("meshCost"), Cancel = stub("meshCancel"), Sight = stub("meshSight") },
}
assert(loadfile("Routing/WalkSwitch.lua"))("SPF", ns)
local Path = ns.Path
local p = { x = 1, y = 2 }
local cb = function() end
local hazards = {}

local walk = Path.Find(1, p, p, cb, true, hazards, true)
assert(walk.by == "mesh", "every walk goes to the mesh")
assert(walk.args[5] == true and walk.args[6] == hazards and walk.args[7] == true, "water walking, hazards, snapGoal")
local cost = Path.FindCost(1, p, p, cb, true, hazards)
assert(cost.by == "meshCost" and cost.args[5] == true and cost.args[6] == hazards, "a cost keeps its arguments")
assert(Path.Sight(1, 1, 2, 0, p).by == "meshSight", "line of sight on the mesh")
ns.db.walkMesh = false
local grid = Path.Find(0, p, p, cb)
assert(grid.by == "grid", "the setting off")
assert(Path.Sight(1, 1, 2, 0, p).by == "gridSight", "line of sight on the grid")
ns.db.walkMesh = true

local mesh = Path.Find(0, p, p, cb)
Path.Cancel(mesh)
assert(calls[#calls].by == "meshCancel" and calls[#calls].args[1] == mesh, "a mesh job cancels")
Path.Cancel(grid)
assert(calls[#calls].by == "gridCancel" and calls[#calls].args[1] == grid, "a grid job cancels on the grid")
print("walk switch: mesh walks and sight under the setting, grid otherwise, cancel by owner")
