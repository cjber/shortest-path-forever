-- Of this addon's files Retail loads only the dependency check (a package adds ForeverCore).
-- Everything else is for Forever until it has Retail data behind it.
local Toc = dofile("tests/toc_fields.lua")
local forever = Toc.load("ShortestPathForever.toc", "forever")
local retail = Toc.load("ShortestPathForever.toc", "retail")

local listed = {}
for line in io.lines("ShortestPathForever.toc") do
	local file = line:match("^([^#%s]%S*)")
	if file then
		listed[#listed + 1] = (file:gsub("\\", "/"))
	end
end
assert(#listed > 100, "the TOC's file lines were read")
assert(table.concat(forever.files, "\n") == table.concat(listed, "\n"), "Forever loads every listed file, in order")

-- A new line needs its game type: one without a condition loads its Forever data on Retail too.
assert(
	table.concat(retail.files, "\n") == "Core/ForeverRequire.lua\nCore/Require.lua",
	"unexpected Retail load list: " .. table.concat(retail.files, ", ")
)
assert(forever.metadata.AddonCompartmentFunc == "ShortestPathForever_OnAddonCompartmentClick")
assert(not retail.metadata.AddonCompartmentFunc, "Retail has no settings handler")

print("retail_boundary_spec: ok")
