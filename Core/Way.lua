---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end
local L = ns.L

-- TomTom's /way: `/way [#mapID] [zone] x y [title]`, with x and y as percentages of the map. With no map ID and no
-- zone, the point is on the map you stand on. A decimal comma reads as a point, and a comma or point straight after
-- x separates it from y, as TomTom reads them. The command plans a journey to that spot, the same way a map click
-- with the journey key held does. Shortest Path claims /way as it loads unless TomTom is installed and enabled,
-- FojjiCore is loaded or an addon that loaded earlier has it, and gives it up at login to TomTom, FojjiCore or another
-- addon with a command spelled /way;
-- `/path way` always works.

-- Zone names as the client spells them, folded: the suite's one fold from ForeverCore's Core/Text.lua (lower case,
-- accents gone), then without spaces or punctuation, so "dun garok" finds "Dûn Garok" and "dunmorogh" still finds
-- "Dun Morogh". Dungeon and raid names fold the same way, but mean the outdoor zone holding their entrance.
---@param name string
---@return string
local function Fold(name)
	return (ForeverCore.Text.Fold(name):gsub("[%s%p]", ""))
end

-- Every map under the world the player stands in, by folded name: zones apart from dungeons and raids, so a dungeon
-- name falls back to the zone holding its entrance. Built once, on the first /way that names a zone.
---@type table<string, UiMapDetails>?
local zones
---@type table<string, UiMapDetails>?
local dungeons
---@type table<string, UiMapDetails>?
local englishZones

---@return table<string, UiMapDetails>, table<string, UiMapDetails>, table<string, UiMapDetails>
local function Maps()
	if zones and dungeons and englishZones then
		return zones, dungeons, englishZones
	end
	local root = C_Map.GetBestMapForUnit("player")
	local info = root and C_Map.GetMapInfo(root)
	while info and info.parentMapID and info.parentMapID ~= 0 do
		local parent = C_Map.GetMapInfo(info.parentMapID)
		if not parent then
			break
		end
		root, info = info.parentMapID, parent
	end
	local found, caves, english = {}, {}, {}
	for _, child in ipairs(root and C_Map.GetMapChildrenInfo(root, nil, true) or {}) do
		local key = Fold(child.name or "")
		if key ~= "" then
			if child.mapType == Enum.UIMapType.Dungeon then
				caves[key] = caves[key] or child
			else
				local held = found[key]
				-- A city and a micro map can share a name; the zone is the one a player means.
				if not held or held.mapType ~= Enum.UIMapType.Zone and child.mapType == Enum.UIMapType.Zone then
					found[key] = child
				end
				local name = ns.ZoneNames and ns.ZoneNames[child.mapID]
				if name then
					local alias = Fold(name)
					english[alias] = english[alias]
						or {
							name = name,
							mapID = child.mapID,
							mapType = child.mapType,
							parentMapID = child.parentMapID,
						}
				end
			end
		end
	end
	if next(found) then
		zones, englishZones = found, english
	end
	if next(caves) then
		dungeons = caves
	end
	return found, caves, english
end

-- The one map in a list a folded key names: its exact name, or the one name it begins, or else the one name it is
-- part of, as TomTom reads "barrens" as The Barrens. Several matches are the names to list in an error.
---@param list table<string, UiMapDetails>
---@param key string
---@return UiMapDetails? info, string[]? matches
local function Match(list, key)
	if list[key] then
		return list[key]
	end
	local matches = {}
	for _, inside in ipairs({ false, true }) do
		for folded, info in pairs(list) do
			local at = key ~= "" and folded:find(key, 1, true)
			if at and (inside or at == 1) then
				matches[#matches + 1] = info.name
			end
		end
		if matches[1] then
			break
		end
	end
	if #matches == 1 then
		return list[Fold(matches[1])]
	end
	if #matches > 1 then
		table.sort(matches)
		return nil, matches
	end
end

-- The outdoor zone a dungeon lies in: the nearest ancestor of its map that is a zone, through any micro map.
---@param mapID integer
---@return integer?
local function ZoneOf(mapID)
	local info = C_Map.GetMapInfo(mapID)
	while info and info.parentMapID and info.parentMapID ~= 0 do
		info = C_Map.GetMapInfo(info.parentMapID)
		if info and info.mapType == Enum.UIMapType.Zone then
			return info.mapID
		end
	end
end

-- The map a zone name means: its exact name, the one zone it begins, or else the one zone it is part of, as TomTom
-- reads "barrens" as The Barrens. A dungeon or raid name means the outdoor zone holding its entrance. An error says
-- why there is none.
---@param name string
---@return integer? map, string? error
local function ZoneMap(name)
	local key = Fold(name)
	local list, caves, english = Maps()
	local info, matches = Match(list, key)
	if info then
		return info.mapID
	end
	if matches then
		return nil, string.format(L["%s could be %s."], name, table.concat(matches, ", "))
	end
	info, matches = Match(caves, key)
	if info then
		local zone = ZoneOf(info.mapID)
		if zone then
			return zone
		end
	end
	if not matches then
		info, matches = Match(english, key)
		if info then
			return info.mapID
		end
	end
	if matches then
		return nil, string.format(L["%s could be %s."], name, table.concat(matches, ", "))
	end
	return nil, string.format(L["no zone called %s."], name)
end

---@param token string?
---@return number?
local function Percent(token)
	-- "45", "45.5", "45." and ".5", as TomTom's tonumber reads them.
	local value = token and (token:match("^%d+%.?%d*$") or token:match("^%.%d+$")) and tonumber(token)
	if value and value >= 0 and value <= 100 then
		return value
	end
end

-- The map, the point on it (0-1) and the title a /way line names, or nil and why not.
---@param message string
---@return integer? map, number? x, number? y, string? title, string? error
function ns.ParseWay(message)
	-- "45.2, 61.8" and "45, 61": the separator straight after x is not a decimal one.
	message = message:gsub("(%d)[%.,]%s+(%d)", "%1 %2")
	local tokens = {}
	for token in message:gmatch("%S+") do
		tokens[#tokens + 1] = (token:gsub("(%d),(%d)", "%1.%2"))
	end
	local map, at
	local id = tokens[1] and tokens[1]:match("^#(%d+)$")
	if id then
		map, at = tonumber(id), 2
		if not (map and C_Map.GetMapInfo(map)) then
			return nil, nil, nil, nil, string.format(L["no map %s."], tokens[1])
		end
	else
		-- The zone is every word before the first two numbers.
		for index = 1, #tokens - 1 do
			if Percent(tokens[index]) and Percent(tokens[index + 1]) then
				at = index
				break
			end
		end
		if not at then
			return nil, nil, nil, nil, L["/way [zone] x y [title], with x and y from 0 to 100."]
		end
		if at > 1 then
			local err
			map, err = ZoneMap(table.concat(tokens, " ", 1, at - 1))
			if not map then
				return nil, nil, nil, nil, err
			end
		else
			map = C_Map.GetBestMapForUnit("player")
			if not map then
				return nil, nil, nil, nil, L["no journey can be planned to that spot."]
			end
		end
	end
	local x, y = Percent(tokens[at]), Percent(tokens[at + 1])
	if not (x and y) then
		return nil, nil, nil, nil, L["/way [zone] x y [title], with x and y from 0 to 100."]
	end
	local title = table.concat(tokens, " ", at + 2)
	return map, x / 100, y / 100, title ~= "" and title or nil
end

-- The map and goal a /way line started. The journey is that one only while the goal is the same, so /way reset never
-- ends a journey planned since from the map, a quest or another addon.
---@type integer?
local wayMap
---@type SPFPoint?
local wayGoal

-- Whether the journey under way is the one the last /way line started.
---@return boolean
local function WayJourney()
	return wayGoal ~= nil and ns.JourneyGoal() == wayGoal
end

-- TomTom's own /way reset: all, away, a zone, or any zone but one. The stand-in has one waypoint, the journey, so a
-- reset ends the journey /way started and never one planned since from elsewhere.
---@param text string
local function ResetWay(text)
	local action, name = text:match("^(%S*)%s*(.-)%s*$")
	action = action:lower()
	if action == "all" then
		if ns.JourneyGoal() then
			ns.PlayerClear()
		end
	elseif action == "away" then
		if WayJourney() and wayMap ~= C_Map.GetBestMapForUnit("player") then
			ns.PlayerClear()
		end
	elseif action ~= "" then
		local notThis = action == "not"
		local zone, err = ZoneMap(notThis and name or text)
		if not zone then
			ns.Print(err or L["no journey can be planned to that spot."])
			return
		end
		if WayJourney() and (wayMap == zone) ~= notThis then
			ns.PlayerClear()
		end
	else
		ns.Print(L["/way reset all, away, <zone> or not <zone>"])
	end
end

-- A /way line, from /way itself or /path way.
---@param message string
function ns.Way(message)
	local command, rest = message:match("^%s*(%S+)%s*(.-)%s*$")
	if command and command:lower() == "reset" then
		ResetWay(rest)
		return
	end
	if not ns.db.journey then
		ns.Notice(L["Journeys are off. Turn on Enable journeys in settings."])
		return
	end
	local map, x, y, title, err = ns.ParseWay(message)
	if not (map and x and y) then
		ns.Print(err or L["no journey can be planned to that spot."])
		return
	end
	if ns.JourneyToMapPoint(map, x, y, title) then
		wayMap, wayGoal = map, ns.JourneyGoal()
	end
end

-- Whether TomTom or FojjiCore has /way, or another addon has a command spelled /way. FojjiCore's Dungeon Journal
-- registers its /way in its own PLAYER_LOGIN handler, which can run after ours, so it is known by being loaded, not by
-- its command. The chat code resolves a slash command from
-- its SlashCmdList entry and the SLASH_<NAME><n> globals that entry names; a SLASH_ global alone is not a command. A
-- command the chat code has parsed moves to hash_SlashCmdList, keyed by its upper-cased word, and leaves SlashCmdList,
-- so both are read; Blizzard's tables are only read. By login every addon that loads has loaded.
---@return boolean
local function WayTaken()
	if C_AddOns and C_AddOns.IsAddOnLoaded and C_AddOns.IsAddOnLoaded("TomTom") then
		return true
	end
	if C_AddOns and C_AddOns.IsAddOnLoaded and C_AddOns.IsAddOnLoaded("FojjiCore_DungeonJournal") then
		return true
	end
	local imported = hash_SlashCmdList["/WAY"]
	if imported ~= nil and imported ~= ns.Way then
		return true
	end
	for name in pairs(SlashCmdList) do
		if type(name) == "string" and name ~= "SHORTESTPATHFOREVERWAY" then
			local index = 1
			local word = _G["SLASH_" .. name .. index]
			while word ~= nil do
				if type(word) == "string" and word:lower() == "/way" then
					return true
				end
				index = index + 1
				word = _G["SLASH_" .. name .. index]
			end
		end
	end
	return false
end

---@param claim boolean
local function Claim(claim)
	SLASH_SHORTESTPATHFOREVERWAY1 = claim and "/way" or nil
	SlashCmdList.SHORTESTPATHFOREVERWAY = claim and ns.Way or nil
end

-- /way is claimed as Shortest Path loads, ahead of addons such as Polestar that claim it at login only while it is
-- free, unless TomTom is installed and enabled, FojjiCore is loaded or an addon that loaded earlier already holds
-- /way. At login, once every addon has loaded, it is claimed again unless TomTom, FojjiCore or another addon has /way.
ns.Init(function()
	Claim(not (ns.TomTomEnabled() or WayTaken()))
	local login = CreateFrame("Frame")
	login:RegisterEvent("PLAYER_LOGIN")
	login:SetScript("OnEvent", function(self)
		self:UnregisterEvent("PLAYER_LOGIN")
		Claim(not WayTaken())
	end)
end)
