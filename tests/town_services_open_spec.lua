-- What opening or zooming the world map costs UI/TownServices.lua with a full catalogue: the learned professions are
-- read once per redraw, no NPC is placed twice on one map, and a map opened again as it was redraws nothing. A change
-- of filter, profession or zoom still reaches the pins.
local dir = arg[0]:match("^(.*)/") or "tests"

-- Every spec runs the fetch: it checksums each pinned file and fetches any that is missing, so a spec started while
-- another is still fetching never reads a file that is not there yet.
do
	local ok = os.execute("bash tools/fetch_blizzard_ui.sh")
	assert(
		ok == true or ok == 0,
		"could not fetch the pinned Blizzard UI fixture for tests/town_services_open_spec.lua"
	)
end

local source = ""
for _, part in ipairs({ "ui_client.lua", "ui_map.lua" }) do
	local file = assert(io.open(dir .. "/" .. part))
	source = source .. file:read("*a")
	file:close()
end

assert(loadstring(source .. [==[
local NPCS = 1000
local goods = {}
local function group(section, key, skill)
	return { section = section, key = key, skill = skill, label = key, icon = "Food", tracking = "Food", npcs = {} }
end
local groups = {
	group("vendors", "trade"),
	group("vendors", "food"),
	group("trainers", "profession:185", 185),
	group("services", "repair"),
}
local index = {}
for at, entry in ipairs(groups) do
	local list = {}
	index[entry.key] = list
	for id = at, NPCS, at do
		list[#list + 1] = {
			id = id,
			name = "NPC " .. id,
			map = 14,
			world = { map = 1, x = (id % 40) * 2400 - 48000, y = math.floor(id / 40) * 1200 - 15000 },
		}
	end
end
ns.ItemProfessions = { [1] = { 185 } }
goods.trade = { 1 }
ns.NearbyServices = {
	Request = function() end,
	State = function()
		return "ready"
	end,
	Index = function()
		return index
	end,
	Groups = function()
		return groups
	end,
	Items = function(key)
		return goods[key]
	end,
	OnReady = function() end,
}
local info = C_Map.GetMapInfo
C_Map.GetMapInfo = function(id)
	local answer = info(id)
	if id == 1414 then
		answer.mapType = Enum.UIMapType.Zone
	end
	return answer
end

local reads, places, groupings, cooking = 0, 0, 0, true
GetProfessions = function()
	reads = reads + 1
	return cooking and 1 or nil
end
GetProfessionInfo = function()
	return "Cooking", 1, 1, 1, 1, 1, 185
end
local place, overlap = ns.MapPinPosition, ns.core.MapCanvas.OverlapGroups
ns.MapPinPosition = function(...)
	places = places + 1
	return place(...)
end
-- The docks group through the same function, so only the town layer's own points count.
ns.core.MapCanvas.OverlapGroups = function(map, points, size)
	if points[1] and (points[1].entry or points[1].services) then
		groupings = groupings + 1
	end
	return overlap(map, points, size)
end

ns.db.townServices, ns.db.onlyMyProfessions = "all", true
ns.db.townServiceKinds = { trade = true, food = true, repair = true, ["profession:185"] = true }
mapID, zoom = 1414, 0
setMapShown(true)

local function redraw()
	reads, places, groupings = 0, 0, 0
	local started = os.clock()
	canvasScaled()
	return (os.clock() - started) * 1000
end
local function shown(key)
	local count = 0
	for _, pin in ipairs(ns.Canvas.Pools(WorldMapFrame).ShortestPathForeverServicePinTemplate.active) do
		for _, point in ipairs(pin.cluster.services) do
			for _, offered in ipairs(point.entry.groups) do
				count = count + (offered.key == key and 1 or 0)
			end
		end
	end
	return count
end

ns.RefreshTownServices()
assert(shown("trade") > 0, "the catalogue draws")
local all = shown("trade")

zoom = 0.4
local zoomed = redraw()
assert(groupings > 0, "a zoom step groups the pins again")
assert(reads == 1, "a zoom step reads the professions once, not " .. reads .. " times")
assert(places == 0, "a zoom step places no NPC again, not " .. places)

local again = redraw()
assert(reads == 1 and places == 0, "the same view reads the professions once and places nothing")
assert(groupings == 0, "the same view groups nothing again")
assert(shown("trade") == all, "and keeps its pins")

-- Forgetting the profession hides its trainers and the vendors who only supply it.
cooking = false
redraw()
assert(shown("trade") < all, "a profession forgotten leaves the map at the next redraw")
cooking = true
redraw()
assert(shown("trade") == all, "and one learned comes back")

ns.SetTownServiceGroupShown(groups[1], false)
ns.SetTownServiceGroupShown(groups[2], false)
ns.SetTownServiceGroupShown(groups[4], false)
assert(shown("trade") < all, "a service switched off leaves the map at once")
ns.SetTownServiceGroupShown(groups[1], true)
ns.SetTownServiceGroupShown(groups[2], true)
ns.SetTownServiceGroupShown(groups[4], true)
assert(shown("trade") == all, "and comes back when it is switched on")

local function size()
	return ns.Canvas.Pools(WorldMapFrame).ShortestPathForeverServicePinTemplate.active[1].startScale
end
local normal = size()
ns.db.mapPinScale = 150
ns.RefreshMap()
assert(size() == normal * 1.5, "a new pin size reaches the pins at once")
ns.db.mapPinScale = nil
ns.RefreshMap()
assert(size() == normal, "and so does the old one")

setMapShown(false)
setMapShown(true)
assert(shown("trade") == all, "a map opened again shows them all")
assert(#errors == 0, table.concat(errors, "\n"))
print(("town_services_open_spec: %d NPCs, zoom step %.2f ms, same view %.2f ms ok"):format(NPCS, zoomed, again))
]==]))()
