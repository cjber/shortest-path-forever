-- The route's painters against the client fixture: strokes land on pooled lines, a core over its outline, and stops
-- at one place share a button. The geometry itself is tests/strokes_spec.lua's.
local dir = arg[0]:match("^(.*)/") or "tests"
local source = ""
for _, part in ipairs({ "ui_client.lua", "ui_map.lua" }) do
	local file = assert(io.open(dir .. "/" .. part))
	source = source .. file:read("*a")
	file:close()
	if part == "ui_client.lua" then
		source = source
			.. [[
_G.FarmHud = stubframe()
FarmHud:Hide()
FarmHud.cluster = stubframe()
FarmHud.cluster:SetSize(500, 500)
FarmHud.cluster.scale = 1.5
function FarmHud:UpdateForeignAddOns(enabled)
 self:SetShown(enabled)
end
]]
	end
end
assert(loadstring(source .. [[
setMapShown(true)
posX, posY, posMap, facing = 0, 0, 1, 0
mapID, zoom = 1414, 1
ns.db.mapRoutes = true
refreshMap()
ns.db.flightPinScale = 50
local flightPin = ns.Canvas.Pools(WorldMapFrame).ShortestPathForeverFlightPinTemplate:Acquire({
 nodeID = 32, name = "Stormwind", position = CreateVector2D(0.5, 0.5),
 faction = Enum.FlightPathFaction.Alliance, atlasName = "taxinode_alliance",
})
assert(flightPin.startScale == 0.5 and flightPin.endScale == 0.6, "flight icons use the selected scale")
assert(flightPin.Texture.atlas == "taxinode_alliance" and not flightPin.Texture.desaturated,
 "a known point is in colour")
local undiscovered = ns.Canvas.Pools(WorldMapFrame).ShortestPathForeverFlightPinTemplate:Acquire({
 nodeID = 2, name = "Southshore", position = CreateVector2D(0.4, 0.4), isUndiscovered = true,
 faction = Enum.FlightPathFaction.Alliance, atlasName = "taxinode_alliance",
})
assert(undiscovered.Texture.atlas == "taxinode_alliance" and undiscovered.Texture.desaturated,
 "an undiscovered point is its side's boot in grey, never the green that reads as known (#1725)")
ns.Canvas.Pools(WorldMapFrame).ShortestPathForeverFlightPinTemplate:Release(undiscovered)
ns.db.journeyKey = "alt"
flightPin:OnMouseEnter()
assert(table.concat(tip, "\n"):find("Alt-click to plan a journey here", 1, true),
 "on the continent map, the flight icon passes clicks through to the map")
flightPin:OnMouseLeave()
mapID = 30
flightPin:OnMouseEnter()
assert(table.concat(tip, "\n"):find("Alt-click to plan a journey to this flight master", 1, true),
 "the flight master tooltip names the selected key and the destination")
flightPin:OnMouseLeave()
ns.db.journeyKey = "shift"
mapID = 1414
-- The journey key's right-click on a flight icon is the map report gesture; a plain right-click is the icon's own.
clickPin(flightPin, "RightButton")
assert(context["Mark: road missing here"] and not context["Flight path known"], "the journey key opens the report menu")
shiftDown = false
clickPin(flightPin, "RightButton")
shiftDown = true
local knownToggle = assert(context["Flight path known"], "right-click opens the flight ownership menu")
local wasKnown = knownToggle.get() == true
knownToggle.click()
assert(ns.KnownTaxiNodes()[flightPin.poiInfo.nodeID] == (not wasKnown or nil),
 "the menu changes persisted flight ownership")
local api = ShortestPathForever.API
local lineTemplate, goalTemplate = "ShortestPathForeverRoutePinTemplate", "ShortestPathForeverGoalPinTemplate"
local DOT = "Interface\\AddOns\\ShortestPathForever\\media\\Dot"

local clicked = assert(ns.WorldPoint(1414, 0.52, 0.5))
clicked.label = "Flight master"
ns.StartJourney(clicked)
settle()
-- A journey to a clicked flight point wears the full goal pin standing on it, not a speck at its corner, and sits
-- under the client's quest marks so a "?" beside the flight point stays in sight (#1079).
local clickedPin = active[goalTemplate][1]
assert(clickedPin.Texture.anchor[1] == "BOTTOM" and clickedPin.Texture.anchor[3] == "CENTER",
 "a clicked icon's goal pin stands on its point")
assert(clickedPin.Texture.width == 29 and clickedPin.Texture.height == 29 and not clickedPin.Texture.hidden,
 "a clicked icon's goal pin is full size")
assert(clickedPin.levelType == "PIN_FRAME_LEVEL_ENCOUNTER", "a lone destination stands under the client's quest marks")
ns.ClearJourney()
ns.StartJourney(assert(ns.WorldPoint(1414, 0.53, 0.5)))
settle()
local reused = active[goalTemplate][1].Texture
assert(reused.anchor[1] == "BOTTOM" and reused.anchor[3] == "CENTER" and reused.width == 29 and reused.height == 29,
 "a reused pin restores full size, standing on its point at the goal")
ns.ClearJourney()

-- A stop above or below the terrain wears the map's floor arrow at the pin's upper right, and its tooltip says which.
-- A stop on the ground wears neither; a pin whose stops disagree wears no arrow.
do
 local ground = ns.PathGrid.ground
 ns.PathGrid.ground = function(_, _, _, z)
  if z == 60 then
   return "up"
  elseif z == -60 then
   return "down"
  end
 end
 assert(api.NavigateRoute("Test", { { map = 1414, x = 0.56, y = 0.5, title = "Tower", z = 60 } }))
 settle()
 local high = active[goalTemplate][1]
 assert(not high.Arrow.hidden and high.Arrow.atlas == "poi-door-arrow-up", "a stop above the ground wears the up arrow")
 assert(high.Arrow.anchor[1] == "TOPRIGHT" and high.Arrow.anchor[3] == "TOPRIGHT", "at the pin's upper right")
-- Outward from the corner, as the action badge is from the lower right, so the arrow never covers the stop number.
assert(high.Arrow.anchor[4] > 0 and high.Arrow.anchor[5] > 0, "the arrow stands outside the pin's upper right corner")
 high.scripts.OnEnter(high)
 assert(tip[2] == "  Above ground level" and tipColors[2] == HIGHLIGHT_FONT_COLOR,
  "the stop above the ground says so under its label")
 high.scripts.OnLeave(high)
 assert(api.NavigateRoute("Test", { { map = 1414, x = 0.56, y = 0.5, title = "City", z = -60 } }))
 settle()
 local low = active[goalTemplate][1]
 assert(
  not low.Arrow.hidden and low.Arrow.atlas == "poi-door-arrow-down",
  "a stop below the ground wears the down arrow"
 )
 low.scripts.OnEnter(low)
 assert(tip[2] == "  Below ground level" and tipColors[2] == HIGHLIGHT_FONT_COLOR,
  "the stop below the ground says so under its label")
 low.scripts.OnLeave(low)
 assert(api.NavigateRoute("Test", { { map = 1414, x = 0.56, y = 0.5, title = "Ground", z = -1 } }))
 settle()
 local flat = active[goalTemplate][1]
 assert(flat.Arrow.hidden, "a stop on the ground wears no arrow")
 flat.scripts.OnEnter(flat)
 assert(tip[2] ~= "  Above ground level" and tip[2] ~= "  Below ground level", "and says neither")
 flat.scripts.OnLeave(flat)
 assert(
  api.NavigateRoute("Test", {
   { map = 1414, x = 0.56, y = 0.5, title = "Tower", z = 60 },
   { map = 1414, x = 0.56, y = 0.5, title = "City", z = -60 },
  })
 )
 settle()
 local mixed = active[goalTemplate][1]
 assert(mixed.Arrow.hidden, "a pin whose stops disagree wears no arrow")
 ns.PathGrid.ground = ground
 ns.ClearJourney()
end

-- Stop 3 goes back to stop 1's place: one button, the first visit's number, both titles and the later detail.
assert(api.NavigateRoute("Test", {
 {map=1414,x=0.51,y=0.5,title="Quest giver"},
 {map=1414,x=0.55,y=0.5,title="Camp"},
 {map=1414,x=0.51,y=0.5,title="Quest giver",tooltip="Quest detail"},
}))
settle()
local rings = active[goalTemplate]
assert(#rings == 2, "the place visited twice shares one button")
assert(not rings[1].Texture.hidden and rings[1].Texture.texture == ns.NumberFile(1) and rings[1].Texture.width == 24,
 "the first stop's gold numbered marker")
assert(rings[1].Button.hidden and rings[1].Disc.hidden, "no quest button under a numbered marker")
assert(rawget(rings[1], "Count") == nil, "shared stop keeps its number without corner text")
assert(rings[1].stopLabels[1] == "Quest giver" and rings[1].stopLabels[2] == "Quest giver")
assert(rings[1].stopNumbers[1] == 1 and rings[1].stopNumbers[2] == 3 and rings[1].stopCount == 3)
assert(#rings[1].stopDetails[1] == 0 and rings[1].stopDetails[2][1] == "Quest detail",
 "shared stop keeps a later detail with its own stop when the lead has none")
assert(rings[2].Texture.alpha == ns.LaterAlpha and rings[2].Disc.alpha == nil, "a later stop's marker dims")

-- The world map draws the legs after the current stop, faded, until the player turns them off. The stop pins and
-- the leg being walked stay either way.
local function routeLegs()
 local _, index = ns.JourneyStops()
 local paths = active[lineTemplate][1] and active[lineTemplate][1].paths or {}
 local later, current = 0, 0
 for _, path in ipairs(paths) do
  if path.stop == index then
   current = current + 1
  else
   later = later + 1
  end
 end
 return later, current
end
local later, current = routeLegs()
assert(later > 0 and current > 0, "a journey of several stops draws the later legs after the current one by default")
local stopPins = #active[goalTemplate]
ns.db.laterLegs = false
ns.RefreshJourneyPreview()
local laterOff, currentOff = routeLegs()
assert(laterOff == 0 and currentOff == current, "with the later legs off, only the leg being walked is drawn")
assert(#active[goalTemplate] == stopPins, "the stop pins stay with the later legs off")
ns.db.laterLegs = true
ns.RefreshJourneyPreview()
assert(routeLegs() == later, "turning the later legs back on draws them again")

-- The line redraws every half second while you move; the button under the pointer stays, hovered, so its
-- right-click to clear is heard. A rebuilt button lost its hover and press, and the click with them.
local hoveredRing = rings[1]
hoveredRing.scripts.OnEnter(hoveredRing)
assert(hoveredRing.highlighted and GameTooltip.owner == hoveredRing, "the pointer is on the first stop")
ns.RefreshJourneyPreview()
assert(active[goalTemplate][1] == hoveredRing and hoveredRing.shown ~= false, "a redraw keeps the stop's button")
assert(hoveredRing.highlighted and GameTooltip.owner == hoveredRing, "and its hover, tooltip and all")
hoveredRing.scripts.OnLeave(hoveredRing)

-- Each breadcrumb lands on a pooled pair of centred textures (outline under core) so zoom transitions and overlay
-- maps keep round dots instead of stretching Line endpoints.
local function painted(owner, label)
	local scale = owner:GetEffectiveScale()
	local paint = owner.paint
	assert(owner.used == paint.sprite.n and paint.line.n == 0, label .. ": breadcrumbs paint as centred textures")
	for i = 1, #paint.sprite.core do
		local sprite, under = paint.sprite.core[i], paint.sprite.under[i]
  assert(sprite.shown == (i <= owner.used) and under.shown == sprite.shown, label .. ": only the strokes in use show")
  if sprite.shown then
   assert(sprite.parent == owner.strokeLayer and under.parent == owner.strokeLayer)
   assert(sprite.layer == "ARTWORK" and sprite.sublevel == 0 and under.layer == "ARTWORK" and under.sublevel == -1)
   assert(sprite.width == sprite.height and under.width == under.height, label .. ": breadcrumbs are square textures")
   assert(math.abs(under.width - sprite.width - 2 / scale) < 1e-9, label .. ": a pixel of outline each side")
   assert(sprite.anchor[1] == "CENTER" and under.anchor[1] == "CENTER", label .. ": centred on the dot point")
   assert(under.alpha == sprite.alpha * 0.5, label .. ": the outline at half the core's strength")
   assert(sprite.texture == DOT and under.texture == DOT, label .. ": a walk's breadcrumbs wear the dot texture")
   assert(sprite.color[1] == 1 and sprite.color[2] == 0.82 and under.color[1] == 0.04, label .. ": gold on dark")
  end
 end
end
local pin, mini = active[lineTemplate][1], ShortestPathForeverMinimapRoute
painted(pin, "world map")
painted(mini, "minimap")
assert(pin.used > 0 and mini.used > 0)
local mapSize, minimapSize = pin.paint.sprite.core[1].width, mini.paint.sprite.core[1].width
local goalWidth = mini.Goal:GetWidth()
ns.db.minimapRouteScale = 50
ns.RefreshRouteLines()
pin = active[lineTemplate][1]
assert(mini.paint.sprite.core[1].width == minimapSize / 2, "changing size repaints the minimap breadcrumbs")
assert(pin.paint.sprite.core[1].width == mapSize, "the world map's breadcrumbs keep their size")
assert(not mini.Goal.hidden and mini.Goal:GetWidth() == goalWidth, "the minimap goal keeps its size")
ns.db.minimapRouteScale = nil
ns.RefreshRouteLines()
assert(mini.paint.sprite.core[1].width == minimapSize, "an older save without the setting uses the default")
for _, size in ipairs({ false, "bad", 0 / 0 }) do
 ns.db.minimapRouteScale = size
 ns.RefreshRouteLines()
 assert(mini.paint.sprite.core[1].width == minimapSize, "invalid saved sizes fall back to the default")
end
for _, size in ipairs({ { 0, 0.25 }, { 300, 1 } }) do
 ns.db.minimapRouteScale = size[1]
 ns.RefreshRouteLines()
 assert(mini.paint.sprite.core[1].width == minimapSize * size[2], "saved sizes stay within the slider range")
end
ns.db.minimapRouteScale = nil
ns.RefreshRouteLines()
-- Each surface's walking line has its own switch. Off draws no dots there; the other surface keeps its own, and
-- the goal ring stays, so only the line goes.
local function linesOn(owner)
	local count = 0
	for i = 1, owner.used do
		if owner.paint.sprite.core[i].shown then
			count = count + 1
		end
	end
	return count
end
assert(ns.db.mapLine == true and ns.db.minimapLine == true, "both walking lines start on")
ns.db.mapLine = false
ns.RefreshRouteLines()
assert(#(active[lineTemplate] or {}) == 0, "the world map's switch off draws no route there")
assert(linesOn(mini) > 0, "the minimap keeps drawing its own")
assert(not mini.Goal.hidden, "the minimap's destination ring stays")
ns.db.mapLine, ns.db.minimapLine = true, false
ns.RefreshRouteLines()
pin = active[lineTemplate][1]
assert(linesOn(pin) > 0, "the world map keeps drawing its own")
assert(linesOn(mini) == 0, "the minimap's switch off draws no route there")
assert(not mini.Goal.hidden, "the minimap's destination ring stays with its line off")
ns.db.minimapLine = true
ns.RefreshRouteLines()
pin = active[lineTemplate][1]
assert(linesOn(pin) > 0 and linesOn(mini) > 0, "turning them back on draws both lines again")
-- The route is laid out only around the view and its margin: a long walk at a zoom where all of it would be hundreds
-- of dots keeps a viewful, in the places the whole walk has them. A drag inside the margin keeps them; past it redraws.
local savedZoom = zoom
zoom = 40
viewRect.left, viewRect.right, viewRect.top, viewRect.bottom = 0, 1, 0, 1
pin:Draw()
local whole = pin.used
viewRect.left, viewRect.right, viewRect.top, viewRect.bottom = 0.52, 0.525, 0.49, 0.51
pin:Draw()
local kept = pin.used
assert(whole > 200 and kept > 0 and kept < 200, "only the view's dots are laid out: " .. kept .. " of " .. whole)
for i = 1, kept do
 local x = pin.paint.sprite.core[i].anchor[4]
 assert(x >= 0.5175 * canvas:GetWidth() and x <= 0.5275 * canvas:GetWidth(), "every dot inside the view's margin")
end
-- A zoom asks on every frame it runs; the redraw waits for the next tenth of a second.
pin:OnCanvasScaleChanged()
assert(pin.scripts.OnUpdate and pin.used == kept, "a zoom waits")
pin.scripts.OnUpdate(pin, 0.05)
assert(pin.scripts.OnUpdate and pin.used == kept, "not before a tenth of a second")
pin.scripts.OnUpdate(pin, 0.06)
assert(not pin.scripts.OnUpdate, "one redraw, then it rests")
-- A drag inside the margin needs nothing; one past it redraws where the view went.
local drawn = pin.paint.sprite.core[1].anchor[4]
viewRect.left, viewRect.right = 0.522, 0.523
pin:OnViewMoved()
assert(pin.paint.sprite.core[1].anchor[4] == drawn, "a drag inside the margin keeps the drawing")
viewRect.left, viewRect.right, viewRect.top, viewRect.bottom = 0.54, 0.545, 0.49, 0.51
pin:OnViewMoved()
assert(pin.paint.sprite.core[1].anchor[4] > 0.535 * canvas:GetWidth(), "a drag past it redraws at the view")
-- Put the whole route back in the pool for the checks after this one.
viewRect.left, viewRect.right, viewRect.top, viewRect.bottom = 0, 1, 0, 1
pin:Draw()
zoom = savedZoom
-- A shorter route hides the pairs it no longer needs and creates none: on the map its few dots fall under the stop.
local longest, created = pin.used, textureCreations
assert(api.NavigateRoute("Test", {{map=1414,x=0.5,y=0.4976,title="Near"}}))
settle()
pin = active[lineTemplate][1]
assert(
	pin.used < longest and #pin.paint.sprite.core == longest and textureCreations == created,
	"pairs are pooled, not recreated"
)
painted(pin, "shorter route")
painted(mini, "shorter route on the minimap")
-- Every redraw after that leaves the spare pairs alone: they are already hidden.
do
	local hides, restore = 0, {}
	for _, pool in ipairs({ pin.paint.line, pin.paint.sprite }) do
		for _, regions in ipairs({ pool.core, pool.under }) do
			for _, region in ipairs(regions) do
				local hide = region.Hide
				restore[region] = hide
				region.Hide = function(...)
					hides = hides + 1
					return hide(...)
				end
			end
		end
	end
	pin:Draw()
	assert(hides == 0, "a redraw hides only what the last one showed: " .. hides)
	for region, hide in pairs(restore) do
		region.Hide = hide
	end
end
assert(mini.used > 0, "the minimap still leads to the stop")
-- Standing still, the minimap drops its every-frame redraw after a second; moving, turning or zooming wakes it.
for _ = 1, 12 do
 if mini.scripts.OnUpdate then mini.scripts.OnUpdate(mini, 0.1) end
end
assert(mini.scripts.OnUpdate == nil, "a still minimap rests")
mini.scripts.OnEvent(mini, "PLAYER_STARTED_MOVING")
assert(mini.scripts.OnUpdate, "moving wakes it")
for _ = 1, 8 do
 mini.scripts.OnUpdate(mini, 0.1)
end
assert(mini.scripts.OnUpdate, "not before a second has passed")
for _ = 1, 4 do
 if mini.scripts.OnUpdate then mini.scripts.OnUpdate(mini, 0.1) end
end
assert(mini.scripts.OnUpdate == nil and mini.ticker, "resting, with the poll running")
mini.ticker.fn()
assert(mini.scripts.OnUpdate == nil, "a poll that finds nothing new leaves it resting")
mini.lastX = nil -- as if a mouse turn or a boat had moved the minimap with no event
mini.ticker.fn()
assert(mini.scripts.OnUpdate, "a poll that finds a change wakes it")
-- The minimap marks the stop where the strokes' geometry puts it: 60 yards north of the player in a 200-yard view.
assert(not mini.Goal.hidden and mini.Goal.anchor[2] == mini and mini.Goal.anchor[4] == 0, "the stop, straight ahead")
assert(math.abs(mini.Goal.anchor[5] - 30) < 1e-9, "three tenths of the way to the rim")
-- FarmHud moves direct minimap children to a placeholder before notifying route addons.
local home = mini:GetParent()
assert(home:GetParent() == Minimap, "FarmHud can move the outer frame without wrapping the route's methods")
local dummy = stubframe()
for _, size in ipairs({500, 400}) do
 home:SetParent(dummy)
 FarmHud.cluster:SetSize(size, size)
 FarmHud:UpdateForeignAddOns(true)
 assert(mini:GetParent() == FarmHud.cluster and mini:GetEffectiveScale() == 1.5, "the route inherits HUD scale")
 assert(mini.Goal.parent == mini and math.abs(mini.Goal.anchor[5] - size * 0.15) < 1e-9, "goal follows HUD radius")
 assert(mini.used > 0 and mini.lastWidth == size, "the route redraws on the HUD while stationary")
 home:SetParent(Minimap)
 FarmHud:UpdateForeignAddOns(false)
 assert(mini:GetParent() == home and mini.lastWidth == 200 and mini:GetEffectiveScale() == 1, "normal map restored")
end
assert(api.Cancel("Test"))

-- Boat and zeppelin routes are drawn while a dock is hovered, and only that dock's.
assert(not active.ShortestPathForeverTransportPinTemplate[1], "no transport route is drawn until a dock is hovered")
local boats = {}
for id, route in pairs(ns.Routes) do
 if route.kind == "boat" and ns.RouteShown(route) then boats[#boats + 1] = id end
end
table.sort(boats)
local dock = {}
local boat = boats[1]
ns.HoverTransportRoutes(dock, { [boat] = true })
local transport = active.ShortestPathForeverTransportPinTemplate[1]
assert(#transport.paths == #ns.Routes[boat].stops, "the hovered dock's route draws a leg from each of its docks")
assert(not transport.strokeLayer, "without the journey's pulse")
ns.HoverTransportRoutes({}, nil)
assert(active.ShortestPathForeverTransportPinTemplate[1], "another dock's leave keeps them")
ns.HoverTransportRoutes(dock, nil)
assert(not active.ShortestPathForeverTransportPinTemplate[1], "and they go when the pointer leaves")
assert(transport.used == 0 and not transport.paint.line.core[1].shown, "so the next dock hovered never shows them")

-- Opening or turning a map is spread over frames: the layers take turns and the journey's line is painted a piece at a
-- time, and neither shows until it is whole.
do
	posX, posY, posMap = 0, 0, 1
	mapID, zoom = 1414, 1
	assert(api.NavigateRoute("Spread", { { map = 1414, x = 0.7, y = 0.7, title = "Far" } }))
	settle()
	local view = ns.Canvas.Watch(WorldMapFrame)
	local line = active[lineTemplate][1]
	local whole = line.used
	assert(whole > 32 and not line.nextStroke, "with time to spare the line is whole at once")
	cpuPerRead = 2
	setMapShown(false)
	setMapShown(true)
	assert(view.nextLayer and view.host.alpha == 0, "the layers still waiting keep the marks unseen")
	assert(#ForeverMapMarkers.ShortestPathForever(WorldMapFrame) == 0, "and unlisted for other addons")
	local frames = 1
	while view.nextLayer do
		mapTick()
		frames = frames + 1
	end
	assert(frames > 2 and view.host.alpha == 1, "the marks show once every layer has drawn")
	line = active[lineTemplate][1]
	assert(line.nextStroke, "the line is not whole in the frame it starts")
	frames = 0
	while line.nextStroke do
		line.scripts.OnUpdate(line, 0.016)
		frames = frames + 1
	end
	assert(frames > 1 and line.used == whole and not line.scripts.OnUpdate, "it is whole some frames later, then rests")
	assert(line.paint.sprite.n + line.paint.line.n == whole, "every stroke lands in its pool")
	for index, stroke in ipairs(line.paint.sprite.core) do
		assert(stroke.shown == (index <= line.paint.sprite.n), "only the sprites in use show")
	end
	for index, stroke in ipairs(line.paint.line.core) do
		assert(stroke.shown == (index <= line.paint.line.n), "only the lines in use show")
	end

	-- Another route painted over several frames is unseen until it is whole, so it is never beside the one before; the
	-- same route, its start walked, stays in view.
	local legPoints = ns.Planner.LegPoints
	ns.Planner.LegPoints = function(leg)
		return leg.walkPoints
	end
	local function leg(mode, side)
		local points = {}
		for i = 1, 60 do
			points[i] = { map = 1, x = i * 100, y = i % 2 * 100 + side }
		end
		return { mode = mode, walkPoints = points }
	end
	local function show(shownLeg, budget)
		cpuPerRead = budget
		ns.SetJourneyRoute({ map = 1, x = 6000, y = 0 }, { legs = { shownLeg } })
		line = active[lineTemplate][1]
	end
	local function finish()
		while line.nextStroke do
			line.scripts.OnUpdate(line, 0.016)
		end
		assert(line.strokeLayer:IsShown(), "a whole line shows")
	end
	local flight, walkLeg = leg("boat", 0), leg("walk", 900)
	show(flight, 0)
	finish()
	assert(line.paint.line.n > 8 and line.paint.sprite.n == 0)
	show(walkLeg, 2)
	assert(line.nextStroke and not line.strokeLayer:IsShown(), "a new route never shows beside the old one")
	finish()
	for _, pair in ipairs(line.paint.line.core) do
		assert(not pair.shown, "and none of the old one is left")
	end
	local ahead = leg("walk", 900)
	table.remove(ahead.walkPoints, 1)
	table.remove(ahead.walkPoints, 1)
	show(ahead, 2)
	assert(line.nextStroke and line.strokeLayer:IsShown(), "the same route stays in view as you walk it")
	finish()
	show(leg("walk", 300), 2)
	assert(line.nextStroke and not line.strokeLayer:IsShown(), "another walk to the same end is another route")
	finish()
	local function at(x, y)
		return { map = 1, x = x, y = y }
	end
	show({ mode = "walk", walkPoints = { at(0, 0), at(3000, 3000), at(6000, 0) } }, 2)
	finish()
	show({ mode = "walk", walkPoints = { at(0, 0), at(6000, 0) } }, 2)
	assert(line.nextStroke and not line.strokeLayer:IsShown(), "a detour replaced by the direct walk is another route")
	finish()
	show(leg("walk", 300), 2)
	finish()
	local moved = leg("walk", 300)
	moved.walkPoints[1].x = 130
	show(moved, 2)
	assert(line.nextStroke and line.strokeLayer:IsShown(), "a corpse run whose start moves with you never blinks")
	finish()
	cpuPerRead = 2
	ns.Planner.LegPoints = legPoints

	-- Once the client has agreed with a map's corners, its points are placed without asking it again.
	local ask, asked = C_Map.GetMapPosFromWorldPos, 0
	C_Map.GetMapPosFromWorldPos = function(...)
		asked = asked + 1
		return ask(...)
	end
	line:Draw()
	C_Map.GetMapPosFromWorldPos = ask
	assert(asked == 0, "a drawn map's points are not projected one by one")

	-- A zoom in the middle of a paint waits for it, then redraws.
	line:Draw()
	line:OnCanvasScaleChanged()
	assert(line.nextStroke and line.elapsed == 0, "the zoom leaves the paint going")
	for _ = 1, 200 do
		if line.scripts.OnUpdate then
			line.scripts.OnUpdate(line, 0.016)
		end
	end
	assert(not (line.nextStroke or line.elapsed or line.scripts.OnUpdate), "both the paint and the redraw end")

	-- Another map's line is never seen on this one.
	line.drawMap = 0
	line:Draw()
	assert(not line.strokeLayer:IsShown(), "a line for another map waits unseen")
	line:PaintNext(math.huge)
	assert(line.strokeLayer:IsShown(), "and shows whole")
	cpuPerRead = 0
	assert(api.Cancel("Spread"))
end

-- The walking line's colour is a preset: repainting reaches both painters without replanning the journey.
posX, posY, posMap = 0, 0, 1414
assert(api.NavigateRoute("Colour", { { map = 1414, x = 0.02, y = 0.02, title = "Colour" } }))
settle()
local cyan
for _, choice in ipairs(ns.RouteColors) do
 if choice.key == "cyan" then cyan = choice.color end
end
ns.SetRouteColor("cyan")
settle()
local red, green, blue = cyan:GetRGBA()
for _, owner in ipairs({ active[lineTemplate][1], mini }) do
 assert(owner.used > 0, "the route still has strokes")
 for i = 1, owner.used do
  local colour = owner.paint.sprite.core[i].color
  assert(colour[1] == red and colour[2] == green and colour[3] == blue, "the walking line wears the chosen colour")
 end
end
assert(api.Cancel("Colour"))
ns.SetRouteColor("gold")

-- Hovering a stop shows the quest's own area, as the game's "..." pin did before the stop replaced it (#859).
do
	local highlighted, clears = nil, 0
	WorldMapFrame.SetHighlightedQuestID = function(_, questID)
		highlighted = questID
	end
	WorldMapFrame.ClearHighlightedQuestID = function()
		highlighted, clears = nil, clears + 1
	end
	assert(api.NavigateRoute("Test", {
		{ map = 1414, x = 0.51, y = 0.5, title = "Quest giver", questID = 4242 },
		{ map = 1414, x = 0.55, y = 0.5, title = "Hand-in", handins = { 4243 } },
	}))
	settle()
	local questPin, handinPin = active[goalTemplate][1], active[goalTemplate][2]
	assert(questPin and handinPin, "both stops are drawn")
	assert(questPin.stopQuests[1] == 4242, "the pin carries the stop's first quest")
	questPin.scripts.OnEnter(questPin)
	assert(highlighted == 4242, "hovering a stop highlights its quest's area")
	questPin.scripts.OnLeave(questPin)
	assert(highlighted == nil and clears == 1, "leaving clears the area again")
	handinPin.scripts.OnEnter(handinPin)
	assert(highlighted == 4243, "a hand-in stop highlights the quest handed in there")
	-- The journey can end under the pointer, and its area goes with the pin.
	assert(api.Cancel("Test"))
	assert(highlighted == nil and clears == 2, "releasing the hovered pin clears the area")

	-- The gamepad interface takes no map Lua from the addon (#158).
	local gamepad = ns.GamepadUI
	assert(api.NavigateRoute("Test", { { map = 1414, x = 0.51, y = 0.5, title = "Quest giver", questID = 4242 } }))
	settle()
	local gamepadPin = active[goalTemplate][1]
	ns.GamepadUI = function()
		return true
	end
	gamepadPin.scripts.OnEnter(gamepadPin)
	assert(highlighted == nil and clears == 2, "under the gamepad interface nothing is highlighted")
	gamepadPin.scripts.OnLeave(gamepadPin)
	assert(highlighted == nil and clears == 2, "and nothing is cleared")
	ns.GamepadUI = gamepad
	assert(api.Cancel("Test"))

	-- A stop that names no quest has nothing to show.
	assert(api.NavigateRoute("Test", { { map = 1414, x = 0.51, y = 0.5, title = "Plain" } }))
	settle()
	local plainPin = active[goalTemplate][1]
	assert(plainPin.stopQuests == nil, "a stop with no quest carries none")
	plainPin.scripts.OnEnter(plainPin)
	plainPin.scripts.OnLeave(plainPin)
	assert(highlighted == nil and clears == 2, "hovering a stop with no quest highlights nothing")
	assert(api.Cancel("Test"))
	WorldMapFrame.SetHighlightedQuestID, WorldMapFrame.ClearHighlightedQuestID = nil, nil
end

-- Jump and passage crosses paint as centred Textures (one horizontal bar, one vertical), not Lines.
do
	posX, posY, posMap = 0, 0, 1
	assert(api.NavigateRoute("Mark", { { map = 1414, x = 0.51, y = 0.5, title = "Mark" } }))
	settle()
	local markPin = active[lineTemplate][1]
	local pts = markPin.paths[1].points
	markPin.paths = { { mode = "passage", points = { pts[#pts] } } }
	markPin:Draw()
	assert(markPin.used == 2 and markPin.paint.sprite.n == 2 and markPin.paint.line.n == 0, "cross mark uses sprite pool")
	local h, v = markPin.paint.sprite.core[1], markPin.paint.sprite.core[2]
	assert(h.anchor[1] == "CENTER" and v.anchor[1] == "CENTER", "cross bars anchor at their centre")
	assert(h.texture == "Interface\\Buttons\\WHITE8X8" and v.texture == h.texture, "cross bars use a solid texture")
	assert(h.width > h.height and v.height > v.width, "one horizontal bar and one vertical bar")
	assert(api.Cancel("Mark"))
end

assert(#errors == 0, table.concat(errors, "\n"))
print("route_ui: shared stop button, pooled stroke pairs, minimap stop mark and hovered transport routes ok")
]]))()
