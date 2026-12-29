-- luacheck: read globals scenario ADDON
local Contract = dofile("tests/questiedb_fake.lua")
local ForeverCore = dofile("tests/forever_core.lua")
-- The world map's filter menu (MENU_WORLD_MAP_TRACKING) carries three of our modifiers: the map filters (UI/Map.lua),
-- the Nearby services submenu (UI/Nearby.lua, also on MENU_MINIMAP_TRACKING) and the town services levels
-- (UI/TownServices.lua). #161 reports a client assertion
-- (ldebug.c:747) on opening it. This opens the real menu again and again, in and out of combat, with the mouse and
-- the gamepad interface, and checks that every entry the menu holds is well formed: text that is a plain string,
-- selection getters that answer a boolean, filters that toggle and toggle back, and a Nearby service that starts
-- its journey and closes the menu. The ldebug.c assertion itself is a client check the simulator cannot raise.
--
-- Under the gamepad interface the client takes every menu it shows into the gamepad focus in the same call, and a
-- menu built with entries from an addon is tainted by that addon, so its next protected call is refused (#645). The
-- addon therefore leaves the game's menus to the game while the interface is on: the gamepad rounds below expect
-- none of our entries, and the mouse rounds after them expect them all back (#161's A/B in miniature).
-- They come first because a menu the mouse has built with our entries leaves the client's own dropdown fields
-- tainted, which no addon can clear; the interface switching on after one may still cost a single refused call
-- (cjber/skillup-forever#454 carries the same limit).

local FILTERS = {
	{ key = "mapFlightMasters", label = "Flight Masters" },
	{ key = "mapRoutes", label = "Boat and Zeppelin Routes" },
	{ key = "pins", label = "Boats & Zeppelins" },
	{ key = "transit", label = "Lifts & Tram" },
	{ key = "portals", label = "Portals" },
	{ key = "otherFaction", label = "Other Faction's Routes" },
}

-- QuestieDB services with fixture positions in Elwynn. The neutral auctioneer is closer than the Alliance one.
local function FakeQuestieDB()
	local npcs = {
		[1] = { "Innkeeper Farley", nil, { [12] = { { 43.7, 65.8 } } }, "AH", 128 },
		[2] = { "Ariena Stormfeather", nil, { [12] = { { 41.0, 64.0 } } }, "A", 8 },
		[3] = { "Brother Wilhelm", "Paladin Trainer", { [12] = { { 41.1, 66.0 } } }, "A", 16 },
		[8719] = { "Auctioneer Fitch", nil, { [12] = { { 47, 65 } } }, "A", 4096 },
		[8661] = { "Auctioneer Beardo", nil, { [12] = { { 43, 65 } } }, "AH", 4096 },
	}
	return {
		Enum = {
			npcFlags = {
				VENDOR = 4,
				TRAINER = 16,
				REPAIR = 16384,
				INNKEEPER = 128,
				BANKER = 256,
				AUCTIONEER = 4096,
				FLIGHT_MASTER = 8,
				STABLEMASTER = 8192,
			},
		},
		Support = {
			Get = function()
				return { private = { areaIdToUiMapId = "return {[12]=1429}", subZoneToParentZone = "return {}" } }
			end,
		},
		Npc = {
			GetAllIds = function()
				return { 1, 2, 3, 8719, 8661 }
			end,
			GetAll = function(id, fields)
				local row = npcs[id]
				if not row then
					return nil
				end
				local at = { name = 1, subName = 2, spawns = 3, friendlyToFaction = 4, npcFlags = 5 }
				local values = {}
				for _, field in ipairs(fields) do
					values[#values + 1] = row[at[field]]
				end
				values.n = #values
				return values
			end,
		},
	}
end

-- A logged-in Elwynn Forest client whose first visible map indexes QuestieDB's services.
local function Login(sim, saved)
	local G = sim.G
	local player = sim.world.player
	player.faction, player.race, player.raceFile = "Alliance", "Human", "Human"
	player.map, player.x, player.y = 1429, 0.42, 0.65
	player.worldX, player.worldY, player.instance = -9449, 64, 0
	sim.world.maps[947] = { name = "Azeroth", mapType = 1 }
	sim.world.maps[1415] = { name = "Eastern Kingdoms", parent = 947, mapType = 2 }
	sim.world.maps[1429] = { name = "Elwynn Forest", parent = 1415, mapType = 3 }
	-- The client's SetToDefaults clears a region's anchors, which Blizzard_Menu's texture pool relies on; the
	-- simulator's keeps them, so a reused checkbox texture reports a false anchor loop (cjber/forever-core#100).
	for _, methods in pairs(sim.widgets.methods) do
		local setToDefaults = methods.SetToDefaults
		if setToDefaults and methods.ClearAllPoints then
			methods.SetToDefaults = function(region)
				region:ClearAllPoints()
				return setToDefaults(region)
			end
		end
	end
	G.GetLibQuestieDB = Contract(FakeQuestieDB())
	-- QuestieDB's zone tables are Lua source that Nearby loads in an empty environment. The simulator's loadstring
	-- instruments the chunk with a global marker that environment lacks (cjber/forever-core#99), so load these
	-- data chunks plainly, as the client does.
	local addonLoadstring = G.loadstring
	G.loadstring = function(code, name)
		if type(code) == "string" and code:match("^return {") then
			return loadstring(code, name)
		end
		return addonLoadstring(code, name)
	end
	sim:login({ savedVariables = saved })
	local ns
	for _, entry in ipairs(sim.loader.addons) do
		if entry.name == ADDON then
			ns = entry.ns
		end
	end
	assert(ns, "full addon namespace loaded")
	-- Login stays lazy; the visible map requests the index, sliced per frame out of combat.
	sim:advance(1)
	assert(ns.NearbyServices.State() == "idle", "login leaves the services index idle")
	sim:openWorldMap(1429)
	sim:advance(1)
	assert(ns.NearbyServices.State() == "ready", "the services index is ready: " .. tostring(ns.NearbyServices.State()))
	sim:closeWorldMap()
	return ns
end

scenario("Nearby services picks each auction house separately", { addons = ForeverCore.addons() }, function(sim)
	local ns = Login(sim)
	sim:openWorldMap(1429)
	sim:input(function()
		sim.G.SlashCmdList.SPFNEAR("")
	end)
	sim:advance(0.1)
	local rows = {}
	for _, row in ipairs(sim.widgets.byType.Button) do
		if row.Filter and row.Label and row.group and row:IsVisible() then
			rows[row.Label:GetText()] = row
		end
	end
	local faction = assert(rows["Faction auction house"], "the faction auction house has its own row")
	local neutral = assert(rows["Neutral auction house"], "the neutral auction house has its own row")
	sim:click(faction)
	assert(ns.JourneyGoal().npc == 8719, "the faction row goes to Fitch")
	sim:click(neutral)
	assert(ns.JourneyGoal().npc == 8661, "the neutral row goes to Beardo")
	sim:closeWorldMap()
	sim:expectNoErrors(ADDON)
end)

-- Every element of a menu description, depth first, with its parent's path.
local function Walk(G, description, path, out)
	out = out or {}
	for _, element in description:EnumerateElementDescriptions() do
		local text = G.MenuUtil.GetElementText(element)
		out[#out + 1] = { element = element, text = text, path = path or "" }
		Walk(G, element, (path or "") .. "/" .. tostring(text), out)
	end
	return out
end

-- How many top-level entries carry this text.
local function Count(entries, text)
	local count = 0
	for _, entry in ipairs(entries) do
		if entry.text == text and entry.path == "" then
			count = count + 1
		end
	end
	return count
end

scenario(
	"the world map filter menu opens cleanly with both modifiers, mouse and gamepad, in and out of combat",
	{ addons = ForeverCore.addons() },
	function(sim)
		local G = sim.G
		local ns = Login(sim)

		local navigations = 0
		local api = G.ShortestPathForever.API
		local navigate = api.NavigateRoute
		api.NavigateRoute = function(...)
			navigations = navigations + 1
			return navigate(...)
		end

		local function Readable(value)
			return not (G.issecretvalue and G.issecretvalue(value))
		end

		local function Find(entries, text, path)
			for _, entry in ipairs(entries) do
				if entry.text == text and (not path or entry.path == path) then
					return entry
				end
			end
		end

		local opens = 0
		---@param how string
		---@param ours boolean whether the gamepad interface leaves our entries in the game's menu
		local function OpenFilterMenu(how, ours)
			local button = G.WorldMapFrame.WorldMapTrackingOptionsButton
			assert(button and button:IsShown(), "the filter button shows on the open map")
			assert(not button:IsMenuOpen(), how .. ": the filter menu starts closed")
			sim:input(function()
				button:OpenMenu()
			end)
			sim:advance(0.1)
			assert(button:IsMenuOpen(), how .. ": the filter menu opens")
			opens = opens + 1
			local description = button.menuDescription
			assert(description, how .. ": the open menu has a description")
			local entries = Walk(G, description)
			for _, entry in ipairs(entries) do
				local where = how .. ": " .. entry.path .. "/" .. tostring(entry.text)
				assert(
					entry.text == nil or (type(entry.text) == "string" and Readable(entry.text)),
					where .. " has plain text"
				)
				assert(entry.text ~= "", where .. " has no empty label")
				local ok, selected = pcall(entry.element.IsSelected, entry.element)
				assert(ok, where .. " answers IsSelected: " .. tostring(selected))
				assert(
					selected == nil or type(selected) == "boolean",
					where .. " is selected or not, never " .. type(selected)
				)
			end

			if not ours then
				-- The game's own menu only: under the gamepad interface its entries are the addon's to leave alone.
				for _, filter in ipairs(FILTERS) do
					local label = ns.L[filter.label]
					assert(Count(entries, label) == 0, how .. ": " .. label .. " is left out of the gamepad's menu")
				end
				assert(
					Count(entries, ns.L["Nearby services"]) == 0,
					how .. ": Nearby services is left out of the gamepad's menu"
				)
				return entries
			end

			-- Our filters: each once, after the game's own, and each pick toggles its option and back.
			for _, filter in ipairs(FILTERS) do
				local label = ns.L[filter.label]
				local count = Count(entries, label)
				assert(count == 1, how .. ": " .. label .. " appears once, not " .. count .. " times")
				local entry = Find(entries, label, "")
				local before = ns.db[filter.key]
				assert(
					entry.element:IsSelected() == (before and true or false),
					how .. ": " .. label .. " shows its setting"
				)
				sim:input(function()
					entry.element:Pick(G.MenuInputContext.MouseButton, "LeftButton")
				end)
				assert(ns.db[filter.key] == not before, how .. ": " .. label .. " toggles its setting")
				sim:input(function()
					entry.element:Pick(G.MenuInputContext.MouseButton, "LeftButton")
				end)
				assert(ns.db[filter.key] == before, how .. ": " .. label .. " toggles back")
			end

			-- The Nearby services submenu: once, with a button per service that is here and a title for none.
			local nearby = ns.L["Nearby services"]
			local count = Count(entries, nearby)
			assert(count == 1, how .. ": Nearby services appears once, not " .. count .. " times")
			local inn = Find(entries, ns.L["Innkeeper"], "/" .. nearby)
			assert(inn, how .. ": the innkeeper is listed under Nearby services")
			return entries
		end

		local function CloseMenus()
			local button = G.WorldMapFrame.WorldMapTrackingOptionsButton
			sim:input(function()
				button:CloseMenu()
			end)
			sim:advance(0.1)
			assert(not button:IsMenuOpen(), "the filter menu closes")
		end

		local function Round(how, ours)
			sim:openWorldMap(1429)
			for _ = 1, 3 do
				OpenFilterMenu(how, ours)
				CloseMenus()
			end
			sim:closeWorldMap()
			sim:advance(0.1)
		end

		-- The gamepad interface first, on a client whose menus have never held an entry of ours: the client takes
		-- every menu it shows into the gamepad focus in the same call, and a menu built with an entry from an addon
		-- is tainted by that addon, so its next protected call is refused (#645). The addon leaves the game's menus
		-- to the game while the interface is on, so these rounds hold only the game's own entries.
		sim:setGamepad(true)
		Round("gamepad", false)
		sim:enterCombat()
		Round("gamepad, in combat", false)
		sim:leaveCombat()
		sim:advance(0.5)
		sim:openWorldMap(1429)
		OpenFilterMenu("gamepad, after combat", false)
		sim:gamepadNavigate()
		CloseMenus()
		sim:closeWorldMap()

		-- With the interface off our entries are back: every one of them is well formed and works.
		sim:setGamepad(false)
		Round("mouse", true)
		sim:enterCombat()
		Round("mouse, in combat", true)
		sim:leaveCombat()
		sim:advance(0.5)
		Round("mouse, after combat", true)

		-- A Nearby service picked from the filter menu hands the place to the journey and closes the menu. The
		-- Forever client's MenuUtil has no CloseAllMenus, which the service buttons used to call after starting it.
		sim:openWorldMap(1429)
		local entries = OpenFilterMenu("picking a service", true)
		-- The labels are read before the click: the menu opens in a client dispatch of its own, where a call into
		-- the addon's own code would taint the manager's fields the dispatch goes on to write.
		local nearbyLabel, innLabel = ns.L["Nearby services"], ns.L["Innkeeper"]
		local submenu = Find(entries, nearbyLabel, "")
		local inn = Find(entries, innLabel, "/" .. nearbyLabel)
		-- As the player does: open the submenu, then click the service in it.
		sim:input(function()
			submenu.element:ForceOpenSubmenu()
		end)
		sim:advance(0.1)
		sim:input(function()
			inn.element:Pick(G.MenuInputContext.MouseButton, "LeftButton")
		end)
		sim:advance(0.1)
		sim:expectNoErrors(ADDON)
		assert(navigations == 1, "the innkeeper button navigates once, not " .. navigations .. " times")
		assert(not G.WorldMapFrame.WorldMapTrackingOptionsButton:IsMenuOpen(), "picking a service closes the menu")
		-- The journey the responder started still draws its stop on the map, and the stop still answers the right
		-- button itself rather than passing it to the canvas: the pin and its click are not given up for the taint.
		local goalPins = ns.Canvas.Pools(G.WorldMapFrame).ShortestPathForeverGoalPinTemplate
		assert(goalPins:GetNumActive() > 0, "the picked service's stop is drawn on the map")
		local goalPin = goalPins.active[1]
		assert(goalPin.takesMouse, "the stop takes the mouse")
		assert(not goalPin:ShouldMouseButtonBePassthrough("RightButton"), "the stop keeps its right click")
		sim:input(function()
			ns.Canvas.Click(goalPin, "RightButton")
		end)
		assert(not ns.HasJourney(), "right-clicking the stop clears the journey")
		sim:closeWorldMap()
		assert(opens == 17, "opened the filter menu 17 times, not " .. opens)
		sim:expectNoErrors(ADDON)
	end
)

-- `/path menutest` leaves one of our two modifiers out of the world map filter menu from the next /reload, so the
-- owner can A/B #161 in game without editing files. Each value is a fresh client session with it saved.
for _, case in ipairs({
	{ value = "map", filters = false, nearby = true },
	{ value = "nearby", filters = true, nearby = false },
	{ value = "both", filters = false, nearby = false },
}) do
	scenario(
		"/path menutest " .. case.value .. " leaves its modifiers out of the filter menu",
		{ addons = ForeverCore.addons() },
		function(sim)
			local G = sim.G
			-- Town services on, so the open map still builds the services index with the Nearby tab left out.
			-- Minimap pins off: ticked services on the minimap read the index at login, and this checks the map's own request.
			local ns = Login(
				sim,
				{ ShortestPathForeverDB = { menuTest = case.value, townServices = "all", minimapPins = false } }
			)
			sim:openWorldMap(1429)
			local button = G.WorldMapFrame.WorldMapTrackingOptionsButton
			sim:input(function()
				button:OpenMenu()
			end)
			sim:advance(0.1)
			local entries = Walk(G, button.menuDescription)
			local filters = Count(entries, ns.L["Flight Masters"])
			local nearby = Count(entries, ns.L["Nearby services"])
			assert(filters == (case.filters and 1 or 0), case.value .. ": map filters listed " .. filters .. " times")
			assert(nearby == (case.nearby and 1 or 0), case.value .. ": Nearby services listed " .. nearby .. " times")
			sim:input(function()
				button:CloseMenu()
			end)
			sim:closeWorldMap()

			-- The command itself: back to off, which a /reload would apply; an unknown value changes nothing.
			sim:input(function()
				G.SlashCmdList.SHORTESTPATHFOREVER("menutest off")
			end)
			assert(ns.db.menuTest == nil, "menutest off clears the test")
			sim:input(function()
				G.SlashCmdList.SHORTESTPATHFOREVER("menutest everything")
			end)
			assert(ns.db.menuTest == nil, "an unknown value changes nothing")
			sim:expectNoErrors(ADDON)
		end
	)
end
