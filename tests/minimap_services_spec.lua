-- Town services on the minimap (UI/MinimapPins.lua with UI/TownServices.lua): a kind ticked in the world map's
-- filter shows on the minimap with its service art and tooltip, an unticked one hides, a filter change refreshes,
-- the minimap switch hides every pin, and only places on the player's map and in view are drawn.
local dir = arg[0]:match("^(.*)/") or "tests"
do
	local ok = os.execute("bash tools/fetch_blizzard_ui.sh")
	assert(ok == true or ok == 0, "could not fetch the pinned Blizzard UI fixture for tests/minimap_services_spec.lua")
end
local source = ""
for _, part in ipairs({ "ui_client.lua", "ui_map.lua" }) do
	local file = assert(io.open(dir .. "/" .. part))
	source = source .. file:read("*a")
	file:close()
end
assert(loadstring(source .. [==[
local layer = ShortestPathForeverMinimapPins
local function group(section, key, label, tracking)
 return { section = section, key = key, label = label, icon = tracking, tracking = tracking, npcs = {} }
end
local groups = {
 group("services", "bank", "Bank", "Banker"),
 group("services", "innkeeper", "Innkeeper", "Innkeeper"),
}
local function place(id, name, x, y, map)
 return { id = id, name = name, map = 14, x = 0.5, y = 0.5, world = { map = map or 1, x = x, y = y } }
end
-- Orgrimmar's own box (Data/Zones.lua) holds the first two; the third is a continent away on another map.
local index = {
 bank = { place(1, "Banker One", 1800, -4900), place(3, "Far Banker", 1800, -4900, 2) },
 innkeeper = { place(2, "Innkeeper Two", 1830, -4900) },
}
local state = "building"
ns.NearbyServices = {
 Request = function() end,
 State = function() return state end,
 Index = function() return index end,
 Groups = function() return groups end,
 Items = function() return nil end,
 OnReady = function() end,
 Navigate = function() return true end,
}
local function shown()
 local list = {}
 for _, pin in ipairs(layer.children or {}) do
  if pin:IsShown() then list[#list + 1] = pin end
 end
 return list
end
local function services()
 local list = {}
 for _, pin in ipairs(shown()) do
  if pin.entry.service then list[#list + 1] = pin end
 end
 return list
end
local function names()
 local list = {}
 for _, pin in ipairs(services()) do list[#list + 1] = pin.entry.service.name end
 table.sort(list)
 return table.concat(list, ",")
end

posX, posY, posZ, posMap = 1800, -4900, 0, 1
ns.db.minimapPins = true
ns.db.journey = true
ns.db.townServices = "all"
ns.RefreshMinimapPins()
assert(#services() == 0, "nothing shows while the catalogue is still building")
state = "ready"
ns.RefreshMinimapPins()
assert(names() == "Banker One,Innkeeper Two", "the ready catalogue shows the player's map only: " .. names())
local bank
for _, pin in ipairs(services()) do
 if pin.entry.service.name == "Banker One" then bank = pin end
end
assert(bank.Texture.atlas == "Banker", "the service wears the client's map icon, as on the world map")
bank.scripts.OnEnter(bank)
assert(GameTooltip:IsOwned(bank), "hovering shows a tooltip")
assert(tip[1] == "# Bank" and tip[2] == "  Banker One", "the world map's tooltip names the service")
bank.scripts.OnLeave(bank)

-- An unticked kind hides; a filter change refreshes at once.
ns.SetTownServiceGroupShown(groups[1], false)
assert(names() == "Innkeeper Two", "an unticked kind leaves the minimap: " .. names())
ns.SetTownServiceGroupShown(groups[1], true)
assert(names() == "Banker One,Innkeeper Two", "ticking it again brings it back: " .. names())

-- The town level setting applies as on the world map.
ns.db.townServices = "off"
ns.RefreshTownServices()
assert(#services() == 0, "town services off shows none on the minimap")
ns.db.townServices = "all"
ns.RefreshTownServices()

-- The rim: out of view hides.
posX = 1800 + 250
ns.RefreshMinimapPins()
assert(#services() == 0, "services beyond the minimap's reach are not drawn")
posX = 1800

-- The minimap switch.
ns.db.minimapPins = false
ns.RefreshMinimapPins()
assert(not layer:IsShown(), "the minimap switch off hides the layer")
ns.db.minimapPins = true
ns.RefreshMinimapPins()
assert(names() == "Banker One,Innkeeper Two", "and on shows them again")

-- Scale follows minimapPinScale.
ns.db.minimapPinScale = 50
ns.RefreshMinimapPins()
assert(bank:GetWidth() == 8, "minimap icon size scales service pins")
ns.db.minimapPinScale = 100
ns.RefreshMinimapPins()

-- Profession trainers and profession-supply vendors under Only my professions: forgetting a profession while the
-- minimap still holds its cached entries (before a rebuild, or when SKILL_LINES_CHANGED fires) must not crash
-- Art.GroupArt with a nil group, and SKILL_LINES_CHANGED must drop the forgotten trainer from the minimap.
do
	local realProfessions, realProfessionInfo = GetProfessions, GetProfessionInfo
	local hasCooking = true
	GetProfessions = function()
		return hasCooking and 1 or nil
	end
	GetProfessionInfo = function()
		return "Cooking", 1, 1, 1, 1, 1, 185
	end
	local cookingGroup = {
		section = "trainers",
		key = "profession:185",
		skill = 185,
		label = "Cooking",
		icon = "Profession",
		tracking = "worldquest-icon-cooking",
		npcs = {},
	}
	local oldGroups, oldIndex = groups, index
	groups = { oldGroups[1], oldGroups[2], cookingGroup }
	index = {
		bank = oldIndex.bank,
		innkeeper = oldIndex.innkeeper,
		["profession:185"] = { place(99, "Chef Trainer", 1800, -4900) },
	}
	ns.db.onlyMyProfessions = true
	-- Start out of view so the trainer is cached in MinimapPins' byMap without having been painted yet.
	posX = 1800 + 250
	ns.RefreshTownServices()
	-- Now forget Cooking without refreshing first, then walk into range: Acquire paints the cached entry.
	hasCooking = false
	posX = 1800
	layer.scripts.OnEvent(layer, "MINIMAP_UPDATE_ZOOM")
	local trainer
	for _, pin in ipairs(services()) do
		if pin.entry.service.name == "Chef Trainer" then
			trainer = pin
		end
	end
	assert(trainer and trainer.Texture.atlas == "worldquest-icon-cooking", "cached minimap entry keeps its paired icon")
	trainer.scripts.OnEnter(trainer)
	assert(tip[1] == "# Cooking", "and its tooltip still renders cleanly before refresh")
	trainer.scripts.OnLeave(trainer)
	-- Firing SKILL_LINES_CHANGED refreshes town services and removes the forgotten trainer from the minimap.
	fireEvent("SKILL_LINES_CHANGED")
	assert(not names():find("Chef Trainer", 1, true), "SKILL_LINES_CHANGED drops the forgotten profession trainer")
	-- Learning Cooking again brings it back on SKILL_LINES_CHANGED.
	hasCooking = true
	fireEvent("SKILL_LINES_CHANGED")
	assert(names():find("Chef Trainer", 1, true), "SKILL_LINES_CHANGED restores a newly learned profession trainer")
	-- A world map redraw between forgetting a profession and SKILL_LINES_CHANGED must not swallow the minimap refresh.
	hasCooking = false
	mapID = 14
	setMapShown(true)
	assert(names():find("Chef Trainer", 1, true), "map redraw alone leaves cached minimap entries until the event")
	fireEvent("SKILL_LINES_CHANGED")
	assert(
		not names():find("Chef Trainer", 1, true),
		"SKILL_LINES_CHANGED still drops the forgotten trainer from the minimap after a map redraw"
	)
	setMapShown(false)

	ns.db.onlyMyProfessions = false
	groups, index = oldGroups, oldIndex
	GetProfessions, GetProfessionInfo = realProfessions, realProfessionInfo
	ns.RefreshTownServices()
end

-- Budget: a big catalogue (a continent's worth of NPCs) stays cheap to redraw, as only the player's map is read.
local many = {}
for i = 1, 4000 do
 local x, y = 1800 + (i % 80) * 40 - 1600, -4900 + math.floor(i / 80) * 40 - 1000
 many[i] = place(100 + i, "Banker " .. i, x, y, i % 4 == 0 and 1 or 2)
end
index = { bank = many, innkeeper = {} }
local steps = 0
local built = ns.TownServicesBuild(index, groups, function() steps = steps + 1 end)
assert(#built == #many and steps >= 2 * #many, "a prepared build pauses after every place and every entry: " .. steps)
ns.RefreshMinimapPins()
local start = os.clock()
for i = 1, 600 do
 posX = 1800 + i * 0.5
 ns.RefreshMinimapPins()
end
local per = (os.clock() - start) * 1000 / 600
print(string.format("minimap_services_spec: %.3f ms per rebuild and redraw with 4000 services", per))
assert(per < 3, "a service-heavy minimap redraw stays inside the 3 ms frame budget")
ns.HideMinimapPins()
assert(#errors == 0, table.concat(errors, "\n"))
print("minimap_services_spec: ok")
]==]))()
