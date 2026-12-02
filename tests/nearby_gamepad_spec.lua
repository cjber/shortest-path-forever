-- Under the gamepad interface Nearby services opens its own panel, but only on a map the player already has open:
-- the addon never opens the world map from its code, and the game's own menus stay the game's.
local h = dofile("tests/nearby_spec.lua")
local env = h.env
h.setGamepad(true)
local opens, entries = h.getMapOpens(), h.getMenuEntries()
env.selectedTab = nil
env.SlashCmdList.SPFNEAR("")
assert(
	h.getMapOpens() == opens and h.getMenuEntries() == entries and env.selectedTab == nil,
	"no map, menu or panel opened by us under the gamepad interface with the map closed"
)
env.WorldMapFrame = {
	IsShown = function()
		return true
	end,
}
env.SlashCmdList.SPFNEAR("")
assert(env.selectedTab == "services", "over an open map the services panel opens")
assert(h.getMapOpens() == opens and h.getMenuEntries() == entries, "and still no map or game menu of ours opens")
h.setGamepad(false)
env.WorldMapFrame = nil
print(
	"nearby: installed QuestieDB contract, sliced loading, faction/class/profession grouping, "
		.. "real map-menu callbacks, UI-coordinate dispatch and gamepad opening: ok"
)
