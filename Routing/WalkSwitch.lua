---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- The branch's walk selector: ns.Path.Find, FindCost and Sight go to the mesh (Routing/MeshPath.lua,
-- Routing/MeshSight.lua) when the walkMesh setting selects it, else to the cell grid's (Routing/PathJobs.lua,
-- Routing/PathGrid.lua). Cancel, Pause and Resume go to the queue that owns the job, and Busy asks both queues.
-- Cutover deletes this file with the grid.
local Path, Mesh = ns.Path, ns.Mesh
local find, findCost, sight, busy = Path.Find, Path.FindCost, Path.Sight, Path.Busy
local meshJobs = setmetatable({}, { __mode = "k" })

local function onMesh()
	return ns.db and ns.db.walkMesh
end

function Path.Find(...)
	if onMesh() then
		local job = Mesh.Find(...)
		meshJobs[job] = true
		return job
	end
	return find(...)
end

function Path.FindCost(...)
	if onMesh() then
		local job = Mesh.FindCost(...)
		meshJobs[job] = true
		return job
	end
	return findCost(...)
end

for _, verb in ipairs({ "Cancel", "Pause", "Resume" }) do
	local grid = Path[verb]
	Path[verb] = function(job)
		return (meshJobs[job] and Mesh[verb] or grid)(job)
	end
end

-- Both queues are asked every time, so each forgets the frames it reported.
function Path.Busy()
	local onGrid = busy()
	return Mesh.Busy() or onGrid
end

function Path.Sight(...)
	return (onMesh() and Mesh.Sight or sight)(...)
end
