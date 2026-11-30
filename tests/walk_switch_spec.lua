-- Routing/WalkSwitch.lua: which walks go to the mesh, and that Cancel reaches the module that owns the job.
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
	Path = { Find = stub("grid"), FindCost = stub("gridCost"), Cancel = stub("gridCancel") },
	Mesh = {
		Find = stub("mesh"),
		FindCost = stub("meshCost"),
		Cancel = stub("meshCancel"),
		Has = function(map)
			return map == 0
		end,
	},
}
assert(loadfile("Routing/WalkSwitch.lua"))("SPF", ns)
local Path = ns.Path
local p = { x = 1, y = 2 }
local cb = function() end

assert(Path.Find(0, p, p, cb).by == "mesh", "a plain walk on a map with tiles")
assert(Path.FindCost(0, p, p, cb).by == "meshCost", "a plain cost on a map with tiles")
assert(Path.Find(1, p, p, cb).by == "grid", "a map without tiles")
assert(Path.Find(0, p, p, cb, true).by == "grid", "water walking")
assert(Path.Find(0, p, p, cb, nil, {}).by == "grid", "hazards")
assert(Path.Find(0, p, p, cb, nil, nil, true).by == "grid", "snapGoal")
assert(Path.FindCost(0, p, p, cb, nil, {}).by == "gridCost", "a cost with hazards")
ns.db.walkMesh = false
local grid = Path.Find(0, p, p, cb)
assert(grid.by == "grid", "the setting off")
ns.db.walkMesh = true

local mesh = Path.Find(0, p, p, cb)
Path.Cancel(mesh)
assert(calls[#calls].by == "meshCancel" and calls[#calls].args[1] == mesh and mesh.cancelled, "a mesh job cancels")
Path.Cancel(grid)
assert(calls[#calls].by == "gridCancel" and calls[#calls].args[1] == grid, "a grid job cancels on the grid")
print("walk switch: mesh for plain walks on tiled maps, grid otherwise, cancel by owner")
