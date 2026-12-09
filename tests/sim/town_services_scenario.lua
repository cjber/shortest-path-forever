-- luacheck: read globals scenario ADDON
local ForeverCore = dofile("tests/forever_core.lua")
-- The world map's town services: service pins in a capital, a group pin wearing the addon's market stall with every
-- service in its tooltip, the Shift-click journey, a zoom re-cluster, the four levels of detail, and combat and the
-- gamepad interface over the layer. The services themselves come from a ready Nearby list here, with a projection
-- into the simulator's Elwynn and Stormwind maps.
scenario(
	"town services draw, split, hover and survive combat and the gamepad interface",
	{ addons = ForeverCore.addons() },
	function(sim)
		local player = sim.world.player
		player.faction, player.race, player.raceFile = "Alliance", "Human", "Human"
		player.map, player.x, player.y = 1429, 0.42, 0.65
		player.worldX, player.worldY, player.instance = -9449, 64, 0
		sim.world.maps[947] = { name = "Azeroth", mapType = 1 }
		sim.world.maps[1415] = { name = "Eastern Kingdoms", parent = 947, mapType = 2 }
		sim.world.maps[1429] = { name = "Elwynn Forest", parent = 1415, mapType = 3 }
		sim.world.maps[1453] = { name = "Stormwind City", parent = 1415, mapType = 3 }
		-- A world point on any map asked for, in the simulator's own map geometry.
		sim.impl["C_Map.GetMapPosFromWorldPos"] = function(_, vector, override)
			local x, y = vector:GetXY()
			return override or 1429,
				{
					GetXY = function()
						return (x + 12000) / 6000, (y + 3000) / 6000
					end,
				}
		end
		sim:login()
		local ns
		for _, entry in ipairs(sim.loader.addons) do
			if entry.name == ADDON then
				ns = entry.ns
			end
		end
		assert(ns, "full addon namespace loaded")

		-- A ready Nearby list: two services inside Stormwind, and a food seller in Elwynn outside it. The groups carry
		-- the client's tracking atlases the map pins wear.
		local function group(section, key, label, tracking)
			return { section = section, key = key, label = label, icon = tracking, tracking = tracking, npcs = {} }
		end
		local groups = {
			group("services", "bank", "Bank", "Banker"),
			group("services", "innkeeper", "Innkeeper", "Innkeeper"),
			group("vendors", "food", "Food", "Food"),
		}
		local function place(id, name, x, y)
			return {
				id = id,
				name = name,
				map = 1429,
				x = 0.5,
				y = 0.5,
				world = { map = 0, x = x, y = y },
			}
		end
		local index = {
			bank = { place(1, "Banker One", -8500, 800) },
			innkeeper = { place(2, "Innkeeper Two", -8440, 860) },
			food = { place(3, "Food Three", -9449, 64) },
		}
		local navigated
		local requests = 0
		ns.NearbyServices = {
			Request = function()
				requests = requests + 1
			end,
			State = function()
				return "ready"
			end,
			Index = function()
				return index
			end,
			Groups = function()
				return groups
			end,
			OnReady = function() end,
			Navigate = function(key, spot)
				navigated = { key = key, spot = spot }
				return true
			end,
		}

		sim:openWorldMap(1429)
		sim:input(function()
			ns.db.townServices = "all"
			-- The vendor kinds start hidden (#978); this player shows food to see the outlying seller.
			ns.db.townServiceFood = true
			ns.RefreshTownServices()
		end)
		sim:advance(0.2)
		assert(requests > 0, "the visible town-services layer requests the catalogue")
		local pins = ns.Canvas.Pools(sim.G.WorldMapFrame).ShortestPathForeverServicePinTemplate
		assert(pins:GetNumActive() == 2, "the capital's grouped services and the outlying seller are drawn")
		local groupPin
		for _, pin in ipairs(pins.active) do
			if #pin.cluster.services > 1 then
				groupPin = pin
			end
		end
		assert(groupPin, "two overlapping services share one pin")
		assert(
			groupPin.Texture:GetTexture() == "Interface\\AddOns\\ShortestPathForever\\media\\TownGroup",
			"the group pin wears the addon's market stall"
		)
		assert(groupPin.Texture:GetAtlas() == nil, "no service's atlas or a town mark on a group pin")
		sim:hover(groupPin)
		sim:advance(0.2)
		sim:leave()
		sim:input(function()
			ns.Canvas.Click(groupPin, "LeftButton")
		end)
		assert(navigated and navigated.key == "bank", "a click plans a journey to the group's service")

		-- A zoom re-clusters the pins; combat defers the redraw and the regen event brings it back.
		sim:zoomMap(2)
		sim:input(function()
			ns.RefreshTownServices()
		end)
		sim:advance(0.2)
		sim:setGamepad(true)
		sim:gamepadNavigate()
		sim:hover(pins.active[1])
		sim:advance(0.2)
		sim:leave()
		sim:enterCombat()
		sim:advance(0.5)
		sim:input(function()
			ns.RefreshTownServices()
		end)
		sim:leaveCombat()
		sim:advance(0.5)
		sim:gamepadNavigate()

		-- Every map atlas the pins wear is in the client's own atlas table.
		local wears = {}
		for _, list in ipairs({ ns.NearbyGroups.vendors, ns.NearbyGroups.services }) do
			for _, entry in ipairs(list) do
				if entry.art then
					assert(ns.Art.File(entry.art), entry.art .. " is the addon's own map art")
				else
					wears[#wears + 1] = entry.tracking
				end
			end
		end
		for _, map in ipairs({ ns.NearbyGroups.roles, ns.NearbyGroups.professions }) do
			for _, tracking in pairs(map) do
				wears[#wears + 1] = tracking
			end
		end
		for _, tracking in ipairs(wears) do
			assert(sim:global("C_Texture").GetAtlasInfo(tracking), tracking .. " is an atlas the client has")
		end

		local smithing = ns.NearbyGroups.professions[164]
		groups[3] = group("trainers", "profession:164", "Blacksmithing", smithing)
		groups[3].iconFile = ns.ProfessionIcons[164]
		index = { bank = index.bank, innkeeper = index.innkeeper }
		index["profession:164"] = { place(4, "Smith", -9449, 64) }
		groups[4] = group("trainers", "weapon", "Weapon master", "Class")
		index.weapon = { place(5, "Weapon teacher", -10000, 500) }
		sim:input(function()
			ns.RefreshTownServices()
		end)
		sim:advance(0.2)
		local foundIcon, foundWeapon
		for _, pin in ipairs(pins.active) do
			assert(pin.Texture:GetTexture() ~= ns.ProfessionIcons[164], "no pin wears the Nearby row's file icon")
			if pin.Texture:GetAtlas() == smithing then
				foundIcon = true
			end
			for _, point in ipairs(pin.cluster.services) do
				if point.entry.id == 5 then
					foundWeapon = true
				end
			end
		end
		assert(foundIcon and foundWeapon, "the blacksmithing mark and the weapon master are drawn")

		-- A permanent cooking fire has no client mark: its pin wears the addon's own campfire (#1542).
		local cooking = group("services", "cooking", "Cooking fire", nil)
		cooking.art = "CookingFire"
		groups[5] = cooking
		-- A new index table, so the layer rebuilds its entries: it reuses the one it built last.
		index = {
			bank = index.bank,
			innkeeper = index.innkeeper,
			["profession:164"] = index["profession:164"],
			weapon = index.weapon,
			cooking = { place(6, "Campfire", -11000, -2000) },
		}
		-- Cooking fires start hidden, so the player ticks them in the map's filter first.
		sim:input(function()
			ns.SetTownServiceGroupShown(cooking, true)
			ns.RefreshTownServices()
		end)
		sim:advance(0.2)
		local fireFile = ns.Art.File("CookingFire")
		local foundFire, foundFireAtlas
		for _, pin in ipairs(pins.active) do
			for _, point in ipairs(pin.cluster.services) do
				if point.entry.id == 6 then
					foundFire = pin.Texture:GetTexture() == fireFile
					foundFireAtlas = pin.Texture:GetAtlas()
				end
			end
		end
		assert(foundFire, "the cooking fire pin wears the addon's own campfire art")
		assert(foundFireAtlas == nil, "and no client atlas, so it never borrows another service's mark")

		sim:input(function()
			ns.SetTownServiceGroupShown(groups[4], false)
		end)
		sim:advance(0.2)
		for _, pin in ipairs(pins.active) do
			for _, point in ipairs(pin.cluster.services) do
				assert(point.entry.id ~= 5, "weapon master filter removes its map pin")
			end
		end

		-- Capitals only: the outlying seller goes, the capital keeps its icon.
		sim:input(function()
			ns.db.townServices = "capitals"
			ns.RefreshMap()
		end)
		sim:advance(0.2)
		assert(pins:GetNumActive() >= 1, "the capital keeps its services")
		sim:input(function()
			ns.db.townServices = "off"
			ns.RefreshMap()
		end)
		sim:advance(0.2)
		assert(pins:GetNumActive() == 0, "off draws nothing")
		sim:setGamepad(false)
		sim:closeWorldMap()
		sim:expectNoErrors(ADDON)
		sim:expectNoGamepadTaint(ADDON)
	end
)
