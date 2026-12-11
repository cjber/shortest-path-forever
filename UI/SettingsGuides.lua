---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end
local L = ns.L

-- The Guidance page's Guides section: which guide addons a journey follows, and the buttons that hand a step back.
-- UI/Settings.lua owns the page and the row builders (as for UI/SettingsMapMarks.lua).

---@class SPFSettingsGuides
local Guides = {}
ns.SettingsGuides = Guides

---@param rows SPFSettingsRows
---@param resumeButton fun(label: string, resume: fun()) adds a Resume guide button to the open page
function Guides.Register(rows, resumeButton)
	local Section, Checkbox, Dropdown = rows.Section, rows.Checkbox, rows.Dropdown
	local openxpAPI = type(OpenXP) == "table" and OpenXP.API
	local openxpAvailable = type(openxpAPI) == "table" and type(openxpAPI.GetStep) == "function"
	Section(L["Guides"])
	Checkbox(
		"tomtom",
		L["Let guides set TomTom waypoints"],
		L["While TomTom is not installed, a guide that sets a TomTom waypoint starts a journey here instead."],
		function()
			ns.RefreshTomTom()
		end
	)
	Checkbox(
		"tomtomFollow",
		L["Follow TomTom's arrow"],
		L["With TomTom installed, a journey here follows the waypoint its arrow points to."],
		function()
			ns.RefreshTomTomFollow(true)
		end
	)
	Checkbox(
		"tomtomArrow",
		L["Use TomTom's arrow"],
		L["With TomTom installed, point TomTom's arrow at each step instead of our arrow and the game's marker."],
		function()
			ns.RefreshTomTomArrow()
		end
	)
	Checkbox("restedxp", L["Follow RestedXP guides"], L["Plan journeys to RestedXP guide targets."], function()
		ns.RefreshRestedXP()
	end)
	Dropdown(
		"restedxpArrow",
		L["RestedXP arrow"],
		L["Choose which arrows to show when following a standalone RestedXP guide."],
		{
			{ key = "restedxp", label = L["RestedXP's arrow"] },
			{ key = "shortestPath", label = L["Shortest Path's arrow"] },
			{ key = "both", label = L["Both"] },
		},
		function()
			ns.ArrowBearingChanged()
			ns.RefreshRestedXP()
		end
	)
	Checkbox(
		"restedxpHideArrow",
		L["Hide RestedXP's arrow"],
		L["Applies when Adventure Guide displays RestedXP steps and Shortest Path provides the directions."],
		function()
			ns.RefreshRestedXP()
		end
	)
	Checkbox(
		"guidelime",
		L["Follow Guidelime guides"],
		L["Plan journeys to Guidelime's current guide step. Guidelime's arrow steps aside while ours draws."],
		function()
			ns.RefreshGuidelime()
		end
	)
	if openxpAvailable then
		Checkbox(
			"openxp",
			L["Follow OpenXP guides"],
			L["Plan journeys to OpenXP's current guide step. OpenXP's arrow steps aside while ours draws."],
			function()
				ns.RefreshOpenXP()
			end
		)
	end
	Checkbox(
		"dugi",
		L["Follow Dugi guides"],
		L["Plan journeys to Dugi's current guide step. Dugi keeps its own arrow."],
		function()
			ns.RefreshDugi()
		end
	)
	Checkbox(
		"zygor",
		L["Follow Zygor guides"],
		L["Plan journeys to Zygor's current guide step, with no TomTom or bridge addon needed. Zygor keeps its own arrow."],
		function()
			ns.RefreshZygor()
		end
	)
	if type(ns.FojjiCoreAvailable) == "function" and ns.FojjiCoreAvailable() then
		Checkbox(
			"fojjicore",
			L["Follow FojjiCore's /way"],
			-- luacheck: push ignore 631
			L["While FojjiCore handles /way, each /way point it sets also starts a journey here. FojjiCore keeps its own arrow and waypoint list."],
			-- luacheck: pop
			function()
				ns.RefreshFojjiCore()
			end
		)
	end
	Checkbox(
		"mountbound",
		L["Follow Mountbound guides"],
		L["Plan journeys to Mountbound's current guide step."],
		ns.RefreshMountbound
	)
	resumeButton(L["Mountbound"], ns.ResumeMountbound)
	resumeButton(L["RestedXP guide"], ns.ResumeRestedXP)
	resumeButton(L["Guidelime"], ns.ResumeGuidelime)
	if openxpAvailable then
		resumeButton(L["OpenXP guide"], ns.ResumeOpenXP)
	end
	resumeButton(L["Dugi Guides"], ns.ResumeDugi)
end
