---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end
local L = ns.L

-- Which town services the player has chosen to show: the level of detail, and a switch for each kind of service.
-- UI/TownServices.lua draws them.

-- Legacy grouped preferences remain the default for each service until its own choice is saved.
-- Entrances and flight points have their own map controls, outside the town service layer.
---@class SPFTownServiceFilter
---@field option string the saved setting, true while the service shows
---@field label string
---@field groups? table<string, boolean> the group keys it hides
---@field sharedKey? string when several Nearby rows always use one map switch
---@field profession? boolean every profession trainer group

---@type SPFTownServiceFilter[]
local FILTERS = {
	{ option = "townServiceInnkeeper", label = L["Innkeeper"], groups = { innkeeper = true } },
	{ option = "townServiceStable", label = L["Stable master"], groups = { stable = true } },
	{ option = "townServiceRepair", label = L["Repair"], groups = { repair = true } },
	{ option = "townServiceBank", label = L["Bank"], groups = { bank = true } },
	{ option = "townServiceMailbox", label = L["Mailbox"], groups = { mailbox = true } },
	{ option = "townServiceCooking", label = L["Cooking fire"], groups = { cooking = true } },
	{ option = "townServiceTransmog", label = L["Transmogrifier"], groups = { transmog = true } },
	{
		option = "townServiceAuction",
		label = L["Auction house"],
		groups = { auction = true, ["auction:neutral"] = true },
		sharedKey = "auction",
	},
	{ option = "townServiceBattlemaster", label = L["Battlemaster"], groups = { battlemaster = true } },
	{ option = "townServiceWeapon", label = L["Weapon master"], groups = { weapon = true } },
	{ option = "townServiceClass", label = L["Class trainer"], groups = { class = true, portal = true } },
	{ option = "townServiceProfessions", label = L["Profession trainers"], profession = true },
	{ option = "townServiceFood", label = L["Food and drink"], groups = { food = true, drink = true } },
	{ option = "townServiceAmmunition", label = L["Ammunition"], groups = { arrows = true, bullets = true } },
	{ option = "townServiceBags", label = L["Bags and trade supplies"], groups = { bags = true, trade = true } },
	{ option = "townServiceReagents", label = L["Reagents"], groups = { reagents = true } },
	{ option = "townServiceBooks", label = L["Books and recipes"], groups = { books = true } },
	{ option = "townServiceGear", label = L["Weapons and armour"], groups = { gear = true } },
}

-- The filter a group belongs to, by its key; a profession trainer group uses the shared Profession trainers switch.
local FILTER_OF_KEY, PROFESSION_FILTER = {}, nil
for _, filter in ipairs(FILTERS) do
	if filter.profession then
		PROFESSION_FILTER = filter
	end
	for key in pairs(filter.groups or {}) do
		FILTER_OF_KEY[key] = filter
	end
end

---@param group SPFNearbyGroup
---@return SPFTownServiceFilter?
local function FilterOf(group)
	if group.key:sub(1, 11) == "profession:" then
		return PROFESSION_FILTER
	end
	return FILTER_OF_KEY[group.key]
end

-- Both map menus list a shared switch once, in the original group's position. Either Nearby row can toggle it.
---@param group SPFNearbyGroup
---@return string?
function ns.TownServiceMenuLabel(group)
	local filter = FilterOf(group)
	if filter and filter.sharedKey then
		return group.key == filter.sharedKey and filter.label or nil
	end
	return group.label
end

---@param group SPFNearbyGroup
---@return string
local function Kind(group)
	local filter = FilterOf(group)
	return filter and filter.sharedKey or group.key
end

-- The old broad switches are the fallback for saves made before per-kind choices.
---@param group SPFNearbyGroup
---@return boolean
function ns.TownServiceFilterable(group)
	return group.section ~= "entrances" and group.key ~= "flight" and FilterOf(group) ~= nil
end

---@param group SPFNearbyGroup
---@return boolean
local function GroupShown(group)
	local kinds = ns.db.townServiceKinds
	local key = Kind(group)
	if kinds and kinds[key] ~= nil then
		return kinds[key]
	end
	local filter = FilterOf(group)
	return not filter or ns.db[filter.option] ~= false
end
ns.TownServiceGroupShown = GroupShown

-- Whether the group's places are on the map: its own choice, under a town services layer that is on.
---@param group SPFNearbyGroup
---@return boolean
function ns.TownServiceOnMap(group)
	return (ns.db.townServices or "off") ~= "off" and GroupShown(group)
end

---@param group SPFNearbyGroup
---@param shown boolean
function ns.SetTownServiceGroupShown(group, shown)
	if not ns.TownServiceFilterable(group) then
		return
	end
	local kinds = {}
	local off = (ns.db.townServices or "off") == "off"
	if shown and off then
		-- Every service was off the map with the layer: it comes on showing only the one asked for, in every town,
		-- since a Nearby services row can name a vendor in any town.
		for _, other in ipairs(ns.NearbyServices.Groups()) do
			if ns.TownServiceFilterable(other) then
				kinds[Kind(other)] = false
			end
		end
	else
		for key, value in pairs(ns.db.townServiceKinds or {}) do
			kinds[key] = value
		end
	end
	kinds[Kind(group)] = shown
	ns.db.townServiceKinds = kinds
	if shown and off then
		ns.SetOption("townServices", "all")
	end
	ns.RefreshTownServices()
end

---@type SPFTownServiceChoice[]
ns.TownServiceChoices = {
	{ key = "capitals", label = L["Capitals only"] },
	{ key = "important", label = L["Capitals and important services"] },
	{ key = "all", label = L["All towns"] },
	{ key = "off", label = OFF },
}
