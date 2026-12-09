-- The extra addons a scenario loads beside the one under test: ForeverCore's checkout, and each map's walking-map
-- addon (tools/baker/mesh_blocks.py), a LoadOnDemand sibling loaded on entering the world on that map.
-- In a checkout it sits in Mesh/<name>/, in the package the packager has moved it beside the main addon. A scenario
-- whose addon can plan a walk needs them registered, or C_AddOns.LoadAddOn answers MISSING in the simulator.
local addons = dofile("tests/forever_core.lua").addons()
local list = io.popen("ls -d Mesh/ShortestPathForeverMesh[0-9]*/ ../ShortestPathForeverMesh[0-9]*/ 2>/dev/null")
for dir in list:lines() do
	addons[#addons + 1] = { dir, dir:match("([^/]+)/$") }
end
list:close()
return addons
