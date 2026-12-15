-- OpenMap's smooth zoom moves the canvas on every frame for a moment. One wheel notch must not rebuild every map
-- layer on each of those frames: the first change draws now, repeats are gathered into one once the view settles
-- (#1716).
local source = ""
for _, part in ipairs({ "tests/ui_client.lua", "tests/ui_map.lua" }) do
	local file = assert(io.open(part))
	source = source .. file:read("*a")
	file:close()
end
assert(loadstring(source .. [[
mapID, zoom = 1414, 1
posX, posY, posMap, facing = 0, 0, 1, 0
setMapShown(true)
ns.db.journey = true
local loadedAddon = C_AddOns.IsAddOnLoaded
C_AddOns.IsAddOnLoaded = function(name)
	return name == "OpenMap" or loadedAddon(name)
end
_G.OpenMapAPI = {
	major = 1,
	version = 2,
	IsStitched = function()
		return true
	end,
	CanvasFromWorldPos = function(continent, x, y)
		local _, position = C_Map.GetMapPosFromWorldPos(continent, CreateVector2D(x, y), mapID)
		return position:GetXY()
	end,
}
mapTick()
assert(ShortestPathForever.API.NavigateRoute("Test", { { map = 1414, x = 0.9, y = 0.9, title = "Far" } }))
settle()
mapTick()
mapTick()

local scales, flightRefreshes = 0, 0
local refreshFlightPins = ns.RefreshFlightPins
ns.RefreshFlightPins = function(...)
	flightRefreshes = flightRefreshes + 1
	return refreshFlightPins(...)
end
ns.Canvas.Watch(WorldMapFrame, function(_, what)
	if what == "scale" then
		scales = scales + 1
	end
end)
-- A wheel notch's smooth zoom: thirty frames, each a further step in.
local view = ns.Canvas.Watch(WorldMapFrame)
for step = 1, 30 do
	zoom = 1 + step * 0.05
	view.scale = nil
	mapTick()
end
mapTick()
assert(scales <= 2, "one animation told the layers twice at most: " .. scales)
assert(scales >= 1, "the zoom drew at least once")
assert(flightRefreshes <= 2, "flight pins refreshed twice at most: " .. flightRefreshes)
assert(not ns.Canvas.Watch(WorldMapFrame).settling, "the view settles after the animation")

-- A single step, with nothing following it, still draws now.
scales, flightRefreshes = 0, 0
zoom = 2.5
canvasScaled()
assert(scales == 1, "a single zoom step is told at once")
assert(flightRefreshes == 1, "and its flight pins redraw at once")
mapTick()
assert(scales == 1, "the frame after a single step tells nothing again")

ns.RefreshFlightPins = refreshFlightPins
assert(#errors == 0, table.concat(errors, "\n"))
print("map_zoom_refresh_spec: a smooth zoom coalesces its layer refreshes, a single step draws at once: ok")
]]))()
