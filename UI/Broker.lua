---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end
local L = ns.L
local ICON = "Interface\\AddOns\\ShortestPathForever\\media\\Icon"

-- A plain click opens the settings the addon compartment opens, so the two launch points cannot drift; Shift-click
-- resumes the RestedXP guide through the tracker menu's own action.
local function OnClick(_, _)
	if IsShiftKeyDown() and ns.RestedXPResumable() then
		if ns.ResumeRestedXP() == false then
			ns.Print(L["That guide has no step to follow."])
		end
		return
	end
	ns.OpenSettings()
end

---@param tooltip GameTooltip
local function OnTooltipShow(tooltip)
	GameTooltip_SetTitle(tooltip, L["Shortest Path"])
	local title = ns.JourneyInfo()
	if title then
		GameTooltip_AddNormalLine(tooltip, title)
	end
	GameTooltip_AddInstructionLine(tooltip, L["Left-click: open settings"])
	if ns.RestedXPResumable() then
		GameTooltip_AddInstructionLine(tooltip, L["Shift-click: resume the RestedXP guide"])
	end
end

local function Register()
	if LibStub == nil then
		return
	end
	local ldb = LibStub("LibDataBroker-1.1", true) --[[@as SPFDataBroker?]]
	if not ldb then
		return
	end
	ldb:NewDataObject("ShortestPathForever", {
		type = "launcher",
		label = L["Shortest Path"],
		icon = ICON,
		OnClick = OnClick,
		OnTooltipShow = OnTooltipShow,
	})
end

-- The package's ForeverCore runner can run these files at login or later, so wait through the addon's own helper.
ns.AfterEvents(Register, "PLAYER_LOGIN")
