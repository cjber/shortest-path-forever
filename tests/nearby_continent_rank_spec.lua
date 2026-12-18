-- #1653 with the real ranking: a service with no provider on the player's continent hands every eligible provider
-- abroad to the journey planner's own estimate, so the fastest wins even when it is not the one nearest a landing,
-- an avoided transport changes or removes the answer, and the winner can stand past the fifth candidate. The
-- walking search is tests/path_fake.lua's straight line; the transport, flight, portal and timetable costs are the
-- addon's real data.
local Contract = dofile("tests/questiedb_fake.lua")
local driver = assert(loadfile("tests/journey_driver.lua"))()
local env, ns = driver.env, driver.ns
env._G = env
driver.load("UI/Looks.lua")
driver.load("Core/APIInput.lua")
driver.load("Core/APIStops.lua")
driver.load("Core/API.lua")
for _, file in ipairs({
	"Data/Routes.lua",
	"Data/Transports.lua",
	"Data/Taxi.lua",
	"Data/Portals.lua",
	"Data/Walks.lua",
}) do
	driver.load(file)
end

-- Every spawn's uiMap names its continent here; the client's projection gives the world yards.
local CONTINENT = {}
for uiMap = 100, 106 do
	CONTINENT[uiMap] = 0
end
CONTINENT[1439] = 1
local project = env.C_Map.GetWorldPosFromMapPos
env.C_Map.GetWorldPosFromMapPos = function(uiMap, point)
	local _, world = project(uiMap, point)
	return CONTINENT[uiMap] or uiMap, world
end
local function ui(worldX, worldY)
	return 0.5 - worldY / 50000, 0.5 - worldX / 50000
end
-- Auberdine, on Kalimdor: the boat to Menethil leaves from the dock beside it.
local PLAYER_X, PLAYER_Y = 6341.38, 557.68
local playerUiX, playerUiY = ui(PLAYER_X, PLAYER_Y)
env.C_Map.GetBestMapForUnit = function()
	return 1439
end
env.C_Map.GetPlayerMapPosition = function()
	return {
		GetXY = function()
			return playerUiX, playerUiY
		end,
	}
end
driver.move({ map = 1, x = PLAYER_X, y = PLAYER_Y, z = 0 })
local travelTimers = {}
env.C_Timer = {
	After = function(_, fn)
		travelTimers[#travelTimers + 1] = fn
	end,
}
env.debugprofilestop = function()
	return 0
end
env.MenuResponse = { Open = 1, CloseAll = 4 }
env.SlashCmdList = {}
ns.known = {}
for id in pairs(ns.TaxiNodes) do
	ns.known[id] = true
end
ns.serverTime = 0
ns.faction, ns.water = "Alliance", false

-- Seven alchemists on the Eastern Kingdoms: six beside docks, and the last at Thelsamar's flight point, reached by
-- boat and flight.
local PLACES = {
	[7001] = { worldX = -14277.7, worldY = 582.9 }, -- Booty Bay's dock
	[7002] = { worldX = -14277.0, worldY = 600.0 }, -- the other merchant beside it
	[7003] = { worldX = -8232.3, worldY = -5800.8 }, -- a southern dock
	[7004] = { worldX = -8232.0, worldY = -5790.0 }, -- its pair
	[7005] = { worldX = 2062.6, worldY = 235.3 }, -- a northern dock
	[7006] = { worldX = 2062.4, worldY = 293.0 }, -- its pair
	[7007] = { worldX = -5421.91, worldY = -2930.01 }, -- Thelsamar's flight point
}
local npcs, npcIDs, areaRows = {}, {}, {}
for index, id in ipairs({ 7001, 7002, 7003, 7004, 7005, 7006, 7007 }) do
	local place = PLACES[id]
	local x, y = ui(place.worldX, place.worldY)
	local area, uiMap = 10 + index - 1, 100 + index - 1
	npcs[id] = { "Alchemist " .. id, { [area] = { { x * 100, y * 100 } } }, "A", 16, "Alchemy Trainer" }
	CONTINENT[uiMap] = 0
	areaRows[#areaRows + 1] = "[" .. area .. "]=" .. uiMap
	npcIDs[#npcIDs + 1] = id
end
table.sort(npcIDs)
local areaSource = "return {" .. table.concat(areaRows, ",") .. "}"
env.GetLibQuestieDB = Contract({
	Enum = { npcFlags = { TRAINER = 16 }, byExpansion = { Classic = { npcFlags = { TRAINER = 16 } } } },
	Support = {
		Get = function(name)
			assert(name == "ZoneDB")
			return { private = { areaIdToUiMapId = areaSource, subZoneToParentZone = "return {}" } }
		end,
	},
	Npc = {
		GetAllIds = function()
			return npcIDs
		end,
		GetAll = function(id, fields)
			local row = npcs[id]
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
			return {}
		end,
		GetAll = function()
			error("this fixture has no items")
		end,
	},
})
env.C_TradeSkillUI = {
	GetTradeSkillDisplayName = function(skill)
		return skill == 171 and "Alchemy" or nil
	end,
}
ns.ProfessionTrainers = {}
for _, id in ipairs(npcIDs) do
	ns.ProfessionTrainers[id] = 171
end
ns.ClassTrainers, ns.PortalTrainers, ns.Battlemasters = {}, {}, {}

local routed, notices = {}, {}
ns.Notice = function(text)
	notices[#notices + 1] = text
end
local api = env.ShortestPathForever.API
api.NavigateRoute = function(_, stops)
	local stop = stops[1]
	routed[#routed + 1] = { map = stop.map, x = stop.x, y = stop.y, title = stop.title, npc = stop.npc }
	return true
end
for _, file in ipairs({
	"UI/MenuModifier.lua",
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
	driver.load(file)
end
ns.NearbyServices.Request()
local guard = 0
-- The read runs on timers this stub queues.
local function pump()
	while #travelTimers > 0 do
		guard = guard + 1
		assert(guard < 10000, "the QuestieDB index settles")
		table.remove(travelTimers, 1)()
	end
end
pump()
assert(ns.NearbyServices.State() == "ready", "the catalogue is ready")

local function distance(a, b)
	return a.map == b.map and math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2) or 0
end
-- The walking search answers at once with the straight line, as tests/path_fake.lua's settle does; a longer cap lets
-- the planner's endpoint probes for every candidate abroad land.
local function settle()
	for _ = 1, 5000 do
		driver.path.runAll()
		local batches = driver.path.waiting(driver.path.batches)
		local probes = driver.path.waiting(driver.path.probes)
		local finds = driver.path.waiting(driver.path.finds)
		if #batches + #probes + #finds == 0 and #driver.path.runs == 0 then
			return
		end
		for _, batch in ipairs(batches) do
			local costs = {}
			for index, target in ipairs(batch.targets) do
				costs[index] = distance(batch.from, target)
			end
			driver.path.finish(batch, costs)
		end
		for _, probe in ipairs(probes) do
			driver.path.finish(probe, distance(probe.from, probe.to))
		end
		for _, find in ipairs(finds) do
			driver.path.finish(find, { find.from, find.to }, distance(find.from, find.to))
		end
	end
	error("the walking search did not settle")
end
local function travel(key)
	routed, notices = {}, {}
	env.SlashCmdList.SPFNEAR(key)
	settle()
	return routed[1]
end
local function avoid(entries)
	ns.charDB.avoided = entries
	ns.TransportAvoided()
end

-- The fastest provider is not the one nearest a landing, and it stands last in the list.
local winner = travel("profession:171")
assert(
	winner and winner.npc == 7007,
	"the boat and flight to Thelsamar's alchemist wins over the six beside the landings: "
		.. tostring(winner and winner.npc)
)

-- Avoiding the boats to Menethil changes the answer to a provider the full ranking still reaches.
avoid({
	{ kind = "boat", ids = { 295 }, name = "Boat to Menethil" },
	{ kind = "boat", ids = { 11167 }, name = "The other boat to Menethil" },
})
local changed = travel("profession:171")
assert(
	changed and changed.npc == 7001,
	"with the boats avoided, Booty Bay's alchemist wins: " .. tostring(changed and changed.npc)
)
avoid({})

-- Avoiding every sea route and portal removes the answer: say so on screen and start nothing.
local avoided = {}
for id, route in pairs(ns.Routes) do
	avoided[#avoided + 1] = { kind = route.kind, ids = { id }, name = "Route " .. id }
end
for _, portal in pairs(ns.Portals) do
	avoided[#avoided + 1] = { kind = portal.kind, ids = { ns.PlanContext.PortalID(portal) }, name = portal.name }
end
avoid(avoided)
routed, notices = {}, {}
env.SlashCmdList.SPFNEAR("profession:171")
settle()
assert(#notices == 1 and notices[1] == "No way there from here.", "no route abroad says so on screen")
assert(#routed == 0, "and starts no journey")
avoid({})

-- NearbyRank.Groups checks place.world.map == here.map before calling Spawn(place) (so foreign places never
-- invoke WorldPoint / decode a foreign cluster). Use a fresh place not already cached in NearbyRank's spawns table.
do
	local wpCalls = 0
	local realWP = ns.WorldPoint
	ns.WorldPoint = function(...)
		wpCalls = wpCalls + 1
		return realWP(...)
	end
	local freshForeign = {
		id = 9999,
		map = 1458,
		x = 0.5,
		y = 0.5,
		name = "Undercity Vendor",
		world = { map = 0, x = 1600, y = 240 },
	}
	local done
	ns.NearbyRank.MeasureWalks({ freshForeign }, function()
		done = true
	end, 1439, 0.5, 0.5)
	settle()
	ns.WorldPoint = realWP
	assert(done, "MeasureWalks finished for foreign place")
	assert(wpCalls == 0, "Groups never calls Spawn/WorldPoint for places on another continent: " .. wpCalls)
end

-- NearbyRank's second pass skips candidates whose first pass already returned "unreachable", keeping the reason.
do
	local c1 = { id = 1, map = 0, x = 0.1, y = 0.1, name = "A", world = { map = 0, x = 1, y = 1 } }
	local c2 = { id = 2, map = 0, x = 0.2, y = 0.2, name = "B", world = { map = 0, x = 2, y = 2 } }
	local c3 = { id = 3, map = 0, x = 0.3, y = 0.3, name = "C", world = { map = 0, x = 3, y = 3 } }
	local calls = 0
	local rank = ns.NearbyRank.New({ c1, c2, c3 }, function()
		calls = calls + 1
		return nil, "unreachable"
	end, 1439, 0.5, 0.5)
	local more
	repeat
		local _, _, again = rank:Step()
		more = again
	until not more
	assert(calls == 3, "second pass skips first-pass unreachable candidates (expected 3 calls, got " .. calls .. ")")
	assert(rank.reason == "unreachable", "all-unreachable reason is preserved: " .. tostring(rank.reason))

	-- Mixed unreachable + transient loading: unreachable is skipped on pass 2, loading still runs pass 2 and keeps
	-- reason nil (transient, not a refusal).
	calls = 0
	local mixed = ns.NearbyRank.New({ c1, c2 }, function(_, _, _, _, _, _, _, _, place)
		calls = calls + 1
		if place == c1 then
			return nil, "unreachable"
		end
		return nil, "loading"
	end, 1439, 0.5, 0.5)
	repeat
		local _, _, again = mixed:Step()
		more = again
	until not more
	assert(calls == 3, "mixed pass skips unreachable on pass 2 and re-checks loading (got " .. calls .. ")")
	assert(mixed.reason == nil, "mixed unreachable + loading is not a refusal")
end

-- real ns.TravelPolicyChanged clears and re-ranks a visible ServicesPanel after transports are allowed again.
do
	local frame, region, frames = assert(loadfile("tests/services_panel_frames.lua"))()
	local origCreateFrame = env.CreateFrame
	local origQuestMap = env.QuestMapFrame
	local origEventUtil = env.EventUtil
	local origZone, origSubZone = env.GetZoneText, env.GetSubZoneText
	local origNormal = env.NORMAL_FONT_COLOR
	local origCore = env.ForeverCore
	local origNewTicker = env.C_Timer.NewTicker
	local tab
	env.CreateFrame = frame
	env.QuestMapFrame = frame("Frame")
	env.QuestMapFrame.ContentsAnchor = frame("Frame")
	env.EventUtil = {
		ContinueOnAddOnLoaded = function(_, fn)
			fn()
		end,
	}
	env.GetZoneText = function()
		return "Darkshore"
	end
	env.GetSubZoneText = function()
		return "Auberdine"
	end
	env.NORMAL_FONT_COLOR = { r = 1, g = 0.82, b = 0 }
	env.C_Timer.NewTicker = function()
		return { Cancel = function() end }
	end
	env.ForeverCore = setmetatable({
		QuestLogTabs = {
			Register = function(_, spec)
				tab = spec
				return { Icon = region() }
			end,
			SetTabShown = function() end,
		},
	}, { __index = origCore })
	ns.FormatCountdown = function(ms)
		local s = math.ceil(ms / 1000)
		return ("%d:%02d"):format(math.floor(s / 60), s % 60)
	end
	ns.TownServiceFilterable = function()
		return false
	end
	ns.Art = {
		Fit = function() end,
		Icon = function() end,
		RowArt = function() end,
		Band = function() end,
		CoverFrame = function() end,
		GroupArt = function() end,
	}
	driver.load("UI/ServicesRow.lua")
	driver.load("UI/ServicesPanel.lua")
	assert(tab, "ServicesPanel registered its tab")

	avoid(avoided)
	tab.shown(true)
	settle()
	local function alchRow()
		for _, f in ipairs(frames) do
			if f.key == "profession:171" and f.Item and f:IsShown() then
				return f
			end
		end
	end
	local row = assert(alchRow(), "Alchemy row shown")
	assert(row.unreachable and row.Detail:GetText() == "No way there from here.", "avoided sea routes leave no way")

	-- Clear avoided transports through the real ns.TravelPolicyChanged(): panel clears and re-ranks to 7007.
	ns.charDB.avoided = {}
	ns.TravelPolicyChanged()
	assert(not row.unreachable and row.place == nil, "TravelPolicyChanged clears the stale no-way answer")
	settle()
	row = assert(alchRow())
	assert(row.place and row.place.id == 7007, "TravelPolicyChanged re-ranks to Thelsamar's alchemist (7007)")

	tab.shown(false)
	env.CreateFrame, env.QuestMapFrame, env.EventUtil = origCreateFrame, origQuestMap, origEventUtil
	env.GetZoneText, env.GetSubZoneText, env.NORMAL_FONT_COLOR = origZone, origSubZone, origNormal
	env.ForeverCore, env.C_Timer.NewTicker = origCore, origNewTicker
end

print("nearby_continent_rank: the estimate chooses among every provider abroad: ok")
