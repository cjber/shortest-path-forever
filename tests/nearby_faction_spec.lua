-- #1499: an Alliance player asking for a service whose nearest provider stands in a Horde town gets the friendly
-- one. The index QuestieDB feeds Nearby services is marked with the side each place's town belongs to, using
-- Journey/Hazards.lua's own hostile-town rule, and a hostile-town place is dropped where the same service has a
-- friendly-town provider on that continent. The map's service pins read the same index, so they lose it too.
local Contract = dofile("tests/questiedb_fake.lua")
local timers = {}
local flags = { VENDOR = 4 }
local NPCS = {
	[5001] = { "Friendly baker", { [10] = { { 90, 90 } } }, "A", flags.VENDOR, "Bread Vendor" },
	[5002] = { "Sepulcher baker", { [10] = { { 10, 10 } } }, "AH", flags.VENDOR, "Bread Vendor" },
	[5003] = { "Orgrimmar bookseller", { [10] = { { 40, 40 } } }, "AH", flags.VENDOR, "Book Vendor" },
}
local ITEMS = {
	[4540] = { { 5001, 5002 }, 0, 0, "Tough Hunk of Bread" },
	[2512] = { { 5002 }, 6, 2, "Rough Arrow" },
	[2555] = { { 5003 }, 9, 0, "Recipe: Swiftness Potion" },
}
local itemIDs, npcIDs = {}, {}
for id in pairs(ITEMS) do
	itemIDs[#itemIDs + 1] = id
end
for id in pairs(NPCS) do
	npcIDs[#npcIDs + 1] = id
end
table.sort(itemIDs)
table.sort(npcIDs)

local lib = {
	Enum = { npcFlags = flags, byExpansion = { Classic = { npcFlags = flags } } },
	Support = {
		Get = function(name)
			assert(name == "ZoneDB")
			return { private = { areaIdToUiMapId = "return {[10]=100}", subZoneToParentZone = "return {}" } }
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
			local row = ITEMS[id]
			return row and { row[1], row[2], row[3], row[4], row[5], n = 5 }
		end,
	},
}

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
		return "Warrior", "WARRIOR", 1
	end,
	UnitLevel = function()
		return 10
	end,
	UnitPowerMax = function()
		return 0
	end,
	C_PaperDollInfo = {
		GetInventorySlotInfo = function()
			return nil
		end,
	},
	C_AddOns = {
		GetAddOnMetadata = function(addon, field)
			return addon == "QuestieDB" and field == "Version" and "1.0.13" or "?"
		end,
	},
	C_Map = {
		GetMapInfo = function()
			return { name = "Elwynn Forest" }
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
	ShortestPathForever = { API = { NavigateRoute = function() end, Resume = function() end } },
}, { __index = _G })
env._G = env
local ForeverCore = dofile("tests/forever_core.lua")
local coreNs = ForeverCore.load(env, "ForeverCore", { "Locales/enUS.lua", "Core/Text.lua" })
env.ForeverCore = { Text = coreNs.Text }

local ns = {
	Init = function(fn)
		fn()
	end,
	db = {},
	charDB = {},
	core = {
		SafeCall = function(_, fn, ...)
			return true, fn(...)
		end,
	},
	GamepadUI = function()
		return false
	end,
	ModifyMenu = function() end,
	OpenWorldMap = function()
		return true
	end,
	-- The fixture's towns are The Sepulcher and Orgrimmar (Horde) and Sentinel Hill (Alliance), all on Eastern
	-- Kingdoms. QuestieDB spawns arrive on Elwynn's map 100 at 0-1: low x is The Sepulcher, middle x Orgrimmar,
	-- high x Sentinel Hill.
	WorldPosition = function(_, x)
		if x < 0.3 then
			return { map = 0, x = 478.86, y = 1536.59 }
		elseif x < 0.6 then
			return { map = 0, x = 1800, y = -4400 }
		end
		return { map = 0, x = -10628.89, y = 1036.68 }
	end,
	-- Static mailboxes are continent yards; the zone map under one answers Elwynn and a 0-1 position. The client
	-- names Orgrimmar's own city map under the city, which is how a capital is known.
	ZoneMap = function(_, x, y)
		if x > 1300 and x < 2300 and y < -3600 and y > -5100 then
			local city = {
				GetXY = function()
					return 0.5, 0.5
				end,
			}
			return 1454, city
		end
		return 100, {
			GetXY = function()
				return x < 0 and 0.9 or 0.1, 0.5
			end,
		}
	end,
	Path = {
		Busy = function()
			return false
		end,
	},
}
for _, file in ipairs({
	"Locales/enUS.lua",
	"Data/Services.lua",
	"Data/Taxi.lua",
	"Data/Zones.lua",
	"Data/TownAreas.lua",
	"Journey/Hazards.lua",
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
ns.Mailboxes = {
	{ id = 9001, map = 0, x = 478.86, y = 1536.59 },
	{ id = 9002, map = 0, x = -10628.89, y = 1036.68 },
}

local function pump()
	while #timers > 0 do
		table.remove(timers, 1)()
	end
end

ns.NearbyServices.Request()
pump()
assert(ns.NearbyServices.State() == "ready", "the read finishes")

local sepulcher = { map = 0, x = 478.86, y = 1536.59 }
local orgrimmar = { map = 0, x = 1800, y = -4400 }
local index = ns.NearbyServices.Index()
local function ids(key)
	local list = {}
	for _, place in ipairs(index[key] or {}) do
		list[#list + 1] = place.id
	end
	table.sort(list)
	return table.concat(list, ",")
end

assert(ids("food") == "5001", "the friendly-town baker is the food provider, not the nearer Horde-town one")
assert(ids("arrows") == "5002", "a service with only a hostile-town provider keeps it")
assert(ids("books") == "5003", "a service with only a hostile-capital provider keeps it")
assert(ids("mailbox") == "9002", "the friendly-town mailbox is kept, the Horde-town one dropped")
assert(
	ns.NearbyServices.Nearest("food", sepulcher).id == 5001,
	"asking from beside The Sepulcher plans to Sentinel Hill"
)
local food = ns.NearbyServices.Shortlist("food", sepulcher, 5)
assert(#food == 1 and food[1].id == 5001, "the shortlist never offers the Horde-town baker")
assert(
	ns.NearbyServices.Nearest("arrows", sepulcher).id == 5002,
	"a service with no friendly provider is still offered"
)
assert(ns.NearbyServices.Nearest("arrows", sepulcher).hostile, "and it is marked as standing in the other side's town")
assert(ns.NearbyServices.Nearest("books", orgrimmar).hostile, "a service in the other side's capital is marked too")
local sections = ns.NearbyServices.Sections(sepulcher, "food")
assert(sections[1] and sections[1].rows[1].npc.id == 5001, "the panel's Food row names the friendly-town baker")

print("nearby_faction: the nearest friendly-town service beats a hostile town's: ok")
