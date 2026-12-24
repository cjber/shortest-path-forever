-- #1653: a service with no provider on the player's continent offers every eligible one on the other continents, in a
-- stable order by id, so the journey planner's own estimate picks the fastest among all of them. A query and the
-- profession, class and trainer rules still filter them, dungeon doors stay out, a group with a provider here is
-- unchanged, and the slash command says so on screen when the planner finds no way. The real ranking on real transport
-- data is tests/nearby_continent_rank_spec.lua.
local Contract = dofile("tests/questiedb_fake.lua")
local timers, trackingMenus = {}, {}
local notices, navigated, ranked = {}, {}

local flags = {
	VENDOR = 4,
	TRAINER = 16,
	REPAIR = 16384,
	INNKEEPER = 128,
	BANKER = 256,
	AUCTIONEER = 4096,
	FLIGHT_MASTER = 8,
	STABLEMASTER = 8192,
	TRANSMOGRIFIER = 32768,
}
-- QuestieDB's places, by the area whose map the zone table names: 10 is another continent (map 0), 11 the player's
-- (map 1) and 12 a map a journey reaches only through a teleport (map 3).
local NPCS = {
	-- Seven alchemists abroad and none here: the whole group is the shortlist, not its first five.
	[7001] = { "Far alchemist one", { [10] = { { 1, 1 } } }, "A", flags.TRAINER, "Alchemy Trainer" },
	[7002] = { "Far alchemist two", { [10] = { { 2, 2 } } }, "A", flags.TRAINER, "Alchemy Trainer" },
	[7003] = { "Far alchemist three", { [10] = { { 3, 3 } } }, "A", flags.TRAINER, "Alchemy Trainer" },
	[7004] = { "Far alchemist four", { [10] = { { 4, 4 } } }, "A", flags.TRAINER, "Alchemy Trainer" },
	[7005] = { "Far alchemist five", { [10] = { { 5, 5 } } }, "A", flags.TRAINER, "Alchemy Trainer" },
	[7006] = { "Far alchemist six", { [10] = { { 6, 6 } } }, "A", flags.TRAINER, "Alchemy Trainer" },
	[7007] = { "Far alchemist seven", { [10] = { { 7, 7 } } }, "A", flags.TRAINER, "Alchemy Trainer" },
	-- Class trainers here and one abroad: a group with a provider here keeps this continent only.
	[7101] = { "Darnassus shaman trainer", { [11] = { { 1, 1 } } }, "A", flags.TRAINER, "Shaman Trainer" },
	[7102] = { "Auberdine shaman trainer", { [11] = { { 9, 9 } } }, "A", flags.TRAINER, "Shaman Trainer" },
	[7103] = { "Ironforge shaman trainer", { [10] = { { 9, 9 } } }, "A", flags.TRAINER, "Shaman Trainer" },
	-- A single book seller abroad: even one foreign candidate goes through the ranking.
	[7201] = { "Far bookseller", { [10] = { { 8, 8 } } }, "A", flags.VENDOR, "Book Vendor" },
	-- A repairer on a map only a teleport reaches: the planner decides whether any journey gets there.
	[7301] = { "Teleport repairer", { [12] = { { 5, 5 } } }, "A", flags.REPAIR, "Blacksmith" },
	-- Tiered bullet vendors abroad only: 7401 sells level 60 bullets (unusable at 40), 7402 sells level 30 bullets.
	[7401] = { "High-level bullet vendor", { [10] = { { 1, 1 } } }, "A", flags.VENDOR, "Ammunition" },
	[7402] = { "Usable bullet vendor", { [10] = { { 2, 2 } } }, "A", flags.VENDOR, "Ammunition" },
	-- Food vendors: local tier 5 (7501), distant local profession-gated tier 25 (7502), foreign tier 25 (7503).
	[7501] = { "Local bread vendor", { [11] = { { 1, 1 } } }, "A", flags.VENDOR, "Baker" },
	[7502] = { "Hidden local feast vendor", { [11] = { { 90, 90 } } }, "A", flags.VENDOR, "Chef" },
	[7503] = { "Foreign feast vendor", { [10] = { { 5, 5 } } }, "A", flags.VENDOR, "Chef" },
}
local npcIDs = {}
for id in pairs(NPCS) do
	npcIDs[#npcIDs + 1] = id
end
table.sort(npcIDs)
local items = {
	[2555] = { { 7201 }, 9, 0, "Recipe: Swiftness Potion", 0 },
	[9401] = { { 7401 }, 6, 3, "Thorium Shells", 60 },
	[9402] = { { 7402 }, 6, 3, "Solid Shot", 30 },
	[9501] = { { 7501 }, 0, 0, "Tough Hunk of Bread", 5 },
	[9502] = { { 7502 }, 0, 0, "Tailor Feast", 25 },
	[9503] = { { 7503 }, 0, 0, "Foreign Feast", 25 },
}
local itemIDs = { 2555, 9401, 9402, 9501, 9502, 9503 }
local lib = {
	Enum = { npcFlags = flags, byExpansion = { Classic = { npcFlags = flags } } },
	Support = {
		Get = function(name)
			assert(name == "ZoneDB")
			return { private = { areaIdToUiMapId = "return {[10]=0,[11]=1,[12]=3}", subZoneToParentZone = "return {}" } }
		end,
	},
	Npc = {
		GetAllIds = function()
			return npcIDs
		end,
		GetAll = function(id, fields)
			local row = NPCS[id]
			if not row then
				return nil
			end
			if #fields == 1 then
				assert(fields[1] == "spawns")
				return { row[2], n = 1 }
			end
			return { row[1], row[3], row[4], row[5], n = 4 }
		end,
	},
	Item = {
		GetAllIds = function()
			return itemIDs
		end,
		GetAll = function(id, fields)
			assert(#fields == 5)
			local row = items[id]
			return row and { row[1], row[2], row[3], row[4], row[5], n = 5 }
		end,
	},
}

-- A menu node, as Blizzard_Menu hands one to a modifier.
local function node(text)
	local n = { text = text, children = {} }
	function n:CreateButton(childText, callback)
		local child = node(childText)
		child.callback = callback
		self.children[#self.children + 1] = child
		return child
	end
	function n:CreateTitle(title)
		self.children[#self.children + 1] = { text = title, title = true }
	end
	function n:CreateDivider()
		self.children[#self.children + 1] = { divider = true }
	end
	function n:SetEnabled(enabled)
		self.enabled = enabled
	end
	function n:SetScrollMode(extent)
		self.scrollExtent = extent
	end
	function n:SetTooltip(fn)
		self.tooltip = fn
	end
	return n
end

local env = setmetatable({
	GetLibQuestieDB = Contract(lib),
	CreateFrame = function()
		return { RegisterEvent = function() end, SetScript = function() end }
	end,
	MenuResponse = { Open = 1, Refresh = 2, Close = 3, CloseAll = 4 },
	UnitFactionGroup = function()
		return "Alliance"
	end,
	UnitClass = function()
		return "Shaman", "SHAMAN", 7
	end,
	UnitLevel = function()
		return 40
	end,
	UnitPowerMax = function()
		return 0
	end,
	C_PaperDollInfo = {
		GetInventorySlotInfo = function()
			return nil
		end,
	},
	GetRealZoneText = function()
		return ""
	end,
	C_TradeSkillUI = {
		GetTradeSkillDisplayName = function(skill)
			return skill == 171 and "Alchemy" or nil
		end,
	},
	C_Map = {
		GetMapInfo = function()
			return { name = "Elwynn Forest" }
		end,
		GetBestMapForUnit = function()
			return 1439
		end,
		GetPlayerMapPosition = function()
			return {
				GetXY = function()
					return 0.5, 0.5
				end,
			}
		end,
	},
	C_Timer = {
		After = function(_, fn)
			timers[#timers + 1] = fn
		end,
	},
	debugprofilestop = function()
		return 0
	end,
	InCombatLockdown = function()
		return false
	end,
	geterrorhandler = function()
		return error
	end,
	SlashCmdList = {},
	EventUtil = {
		ContinueAfterAllEvents = function(fn)
			fn()
		end,
	},
	ShortestPathForever = {
		API = {
			NavigateRoute = function(_, stops)
				navigated[#navigated + 1] = stops[1]
				return true
			end,
			Resume = function() end,
		},
	},
}, { __index = _G })
env._G = env
local ForeverCore = dofile("tests/forever_core.lua")
local coreNs = ForeverCore.load(env, "ForeverCore", { "Locales/enUS.lua", "Core/Text.lua" })
local foldedForeign = 0
local realFold = coreNs.Text.Fold
env.ForeverCore = {
	Text = {
		Fold = function(text)
			if text == "Ironforge shaman trainer" then
				foldedForeign = foldedForeign + 1
			end
			return realFold(text)
		end,
	},
}

local ns = {
	Init = function(fn)
		fn()
	end,
	db = {},
	core = {
		SafeCall = function(_, fn, ...)
			return true, fn(...)
		end,
	},
	Path = {
		Busy = function()
			return false
		end,
	},
	-- Spawn maps are continents: 0 the other one, 1 the player's, 3 a teleport-only one. 1439 is the player's own.
	WorldPosition = function(uiMap, x, y)
		return { map = uiMap == 1439 and 1 or uiMap, x = x * 3000, y = y * 3000 }
	end,
	ClassTrainers = { [7101] = 7, [7102] = 7, [7103] = 7 },
	Food = { 9501, 9502, 9503 },
	ItemProfessions = { [9502] = { 197 } },
	ProfessionTrainers = {
		[7001] = 171,
		[7002] = 171,
		[7003] = 171,
		[7004] = 171,
		[7005] = 171,
		[7006] = 171,
		[7007] = 171,
	},
	Entrances = { [33] = { name = "Shadowfang Keep", map = 0, x = 100, y = 100 } },
	Locate = function(point)
		return { uiMap = point.map, x = 0.05, y = 0.05, zone = "Silverpine Forest" }
	end,
	ModifyMenu = function(tag, _, callback)
		trackingMenus[tag] = callback
	end,
	OpenWorldMap = function()
		return false
	end,
	GamepadUI = function()
		return false
	end,
	Notice = function(text)
		notices[#notices + 1] = text
	end,
	EstimateIn = function() end,
	PlayerPicked = function() end,
	PlayerRequests = function()
		return 0
	end,
}
for _, file in ipairs({
	"Locales/enUS.lua",
	"UI/NearbyGroups.lua",
	"UI/NearbyQuestie.lua",
	"UI/NearbyEntrances.lua",
	"UI/NearbyRoles.lua",
	"UI/NearbyProfessions.lua",
	"UI/NearbyRank.lua",
	"UI/NearbyIndex.lua",
	"UI/Nearby.lua",
	"UI/NearbyChoice.lua",
}) do
	setfenv(assert(loadfile(file)), env)("ShortestPathForever", ns)
end
-- The ranking is NearbyRank's own; here it answers at once with the candidate the spec names.
ns.NearbyRank.Choose = function(candidates, map, x, y, callback)
	ranked = { candidates = candidates, map = map, x = x, y = y }
	callback(candidates[2] or candidates[1])
	return function() end
end

local function pump()
	while #timers > 0 do
		table.remove(timers, 1)()
	end
end

ns.NearbyServices.Request()
pump()
assert(ns.NearbyServices.State() == "ready", "the fixture reads")

local here1 = { map = 1, x = 0, y = 0 }
local function ids(places)
	local list = {}
	for _, place in ipairs(places) do
		list[#list + 1] = place.id
	end
	return table.concat(list, ",")
end
local function sectionOf(list, key)
	for _, section in ipairs(list) do
		if section.section == key then
			return section
		end
	end
end
local function rowOf(section, label)
	for _, row in ipairs(section and section.rows or {}) do
		if row.group.label == label then
			return row
		end
	end
end
local function entry(children, text)
	for _, item in ipairs(children) do
		if item.text == text then
			return item
		end
	end
end
local function menu()
	local root = node()
	trackingMenus.MENU_WORLD_MAP_TRACKING(nil, root)
	return assert(entry(root.children, "Nearby services"))
end

-- A group with nothing here is every eligible place across the sea, in a stable order by id, even when the caller
-- asks for one row: the ranking needs all of them.
local alchemists = ns.NearbyServices.Shortlist("profession:171", here1, 1)
assert(#alchemists == 7, "all seven alchemists abroad are offered: " .. #alchemists)
assert(ids(alchemists) == "7001,7002,7003,7004,7005,7006,7007", "in a stable order by id: " .. ids(alchemists))
assert(
	ids(ns.NearbyServices.Shortlist("profession:171", here1, 1)) == "7001,7002,7003,7004,7005,7006,7007",
	"the same order on a later ask"
)

-- A group with a provider here behaves as before: this continent's nearest only, cut to the limit.
local class = ns.NearbyServices.Shortlist("class", here1, 5)
assert(ids(class) == "7101,7102", "only this continent's class trainers: " .. ids(class))
assert(ns.NearbyServices.Nearest("class", here1).id == 7101, "nearest by straight line here")

-- The panel marks the group as abroad, and names its first place only as the placeholder the ranking replaces.
local sections = ns.NearbyServices.Sections(here1, "")
local trainers = assert(sectionOf(sections, "trainers"))
local alchemyRow = assert(rowOf(trainers, "Alchemy"))
assert(alchemyRow.foreign and alchemyRow.npc.id == 7001, "the alchemy row is marked abroad")
local classRow = assert(rowOf(trainers, "Class trainer"))
assert(not classRow.foreign and classRow.npc.id == 7101, "a group with a trainer here is not")

-- A query filters the far places by the same rule.
local searched = ns.NearbyServices.Shortlist("profession:171", here1, 5, "Far alchemist three")
assert(ids(searched) == "7003", "a search keeps the far place it names: " .. ids(searched))

-- The tracking menu offers the group rather than calling it unavailable here.
local submenu = menu()
assert(assert(entry(submenu.children, "Alchemy")).enabled ~= false, "the far group can start its journey")
assert(assert(entry(submenu.children, "Class trainer")).enabled ~= false, "the local group still can")

-- Dungeon and raid doors never take the fallback.
assert(#ns.NearbyServices.Shortlist("entrance:33", here1, 5) == 0, "a door abroad is never shortlisted")
assert(not entry(menu().children, "Shadowfang Keep"), "and the menu leaves it out")

-- The slash command hands the planner every foreign candidate, including when only one stands abroad, and travels to
-- the estimate's winner rather than the shortlist's first.
navigated = {}
env.SlashCmdList.SPFNEAR("profession:171")
assert(ranked and ids(ranked.candidates) == "7001,7002,7003,7004,7005,7006,7007", "the estimate ranks all seven")
assert(#navigated == 1 and navigated[1].npc == 7002, "the estimate's winner is the journey")
navigated, ranked = {}, nil
env.SlashCmdList.SPFNEAR("books")
assert(ranked and ids(ranked.candidates) == "7201", "a single far candidate is still ranked")
assert(#navigated == 1 and navigated[1].npc == 7201, "then it is the journey")

-- When the ranking finds no way to any candidate, say so on screen and start nothing.
navigated, notices = {}, {}
ns.NearbyRank.Choose = function(_, _, _, _, callback)
	callback(nil, "unreachable")
	return function() end
end
env.SlashCmdList.SPFNEAR("profession:171")
assert(#notices == 1 and notices[1] == "No way there from here.", "a far group with no route says so")
assert(#navigated == 0, "and starts no journey")

-- Same continent, no estimate found: the click still goes to the nearest, as it always did.
navigated = {}
ns.NearbyRank.Choose = function(_, _, _, _, callback)
	callback(nil)
	return function() end
end
env.SlashCmdList.SPFNEAR("class")
-- The slash command plans from the player's own spot (500, 500 here), where 7102 is the nearer trainer.
assert(navigated[1] and navigated[1].npc == 7102, "a local group falls back to its nearest")

print("nearby_continent: every eligible provider abroad is ranked, and only the planner chooses: ok")

-- A transient estimate answer (loading, combat, a refused origin) is no refusal: the row waits and the command
-- starts nothing and says nothing.
local function chooseWith(reason)
	ns.NearbyRank.Choose = function(candidates, _, _, _, callback)
		ranked = { candidates = candidates }
		callback(nil, reason)
		return function() end
	end
end
navigated, notices = {}, {}
chooseWith("loading")
env.SlashCmdList.SPFNEAR("profession:171")
assert(#notices == 0 and #navigated == 0, "a transient answer is no refusal")
chooseWith("unreachable")
env.SlashCmdList.SPFNEAR("profession:171")
assert(#notices == 1 and notices[1] == "No way there from here.", "only every unreachable candidate says no way")

-- The panel is told to rank again when the choice ends without a journey.
local idled
chooseWith("unreachable")
navigated, notices = {}, {}
ns.NearbyChoice.Travel("profession:171", here1, nil, nil, function()
	idled = true
end)
assert(idled, "a choice that starts no journey asks the panel to rank again")

-- A newer pick from another row cancels the choice still running.
local requests = 0
ns.PlayerPicked = function()
	requests = requests + 1
end
ns.PlayerRequests = function()
	return requests
end
local pendingChoice
ns.NearbyRank.Choose = function(_, _, _, _, callback)
	pendingChoice = callback
	return function() end
end
navigated = {}
env.SlashCmdList.SPFNEAR("profession:171")
local newer = ns.NearbyServices.Shortlist("class", here1, 1)[1]
ns.NearbyServices.Navigate("class", newer)
assert(#navigated == 1, "the newer pick starts its journey")
pendingChoice(ranked.candidates[1])
assert(#navigated == 1 and navigated[1].npc == newer.npc, "the older choice does not overwrite it")

-- With no estimate to make and every candidate abroad, nothing is started.
local realEstimateIn = ns.EstimateIn
ns.EstimateIn = nil
navigated, notices = {}, {}
env.SlashCmdList.SPFNEAR("profession:171")
assert(#navigated == 0, "no estimate abroad starts no journey")
ns.EstimateIn = realEstimateIn

-- NPC 7301 on a teleport-only map (map 3): shortlisted abroad so the planner decides reachability.
local repairers = ns.NearbyServices.Shortlist("repair", here1, 5)
assert(ids(repairers) == "7301", "teleport-only map repairer is shortlisted abroad: " .. ids(repairers))
navigated, notices, ranked = {}, {}, nil
ns.NearbyRank.Choose = function(candidates, _, _, _, callback)
	ranked = { candidates = candidates }
	callback(candidates[1])
	return function() end
end
env.SlashCmdList.SPFNEAR("repair")
assert(ranked and ids(ranked.candidates) == "7301", "repair slash command ranks 7301")
assert(#navigated == 1 and navigated[1].npc == 7301, "reachable 7301 starts a journey")
navigated, notices = {}, {}
chooseWith("unreachable")
env.SlashCmdList.SPFNEAR("repair")
assert(#notices == 1 and notices[1] == "No way there from here." and #navigated == 0, "unreachable 7301 says no way")

-- A tiered group abroad offers only vendors with a usable tier for the player's level (level 40).
local bullets = ns.NearbyServices.Shortlist("bullets", here1, 5)
assert(ids(bullets) == "7402", "tiered foreign group skips vendor with only level 60 bullets: " .. ids(bullets))

-- Better rows stay on this continent and apply the same profession eligibility as Shortlist.
ns.db.onlyMyProfessions = true
local foodSections = ns.NearbyServices.Sections(here1, "")
local vendors = assert(sectionOf(foodSections, "vendors"))
local betterFood
for _, r in ipairs(vendors.rows) do
	if r.id == "better:food" then
		betterFood = r
	end
end
assert(not betterFood, "hidden local vendor's tier never produces a better row pointing abroad")
ns.db.onlyMyProfessions = false

-- Shortlist matches this continent first and does not fold foreign places when this continent hits.
foldedForeign = 0
local localMatch = ns.NearbyServices.Shortlist("class", here1, 5, "Darnassus")
assert(ids(localMatch) == "7101", "local search finds local trainer")
assert(foldedForeign == 0, "local search does not fold foreign places: " .. foldedForeign)
local foreignMatch = ns.NearbyServices.Shortlist("class", here1, 5, "Ironforge")
assert(ids(foreignMatch) == "7103", "foreign search finds foreign trainer when local gives nothing")
assert(foldedForeign > 0, "foreign search folds foreign places when local gives nothing")

-- /spfnear calls Shortlist once (inside Travel), and Travel gives the notice for an empty list.
local shortlistCalls, foreignCalls = 0, 0
local realShortlist = ns.NearbyServices.Shortlist
local realForeign = ns.NearbyChoice.Foreign
ns.NearbyServices.Shortlist = function(...)
	shortlistCalls = shortlistCalls + 1
	return realShortlist(...)
end
ns.NearbyChoice.Foreign = function(...)
	foreignCalls = foreignCalls + 1
	return realForeign(...)
end
navigated, notices = {}, {}
chooseWith("unreachable")
env.SlashCmdList.SPFNEAR("profession:171")
assert(shortlistCalls == 1, "/spfnear calls Travel's Shortlist once, got " .. shortlistCalls)
assert(foreignCalls == 1, "/spfnear shortlists only once (not before Travel), got " .. foreignCalls)
shortlistCalls, navigated, notices = 0, {}, {}
local emptyIdled = false
ns.NearbyChoice.Travel("entrance:33", here1, nil, nil, function()
	emptyIdled = true
end)
assert(shortlistCalls == 1, "Travel calls Shortlist once for empty group")
assert(#notices == 1 and notices[1] == "No way there from here.", "empty Travel says no way")
assert(emptyIdled, "empty Travel calls whenIdle")
ns.NearbyServices.Shortlist = realShortlist

-- Sections uses FirstForeign rather than sorting every foreign place through Choice.Foreign.
foreignCalls = 0
local sec = ns.NearbyServices.Sections(here1, "")
local tr = assert(sectionOf(sec, "trainers"))
local alch = assert(rowOf(tr, "Alchemy"))
assert(alch.foreign and alch.npc.id == 7001, "Sections still picks the first foreign alchemist")
assert(foreignCalls == 0, "Sections never sorts all foreign places via Choice.Foreign: " .. foreignCalls)
ns.NearbyChoice.Foreign = realForeign
