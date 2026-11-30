---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- The branch's walk selector: ns.Path.Find, FindCost, Cancel and Sight go to the mesh (Routing/MeshPath.lua,
-- Routing/MeshSight.lua) when the walkMesh setting selects it, else to the cell grid's (Routing/PathJobs.lua,
-- Routing/PathGrid.lua). Cutover deletes this file with the grid.
local Path, Mesh = ns.Path, ns.Mesh
local find, findCost, cancel, sight = Path.Find, Path.FindCost, Path.Cancel, Path.Sight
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

function Path.Cancel(job)
	if meshJobs[job] then
		return Mesh.Cancel(job)
	end
	return cancel(job)
end

function Path.Sight(...)
	return (onMesh() and Mesh.Sight or sight)(...)
end
