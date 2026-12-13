---@type string, SPFNamespace
local _, ns = ...

if ns.broken then
	return
end
local L = ns.L
-- The groups' labels and icons, and the service kinds, live in UI/NearbyGroups.lua so the world map's town services
-- draw the same ones.
local GROUPS = ns.NearbyGroups
local ROLES = ns.NearbyRoles
local VENDOR_GROUPS, SERVICES, SECTION_LABELS = GROUPS.vendors, GROUPS.services, GROUPS.sections
-- Groups whose goods come in level tiers (QuestieDB's requiredLevel): Rough to Jagged Arrow, Tough Hunk of Bread
-- to Homemade Cherry Pie, Spring Water to Morning Glory Dew. The nearest arrow seller in Orgrimmar sells Rough and
-- Sharp only, while the bow merchant beside him sells Razor and Jagged too.
local TIERED = { arrows = true, bullets = true, food = true, drink = true }
-- Yards farther than the nearest seller a vendor of a better tier for your level may stand and still be chosen:
-- about a minute's run, which crosses a capital. The best tiers of all (level 51 and up) are each sold by one vendor
-- on a continent, so a tier is only ever chosen from around you.
local TIER_REACH = 400
-- The ranged weapons each ammunition group feeds (item subclass: Bows, Guns, Crossbows), so a better arrow far off is
-- offered only to whoever carries a bow.
local AMMO = { [2] = "arrows", [3] = "bullets", [18] = "arrows" }
-- The client's own upgrade mark on an item (Blizzard_UIPanels_Game/Mainline/ContainerFrame.xml:109, and Forever's
-- Camelot/EquipmentFlyout.xml:12), before a better trip's menu button; 12 high keeps its 20x22 shape (WFA-27).
local UPGRADE_ATLAS, UPGRADE_MARKUP = "bags-greenarrow", 12
-- A vendor group's item IDs by NPC, which a search matches and a row says it sells.
local index, vendorItems, groups, groupByKey, state = {}, {}, {}, {}, "idle"
-- Every spawn of a class trainer of the player's class, outgrown or not: index.class is the share that can still teach.
local classPlaces = {}
-- Every vendor item's name, so a search matches what a vendor sells and a row can name it.
local itemNames = {}
-- The level a tiered group's item needs, by item ID; 0 for none.
local itemLevels = {}
-- Each tiered group's best tier by NPC for one player level, since the level last asked.
local tierLevel, tierCache = nil, {}
-- Callers that follow the index, so an open panel or layer fills as soon as the read finishes, or says why it could
-- not. They stay subscribed: Questie's late ready callback has the database read again, and each new index is news.
local waiting = {}

---@param fn fun()
local function WhenReady(fn)
	waiting[#waiting + 1] = fn
	if state == "ready" then
		fn()
	end
end

-- Tells those callers the index is ready (again), or that it never will be.
local function Notify()
	for _, fn in ipairs({ unpack(waiting) }) do
		fn()
	end
end

-- Case-folded matching for the panel's search box: plain substring, never a keyword list.
local Fold = ForeverCore.Text.Fold

local function Contains(folded, query)
	return query == "" or folded:find(query, 1, true) ~= nil
end
-- What the menu says in place of the services: QuestieDB is still being read, is not installed, or could not be read.
local STATUS = {
	building = L["Loading QuestieDB…"],
	missing = L["Nearby services need the QuestieDB addon."],
	failed = L["Nearby services could not read QuestieDB."],
}
-- A group list can run past the screen edge (a capital city sells dozens), and a menu never clamps to the screen,
-- so it scrolls past this many rows the way Blizzard's own long menus do (Blizzard_Menu SetScrollMode).
local MENU_ROW, MENU_ROWS = 20, 20

-- What put an NPC in a group (defined below, after the index is built), and the goods a row names.
local Items, Goods

-- Every NPC of a group on `map` (or off `map` when `abroad` is true) that a folded query matches, or nil with an
-- empty query. A group label, an NPC's name or title, or the name of an item that puts the NPC in the group count.
---@param key string
---@param query string
---@param map number
---@param abroad? boolean
---@return table<integer, boolean>?
local function Matching(key, query, map, abroad)
	if query == "" then
		return nil
	end
	local matching = {}
	local labelHit = Contains(Fold((groupByKey[key] or {}).label), query)
	for _, place in ipairs(index[key] or {}) do
		if (place.world.map == map) ~= (abroad == true) then
			local hit = labelHit or Contains(Fold(place.name), query)
			if not hit then
				hit = Contains(Fold(place.title), query)
			end
			if not hit then
				for _, itemID in ipairs(Items(key, place.id) or {}) do
					if Contains(Fold(itemNames[itemID]), query) then
						hit = true
						break
					end
				end
			end
			if hit then
				matching[place.id] = true
			end
		end
	end
	return matching
end

-- Whether a place passes the profession filter and query match for `key`. Shared by BestTier and Shortlist so a
-- better tier is never picked from a vendor Shortlist hides.
---@param key string
---@param place SPFNearbyPlace
---@param matching? table<integer, boolean>
---@return boolean
local function Eligible(key, place, matching)
	local items = vendorItems[key]
	return ns.NearbyProfessions.Shown(groupByKey[key], place, items and items[place.id])
		and (not matching or matching[place.id] == true)
end

local function PlayerLevel()
	local level = UnitLevel and UnitLevel("player")
	return type(level) == "number" and level > 0 and level or nil
end

-- The level of the best goods of a tiered group an NPC sells that you can use: nil when it sells none you can, or
-- when your level or the group's tiers are unknown.
---@param key string
---@param npc integer
---@return integer?
local function Tier(key, npc)
	local level = PlayerLevel()
	if not (level and TIERED[key]) then
		return nil
	end
	if level ~= tierLevel then
		tierLevel, tierCache = level, {}
	end
	local byNpc = tierCache[key]
	if not byNpc then
		byNpc = {}
		tierCache[key] = byNpc
	end
	local tier = byNpc[npc]
	if tier == nil then
		tier = false
		local items = vendorItems[key] and vendorItems[key][npc]
		for _, itemID in ipairs(items or {}) do
			local needs = itemLevels[itemID] or 0
			if needs <= level and (not tier or needs > tier) then
				tier = needs
			end
		end
		byNpc[npc] = tier
	end
	return tier or nil
end

-- The tier to buy here: the best one you can use that a vendor sells within `reach` yards of the nearest seller
-- (TIER_REACH, or the whole continent). A search for an item or an NPC wants what it names, so only the group's own
-- label (or no query) picks a tier.
local function BestTier(key, world, folded, matching, reach)
	if not (TIERED[key] and PlayerLevel()) then
		return nil
	end
	if folded ~= "" and not Contains(Fold((groupByKey[key] or {}).label), folded) then
		return nil
	end
	local function Gap(place)
		if place.world.map == world.map and Eligible(key, place, matching) then
			return math.sqrt((place.world.x - world.x) ^ 2 + (place.world.y - world.y) ^ 2)
		end
	end
	local nearest = math.huge
	for _, place in ipairs(index[key] or {}) do
		nearest = math.min(nearest, Gap(place) or math.huge)
	end
	local best
	for _, place in ipairs(index[key] or {}) do
		local gap = Gap(place)
		local tier = gap and gap <= nearest + reach and Tier(key, place.id)
		if tier and (not best or tier > best) then
			best = tier
		end
	end
	return best
end

-- Whether a place stands in a town the other side holds. Journey/Hazards.lua already owns that rule: its flight
-- masters with none of yours within SHARED yards, and the other side's capitals. A profile with no journey ends
-- exempts no town, and its Chord over a walk of no length is that town's ground charge: above 1 inside a hostile
-- town, 1 outside every town. A capital is its zone's own city. The profile is kept per faction.
local hostileProfiles = {}
---@param world SPFPoint
---@return boolean
local function Hostile(world)
	local faction = UnitFactionGroup and UnitFactionGroup("player")
	if not (faction and ns.Hazards and ns.Hazards.Profile and ns.Hazards.ZoneAt) then
		return false
	end
	if not (ns.TaxiNodes and ns.Zones and ns.ZoneMap) then
		return false
	end
	local hazards = hostileProfiles[faction]
	if hazards == nil then
		local ok, profile = pcall(ns.Hazards.Profile, nil, nil)
		if not (ok and type(profile) == "table") then
			hostileProfiles[faction] = false
			return false
		end
		hazards, hostileProfiles[faction] = profile, profile
	elseif hazards == false then
		return false
	end
	if hazards.Chord(world.map, world.x, world.y, world.x, world.y) > 1 then
		return true
	end
	local zone = ns.Hazards.ZoneAt(world.map, world.x, world.y)
	local info = zone and ns.Zones[zone]
	return info ~= nil and info.city ~= nil and info.city ~= faction
end

-- The closest `limit` eligible places on this continent for `key`, plus a foreign predicate when this continent has
-- none. Matches this continent first, and folds foreign places only when `#list == 0` (once per call). Tiered groups
-- abroad keep only vendors with a usable tier for the player's level.
---@param key string
---@param world SPFPoint
---@param limit integer
---@param query? string
---@param tier? integer
---@return SPFNearbyPlace[], SPFKeeper?
local function Here(key, world, limit, query, tier)
	local folded = Fold(query)
	local matching = Matching(key, folded, world.map)
	tier = tier or BestTier(key, world, folded, matching, TIER_REACH)
	local list, gaps = {}, {}
	---@param place SPFNearbyPlace
	---@param gap number
	local function Insert(place, gap)
		local last = #list
		if last < limit or gap < gaps[last] or (gap == gaps[last] and place.id < list[last].id) then
			local at = last + 1
			while at > 1 and (gaps[at - 1] > gap or (gaps[at - 1] == gap and list[at - 1].id > place.id)) do
				at = at - 1
			end
			table.insert(list, at, place)
			table.insert(gaps, at, gap)
			if #list > limit then
				list[#list], gaps[#gaps] = nil, nil
			end
		end
	end
	for _, place in ipairs(index[key] or {}) do
		if
			place.world.map == world.map
			and Eligible(key, place, matching)
			and (not tier or Tier(key, place.id) == tier)
		then
			Insert(place, (place.world.x - world.x) ^ 2 + (place.world.y - world.y) ^ 2)
		end
	end
	if #list > 0 then
		return list
	end
	local foreignMatching = Matching(key, folded, world.map, true)
	local usable = TIERED[key] and PlayerLevel() ~= nil
	---@param place SPFNearbyPlace
	---@return boolean
	local function KeptForeign(place)
		return Eligible(key, place, foreignMatching)
			and (tier and Tier(key, place.id) == tier or not tier and (not usable or Tier(key, place.id) ~= nil))
	end
	return list, KeptForeign
end

-- The closest `limit` places that keep the query and the tier on this continent. A group with none standing here is
-- offered every eligible place on the other continents instead, ordered by id: the panel and the menu then have the
-- planner's own journey time decide the winner among all of them, so no provider is dropped before it is priced.
-- Dungeon and raid doors keep this continent only: their section is a list of what is around you.
---@param key string
---@param world SPFPoint
---@param limit integer
---@param query? string a raw search query, matched without case or accent
---@param tier? integer the tier to keep, in place of the best one around you
---@return SPFNearbyPlace[]
local function Shortlist(key, world, limit, query, tier)
	local list, keptForeign = Here(key, world, limit, query, tier)
	if keptForeign then
		return ns.NearbyChoice.Foreign(index[key] or {}, world, keptForeign)
	end
	return list
end

-- The nearest eligible place on this continent, or the first eligible placeholder abroad without sorting all of them.
---@param key string
---@param world SPFPoint
---@param query? string
---@param tier? integer
---@return SPFNearbyPlace?
local function First(key, world, query, tier)
	local list, keptForeign = Here(key, world, 1, query, tier)
	if keptForeign then
		return ns.NearbyChoice.FirstForeign(index[key] or {}, world, keptForeign)
	end
	return list[1]
end

-- Whether this character would go out of its way for a group's goods: food always, drink with a mana bar, and
-- ammunition for the ranged weapon it carries.
local function Wanted(key)
	if key == "food" then
		return true
	elseif key == "drink" then
		return (UnitPowerMax("player", Enum.PowerType.Mana) or 0) > 0
	end
	local slot = GetInventorySlotInfo("RANGEDSLOT")
	local item = slot and GetInventoryItemID("player", slot)
	local subClass = item and select(7, C_Item.GetItemInfoInstant(item)) -- multi-value: the subclass is seventh
	return subClass ~= nil and AMMO[subClass] == key
end

-- The best tier you can use that any vendor on your continent sells, when it beats the one sold around you: the
-- panel and the menu offer it as a trip of its own, for whoever would walk farther for better goods. nil when the
-- best is around you already, while a search names an item or an NPC, or for goods this character has no use for.
---@param key string
---@param world SPFPoint
---@param query? string
---@return integer?
local function Better(key, world, query)
	if not TIERED[key] then
		return nil
	end
	local folded = Fold(query)
	local matching = Matching(key, folded, world.map)
	local here = BestTier(key, world, folded, matching, TIER_REACH)
	if not (here and Wanted(key)) then
		return nil
	end
	local best = BestTier(key, world, folded, matching, math.huge)
	return best and best > here and best or nil
end

-- The zone a place stands in, as the client names it.
---@param place SPFNearbyPlace
---@return string?
local function Zone(place)
	local info = C_Map.GetMapInfo(place.map)
	return info and info.name ~= "" and info.name or nil
end
-- The trainer groups are the class, portal and profession ones; battlemasters wear the client's own mark.
local function Kind(key)
	if key == "class" or key == "portal" or key == "weapon" or key:sub(1, 11) == "profession:" then
		return "trainer"
	end
	if key == "battlemaster" then
		return "battlemaster"
	end
	if key == "innkeeper" then
		return "innkeeper"
	end
	if key == "flight" then
		return "flightmaster"
	end
end
local function Navigate(key, place)
	if not place then
		return false
	end
	if ns.StopServiceRanking then
		ns.StopServiceRanking()
	end
	if place.entrance then
		return ns.NearbyEntrances.Navigate(place)
	end
	-- NPC stops carry their NPC id, so nameplate arrows can point at the NPC the journey walks to.
	local stop = { map = place.map, x = place.x, y = place.y, title = place.name, kind = Kind(key), npc = place.npc }
	if InCombatLockdown() then
		return ns.PickInCombat(stop)
	end
	local api = ShortestPathForever.API
	local owner = "Shortest Path Forever"
	local started = api.NavigateRoute(owner, { stop })
	if started then
		-- A pick from a row is the player's own: a choice still ranking must give way to it.
		ns.PlayerPicked()
		-- A repeated destination can reuse a paused route. Selecting the row asks for directions again.
		api.Resume(owner)
	end
	return started
end
-- Food and drink are exact item IDs from the client's own spell effects (Data/Services.lua).
local function Set(list)
	local set = {}
	if type(list) == "table" then
		for _, id in ipairs(list) do
			set[id] = true
		end
	end
	return set
end
local FOOD, DRINK = Set(ns.Food), Set(ns.Drink)
-- The vendor groups an item belongs to, from QuestieDB's item class and subclass and its food and drink IDs.
local function VendorKeys(itemID, class, subClass)
	local keys = {}
	if class == 6 and subClass == 2 then
		keys[#keys + 1] = "arrows"
	elseif class == 6 and subClass == 3 then
		keys[#keys + 1] = "bullets"
	elseif class == 1 then
		keys[#keys + 1] = "bags"
	elseif class == 7 then
		keys[#keys + 1] = "trade"
	elseif class == 5 or (class == 15 and subClass == 1) then
		keys[#keys + 1] = "reagents"
	elseif class == 9 then
		keys[#keys + 1] = "books"
	elseif (class == 2 and subClass ~= 14 and subClass ~= 20) or class == 4 then
		keys[#keys + 1] = "gear"
	end
	if FOOD[itemID] then
		keys[#keys + 1] = "food"
	end
	if DRINK[itemID] then
		keys[#keys + 1] = "drink"
	end
	return keys
end
-- A profession group's label is the client's localised name for its skill line, as the Professions book shows it.
local function ProfessionName(skill)
	local name = C_TradeSkillUI and C_TradeSkillUI.GetTradeSkillDisplayName(skill)
	return name ~= "" and name or nil
end
-- Every NPC that has a spawn in one group, once, in a stable order.
local function GroupNPCs(key)
	local seen, npcs = {}, {}
	for _, place in ipairs(index[key] or {}) do
		if not seen[place.id] then
			seen[place.id] = true
			npcs[#npcs + 1] = place.id
		end
	end
	table.sort(npcs)
	return npcs
end
-- Keeps only the class trainers with something left to teach at `level` (the player's when nil).
---@param level number?
local function FilterClass(level)
	level = level or (UnitLevel and UnitLevel("player"))
	local kept = {}
	for _, place in ipairs(classPlaces) do
		if ROLES.CanTeachClass(place.id, level) then
			kept[#kept + 1] = place
		end
	end
	index.class = kept
end
local function BuildGroups()
	for _, byNpc in pairs(vendorItems) do
		for _, items in pairs(byNpc) do
			table.sort(items)
		end
	end
	local list = {}
	local byKey = {}
	local function Add(group)
		list[#list + 1] = group
		byKey[group.key] = group
	end
	for _, group in ipairs(VENDOR_GROUPS) do
		Add({
			section = "vendors",
			key = group.key,
			label = group.label,
			icon = group.icon,
			tracking = group.tracking,
			npcs = GroupNPCs(group.key),
		})
	end
	ROLES.AddClassGroup(Add, GroupNPCs)
	ROLES.AddPortalGroup(Add, GroupNPCs)
	ROLES.AddWeaponGroup(Add, GroupNPCs)
	local skills, seen = {}, {}
	for _, skill in pairs(ns.ProfessionTrainers or {}) do
		if not seen[skill] then
			seen[skill] = true
			skills[#skills + 1] = skill
		end
	end
	table.sort(skills)
	for _, skill in ipairs(skills) do
		local label = ProfessionName(skill)
		if label then
			Add({
				section = "trainers",
				key = "profession:" .. skill,
				skill = skill,
				label = label,
				icon = "Profession",
				iconFile = ns.ProfessionIcons and ns.ProfessionIcons[skill],
				-- A skill with no profession mark of its own wears the tracking sheet's profession book.
				tracking = GROUPS.professions[skill] or "Profession",
				npcs = GroupNPCs("profession:" .. skill),
			})
		end
	end
	for _, service in ipairs(SERVICES) do
		Add({
			section = "services",
			key = service.key,
			label = service.label,
			icon = service.icon,
			art = service.art,
			tracking = service.tracking,
			tip = service.tip,
			npcs = GroupNPCs(service.key),
		})
	end
	ROLES.AddBattlemasterGroup(Add, GroupNPCs)
	ns.NearbyEntrances.Add(index, Add)
	groupByKey = byKey
	return list
end
-- The skill line of each profession slot given, ranked by its slot. An unlearned slot is nil.
---@param rank table<integer, integer>
---@return table<integer, integer>
local function SlotRanks(rank, ...)
	for slot = 1, select("#", ...) do
		local book = select(slot, ...)
		local skill = book and select(7, GetProfessionInfo(book)) -- multi-value: the skill line is seventh
		if type(skill) == "number" and not rank[skill] then
			rank[skill] = slot
		end
	end
	return rank
end
-- Your professions' skill lines, ranked as GetProfessions returns them: the two primary ones, then First Aid,
-- Fishing and Cooking (Forever's Camelot/Blizzard_ProfessionsBook.lua:21).
---@return table<integer, integer>
local function YourProfessions()
	if not (GetProfessions and GetProfessionInfo) then
		return {}
	end
	return SlotRanks({}, GetProfessions())
end
-- The groups in their order: under the class trainer, your own professions first, primary then secondary, and the
-- rest by name, so whoever has Tailoring or Skinning finds its trainer without scrolling past every other one.
---@return SPFNearbyGroup[], table<integer, integer>
local function Ordered(world)
	local yours = YourProfessions()
	local professions = {}
	for _, group in ipairs(groups) do
		if group.skill then
			professions[#professions + 1] = group
		end
	end
	table.sort(professions, function(a, b)
		local rankA, rankB = yours[a.skill], yours[b.skill]
		if rankA or rankB then
			return rankA ~= nil and (rankB == nil or rankA < rankB)
		end
		return Fold(a.label) < Fold(b.label)
	end)
	local list, at = {}, 0
	for _, group in ipairs(groups) do
		if group.skill then
			at = at + 1
			group = professions[at]
		end
		list[#list + 1] = group
	end
	ns.NearbyEntrances.Sort(list, world)
	return list, yours
end
-- The NPC flag names whose rows the list needs: the services it groups on, and trainer for a class a companion addon
-- names as taught by an NPC this addon's own trainer list does not hold.
local KEEP_FLAGS = {}
for _, service in ipairs(SERVICES) do
	if service.flag then
		KEEP_FLAGS[#KEEP_FLAGS + 1] = service.flag
	end
end
KEEP_FLAGS[#KEEP_FLAGS + 1] = "TRAINER"

-- The index, from QuestieDB's rows: the vendor groups, the level tiers, and every service NPC's spawns, a slice a
-- frame. The rows are read in UI/NearbyQuestie.lua, which checks what QuestieDB answers.
local function Finish(newNames, newLevels, newIndex, newVendorItems)
	itemNames, itemLevels, index, vendorItems = newNames, newLevels, newIndex, newVendorItems
	tierLevel, tierCache = nil, {}
	classPlaces = index.class or {}
	FilterClass()
	groups = BuildGroups()
	state = "ready"
	Notify()
end

local function Failed(err)
	state = "failed"
	geterrorhandler()(err)
	Notify()
end

-- QuestieDB's answer: the index is assembled from the read, or the list says why there is none.
---@param read SPFNearbyQuestieRead?
---@param outcome string
local function Read(read, outcome)
	if read then
		itemNames, itemLevels, index, vendorItems, groups = {}, {}, {}, {}, {}
		tierLevel, tierCache = nil, {}
	end
	if
		read
		and ns.core.SafeCall("nearby services index", ns.NearbyIndex.Assemble, read, {
			Tiered = TIERED,
			VendorGroups = VENDOR_GROUPS,
			Services = SERVICES,
			Roles = ROLES,
			VendorKeys = VendorKeys,
			Hostile = Hostile,
		}, Finish, Failed)
	then
		return
	end
	state = (read and "failed") or outcome
	Notify()
end

-- Starts the read, once: a saved read is assembled as it is, and a fresh one waits for Questie's own start.
local function Build()
	if state ~= "idle" then
		return
	end
	state = "building"
	ns.NearbyQuestie.Read(KEEP_FLAGS, Read)
end

-- The player's own map coordinates, which the public estimate takes.
local function PlayerUi()
	local map = C_Map.GetBestMapForUnit("player")
	local point = map and C_Map.GetPlayerMapPosition(map, "player")
	if map and point then
		local x, y = point:GetXY() -- multi-value: x and y
		return map, x, y
	end
end
local function PlayerWorld()
	local map, x, y = PlayerUi()
	if map then
		return ns.WorldPosition(map, x, y)
	end
end
-- The tooltip an upgrade's row and menu button share: the goods, why they are offered, and who sells them where.
---@param tooltip GameTooltip
---@param itemID integer
---@param place SPFNearbyPlace
local function BetterTooltip(tooltip, itemID, place)
	GameTooltip_SetTitle(tooltip, itemNames[itemID])
	GameTooltip_AddNormalLine(tooltip, L["Better for your level, farther away"])
	local zone = Zone(place)
	GameTooltip_AddColoredLine(
		tooltip,
		zone and L["%s, %s"]:format(place.name, zone) or place.name,
		HIGHLIGHT_FONT_COLOR
	)
end

-- A group's nearest from here, or a row that says it is not on this map. Under a tiered group, the better goods
-- farther away (Better), marked with the client's green upgrade arrow.
local function AddGroups(root, world)
	root:SetScrollMode(MENU_ROW * MENU_ROWS)
	local section, afterYours
	local ordered, yours = Ordered(world)
	for _, group in ipairs(ordered) do
		-- A profession the character has not learned has no row to offer under "Only my professions", rather than a
		-- row that cannot be reached.
		if not (group.skill and not ns.NearbyProfessions.Shown(group)) then
			if group.section ~= section then
				section = group.section
				root:CreateTitle(SECTION_LABELS[section])
			end
			-- A line between your professions and the others.
			if group.skill and yours[group.skill] then
				afterYours = true
			elseif group.skill and afterYours then
				afterYours = false
				root:CreateDivider()
			end
			local place = world and First(group.key, world)
			local label = place and group.label or L["%s — unavailable here"]:format(group.label)
			local entry = root:CreateButton(label, function()
				return ns.NearbyChoice.Travel(group.key, world)
			end)
			entry:SetEnabled(place ~= nil)
			local tier = place and Better(group.key, world)
			local far = tier and First(group.key, world, nil, tier)
			local goods = far and Goods(group.key, far)
			if goods then
				---@cast far -?
				local arrow = ns.Art and ns.Art.Markup(UPGRADE_ATLAS, UPGRADE_MARKUP)
				local better = root:CreateButton((arrow and arrow .. " " or "") .. itemNames[goods[1]], function()
					return ns.NearbyChoice.Travel(group.key, world, nil, tier)
				end)
				better:SetTooltip(function(tooltip)
					BetterTooltip(tooltip, goods[1], far)
				end)
			end
		end
	end
end

-- The panel itself lives in UI/ServicesPanel.lua; this is the way in both the tracking menu and /spfnear take.
local function OpenServices()
	Build()
	-- The tab is ForeverCore's, in the quest log beside the map, and writes no Blizzard state. Under the gamepad
	-- interface ns.OpenWorldMap never opens the map from addon code (#158): it answers true only for a map the player
	-- already has open, and otherwise tells them to open it, so the way in stays safe with a controller.
	if ns.OpenWorldMap() then
		ForeverCore.QuestLogTabs.Select("services")
	end
end

-- The world map's tracking menu and the minimap's (Blizzard_Minimap/Mainline/Minimap.lua:645, Gethe/wow-ui-source
-- branch forever, tags it MENU_MINIMAP_TRACKING) both carry this submenu.
local function AddTrackingEntry(_, root)
	Build()
	local world = PlayerWorld()
	local submenu = root:CreateButton(L["Nearby services"])
	-- The way into the quest log's Nearby services tab, above the groups themselves.
	submenu:CreateButton(L["Open Nearby services"], function()
		OpenServices()
		return MenuResponse.CloseAll
	end)
	if not world then
		submenu:CreateTitle(L["Your position is unavailable"])
		return
	end
	if state ~= "ready" then
		submenu:CreateTitle(STATUS[state])
		return
	end
	AddGroups(submenu, world)
end

---@class SPFNearbyGroup
---@field section "vendors"|"trainers"|"services"|"entrances"
---@field key string
---@field label string
---@field icon? number|string
---@field iconFile? integer a square client content icon the Nearby services row shows; never drawn on a map
---@field art? string the addon's own file art (UI/Art.lua's FILES) the row and the map pin wear instead of an atlas
---@field tracking? string the client's minimap tracking atlas the world map's service pins wear
---@field tip? string a one-line explanation of what the group offers, shown over its row
---@field npcs number[]
---@field skill? integer a profession group's skill line
---@field entrance? integer a dungeon or raid group's instance map ID
---@class SPFNearbyRow
---@field id string the group's key, or "better:" and the key for its upgrade row
---@field apart? boolean the first of the other professions under yours, set off by a line
---@field group SPFNearbyGroup
---@field npc SPFNearbyPlace the nearest matching NPC by straight line, or the first abroad
---@field foreign? boolean every eligible provider stands on another continent: only the planner can choose
---@field tier? integer on an upgrade row, the better tier it goes to (Better)
---@class SPFNearbySection
---@field section "vendors"|"trainers"|"services"|"entrances"
---@field label string
---@field count integer
---@field collapsed boolean
---@field rows SPFNearbyRow[]
-- luacheck: push ignore 631
---@alias SPFEstimate fun(fromMap: integer, fromX: number, fromY: number, toMap: integer, toX: number, toY: number, walk?: number|false, bound?: boolean, place?: SPFNearbyPlace, ceiling?: number): number?, string?, SPFLeg[]?
---@alias SPFRank fun(places: SPFNearbyPlace[], estimate: SPFEstimate, map: number, x: number, y: number, walks?: SPFWalks, pending?: SPFWalksPending): SPFNearbyRank
-- luacheck: pop
---@alias SPFClosed table<string, boolean> the sections the player folded shut
---@alias SPFSeconds table<string, number> the panel's travel estimates, by row id
---@class SPFNearbyServices
---@field Nearest fun(key: string, world: SPFPoint): SPFNearbyPlace?
---@field Index fun(): table<string, SPFNearbyPlace[]>
---@field Groups fun(): SPFNearbyGroup[]
---@field Items fun(key: string, npc: number): integer[]?
---@field Request fun() starts the catalogue once, when a consumer needs it
---@field State fun(): string
---@field OnReady fun(fn: fun()) runs fn now when ready, and after every later index build
---@field Sections fun(world: SPFPoint, query?: string, collapsed?: SPFClosed, seconds?: SPFSeconds): SPFNearbySection[]
---@field Shortlist fun(key: string, world: SPFPoint, limit: integer, query?: string, tier?: integer): SPFNearbyPlace[]
---@field Rank SPFRank
---@field MeasureWalks SPFMeasureWalks
---@field Cancel fun(job: SPFPathJob)
---@field Holds fun(job: SPFPathJob): boolean
---@field Pause fun(job: SPFPathJob)
---@field Detail fun(key: string, place: SPFNearbyPlace, query?: string): string
---@field Goods fun(key: string, place: SPFNearbyPlace, query?: string): integer[]?
---@field ItemName fun(itemID: integer): string?
---@field Zone fun(place: SPFNearbyPlace): string?
---@field BetterTooltip fun(tooltip: GameTooltip, itemID: integer, place: SPFNearbyPlace)
---@field Navigate fun(key: string, place: SPFNearbyPlace?): boolean
---@field PlayerUi fun(): integer?, number?, number?
---@field PlayerWorld fun(): SPFPoint?
---@field Open fun()
---@class SPFNearbyPlace
---@field id integer
---@field npc? integer the NPC this place reaches; static services have no NPC
---@field name string
---@field title? string
---@field map integer
---@field x number
---@field y number
---@field world SPFPoint
---@field hostile? boolean the place stands in a town of the player's other side (Nearby's Hostile)
---@field entrance? integer the instance map ID when the place is a dungeon or raid door
---@field station? integer the cooking station object ID when the place is a permanent cooking fire

function Items(key, npcID)
	local byNpc = vendorItems[key]
	local items = byNpc and byNpc[npcID]
	if not items then
		return nil
	end
	local copy = {}
	for at, id in ipairs(items) do
		copy[at] = id
	end
	return copy
end

-- The panel's list: sections in their fixed order, each a header and the groups the query keeps. A group with no NPC
-- on the player's continent is still offered (marked foreign, except dungeon and raid doors) when an eligible provider
-- stands across the sea; a group with none anywhere, and a section with no rows, are left out.
local function Sections(world, query, collapsed, seconds)
	local folded = Fold(query)
	local list = {}
	local ordered, yours = Ordered(world)
	for _, section in ipairs({ "vendors", "trainers", "services", "entrances" }) do
		local rows, count, afterYours = {}, 0, false
		for _, group in ipairs(ordered) do
			if group.section == section then
				local place = First(group.key, world, folded)
				if place then
					count = count + 1
					local row =
						{ id = group.key, group = group, npc = place, foreign = place.world.map ~= world.map or nil }
					-- The first of the other professions shown under yours opens with a line.
					if group.skill and yours[group.skill] then
						afterYours = true
					elseif group.skill and afterYours then
						row.apart, afterYours = true, false
					end
					rows[#rows + 1] = row
					local tier = Better(group.key, world, folded)
					local far = tier and First(group.key, world, folded, tier)
					if far then
						rows[#rows + 1] = { id = "better:" .. group.key, group = group, npc = far, tier = tier }
					end
				end
			end
		end
		ns.NearbyEntrances.Order(section, rows, world, seconds)
		if #rows > 0 then
			local isCollapsed = type(collapsed) == "table" and collapsed[section] == true
			list[#list + 1] = {
				section = section,
				label = SECTION_LABELS[section],
				count = count,
				collapsed = isCollapsed,
				rows = isCollapsed and {} or rows,
			}
		end
	end
	return list
end

-- The goods a row names, sorted by name: while searching, the NPC's items that matched; otherwise, in a tiered group,
-- the NPC's goods of the best tier you can use. nil for none.
---@param key string
---@param place SPFNearbyPlace
---@param query? string
---@return integer[]?
function Goods(key, place, query)
	local folded = Fold(query)
	local tier = folded == "" and Tier(key, place.id)
	if folded == "" and not tier then
		return nil
	end
	local goods = {}
	for _, itemID in ipairs(Items(key, place.id) or {}) do
		local name = itemNames[itemID]
		if name and (tier and (itemLevels[itemID] or 0) == tier or not tier and Contains(Fold(name), folded)) then
			goods[#goods + 1] = itemID
		end
	end
	table.sort(goods, function(a, b)
		return itemNames[a] < itemNames[b]
	end)
	return #goods > 0 and goods or nil
end

-- A row's detail line: the NPC and its title, or the NPC and the goods the row names (Goods) in place of the title.
local function Detail(key, place, query)
	if place.entrance then
		return ns.NearbyEntrances.Detail(place)
	end
	local goods = Goods(key, place, query)
	if goods then
		local names = {}
		for at, itemID in ipairs(goods) do
			names[at] = itemNames[itemID]
		end
		return L["%s · %s"]:format(place.name, table.concat(names, ", "))
	end
	if Fold(query) == "" and place.title then
		return L["%s · %s"]:format(place.name, place.title)
	end
	return place.name
end

ns.NearbyServices = {
	Nearest = First,
	Index = function()
		return index
	end,
	Groups = function()
		return groups
	end,
	Items = Items,
	State = function()
		return state
	end,
	Request = Build,
	OnReady = WhenReady,
	Sections = Sections,
	Shortlist = Shortlist,
	Rank = ns.NearbyRank.New,
	MeasureWalks = ns.NearbyRank.MeasureWalks,
	Cancel = ns.NearbyRank.Cancel,
	Holds = ns.NearbyRank.Holds,
	Pause = ns.NearbyRank.Pause,
	Detail = Detail,
	Goods = Goods,
	ItemName = function(itemID)
		return itemNames[itemID]
	end,
	Zone = Zone,
	BetterTooltip = BetterTooltip,
	Navigate = Navigate,
	PlayerUi = PlayerUi,
	PlayerWorld = PlayerWorld,
	Open = OpenServices,
}
-- A level-up or a trainer's newly learned cap can outgrow a class trainer: the built index re-filters its class group.
---@param level number?
local function RefreshClass(level)
	if state ~= "ready" then
		return
	end
	-- A new table, since the town services (UI/TownServices.lua) build again only for an index they have not seen.
	local refreshed = {}
	for key, places in pairs(index) do
		refreshed[key] = places
	end
	index = refreshed
	FilterClass(level)
	local group = groupByKey.class
	if group then
		group.npcs = GroupNPCs("class")
	end
	Notify()
end
ROLES.OnTeachableChanged = RefreshClass

ns.Init(function()
	ns.ModifyMenu("MENU_WORLD_MAP_TRACKING", "nearby", AddTrackingEntry)
	ns.ModifyMenu("MENU_MINIMAP_TRACKING", "nearby", AddTrackingEntry)
	SLASH_SPFNEAR1 = "/spfnear"
	SlashCmdList.SPFNEAR = function(message)
		Build()
		local key = string.lower((message or ""):match("^%s*(.-)%s*$"))
		local world = PlayerWorld()
		if key ~= "" and state == "ready" and world then
			for _, group in ipairs(groups) do
				if group.key == key then
					ns.NearbyChoice.Travel(group.key, world)
					return
				end
			end
		end
		OpenServices()
	end
end)
