-- The shipped data names lifts, the Deeprun Tram and portals in English; a journey reads them in the player's
-- language, and a pier by its town as the flight map names it. A Korean client stands in for any translated one.
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns, env = driver.ns, driver.env
env.GetLocale = function()
	return "koKR"
end
driver.load("Locales/koKR.lua")
env.ForeverCore.Register = function()
	return ns.core
end
local locate, zoneMap = ns.Locate, ns.ZoneMap
driver.load("Core/Core.lua")
ns.Locate, ns.ZoneMap = locate, zoneMap
ns.Docks, ns.Routes = {}, {}
driver.load("Data/Transports.lua")

local function equal(actual, expected, what)
	assert(actual == expected, string.format("%s: %q, expected %q", what, tostring(actual), tostring(expected)))
end

-- Tram stations and lift landings: the site and the stop, each translated.
local ironforge, bottom
for id, dock in pairs(ns.Docks) do
	if dock.site == "Deeprun Tram" and dock.name == "Ironforge" then
		ironforge = id
	elseif dock.site == "Undercity, south lift" and dock.name == "Bottom" then
		bottom = id
	end
end
equal(ns.DockTitle(ironforge), "깊은굴 지하철, 아이언포지", "a tram station's walking title")
equal(ns.DockLabel(ironforge), "아이언포지", "a tram's destination")
equal(ns.DockTitle(bottom), "언더시티 남쪽 승강기, 아래", "a lift landing's walking title")
equal(ns.DockLabel(bottom), "아래", "a lift's destination")

-- A shipped portal by its own name at the door and by where it leads on the far side; another addon's portal
-- keeps the name that addon gave it.
local passage = { name = "Passage to Deeprun Tram (Stormwind)" }
equal(
	ns.PlaceLabel({ kind = "portal", label = passage.name }),
	"깊은굴 지하철 통로 (스톰윈드)",
	"a passage's door"
)
equal(
	ns.PlaceLabel({ kind = "portal", label = ns.Planner.PortalDestination(passage) }),
	"깊은굴 지하철 (스톰윈드)",
	"where a passage leads"
)
equal(
	ns.PlaceLabel({ kind = "portal", label = ns.Planner.PortalDestination({ name = "Passage to Ironforge" }) }),
	"아이언포지",
	"a passage into a capital"
)
-- "Top" is also a lift landing's phrase.
assert(ns.L["Top"] ~= "Top", "the collision this covers")
equal(ns.PlaceLabel({ kind = "portal", label = "Top", custom = true }), "Top", "a provider's portal")

-- Every name the data ships is a phrase the Korean file translates.
for _, dock in pairs(ns.Docks) do
	for _, name in ipairs({ dock.site or false, dock.site and dock.name or false }) do
		if name then
			assert(ns.L[name] ~= name, "koKR names " .. name)
		end
	end
end
driver.load("Data/Portals.lua")
for _, portal in ipairs(ns.Portals) do
	assert(ns.L[portal.name] ~= portal.name, "koKR names " .. portal.name)
	local destination = ns.Planner.PortalDestination(portal)
	assert(ns.L[destination] ~= destination, "koKR names " .. destination)
end

-- A pier is named by the nearest flight point's town: the shipped English one until a flight map has named it,
-- then the client's, whose zone follows in brackets (Korean) or after a full-width comma (Chinese).
ns.Canvas = { PinMixin = {} }
local init, dockKind, mixins = ns.Init, ns.DockKind, env.CreateFromMixins
ns.Init = function() end
env.CreateFromMixins = function()
	return {}
end
driver.load("UI/Map.lua")
ns.Init, env.CreateFromMixins = init, mixins
ns.Docks = { [1] = { map = 0, x = 0, y = 0 } }
ns.DockKind = function()
	return "boat"
end
ns.TaxiNodes = {
	[7] = { map = 0, x = 30, y = 40, name = "Menethil Harbor, Wetlands" },
	[8] = { map = 1, x = 0, y = 0, name = "Ratchet, The Barrens" },
}
ns.charDB = { taxiNames = {} }
local english = ns.DockPierName(1)
assert(english:find("^Menethil Harbor %S"), "the shipped name before any flight map: " .. english)
ns.charDB.taxiNames[7] = "메네실 항구 (저습지)"
local named = ns.DockPierName(1)
local pier = english:sub(#"Menethil Harbor " + 1)
equal(named, "메네실 항구 " .. pier, "the flight map's town, once it has named it")
ns.charDB.taxiNames[7] = "米奈希尔港，湿地"
equal(ns.DockPierName(1), "米奈希尔港 " .. pier, "a Chinese client's town")
ns.charDB.taxiNames[7] = "乱风岗 ，千针石林"
equal(ns.DockPierName(1), "乱风岗 " .. pier, "a Chinese client's town with a space before the comma")
ns.charDB = nil
equal(ns.DockPierName(1), english, "no saved names yet")

-- Booty Bay's second pier stands nearest the Horde's flight master; an Alliance flight map names only its own.
ns.Docks, ns.TaxiNodes, ns.Routes = {}, {}, {}
driver.load("Data/Taxi.lua")
driver.load("Data/Routes.lua")
ns.charDB = { taxiNames = { [19] = "무법항 (가시덤불 골짜기)" } }
equal(ns.DockPierName(2):match("^%S+"), "무법항", "a pier named by the player's own flight master")
ns.charDB = { taxiNames = { [18] = "무법항 (가시덤불 골짜기)" } }
equal(ns.DockPierName(2):match("^%S+"), "무법항", "the other faction's player reads the same town")
ns.DockKind = dockKind

print("place_names_spec: ok")
