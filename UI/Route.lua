---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end
local L = ns.L

local MapCanvas = ns.Canvas
local LINE_TEMPLATE = "ShortestPathForeverRoutePinTemplate"
local GOAL_TEMPLATE = "ShortestPathForeverGoalPinTemplate"
-- The route's painters: the world map's pin and the minimap's frame copy Strokes.lua's strokes onto pooled lines,
-- each a core over a dark outline. RouteTransports.lua's pin paints the same way.
local Strokes = ns.Strokes
local DOT_TEXTURE = "Interface\\AddOns\\ShortestPathForever\\media\\Dot"
local UNDER_ALPHA = 0.5
-- RouteTransports.lua fades its outlines with the same share.
ns.RouteUnderAlpha = UNDER_ALPHA
-- StopPin.lua's marks. On the minimap a hollow ring circles the game's own icon at a stop with a known mark.
local RING_ATLAS, STOP_SIZE = "adventureguide-ring", ns.StopSize
local MINIMAP_GOAL, MINIMAP_RING = 16, 22

-- The destination pin's share of its stock size (UI/StopPin.lua), clamped to the 50 to 100 the Settings slider
-- offers. A saved value from another client, or none at all, draws the pin as it always was.
---@return number
function ns.DestinationPinScale()
	local value = ns.db and ns.db.destinationPinSize
	if type(value) ~= "number" or value ~= value then
		return 1
	end
	return math.max(50, math.min(100, value)) / 100
end

-- A stop that is ringed (Ringed, on the minimap) shows what stands there through the ring; every other goal wears our
-- own pin, gold while Guide tracks it and bronze while the route is only planned.
---@param texture Texture
---@param ringed boolean
---@param size number
---@param active boolean?
local function SetGoalArt(texture, ringed, size, active)
	if ringed then
		ns.Art.Fit(texture, RING_ATLAS, size, size)
	else
		ns.Art.Icon(texture, ns.GoalPinFile(active), size)
	end
end
-- How strongly the goal's mark shows when it waits on the minimap's rim, off its face.
local EDGE_ALPHA = 0.6
local COLORS = {
	walk = NORMAL_FONT_COLOR,
	flight = CreateColor(0.2, 1, 0.35),
	boat = CreateColor(0, 0.75, 1),
	zeppelin = CreateColor(1, 0.35, 0.1),
	lift = ORANGE_FONT_COLOR,
	tram = ORANGE_FONT_COLOR,
	portal = CreateColor(0.85, 0.35, 1),
	passage = CreateColor(0.85, 0.35, 1),
	teleport = CreateColor(0.85, 0.35, 1),
}
-- The walking route line's presets. Each is bright enough for the dark outline to keep it readable on parchment and
-- the minimap, and gold is the client's own marker gold, so a fresh install draws what it always did.
---@class SPFRouteColorChoice
---@field key string
---@field label string
---@field color ColorMixin
---@type SPFRouteColorChoice[]
local ROUTE_COLORS = {
	{ key = "gold", label = L["Gold"], color = NORMAL_FONT_COLOR },
	{ key = "white", label = L["White"], color = CreateColor(1, 1, 1) },
	{ key = "cyan", label = L["Cyan"], color = CreateColor(0.2, 0.9, 1) },
	{ key = "green", label = L["Green"], color = CreateColor(0.3, 1, 0.35) },
	{ key = "magenta", label = L["Magenta"], color = CreateColor(1, 0.35, 1) },
}
ns.RouteColors = ROUTE_COLORS
---@type table<string, ColorMixin>
local routeColorByKey = {}
for _, choice in ipairs(ROUTE_COLORS) do
	routeColorByKey[choice.key] = choice.color
end
local provider, goal, paths, worldPaths, stops, stopIndex
-- Whether the journey is a tour of many close stops (NavigateRoute's tourLine).
local function Tour()
	local stop = goal and (goal.stop or goal)
	return stop ~= nil and stop.tourLine == true
end
-- Addon textures draw over the minimap's own icons, so a stop with a known mark (a "?", a flight master) and every
-- stop of a tour of close stops (often a herb or vein to be seen) is only circled there.
local function Ringed()
	return goal ~= nil and (goal.look ~= nil or Tour())
end
-- The route's pools on the world map (UI/Canvas.lua), made at load.
---@type SPFCanvasPool, SPFCanvasPool
local linePins, goalPins
-- The journey's strokes are painted as soon as they are made, so the map pin and the minimap share one buffer.
local journeyStrokes = Strokes.New()
-- A surface with its line switched off still draws its goal mark, so both share one empty path list.
local NO_PATHS = {}
---@class SPFMinimapRoute : Frame
---@field lines Line[]
---@field underlines Line[]
---@field dots boolean[]
---@field used number
---@field Goal Texture
---@field strokeLayer SPFStrokeLayer
---@field elapsed number
---@field goalRinged? boolean the goal's mark is drawn as a ring; nil until it is drawn
---@field idle number seconds the minimap has drawn nothing new
---@field usesForeverMinimapView boolean read by ForeverMinimap: this frame draws through ForeverMinimap.routeView()
---@field ticker? FunctionContainer the slow poll while the every-frame update rests
---@field lastX? number
---@field lastY? number
---@field lastMap? number
---@field lastRadius? number
---@field lastFacing? number
---@field lastWidth? number
---@field lastHeight? number
---@field lastScale? number
---@field lastSquare? boolean
---@field revision? number
---@type SPFMinimapRoute
local minimap
local geometryRevision = 0
local loading = false
-- The stops whose legs the pointer is on (UI/StopPin.lua), as a set of stop numbers.
---@type table<number, boolean>?
local hoveredStops

-- Each map's world corners: { continent, x and y at the top left, x and y at the bottom right }.
local corners = {}

local function Corners(mapID)
	if corners[mapID] == nil then
		local continent, topLeft = C_Map.GetWorldPosFromMapPos(mapID, CreateVector2D(0, 0))
		local other, bottomRight = C_Map.GetWorldPosFromMapPos(mapID, CreateVector2D(1, 1))
		corners[mapID] = false
		if continent and continent == other and topLeft and bottomRight then
			local x0, y0 = topLeft:GetXY()
			local x1, y1 = bottomRight:GetXY()
			if x0 ~= x1 and y0 ~= y1 then
				corners[mapID] = { continent, x0, y0, x1, y1 }
			end
		end
	end
	return corners[mapID]
end

-- A world point on this map, in map fractions. Under OpenMap's stitched map the point is placed on the stitched
-- canvas instead, where 0..1 is the map the map frame is on and the view carries on past it into its neighbours, so
-- the whole journey draws and not only the part of it on the host map. Otherwise lines are clipped to the map, so a
-- point past its edge still counts: the client projects only points it places on the map, and the rest follow from
-- the map's corners.
local function MapPosition(point, mapID)
	local stitchedX, stitchedY = ns.OpenMapAddon.Canvas(point)
	if stitchedX then
		return stitchedX, stitchedY
	end
	local uiMap, position = C_Map.GetMapPosFromWorldPos(point.map, CreateVector2D(point.x, point.y), mapID)
	if uiMap == mapID and position then
		return position:GetXY()
	end
	local map = Corners(mapID)
	if map and map[1] == point.map then
		-- World x runs north and y west, so the map's x follows world y and its y follows world x.
		return (point.y - map[3]) / (map[5] - map[3]), (point.x - map[2]) / (map[4] - map[2])
	end
end

-- Whether a MapPosition result is on the map as drawn: always over OpenMap's stitched map, whose view runs past the
-- host map's rectangle, and otherwise only inside it.
---@param x number?
---@param y number?
---@return boolean
local function OnMap(x, y)
	return x ~= nil and (ns.OpenMapAddon.Stitched() or (x >= 0 and x <= 1 and y >= 0 and y <= 1))
end
-- The journey's own placements, for the specs: the map's fractions, or the stitched canvas's.
ns.JourneyMapPosition = MapPosition

-- The route redraws at most this often in seconds, on the map while it zooms and on the minimap.
local REDRAW_EVERY = 0.1
-- How far past the view the journey is drawn, in views, so a drag stays drawn until it has gone that far.
local VIEW_MARGIN = 0.5
-- How many legs past the current one the world map draws on a tour (NavigateRoute's tourLine).
local TOUR_LATER_LEGS = 4

-- What Strokes.lua draws through, refilled for each drawing rather than rebuilt.
---@type SPFMapView
local mapView = {
	mapID = 0,
	position = MapPosition,
	width = 0,
	height = 0,
	scale = 1,
	zoom = 1,
	small = false,
	current = 0,
	colors = COLORS,
}
---@type SPFMinimapView
local minimapView = { width = 0, height = 0, scale = 1, goalRadius = 0, colors = COLORS }

-- Pooled lines swap between a flat colour and the dot texture only when their use changes.
local function Texture(owner, index, dot)
	if owner.dots[index] == dot then
		return
	end
	owner.dots[index] = dot
	local line, underline = owner.lines[index], owner.underlines[index]
	if dot then
		line:SetTexture(DOT_TEXTURE) -- art-ok: a route line segment, its dots along a Line
		underline:SetTexture(DOT_TEXTURE) -- art-ok: the same segment's dark underline
		underline:SetVertexColor(0.04, 0.04, 0.04)
	else
		line:SetColorTexture(1, 1, 1, 1)
		underline:SetColorTexture(0.04, 0.04, 0.04, 1)
		underline:SetVertexColor(1, 1, 1)
	end
end

local function StopPulse(layer)
	layer.animation:Stop()
	layer:SetAlpha(1)
end

local function Pulse(owner)
	local layer = owner.strokeLayer
	if not layer then
		return
	end
	if loading and owner.used > 0 and owner:IsVisible() then
		if not layer.animation:IsPlaying() then
			layer.animation:Play()
		end
	else
		StopPulse(layer)
	end
end

-- Each stroke on its own pooled pair of lines, the outline under the core; pairs left over are hidden.
---@param owner SPFRoutePin|SPFMinimapRoute
---@param strokes SPFStrokes
local function Paint(owner, strokes)
	local lines, underlines = owner.lines, owner.underlines
	for index = 1, strokes.n do
		local line, underline = lines[index], underlines[index]
		if not line then
			local layer = owner.strokeLayer or owner
			underline = layer:CreateLine(nil, "ARTWORK", nil, -1)
			underline:SetColorTexture(0.04, 0.04, 0.04, 1)
			line = layer:CreateLine(nil, "ARTWORK")
			lines[index], underlines[index] = line, underline
		end
		Texture(owner, index, strokes.dot[index])
		local x1, y1, x2, y2 = strokes.x1[index], strokes.y1[index], strokes.x2[index], strokes.y2[index]
		local ux, uy, alpha = strokes.ux[index], strokes.uy[index], strokes.alpha[index]
		underline:SetAlpha(alpha * UNDER_ALPHA)
		underline:SetThickness(strokes.under[index])
		underline:SetStartPoint("TOPLEFT", owner, x1 - ux, y1 - uy)
		underline:SetEndPoint("TOPLEFT", owner, x2 + ux, y2 + uy)
		underline:Show()
		line:SetVertexColor(strokes.color[index]:GetRGBA())
		line:SetAlpha(alpha)
		line:SetThickness(strokes.width[index])
		line:SetStartPoint("TOPLEFT", owner, x1, y1)
		line:SetEndPoint("TOPLEFT", owner, x2, y2)
		line:Show()
	end
	for index = strokes.n + 1, #lines do
		lines[index]:Hide()
		underlines[index]:Hide()
	end
	owner.used = strokes.n
	Pulse(owner)
end

-- One loading animation covers all strokes and outlines. The layer sets no show or hide script: on the map it sits
-- under the canvas, where the panel manager's own show and hide would run addon code inside the gamepad's binding
-- work (#158). The route's map listener and the minimap's own scripts pulse it and stop it instead.
local function StrokeLayer(owner)
	---@class SPFStrokeLayer : Frame
	local layer = CreateFrame("Frame", nil, owner)
	owner.strokeLayer = layer
	layer:SetAllPoints(owner)
	layer:EnableMouse(false)
	local animation = layer:CreateAnimationGroup()
	animation:SetLooping("BOUNCE")
	local alpha = animation:CreateAnimation("Alpha")
	alpha:SetFromAlpha(0.8)
	alpha:SetToAlpha(0.35)
	alpha:SetDuration(0.6)
	alpha:SetSmoothing("IN_OUT")
	layer.animation = animation
end

-- JourneyInfo's loading flag drives both the header spinner and the route, even when geometry is kept.
---@param shown boolean
function ns.RefreshJourneyPulse(shown)
	if loading == shown then
		return
	end
	loading = shown
	if linePins then
		for pin in linePins:EnumerateActive() do
			---@cast pin SPFRoutePin
			Pulse(pin)
		end
	end
	if minimap then
		Pulse(minimap)
	end
end

-- One frame the size of the canvas that grows with the terrain (no scaling limits, the pin scale ignored), holding
-- the route's strokes.
---@class SPFRoutePin : SPFCanvasPin
---@field lines Line[]
---@field underlines Line[]
---@field dots boolean[]
---@field used number
---@field paths? SPFDrawPath[]
---@field drawMap? number
---@field drawWidth? number
---@field drawHeight? number
---@field drawScale? number
---@field elapsed? number -- since a zoom asked for a redraw
---@field drawnLeft? number -- the map fractions the journey was last drawn in
---@field drawnRight? number
---@field drawnTop? number
---@field drawnBottom? number
---@field strokeLayer? SPFStrokeLayer
---@field strokes? SPFStrokes -- a pin that keeps its strokes between draws (RouteTransports.lua) has its own buffer
---@field UpdateAlpha? fun(self: SPFRoutePin)
local RoutePin = CreateFromMixins(MapCanvas.PinMixin)
ns.RoutePinMixin = RoutePin

function RoutePin:OnLoad()
	self:UseFrameLevelType("PIN_FRAME_LEVEL_QUEST_BLOB")
	self:SetIgnoreGlobalPinScale(true)
	self.lines, self.underlines, self.dots, self.used = {}, {}, {}, 0
	if self.pool.passive then
		StrokeLayer(self)
	end
end

function RoutePin:Draw()
	self:SetScript("OnUpdate", nil)
	local map = self:GetMap()
	local canvas = map:GetCanvas()
	self.drawMap, self.drawWidth, self.drawHeight, self.drawScale =
		map:GetMapID(), --[[@as number]]
		canvas:GetWidth(),
		canvas:GetHeight(),
		self:GetEffectiveScale()
	self:SetSize(canvas:GetWidth(), canvas:GetHeight())
	self:SetPosition(0.5, 0.5)
	local info = C_Map.GetMapInfo(map:GetMapID() --[[@as number]])
	local journey = self.paths == worldPaths
	mapView.mapID = map:GetMapID() --[[@as number]]
	mapView.width, mapView.height, mapView.scale = self:GetWidth(), self:GetHeight(), self:GetEffectiveScale()
	mapView.zoom = map:GetCanvasScale() --[[@as number]]
	mapView.small = info and info.mapType <= Enum.UIMapType.Continent
	mapView.stitched = ns.OpenMapAddon.Stitched()
	mapView.marks = journey and (not self.view.frozen or self.view.layer:IsShown()) and provider.stopMarks or nil
	-- The journey's own paths come first; Itinerary.lua's later hops recede, unless NavigateRoute asked for full strength.
	mapView.current = journey and not (goal and (goal.stop or goal).unfaded) and #paths or math.huge
	mapView.tour = journey and Tour()
	mapView.loop = mapView.tour and ns.JourneyStops and select(3, ns.JourneyStops()) ~= nil or false
	mapView.highlight = journey and hoveredStops or nil
	-- A journey's dots run every few pixels whatever the zoom: only those near the view are drawn. Lines of other
	-- pins (RouteTransports.lua) are short and do not follow the view.
	mapView.clipLeft, mapView.clipRight, mapView.clipTop, mapView.clipBottom = nil, nil, nil, nil
	local left, right, top, bottom = MapCanvas.ViewRect(map)
	if journey and left then
		local marginX, marginY = (right - left) * VIEW_MARGIN, (bottom - top) * VIEW_MARGIN
		mapView.clipLeft, mapView.clipRight = left - marginX, right + marginX
		mapView.clipTop, mapView.clipBottom = top - marginY, bottom + marginY
	end
	self.drawnLeft, self.drawnRight, self.drawnTop, self.drawnBottom =
		mapView.clipLeft, mapView.clipRight, mapView.clipTop, mapView.clipBottom
	local strokes = self.strokes or journeyStrokes
	Strokes.Map(strokes, self.paths, mapView)
	Paint(self, strokes)
	if self.strokes then
		self:UpdateAlpha()
	end
end

function RoutePin:OnReleased()
	self:SetScript("OnUpdate", nil)
	if self.strokeLayer then
		StopPulse(self.strokeLayer)
	end
	-- Released journey pins must not keep the last route alive through the pool.
	self.paths = nil
end

---@param geometry SPFDrawPath[]
function RoutePin:OnAcquired(geometry)
	local same = self.strokes and self.paths and #self.paths == #geometry
	if same then
		for i, path in ipairs(geometry) do
			if self.paths[i] ~= path then
				same = false
				break
			end
		end
	end
	self.paths = geometry
	local map, canvas = self:GetMap(), self:GetMap():GetCanvas()
	local width, height, scale = canvas:GetWidth(), canvas:GetHeight(), self:GetEffectiveScale()
	if
		same
		and self.drawMap == map:GetMapID()
		and self.drawWidth == width
		and self.drawHeight == height
		and self.drawScale == scale
	then
		-- The pool clears anchors on release, even when the strokes remain reusable.
		self:SetPosition(0.5, 0.5)
		self:UpdateAlpha()
		return
	end
	self:Draw()
end

---@param self SPFRoutePin
---@param elapsed number
local function RedrawWhenDue(self, elapsed)
	self.elapsed = (self.elapsed or 0) + elapsed
	if self.elapsed >= REDRAW_EVERY then
		self:Draw()
	end
end

-- A zoom asks on every frame it runs. The canvas already scales the strokes, so a redraw only puts their widths and
-- the dots' spacing back on screen, and it can wait.
function RoutePin:OnCanvasScaleChanged()
	if not self:GetScript("OnUpdate") then
		self.elapsed = 0
		self:SetScript("OnUpdate", RedrawWhenDue)
	end
end

-- The view left what was drawn around it.
function RoutePin:OnViewMoved()
	if not self.drawnLeft then
		return
	end
	local left, right, top, bottom = MapCanvas.ViewRect(self:GetMap())
	if
		left
		and (left < self.drawnLeft or right > self.drawnRight or top < self.drawnTop or bottom > self.drawnBottom)
	then
		self:Draw()
	end
end

function RoutePin:OnCanvasSizeChanged()
	self:Draw()
end

-- The journey's layer on the world map: the line and the stops' buttons.
---@class SPFRouteLayer
---@field stopsKey? string
---@field stopMarks? {x: number, y: number, radius: number}[]
---@field drawnGoal? SPFPoint
local Layer = {}

function Layer:RefreshAllData()
	local map, locked = WorldMapFrame, InCombatLockdown()
	local drawing = goal and (ns.db.journey or goal.corpse) and map:IsVisible() and map:GetMapID()
	linePins:ReleaseAll()
	if locked then
		-- The line is mouse-transparent. Rebuilding the stops would call SetPassThroughButtons.
		ns.QueueMapRefresh()
		if self.drawnGoal ~= goal then
			for pin in goalPins:EnumerateActive() do
				pin:Hide()
			end
			self.stopsKey, self.stopMarks = nil, nil
		end
	elseif drawing then
		self:RefreshStops()
	else
		goalPins:ReleaseAll()
		self.stopsKey, self.stopMarks, self.mirroredWaypoint = nil, nil, false
	end
	if drawing and #worldPaths > 0 and ns.db.mapLine ~= false then
		linePins:Acquire(worldPaths)
	end
	if locked then
		return
	end
	self.drawnGoal = drawing and goal or nil
	ns.RefreshQuestPins()
	-- A button under the pointer shows its tooltip and lights its leg again, on the new line and with the time left now.
	for pin in goalPins:EnumerateActive() do
		if GameTooltip:IsOwned(pin) then
			pin:OnMouseEnter()
		end
	end
end

-- Stops whose buttons would overlap at this zoom share one. Keep the buttons unless their group changes so
-- a held click completes, and draw the line around them.
function Layer:RefreshStops()
	local map = WorldMapFrame
	local mapID = map:GetMapID()
	-- The game's tombstone and OpenMap's followed waypoint already mark their own goals.
	if
		not (mapID and map:IsVisible() and ns.db.journey and goal)
		or goal.corpse
		or ns.OpenMapAddon.ShowsFollowedPin()
	then
		goalPins:ReleaseAll()
		self.stopsKey, self.stopMarks, self.mirroredWaypoint = nil, nil, false
		return
	end
	local first, marks = stopIndex or 1, {}
	local behindIcon = ns.db.keepOriginalMapIcons == true
	self.mirroredWaypoint = ns.CompanionMaps.OpenWaypointMarksStop(stops and stops[first] or goal)
	for _, index in ipairs(stops and ns.StopsToMark() or { 1 }) do
		local point = stops and stops[index] or goal
		local x, y = MapPosition(point, mapID)
		if
			not (point.stop or point).unmarked
			and OnMap(x, y)
			and (behindIcon or index ~= first or not self.mirroredWaypoint)
		then
			marks[#marks + 1] = {
				x = x,
				y = y,
				index = index,
				label = point.stopLabel,
				details = point.details,
				look = point.look,
				ground = ns.PathGrid.ground(point.map, point.x, point.y, point.z),
				quests = ns.StopQuests(point),
				handins = point.handins,
			}
		end
	end
	-- Groups keep their marks in order, so the current stop leads its group. Whether Guide tracks the goal is part
	-- of the key: tracking, pausing, yielding or turning Guide off turns the goal pin gold or bronze. So is everything
	-- a button shows, since a new route keeps the buttons when the key is the same.
	local groups, keys =
		ns.core.MapCanvas.OverlapGroups(map, marks, STOP_SIZE), {
			mapID,
			ns.GoalPinActive() and "tracked" or "untracked",
			first,
			stops and #stops or 0,
			ns.DestinationPinScale(),
			behindIcon and "behind" or "normal",
		}
	for _, group in ipairs(groups) do
		for _, mark in ipairs(group) do
			keys[#keys + 1] = string.format(
				"%d:%.6f:%.6f:%s:%s:%s:%s:%s:%s",
				mark.index,
				mark.x,
				mark.y,
				tostring(mark.label),
				tostring(mark.detail),
				tostring(mark.look),
				tostring(mark.ground),
				tostring(mark.quests and table.concat(mark.quests, ",")),
				tostring(mark.handins and table.concat(mark.handins, ","))
			)
		end
		keys[#keys + 1] = 0 -- between groups; stops count from 1
	end
	local key = table.concat(keys, ",")
	if key == self.stopsKey then
		return
	end
	self.stopsKey = key
	goalPins:ReleaseAll()
	self.stopMarks = {}
	for _, group in ipairs(groups) do
		local x, y, numbers, labels, details, ground = 0, 0, {}, {}, {}, {}
		for i, mark in ipairs(group) do
			x, y, numbers[i], labels[i] = x + mark.x, y + mark.y, mark.index, mark.label
			-- Details stay with the stop that has them, so the tooltip can keep each stop's own lines together.
			details[i] = mark.details or {}
			ground[i] = mark.ground or false
		end
		local quests, lead = ns.GroupQuests(group), group[1]
		-- A shared button stands for several places, so only a stop on its own wears its badge.
		local look = #group == 1 and lead.look or nil
		local later, numbered = lead.index ~= first, numbers
		if later then
			x, y = x / #group, y / #group
		else
			x, y, numbered = lead.x, lead.y, stops and numbers
		end
		local pin =
			goalPins:Acquire(x, y, numbered, stops and #stops, labels, later, look, details, ground, quests, behindIcon)
		if not behindIcon then
			self.stopMarks[#self.stopMarks + 1] = { x = x, y = y, radius = pin:GetWidth() / 2 }
		end
	end
	for pin in linePins:EnumerateActive() do
		---@cast pin SPFRoutePin
		pin:Draw()
	end
end

function Layer:OnCanvasScaleChanged()
	if InCombatLockdown() then
		ns.QueueMapRefresh()
		return
	end
	self:RefreshStops()
end

-- The minimap's view radius in yards, and how far it is turned from north-up.
local function MinimapView()
	-- Blizzard_APIDocumentationGenerated/MinimapDocumentation.lua:127 (yards).
	local radius = C_Minimap.GetViewRadius()
	if GetCVar("rotateMinimap") == "1" then
		return radius, GetPlayerFacing()
	end
	return radius, 0
end

-- The minimap's transport pins look through the same view.
ns.MinimapView = MinimapView

-- The view the route line is drawn through. ForeverMinimap moves our route frame onto its own far-zoom map, which
-- shows far more than the game's view radius; asked through ForeverMinimap.routeView(), it returns the yards round
-- the player that reach every corner of what it shows, north up, so the whole trail is drawn. Anywhere else, and with
-- no ForeverMinimap, it returns nil and the game's own view stays.
local function MinimapRouteView()
	local foreverMinimap = ForeverMinimap
	if foreverMinimap and type(foreverMinimap.routeView) == "function" then
		local ok, radius, facing = pcall(foreverMinimap.routeView)
		if ok and type(radius) == "number" and radius > 0 then
			return radius, type(facing) == "number" and facing or 0
		end
	end
	return MinimapView()
end
ns.MinimapRouteView = MinimapRouteView

local function IsSquareMinimap()
	-- client-ok: GetMinimapShape is a minimap addon convention (HBD-Pins), nil without one
	return GetMinimapShape and GetMinimapShape() == "SQUARE"
end

-- The world point under the cursor on the minimap, undoing Strokes.Project; nil off its face.
function ns.MinimapPoint()
	local x, y, _, map = ns.JourneyPosition()
	---@type number?, number?
	local radius, facing = MinimapView()
	local scale = Minimap:GetEffectiveScale()
	local cx, cy = Minimap:GetCenter()
	local mx, my = GetCursorPosition()
	local u, v = (mx / scale - cx) / (Minimap:GetWidth() / 2), (my / scale - cy) / (Minimap:GetHeight() / 2)
	if not (x and canaccessvalue(radius) and canaccessvalue(facing) and radius and facing) then
		return nil
	end
	-- The visible face is in frame coordinates, before undoing the minimap's rotation.
	if IsSquareMinimap() then
		if math.abs(u) > 1 or math.abs(v) > 1 then
			return nil
		end
	elseif u * u + v * v > 1 then
		return nil
	end
	local cosine, sine = math.cos(facing), math.sin(facing)
	local east, north = radius * (u * cosine - v * sine), radius * (u * sine + v * cosine)
	return { map = map, x = x + north, y = y - east }
end

---@param self SPFMinimapRoute
local function DrawMinimap(self)
	local x, y, _, map = ns.JourneyPosition()
	---@type number?, number?
	local radius, facing = MinimapRouteView()
	if not (canaccessvalue(radius) and canaccessvalue(facing)) then
		radius, facing = nil, nil
	end
	local width, height = self:GetWidth(), self:GetHeight()
	local scale = self:GetEffectiveScale()
	local square = IsSquareMinimap()
	if
		self.lastX == x
		and self.lastY == y
		and self.lastMap == map
		and self.lastRadius == radius
		and self.lastFacing == facing
		and self.lastWidth == width
		and self.lastHeight == height
		and self.lastScale == scale
		and self.lastSquare == square
		and self.revision == geometryRevision
	then
		return false
	end
	self.lastX, self.lastY, self.lastMap, self.lastRadius, self.lastFacing = x, y, map, radius, facing
	self.lastWidth, self.lastHeight, self.lastScale, self.lastSquare = width, height, scale, square
	self.revision = geometryRevision
	self.Goal:Hide()
	local view = minimapView
	view.x, view.y, view.map, view.radius, view.facing = x, y, map, radius, facing
	view.width, view.height, view.scale, view.square = width, height, scale, square
	view.walkSize = ns.db.minimapRouteScale
	view.goal, view.goalRadius = goal, (Ringed() and MINIMAP_RING or MINIMAP_GOAL) / 2
	view.tour = Tour()
	local linePaths = paths
	if ns.db.minimapLine == false then
		linePaths = NO_PATHS
	end
	local gx, gy, edge = Strokes.Minimap(journeyStrokes, linePaths, view)
	if gx then
		self.Goal:SetPoint("CENTER", self, "CENTER", gx * width / 2, gy * height / 2)
		-- Off the minimap it only shows the way, a little faded, as the game's own tracked pin is at the minimap's
		-- edge, and always as the goal pin: a ring would circle nothing there.
		self.Goal:SetAlpha(edge and EDGE_ALPHA or 1)
		local ringed = not edge and Ringed()
		if ringed ~= self.goalRinged then
			self.goalRinged = ringed
			local size = ringed and MINIMAP_RING or MINIMAP_GOAL
			SetGoalArt(self.Goal, ringed, size, ns.GoalPinActive())
		end
		self.Goal:Show()
	end
	Paint(self, journeyStrokes)
	return true
end

-- The minimap redraws ten times a second while you move or turn or its zoom changes. Once nothing has changed for a
-- second it drops its every-frame script, and a quarter-second poll wakes it: a mouse turn, a boat or a flight moves
-- the minimap with no event to say so.
local POLL_EVERY, REST_AFTER = 0.25, 1
local UpdateMinimap

---@param self SPFMinimapRoute
local function WakeMinimap(self)
	self.idle = 0
	if not self:GetScript("OnUpdate") then
		self.elapsed = 0
		self:SetScript("OnUpdate", UpdateMinimap)
	end
end

---@param self SPFMinimapRoute
---@param elapsed number
UpdateMinimap = function(self, elapsed)
	if not (goal and (ns.db.journey or goal.corpse)) then
		self.Goal:Hide()
		self:Hide()
		return
	end
	self.elapsed = self.elapsed + elapsed
	if self.elapsed < REDRAW_EVERY then
		return
	end
	local step = self.elapsed
	self.elapsed = 0
	if DrawMinimap(self) then
		self.idle = 0
	else
		self.idle = self.idle + step
		if self.idle >= REST_AFTER then
			self:SetScript("OnUpdate", nil)
		end
	end
end

local function PollMinimap()
	local self = minimap
	if not self or self:GetScript("OnUpdate") then
		return
	end
	if not (goal and (ns.db.journey or goal.corpse)) then
		self.Goal:Hide()
		self:Hide()
	elseif DrawMinimap(self) then
		WakeMinimap(self)
	end
end

-- The world map adds Itinerary.lua's later hops unless laterLegs is off; the minimap guides along the current leg.
local function WorldPaths()
	worldPaths = paths
	if stops then
		worldPaths = {}
		for _, path in ipairs(paths) do
			-- Every stroke of the current leg leads to the stop being guided to.
			path.stop = stopIndex
			worldPaths[#worldPaths + 1] = path
		end
		for _, path in ipairs(ns.db.laterLegs ~= false and ns.JourneyPreview(Tour() and TOUR_LATER_LEGS or nil) or {}) do
			worldPaths[#worldPaths + 1] = path
		end
	end
end

-- The stop under the pointer lights its own leg, and only its own; nil restores the faded way ahead.
---@param numbers integer[]?
function ns.HoverStop(numbers)
	if numbers then
		local set = {}
		for _, number in ipairs(numbers) do
			set[number] = true
		end
		hoveredStops = set
	else
		hoveredStops = nil
	end
	if linePins then
		for pin in linePins:EnumerateActive() do
			---@cast pin SPFRoutePin
			pin:Draw()
		end
	end
end

-- A later hop, or one of its walks, finished planning; only the world map draws the itinerary.
function ns.RefreshJourneyPreview()
	if not stops then
		return
	end
	WorldPaths()
	if provider and WorldMapFrame:IsShown() then
		provider:RefreshAllData()
	end
end

-- The chosen walking line colour, applied to both painters. An unknown saved value falls back to gold, as a database
-- written by an older version has none.
---@param value string?
function ns.SetRouteColor(value)
	local chosen = routeColorByKey[value or ""] or routeColorByKey.gold
	COLORS.walk = chosen
	geometryRevision = geometryRevision + 1
	if linePins and WorldMapFrame:IsShown() then
		for pin in linePins:EnumerateActive() do
			---@cast pin SPFRoutePin
			pin:Draw()
		end
	end
	if minimap and minimap:IsShown() then
		DrawMinimap(minimap)
		WakeMinimap(minimap)
	end
end

-- Each surface's line has its own switch. Repaint both at once, without replanning the journey: the map takes its
-- line pins back or lets them go, and the minimap redraws with the new choice.
function ns.RefreshRouteLines()
	geometryRevision = geometryRevision + 1
	-- A resubmit may change how many later legs the map draws.
	if goal then
		WorldPaths()
	end
	if linePins and WorldMapFrame:IsShown() then
		provider:RefreshAllData()
	end
	if minimap and minimap:IsShown() then
		DrawMinimap(minimap)
		WakeMinimap(minimap)
	end
end

local function RefreshShownMap()
	if provider and WorldMapFrame:IsShown() then
		provider:RefreshAllData()
	end
end
-- Settings can change the visible pins without replanning.
ns.RefreshJourneyMapIcons = RefreshShownMap

---@param destination SPFPoint?
---@param route SPFPlan?
function ns.SetJourneyRoute(destination, route)
	goal = destination
	geometryRevision = geometryRevision + 1
	paths = {}
	for _, leg in ipairs(route and route.legs or {}) do
		paths[#paths + 1] = {
			mode = leg.mode,
			color = leg.color,
			points = ns.Planner.LegPoints(leg, ns.Routes),
			-- A walk still drawn as a straight placeholder is an unmeasured hint, never the solid route (#894).
			preview = leg.walkPlaceholder or nil,
			placeholder = leg.walkPlaceholder or nil,
		}
	end
	stops, stopIndex = nil, nil
	if destination and not destination.corpse and ns.JourneyStops then
		stops, stopIndex = ns.JourneyStops()
	end
	WorldPaths()
	-- The map refreshes every provider when it opens, so a closed one is left until then.
	if provider and (WorldMapFrame:IsShown() or not destination) then
		provider:RefreshAllData()
	end
	if minimap then
		minimap.goalRinged = nil
		if destination then
			minimap:Show()
			DrawMinimap(minimap)
			WakeMinimap(minimap)
		else
			minimap.Goal:Hide()
			minimap:Hide()
		end
	end
end

-- Guide changes can recolour the goal pin on all surfaces, or replace it with OpenMap's waypoint on the world map.
local journeyPinActive
function ns.RefreshJourneyPin()
	if not goal then
		journeyPinActive = nil
		return
	end
	local active = ns.GoalPinActive()
	local mirrored = ns.CompanionMaps.OpenWaypointMarksStop(stops and stops[stopIndex or 1] or goal)
	if journeyPinActive == active and Layer.mirroredWaypoint == mirrored then
		return
	end
	journeyPinActive = active
	if minimap then
		local ringed = minimap.goalRinged == true
		local size = ringed and MINIMAP_RING or MINIMAP_GOAL
		SetGoalArt(minimap.Goal, ringed, size, active)
	end
	if provider and WorldMapFrame and WorldMapFrame:IsShown() then
		provider:RefreshAllData()
	end
	if ns.RefreshDestinationPin then
		ns.RefreshDestinationPin()
	end
end

ns.Init(function()
	linePins = MapCanvas.Pool(WorldMapFrame, LINE_TEMPLATE, RoutePin, { passive = true })
	local goalOptions = { template = GOAL_TEMPLATE, marker = "stop", journey = true }
	goalPins = MapCanvas.Pool(WorldMapFrame, GOAL_TEMPLATE, ns.GoalPinMixin, goalOptions)
	provider = Layer
	ns.OpenMapAddon.WatchPinOwner(RefreshShownMap)
	MapCanvas.Watch(WorldMapFrame, function(_, what)
		if what == "show" or what == "map" or what == "thaw" then
			if ns.db.keepOriginalMapIcons then
				ns.RedrawGuideMarker()
			end
			provider:RefreshAllData()
		elseif what == "scale" then
			provider:OnCanvasScaleChanged()
		elseif what == "moved" then
			for pin in linePins:EnumerateActive() do
				---@cast pin SPFRoutePin
				pin:OnViewMoved()
			end
		elseif what == "hide" and linePins then
			for pin in linePins:EnumerateActive() do
				---@cast pin SPFRoutePin
				if pin.strokeLayer then
					StopPulse(pin.strokeLayer)
				end
			end
		end
	end)
	local minimapRoute = CreateFrame("Frame", "ShortestPathForeverMinimapRoute", Minimap)
	---@cast minimapRoute SPFMinimapRoute
	minimap = minimapRoute
	minimap:SetAllPoints(Minimap)
	minimap:EnableMouse(false)
	-- Tells ForeverMinimap that this frame draws through MinimapRouteView, so it sizes the frame to its whole map.
	minimap.usesForeverMinimapView = true
	minimap.lines, minimap.underlines, minimap.dots, minimap.used = {}, {}, {}, 0
	minimap.elapsed, minimap.idle = 0, 0
	StrokeLayer(minimap)
	minimap.Goal = Minimap:CreateTexture(nil, "OVERLAY")
	SetGoalArt(minimap.Goal, false, MINIMAP_GOAL, true)
	minimap.Goal:Hide()
	-- Moving, turning or zooming the minimap wakes its every-frame redraw.
	minimap:SetScript("OnEvent", function(self)
		if goal then
			WakeMinimap(self)
		end
	end)
	-- While shown: the poll, and moving, turning or zooming the minimap wake the every-frame redraw.
	minimap:SetScript("OnShow", function(self)
		if self.ticker then
			self.ticker:Cancel()
		end
		self.ticker = C_Timer.NewTicker(POLL_EVERY, PollMinimap)
		self:RegisterEvent("PLAYER_STARTED_MOVING")
		self:RegisterEvent("PLAYER_STARTED_TURNING")
		self:RegisterEvent("MINIMAP_UPDATE_ZOOM")
		Pulse(self)
		WakeMinimap(self)
	end)
	minimap:SetScript("OnHide", function(self)
		if self.strokeLayer then
			StopPulse(self.strokeLayer)
		end
		if self.ticker then
			self.ticker:Cancel()
			self.ticker = nil
		end
		self:UnregisterEvent("PLAYER_STARTED_MOVING")
		self:UnregisterEvent("PLAYER_STARTED_TURNING")
		self:UnregisterEvent("MINIMAP_UPDATE_ZOOM")
		self:SetScript("OnUpdate", nil)
	end)
	minimap:Hide()
	ns.SetRouteColor(ns.db and ns.db.routeColor)
end)
