-- Retail loads the shared journey UI and planner, with its own data and player queries.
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
	"Locales/enUS.lua",
	"Locales/deDE.lua",
	"Locales/esES.lua",
	"Locales/esMX.lua",
	"Locales/frFR.lua",
	"Locales/koKR.lua",
	"Locales/ptBR.lua",
	"Locales/ruRU.lua",
	"Locales/zhCN.lua",
	"Locales/zhTW.lua",
	"Data/Credits.lua",
	"Data/Retail/Portals.lua",
	"Data/Retail/Conditions.lua",
	"Data/Retail/FlightRegions.lua",
	"Data/Retail/Teleports.lua",
	"Retail/Conditions.lua",
	"Retail/Movement.lua",
	"Retail/Teleports.lua",
	"Transport/Model.lua",
	"Routing/Checkpoint.lua",
	"Routing/Savings.lua",
	"Routing/PlanBounds.lua",
	"Routing/Planner.lua",
	"Routing/LegPoints.lua",
	"Core/Core.lua",
	"Core/Distance.lua",
	"Core/PlanContext.lua",
	"UI/Art.lua",
	"UI/Canvas.lua",
	"UI/Tracker.xml",
	"UI/Tracker.lua",
	"UI/Mover.lua",
	"UI/TurnAround.lua",
	"UI/Arrow.lua",
	"Journey/JourneySteps.lua",
	"Retail/Guide.lua",
	"Retail/Input.lua",
	"Journey/JourneyInput.lua",
	"UI/Strokes.lua",
	"Retail/Route.lua",
	"UI/Route.lua",
	"UI/Settings.lua",
}
assert(
	table.concat(retail.files, "\n") == table.concat(expected, "\n"),
	"unexpected Retail load list: " .. table.concat(retail.files, ", ")
)
assert(forever.metadata.AddonCompartmentFunc == "ShortestPathForever_OnAddonCompartmentClick")
assert(not retail.metadata.AddonCompartmentFunc, "Retail has no addon compartment entry")

print("retail_boundary_spec: ok")
