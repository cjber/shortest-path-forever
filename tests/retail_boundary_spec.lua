-- Retail loads the dependency check and the idle planner, with its own data and player queries.
local Toc = dofile("tests/toc_fields.lua")
local forever = Toc.load("ShortestPathForever.toc", "forever")
local retail = Toc.load("ShortestPathForever.toc", "retail")

local listed = {}
for line in io.lines("ShortestPathForever.toc") do
	local file = line:match("^([^#%s]%S*)")
	if file then
		file = file:gsub("\\", "/")
		if file:find("Retail/", 1, true) then
			assert(line:find("[AllowLoadGameType standard]", 1, true), file)
		else
			listed[#listed + 1] = file
		end
	end
end
assert(#listed > 100, "the TOC's file lines were read")
assert(table.concat(forever.files, "\n") == table.concat(listed, "\n"), "Forever load order changed")

-- A new line needs its game type: one without a condition loads its Forever data on Retail too.
local expected = {
	"Core/ForeverRequire.lua",
	"Core/Require.lua",
	"Data/Retail/Portals.lua",
	"Data/Retail/Conditions.lua",
	"Data/Retail/FlightRegions.lua",
	"Data/Retail/Teleports.lua",
	"Retail/Conditions.lua",
	"Retail/Movement.lua",
	"Retail/Teleports.lua",
	"Routing/Checkpoint.lua",
	"Routing/Savings.lua",
	"Routing/PlanBounds.lua",
	"Routing/Planner.lua",
	"Routing/LegPoints.lua",
	"Core/PlanContext.lua",
}
assert(
	table.concat(retail.files, "\n") == table.concat(expected, "\n"),
	"unexpected Retail load list: " .. table.concat(retail.files, ", ")
)
assert(forever.metadata.AddonCompartmentFunc == "ShortestPathForever_OnAddonCompartmentClick")
assert(not retail.metadata.AddonCompartmentFunc, "Retail has no settings handler")

print("retail_boundary_spec: ok")
