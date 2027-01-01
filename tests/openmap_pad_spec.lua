-- OpenMap's controller view (OpenMapAPI version 7): with the gamepad interface up, OpenMap draws the stitched world
-- on a canvas of its own over Blizzard's see-through map. Our pins and route line move onto that canvas, so they draw
-- with it rather than on the map underneath (#1700).
local source = ""
for _, part in ipairs({ "tests/ui_client.lua", "tests/ui_map.lua" }) do
	local file = assert(io.open(part))
	source = source .. file:read("*a")
	file:close()
end
assert(loadstring(source .. [[
local padParent = CreateFrame("Frame")
padParent:SetSize(2000, 1200)
local padCanvas = CreateFrame("Frame")
padCanvas:SetParent(padParent)
padCanvas:SetSize(2000, 1200)
padCanvas:SetScale(1)
padCanvas.GetFrameLevel = function()
	return 0
end
_G.OpenMapAPI = {
	major = 1,
	version = 7,
	IsStitched = function()
		return false
	end,
	Showing = function()
		return "pad"
	end,
	GetPadMap = function()
		return padCanvas, 947, 0.5, 0.5, 1
	end,
	WorldFromMap = function(uiMap, x, y)
		if uiMap == 1414 then
			return x, y
		end
	end,
}
mapID, zoom = 1414, 1
posX, posY, posMap, facing = 0, 0, 1, 0
setMapShown(true)
ns.db.journey = true
local view = ns.Canvas.Watch(WorldMapFrame)
assert(view.canvas == padCanvas, "the view draws on OpenMap's controller canvas")
assert(view.host.parent == padCanvas, "the addon's frames moved under the controller canvas")
assert(view.pad and ns.OpenMapAddon.Wide(), "the view knows the controller map runs past the host map")

assert(ShortestPathForever.API.NavigateRoute("Test", {
	{ map = 1414, x = 0.9, y = 0.9, title = "Quarry" },
}))
settle()
local line = active.ShortestPathForeverRoutePinTemplate[1]
assert(line and line.used > 0, "the route line draws on the controller canvas")
assert(line.parent == view.line, "the line keeps its own passive frame")
assert(
	line:GetWidth() == 2000 and line:GetHeight() == 1200 and line.drawMap == 947,
	"the route pin uses the controller canvas's size and map ID"
)
local goal = active.ShortestPathForeverGoalPinTemplate[1]
assert(goal and goal.mapX == 0.9 and goal.mapY == 0.9, "the stop pin lands on the controller canvas's point")
assert(view:Level("PIN_FRAME_LEVEL_ENCOUNTER") > 80, "a pin stands over OpenMap's controller art")

assert(ShortestPathForever.API.Cancel("Test"))
-- Stops 40 units apart on the controller view's canvas have a button each, whatever the zoom of the map hidden beneath.
assert(ShortestPathForever.API.NavigateRoute("Test", {
	{ map = 1414, x = 0.9, y = 0.9, title = "Quarry" },
	{ map = 1414, x = 0.92, y = 0.9, title = "Mill" },
}))
settle()
for _, hidden in ipairs({ 0, 1 }) do
	zoom = hidden
	ns.RefreshJourneyMapIcons()
	assert(#active.ShortestPathForeverGoalPinTemplate == 2, "stops apart share no button, hidden zoom " .. hidden)
end
padCanvas:SetScale(0.2)
mapTick()
mapTick()
assert(#active.ShortestPathForeverGoalPinTemplate == 1, "zoomed out until they overlap, they share one")
padCanvas:SetScale(1)
mapTick()
mapTick()

-- OpenMap cannot place a point: the line and its stop fall back to the same map, the controller view's own, and never
-- to the one Blizzard's map was left on.
_G.OpenMapAPI.WorldFromMap = function() end
local asked = {}
local project = ns.ProjectToMap
ns.ProjectToMap = function(point, uiMap)
	asked[uiMap] = true
	return project(point, uiMap)
end
ns.RefreshRouteLines()
mapTick()
ns.ProjectToMap = project
assert(asked[947] and not asked[1414], "the line and the stop are placed on the controller view's map")

-- The controller view closed: the frames go back under Blizzard's own map canvas.
_G.OpenMapAPI.Showing = function()
	return false
end
mapTick()
assert(view.canvas == canvas and view.host.parent == canvas, "the frames return to the map's canvas")
assert(not view.pad, "the view is the map's again")
line = active.ShortestPathForeverRoutePinTemplate[1]
assert(
	line and line:GetWidth() == canvas:GetWidth() and line:GetHeight() == canvas:GetHeight() and line.drawMap == 1414,
	"the route pin returns to the map canvas's size and map ID"
)

assert(#errors == 0, table.concat(errors, "\n"))
print("openmap_pad_spec: controller canvas drawing, stop pins over the art and the return to the map ok")
]]))()
