-- The walking-map block addons beside the addon, as { dir, name } for a scenario's `addons` option: in a checkout they
-- sit in Mesh/<name>/, in the package the packager has moved them to the top level beside it. The game loads them on
-- demand (Routing/MeshTile.lua), so a scenario that walks needs them registered as the client lists them.
local blocks = {}
local list = io.popen("ls -d Mesh/ShortestPathForeverMesh*/ ../ShortestPathForeverMesh*/ 2>/dev/null")
for dir in list:lines() do
	blocks[#blocks + 1] = { dir, dir:match("([^/]+)/$") }
end
list:close()
return blocks
