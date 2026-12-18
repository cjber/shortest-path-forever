---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end
local L = ns.L
local Art = ns.Art

-- Row, header and divider builders and painting for the Nearby services panel (UI/ServicesPanel.lua).
local HEADER_HEIGHT = 22
local ROW_HEIGHT = 44
local ICON = 30
-- A better trip (NearbyServices.Better: better goods for your level, farther away) is a row of one line, indented
-- under its group's row, its item icon wearing the client's own upgrade mark at the top left, as a bag slot's does
-- (Blizzard_UIPanels_Game/Mainline/ContainerFrame.xml:109, and Forever's Camelot/EquipmentFlyout.xml:12).
local BETTER_HEIGHT = 28
local BETTER_ICON = 22
local UPGRADE_ATLAS = "bags-greenarrow"
local BADGE_WIDTH, BADGE_HEIGHT = 11, 12
-- The line between your professions and the other trainers: the quest log's own separator, stretched across the
-- list at its 15 height as the quest log stretches it (Blizzard_UIPanels_Game/Mainline/QuestMapFrame.xml:541).
local DIVIDER_ATLAS = "QuestLog-frame-devider"
local DIVIDER_HEIGHT = 15

---@class SPFCollapseButton : Button
---@field UpdateCollapsedState fun(self: SPFCollapseButton, collapsed: boolean)
---@class SPFServicesHeader : Button
---@field key string
---@field Name FontString
---@field Count FontString
---@field CollapseButton SPFCollapseButton

---@class SPFServicesRow : Button
---@field id string the row's own id in the section (SPFNearbyRow.id), which its estimate is kept by
---@field key string the group's key, which the journey goes by
---@field group SPFNearbyGroup
---@field place SPFNearbyPlace?
---@field foreign? boolean every eligible provider stands on another continent
---@field unreachable? boolean a foreign row with no way to any candidate
---@field seconds number?
---@field query string
---@field itemID integer? the goods the row names first (NearbyServices.Goods), which its icon shows
---@field Filter CheckButton? map visibility, on ordinary service rows only
---@field Item Button the icon's hover and click: the item's own tooltip, and Shift-click links it
---@field Icon Texture
---@field Label FontString
---@field Detail FontString
---@field Time FontString
---@field Badge? Texture on a better trip's row only, the upgrade arrow over its icon
---@class SPFServicesBetterRow : SPFServicesRow
---@field place SPFNearbyPlace

-- An item's icon from the client's item data, which it holds for every item whether or not it is cached; the
-- question mark if the client has no such item.
local QUESTION_MARK = 134400
---@param itemID integer
---@return integer
local function ItemIcon(itemID)
	return C_Item.GetItemIconByID(itemID) or QUESTION_MARK
end

---@param row SPFServicesRow
---@param onMap fun(group: SPFNearbyGroup): boolean?
local function PaintFilter(row, onMap)
	if row.Filter then
		local shown = onMap(row.group)
		local filterable = shown ~= nil
		row.Filter:SetShown(filterable)
		row.Filter:SetChecked(shown == true)
		row.Icon:ClearAllPoints()
		row.Icon:SetPoint("LEFT", filterable and 34 or 8, 0)
	end
end

---@param row SPFServicesRow
local function PaintIcon(row)
	local group, icon = row.group, row.group.icon
	if row.itemID then
		Art.Icon(row.Icon, ItemIcon(row.itemID), ICON)
	elseif group.iconFile then
		Art.Icon(row.Icon, group.iconFile, ICON)
	elseif group.art then
		Art.GroupArt(row.Icon, group, ICON)
	elseif type(icon) == "number" then
		Art.Icon(row.Icon, ItemIcon(icon), ICON)
	elseif icon then
		Art.Fit(row.Icon, icon, ICON, ICON)
	end
end

---@param row SPFServicesRow
---@param onMap fun(group: SPFNearbyGroup): boolean?
local function PaintRow(row, onMap)
	local group, place = row.group, row.place --[[@as SPFNearbyPlace]]
	PaintFilter(row, onMap)
	local goods = ns.NearbyServices.Goods(group.key, place, row.query)
	row.itemID = goods and goods[1]
	PaintIcon(row)
	row.Label:SetText(group.label)
	row.Detail:SetText(ns.NearbyServices.Detail(group.key, place, row.query))
	row.Time:SetText(row.seconds and ns.FormatCountdown(row.seconds * 1000) or "")
end

-- A row whose providers all stand across the sea: before the planner has priced them there is no answer to name, so
-- the row shows its group and the pending state, and once it has failed it says there is no way.
---@param row SPFServicesRow
---@param onMap fun(group: SPFNearbyGroup): boolean?
local function PaintAway(row, onMap)
	PaintFilter(row, onMap)
	row.itemID = nil
	PaintIcon(row)
	row.Label:SetText(row.group.label)
	row.Detail:SetText(row.unreachable and L["No way there from here."] or L["Finding the fastest way…"])
	row.Time:SetText("")
end

-- A better trip's row: its goods in their quality's colour and the zone they are sold in; who sells them is in its
-- tooltip.
---@param row SPFServicesBetterRow
local function PaintBetterRow(row)
	local place = row.place --[[@as SPFNearbyPlace]]
	local goods = ns.NearbyServices.Goods(row.group.key, place)
	row.itemID = goods and goods[1]
	Art.Icon(row.Icon, row.itemID and ItemIcon(row.itemID) or QUESTION_MARK, BETTER_ICON)
	local name = row.itemID and ns.NearbyServices.ItemName(row.itemID) or place.name
	local quality = row.itemID and C_Item.GetItemQualityByID(row.itemID)
	local hex = quality and select(4, C_Item.GetItemQualityColor(quality)) -- multi-value: the hex string is fourth
	if hex then
		name = ("|c%s%s|r"):format(hex, name)
	end
	local zone = ns.NearbyServices.Zone(place)
	row.Label:SetText(zone and L["%s · %s"]:format(name, zone) or name)
	row.Time:SetText(row.seconds and ns.FormatCountdown(row.seconds * 1000) or "")
end

---@param row SPFServicesRow
---@param onMap fun(group: SPFNearbyGroup): boolean?
local function Paint(row, onMap)
	if row.Badge then
		PaintBetterRow(row --[[@as SPFServicesBetterRow]])
	elseif row.foreign and not row.place then
		PaintAway(row, onMap)
	else
		PaintRow(row, onMap)
	end
end

-- Over a row's icon, the goods the row names show their own tooltip, as a merchant's or a quest reward's do; the row
-- keeps its hover light meanwhile, and a click that links nothing still starts the journey.
---@param row SPFServicesRow
---@param size number
---@param onClick fun(row: SPFServicesRow)
local function AddItemButton(row, size, onClick)
	row.Item = CreateFrame("Button", nil, row)
	row.Item:SetSize(size, size)
	row.Item:SetPoint("CENTER", row.Icon)
	row.Item:SetScript("OnEnter", function(self)
		row:LockHighlight()
		if row.itemID then
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:SetItemByID(row.itemID)
			GameTooltip:Show()
		end
	end)
	row.Item:SetScript("OnLeave", function(self)
		row:UnlockHighlight()
		if GameTooltip:IsOwned(self) then
			GameTooltip:Hide()
		end
	end)
	row.Item:SetScript("OnClick", function()
		local link = row.itemID and select(2, C_Item.GetItemInfo(row.itemID)) -- multi-value: the link is second
		if not (link and HandleModifiedItemClick(link)) then
			onClick(row)
		end
	end)
end

---@param parent Frame
---@param setOnMap fun(group: SPFNearbyGroup, shown: boolean)
---@param onClick fun(row: SPFServicesRow)
---@return SPFServicesRow
local function CreateRow(parent, setOnMap, onClick)
	local row = CreateFrame("Button", nil, parent) --[[@as SPFServicesRow]]
	row:SetHeight(ROW_HEIGHT)
	row.Filter = CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate") --[[@as CheckButton]]
	row.Filter:SetPoint("LEFT", 0, 0)
	row.Filter:SetScript("OnEnter", function(button)
		GameTooltip:SetOwner(button, "ANCHOR_RIGHT")
		GameTooltip:SetText(L["Show on map"])
		GameTooltip:Show()
	end)
	row.Filter:SetScript("OnLeave", function(button)
		if GameTooltip:IsOwned(button) then
			GameTooltip:Hide()
		end
	end)
	row.Filter:SetScript("OnClick", function(button)
		setOnMap(row.group, button:GetChecked())
	end)
	Art.RowArt(row)
	row.Icon = row:CreateTexture(nil, "ARTWORK")
	row.Icon:SetPoint("LEFT", 8, 0)
	AddItemButton(row, ICON, onClick)
	row.Label = row:CreateFontString(nil, "ARTWORK", "GameFontNormalMed3")
	row.Label:SetJustifyH("LEFT")
	row.Label:SetWordWrap(false)
	row.Time = row:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	row.Time:SetPoint("TOPRIGHT", -8, -8)
	row.Time:SetJustifyH("RIGHT")
	row.Label:SetPoint("TOPLEFT", row.Icon, "TOPRIGHT", 8, 4)
	row.Label:SetPoint("RIGHT", row.Time, "LEFT", -6, 0)
	row.Detail = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
	row.Detail:SetPoint("TOPLEFT", row.Label, "BOTTOMLEFT", 0, -4)
	row.Detail:SetPoint("RIGHT", row.Time, "LEFT", -6, 0)
	row.Detail:SetJustifyH("LEFT")
	row.Detail:SetWordWrap(false)
	row:SetScript("OnClick", onClick)
	-- A group with a one-line explanation shows it over its row; an NPC service needs none.
	row:SetScript("OnEnter", function(self)
		local tip = self.group and self.group.tip
		if tip then
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:SetText(tip)
			GameTooltip:Show()
		end
	end)
	row:SetScript("OnLeave", function(self)
		if GameTooltip:IsOwned(self) then
			GameTooltip:Hide()
		end
	end)
	return row
end

---@param parent Frame
---@param onClick fun(row: SPFServicesRow)
---@return SPFServicesBetterRow
local function CreateBetterRow(parent, onClick)
	local row = CreateFrame("Button", nil, parent) --[[@as SPFServicesBetterRow]]
	row:SetHeight(BETTER_HEIGHT)
	Art.RowArt(row)
	row.Icon = row:CreateTexture(nil, "ARTWORK")
	row.Icon:SetPoint("LEFT", 6, 0)
	local badge = row:CreateTexture(nil, "OVERLAY")
	badge:SetPoint("TOPLEFT", row.Icon)
	Art.Fit(badge, UPGRADE_ATLAS, BADGE_WIDTH, BADGE_HEIGHT)
	row.Badge = badge
	AddItemButton(row, BETTER_ICON, onClick)
	row.Time = row:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	row.Time:SetPoint("RIGHT", -8, 0)
	row.Time:SetJustifyH("RIGHT")
	row.Label = row:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	row.Label:SetPoint("LEFT", row.Icon, "RIGHT", 8, 0)
	row.Label:SetPoint("RIGHT", row.Time, "LEFT", -6, 0)
	row.Label:SetJustifyH("LEFT")
	row.Label:SetWordWrap(false)
	row:SetScript("OnEnter", function(self)
		local place = self.place --[[@as SPFNearbyPlace]]
		if self.itemID and place then
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			ns.NearbyServices.BetterTooltip(GameTooltip, self.itemID, place)
			GameTooltip:Show()
		end
	end)
	row:SetScript("OnLeave", function(self)
		if GameTooltip:IsOwned(self) then
			GameTooltip:Hide()
		end
	end)
	row:SetScript("OnClick", onClick)
	return row
end

---@param parent Frame
---@return Frame
local function CreateDivider(parent)
	local divider = CreateFrame("Frame", nil, parent)
	divider:SetHeight(DIVIDER_HEIGHT)
	Art.Band(divider:CreateTexture(nil, "OVERLAY"), DIVIDER_ATLAS)
	return divider
end

---@param parent Frame
---@param onToggle fun(key: string)
---@return SPFServicesHeader
local function CreateHeader(parent, onToggle)
	local header = CreateFrame("Button", nil, parent) --[[@as SPFServicesHeader]]
	header:SetHeight(HEADER_HEIGHT)
	for _, layer in ipairs({ "BACKGROUND", "HIGHLIGHT" }) do
		local art = header:CreateTexture(nil, layer)
		Art.Band(art, "common-button-list-collapseExpand")
		if layer == "HIGHLIGHT" then
			art:SetBlendMode("ADD")
			art:SetAlpha(0.4)
		end
	end
	header.CollapseButton = CreateFrame("Button", nil, header, "CollapseButtonTemplate") --[[@as SPFCollapseButton]]
	header.CollapseButton:SetPoint("RIGHT", -6, 0)
	header.Count = header:CreateFontString(nil, "ARTWORK", "Game15Font_Shadow")
	header.Count:SetPoint("RIGHT", -28, 0)
	header.Count:SetJustifyH("RIGHT")
	header.Name = header:CreateFontString(nil, "ARTWORK", "Game15Font_Shadow")
	header.Name:SetPoint("LEFT", 8, 0)
	header.Name:SetPoint("RIGHT", header.Count, "LEFT", -4, 0)
	header.Name:SetJustifyH("LEFT")
	header.Name:SetWordWrap(false)
	header.Name:SetMaxLines(1)
	for _, text in ipairs({ header.Name, header.Count }) do
		text:SetTextColor(NORMAL_FONT_COLOR.r, NORMAL_FONT_COLOR.g, NORMAL_FONT_COLOR.b)
	end
	local function Toggle()
		onToggle(header.key)
	end
	header:SetScript("OnClick", Toggle)
	header.CollapseButton:SetScript("OnClick", Toggle)
	return header
end

---@alias SPFServicesOnMap fun(group: SPFNearbyGroup): boolean?
---@alias SPFServicesSetOnMap fun(group: SPFNearbyGroup, shown: boolean)
---@alias SPFServicesOnClick fun(row: SPFServicesRow)

---@class SPFServicesRowAPI
---@field HEADER_HEIGHT integer
---@field ROW_HEIGHT integer
---@field BETTER_HEIGHT integer
---@field DIVIDER_HEIGHT integer
---@field ICON integer
---@field Paint fun(row: SPFServicesRow, onMap: SPFServicesOnMap)
---@field CreateRow fun(parent: Frame, setOnMap: SPFServicesSetOnMap, onClick: SPFServicesOnClick): SPFServicesRow
---@field CreateBetterRow fun(parent: Frame, onClick: SPFServicesOnClick): SPFServicesBetterRow
---@field CreateDivider fun(parent: Frame): Frame
---@field CreateHeader fun(parent: Frame, onToggle: fun(key: string)): SPFServicesHeader
ns.ServicesRow = {
	HEADER_HEIGHT = HEADER_HEIGHT,
	ROW_HEIGHT = ROW_HEIGHT,
	BETTER_HEIGHT = BETTER_HEIGHT,
	DIVIDER_HEIGHT = DIVIDER_HEIGHT,
	ICON = ICON,
	Paint = Paint,
	CreateRow = CreateRow,
	CreateBetterRow = CreateBetterRow,
	CreateDivider = CreateDivider,
	CreateHeader = CreateHeader,
}
