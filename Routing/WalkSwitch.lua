---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- The branch's walk selector: ns.Path.Find, FindCost and Cancel go to the mesh (Routing/Mesh.lua) when the walkMesh
-- setting selects it and the map has tiles, for a plain walk. Water walking, hazards and snapGoal stay the cell grid's
-- (Routing/PathJobs.lua). Cutover deletes this file with the grid.
local Path, Mesh = ns.Path, ns.Mesh
local find, findCost, cancel = Path.Find, Path.FindCost, Path.Cancel
local meshJobs = setmetatable({}, { __mode = "k" })

local function onMesh(map, waterWalking, hazards, snapGoal)
	return ns.db and ns.db.walkMesh and not waterWalking and not hazards and not snapGoal and Mesh.Has(map)
end

function Path.Find(map, from, to, callback, waterWalking, hazards, snapGoal)
	if onMesh(map, waterWalking, hazards, snapGoal) then
		local job = Mesh.Find(map, from, to, callback)
		meshJobs[job] = true
		return job
	end
	return find(map, from, to, callback, waterWalking, hazards, snapGoal)
end

function Path.FindCost(map, from, to, callback, waterWalking, hazards)
	if onMesh(map, waterWalking, hazards) then
		local job = Mesh.FindCost(map, from, to, callback)
		meshJobs[job] = true
		return job
	end
	return findCost(map, from, to, callback, waterWalking, hazards)
end

function Path.Cancel(job)
	if meshJobs[job] then
		Mesh.Cancel(job)
		job.cancelled = true -- callers test it, as on a grid job
		return
	end
	return cancel(job)
end
