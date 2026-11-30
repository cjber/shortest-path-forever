---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- The Step 0 comparison only, on this branch: ns.db.walkMesh picks the cell grid's floor (Floor.lua) or the mesh's
-- (MeshFloor.lua). Loaded between the two, it keeps the grid's at load and the mesh's at start. Each follows the
-- player only while picked, and ns.Floor answers from the one picked. The cutover deletes this file, Floor.lua and
-- the setting, leaving MeshFloor.lua's ns.Floor.
local grid = ns.Floor

ns.Init(function()
	local mesh = ns.Floor
	local function picked()
		return ns.db and ns.db.walkMesh and mesh or grid
	end
	for _, floor in ipairs({ grid, mesh }) do
		local sample = floor.Sample
		floor.Sample = function(...)
			if picked() == floor then
				return sample(...)
			end
		end
	end
	ns.Floor = setmetatable({}, {
		__index = function(_, key)
			return picked()[key]
		end,
	})
end)
