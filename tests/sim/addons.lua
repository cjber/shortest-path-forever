-- The extra addons a scenario loads beside the one under test: ForeverCore's checkout, and the walking-map block
-- addons the game lists as load-on-demand siblings and loads when a route needs one of their tiles
-- (tests/sim/mesh_blocks.lua). A scenario whose addon can plan a walk needs the blocks registered, or
-- C_AddOns.LoadAddOn answers MISSING in the simulator.
local ForeverCore = dofile("tests/forever_core.lua")
local addons = ForeverCore.addons()
for _, block in ipairs(dofile("tests/sim/mesh_blocks.lua")) do
	addons[#addons + 1] = block
end
return addons
