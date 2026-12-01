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
	Path = {
		Find = stub("grid"),
		FindCost = stub("gridCost"),
		Cancel = stub("gridCancel"),
		Sight = stub("gridSight"),
		Pause = stub("gridPause"),
		Resume = stub("gridResume"),
	},
	Mesh = {
		Find = stub("mesh"),
		FindCost = stub("meshCost"),
		Cancel = stub("meshCancel"),
		Sight = stub("meshSight"),
		Pause = stub("meshPause"),
		Resume = stub("meshResume"),
	},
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
for _, verb in ipairs({ "Pause", "Resume" }) do
	Path[verb](mesh)
	assert(calls[#calls].by == "mesh" .. verb and calls[#calls].args[1] == mesh, "a mesh job " .. verb)
	Path[verb](grid)
	assert(
		calls[#calls].by == "grid" .. verb and calls[#calls].args[1] == grid,
		"a grid job " .. verb .. " on the grid"
	)
end

-- Busy is either queue's frames, and asks both so each forgets its own.
local gridBusy, meshBusy, asked = false, false, {}
ns.Path.Busy = nil
ns.Mesh.Busy = function()
	asked.mesh = true
	return meshBusy
end
local switch = { db = ns.db, Path = {
	Busy = function()
		asked.grid = true
		return gridBusy
	end,
}, Mesh = ns.Mesh }
for _, name in ipairs({ "Find", "FindCost", "Cancel", "Sight", "Pause", "Resume" }) do
	switch.Path[name] = stub(name)
end
assert(loadfile("Routing/WalkSwitch.lua"))("SPF", switch)
meshBusy = true
assert(switch.Path.Busy() and asked.grid and asked.mesh, "mesh work is busy; both queues asked")
meshBusy, gridBusy, asked = false, true, {}
assert(switch.Path.Busy() and asked.mesh, "grid work is busy; the mesh still asked")
gridBusy = false
assert(not switch.Path.Busy(), "neither")
print("walk switch: mesh under the setting, grid otherwise; cancel, pause, resume by owner; busy over both")
