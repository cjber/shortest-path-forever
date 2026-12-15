---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- The addon's drawings on the world map (#158), on frames of its own and with nothing written into the map.
--
-- Forever's gamepad interface runs the map's Lua from secure code. Each frame MapCanvasMixin:UpdateGamepadCursor walks
-- every pin in map.pinPools (ExecuteOnAllPins), enters the ones under the cursor and keeps them in
-- map.currentPoIPins; closing the map leaves each of them again (MapCanvasMixin:OnHide). A data provider the addon
-- adds sits in map.dataProviders, and a pin it acquires puts the addon's template, pool and frame in map.pinPools, so
-- that secure walk ran through the addon's values and tainted, and the gamepad action bar's later protected call
-- (SetPreferredGamepadInteractTarget) was blocked. So the addon adds no data provider, acquires no pin, and calls no
-- map method that writes. The one write is a stop pin's hover outside the gamepad interface, which sets the map's
-- highlighted quest so the game draws its area (UI/StopPin.lua, #859). Otherwise it only reads the map, through
--   map:GetMapID(), map:GetCanvas(), map:GetCanvasScale(), map:GetCanvasZoomPercent(), map:GetGlobalPinScale(),
--   map:IsVisible() and map:GetPinFrameLevelsManager():GetValidFrameLevel(type, index)
-- (each returns a field or works one out from fields; Blizzard_MapCanvas.lua, MapCanvas_PinFrameLevelsManager.lua),
-- plus the scroll container's view rectangle, the canvas's size and the gamepad's SoftCursor rect. tests/ui_map.lua
-- runs the addon against a map that fails on any write.
--
-- One view per map: a frame of the addon's set on the canvas (the client parents it, in C: the scroll frame clips it
-- and it shows and hides with the map), made with no parent and then moved there, since the gamepad interface follows
-- frames created inside an open window. Its OnUpdate runs only while the map is shown (a hidden frame gets none) and
-- compares a handful of reads each frame, telling its listeners what changed:
--   "show"  the map opened          "map"   another map is shown       "size"  the canvas was resized
--   "scale" the zoom or pin scale   "moved" the canvas moved           "hide"  the map closed
-- The close is heard through the panel manager's own callback, not a script on this frame: a script there runs
-- inside UIParentPanelManager's hide, before it clears the gamepad binding stack, and this addon's taint blocks
-- SetPreferredGamepadInteractTarget (#158). The manager calls its callbacks isolated from the hide, as the gamepad's
-- FrameControlsManager listens for the same two.
-- Interactive pins live on a layer that can hide when the map turns in combat. Most pools sit on a frame under
-- that layer, so another addon's hold (ns.SuspendMapPins) hides them together. The journey line can redraw in combat.
--
-- Pins are plain frames that take the mouse with OnEnter and OnLeave only: the gamepad interface reads a frame with a
-- click script (OnClick, OnMouseDown, OnMouseUp) as a button of the window it scans. A click is the press and release
-- of a button over the hovered pin, seen through GLOBAL_MOUSE_DOWN and GLOBAL_MOUSE_UP on a frame of the addon's. A
-- pin passes the right button through to the canvas (zoom out) unless it says otherwise, as the map's own pins do,
-- through the client's restricted SetPassThroughButtons run by its secure delegate (Pool:Acquire). Under the gamepad
-- interface a pin within reach of the map cursor shows its tooltip, as the map's own pins do; its clicks stay with
-- the mouse.
--
-- A pin sets no OnHide script: closing the map would run it inside the panel's own hide, before the gamepad binding
-- stack is cleared, and the addon's taint would block SetPreferredGamepadInteractTarget (#158). The view clears the
-- hovered pin (its OnMouseLeave, and the tooltip with it) when it hears the panel hidden.
--
-- A pin tells the player it can be clicked the way the stock pins do: a `HighlightTexture` on the HIGHLIGHT layer wears
-- the pin's own art again with the ADD blend while the pointer is over it (BaseHighlightableMapPoiPinTemplate), and
-- `SetPressed` shifts the pin's art down and right by one while the button is held (POIButtonMixin's display layer,
-- SuperTrackablePinMixin's nudge), restoring it on release or when the pointer leaves. Only the art moves: the pin's
-- anchor, size and hit rect stay put.

local Canvas = {}
ns.Canvas = Canvas

-- How close the gamepad's map cursor comes to a pin to hover it, as the map's own pins (MIN_PIN_DISTANCE_SQUARED).
local CURSOR_REACH = 12
-- OpenMap's controller view builds its stitched art in its own canvas up to 80 frame levels over it (PadView.lua's
-- ART_RANGE). A pin there has to stand above that art, and the API gives no art level for this view.
local PAD_ART_LEVEL = 82

---@class SPFCanvasView
---@field map SPFMapCanvas
---@field canvas Frame
---@field host Frame
---@field layer Frame
---@field marks Frame under the layer: the pins a hold hides, every pool's but the journey's
---@field line Frame the journey line's parent, outside the layer: combat redraws it while the layer is frozen
---@field shown boolean
---@field mapID? number
---@field width number
---@field height number
---@field scale number
---@field zoom number
---@field frozen? { mapID?: number, stitched?: boolean } the map the pins were drawn for, while combat freezes them
---@field marksShown boolean whether the addon's drawings show by the marks switch
---@field pinScale number
---@field stitched boolean
---@field pad boolean OpenMap's controller canvas, which the frames are moved under while it is the map shown
---@field settling? boolean a size, zoom or drag was told and more of the same may follow this frame
---@field pendingSize? boolean
---@field pendingScale? boolean
---@field pendingMoved? boolean
---@field companionLayers? string
---@field viewLeft? number -- the map's view, to hear of a drag
---@field viewRight? number
---@field viewTop? number
---@field viewBottom? number
---@field gamepad boolean
---@field listeners fun(view: SPFCanvasView, what: string)[]
---@field pools table<string, SPFCanvasPool>
local View = {}
View.__index = View

---@type table<SPFMapCanvas, SPFCanvasView>
local views = {}
-- Owners holding the marks back (ShortestPathForever.API.SuspendMapPins). Memory only, so a reload clears them.
---@type table<string, true>
local holds = {}
---@type SPFCanvasPin?, SPFCanvasPin?, string?
local hovered, pressed, pressedButton
-- Whether the gamepad's map cursor, not the mouse, is hovering `hovered`.
local hoveredByCursor = false
---@type (fun(pin: SPFCanvasPin, button: string): boolean?)[]
local clickFilters = {}
local clicks

-- The frame level the map gives pins of this type, as MapCanvasPinMixin:ApplyFrameLevel asks for it.
---@param levelType? string
---@param index? number
---@return number
function View:Level(levelType, index)
	if self.pad then
		-- The controller view's canvas holds OpenMap's art, built beside our frames: a pin stands over it by level.
		local base = self.canvas.GetFrameLevel and self.canvas:GetFrameLevel() or 0
		return base + PAD_ART_LEVEL + (index or 1)
	end
	local map = self.map
	local levels = map.GetPinFrameLevelsManager and map:GetPinFrameLevelsManager()
	-- A pin without a type is a point of interest: the map's explored-area art lies above the canvas.
	local level = levels
		and levels.GetValidFrameLevel
		and levels:GetValidFrameLevel(levelType or "PIN_FRAME_LEVEL_AREA_POI", index)
	level = level or self.canvas:GetFrameLevel() + 1
	-- OpenMap's stitched art reaches over Blizzard's pin levels: over the stitched map a pin has to be above it to show.
	local art = ns.OpenMapAddon.TopLevel()
	if art and level <= art then
		level = art + 1
	end
	return level
end

-- What the map shows now; every call a read. A map never opened has no zoom levels, so its scale is read only while
-- it is visible. The controller view's canvas is the whole stitched world, sized and scaled by OpenMap.
---@param view SPFCanvasView
---@param padCanvas? Frame
---@param padMapID? number
local function Read(view, padCanvas, padMapID)
	local map, canvas = view.map, view.canvas
	if padCanvas then
		local scale = padCanvas:GetScale()
		if not scale or scale <= 0 then
			scale = 1
		end
		return padMapID or map:GetMapID(),
			padCanvas:GetWidth() or 0,
			padCanvas:GetHeight() or 0,
			scale,
			1, -- the controller world is the whole map: a stop's pin wears its zoomed-in size
			map:GetGlobalPinScale() or 1,
			false
	end
	local scale = map:GetCanvasScale()
	if not scale or scale <= 0 then
		scale = 1
	end
	return map:GetMapID(),
		canvas:GetWidth() or 0,
		canvas:GetHeight() or 0,
		scale,
		Saturate(map:GetCanvasZoomPercent() or 0),
		map:GetGlobalPinScale() or 1,
		ns.OpenMapAddon.Stitched()
end

-- What of the map the view shows, in map fractions: the same space MapPosition places a journey in, where OpenMap's
-- stitched map carries on past 0..1. Nil until the map is laid out. Every call a read.
---@param map SPFMapCanvas
---@return number?, number?, number?, number?
function Canvas.ViewRect(map)
	local padLeft, padRight, padTop, padBottom = ns.OpenMapAddon.PadRect()
	if padLeft then
		return padLeft, padRight, padTop, padBottom
	end
	-- Read the laid-out frames directly. Blizzard's GetViewRect fills a cache on the scroll frame.
	local scroll = map.ScrollContainer
	local canvas = scroll:GetScrollChild()
	local width, height = scroll:GetSize()
	local canvasWidth, canvasHeight = canvas:GetSize()
	local scale = canvas:GetScale()
	if width <= 0 or height <= 0 or canvasWidth <= 0 or canvasHeight <= 0 or scale <= 0 then
		return nil
	end
	local left = scroll:GetHorizontalScroll() / canvasWidth
	local top = scroll:GetVerticalScroll() / canvasHeight
	return left, left + width / scale / canvasWidth, top, top + height / scale / canvasHeight
end

local function Notify(view, what)
	for _, listener in ipairs(view.listeners) do
		ns.core.SafeCall("map canvas " .. what, listener, view, what)
	end
end

-- Pins kept from before (a map shown again, a ping set on the map being turned to) follow the view first, and hear
-- of a size or zoom that changed while the map was hidden or turned.
---@param view SPFCanvasView
---@param sized? boolean the canvas size changed since the last frame
---@param scaled? boolean the zoom or pin scale changed since the last frame
local function ApplyPins(view, sized, scaled)
	for _, pool in pairs(view.pools) do
		for pin in pool:EnumerateActive() do
			pin:ApplyScale()
			pin:ApplyPosition()
			if sized then
				pin:OnCanvasSizeChanged()
			end
			if scaled then
				pin:OnCanvasScaleChanged()
			end
		end
	end
end

local Fire

-- A pending change told only once the view settles: OpenMap's smooth zoom moves it on every frame for a moment, and a
-- full refresh of every layer on each of those frames made the zoom sluggish (#1716). The first change is told at
-- once, so one wheel step or a single resize still draws now; repeats that follow it are gathered into one.
---@param view SPFCanvasView
local function ResetPending(view)
	view.settling, view.pendingSize, view.pendingScale, view.pendingMoved = false, false, false, false
end

---@param view SPFCanvasView
local function TellPending(view)
	local sized, scaled, moved = view.pendingSize, view.pendingScale, view.pendingMoved
	ResetPending(view)
	if sized then
		Fire(view, "size", true, false)
	end
	if scaled then
		Fire(view, "scale", false, true)
	end
	if moved then
		Fire(view, "moved")
	end
end

---@param view SPFCanvasView
---@param what string
---@param sized? boolean the canvas size changed since the last frame
---@param scaled? boolean the zoom or pin scale changed since the last frame
Fire = function(view, what, sized, scaled)
	if what ~= "hide" then
		ApplyPins(view, sized, scaled)
	end
	Notify(view, what)
end

---@param pin SPFCanvasPin?
local function SetHovered(pin)
	if pin and pin.view and pin.view.frozen then
		pin = nil
	end
	if hovered == pin then
		return
	end
	local previous = hovered
	hovered = pin
	if previous then
		previous:SetHighlighted(false)
		previous:SetPressed(false)
		if pressed == previous then
			pressed = nil
		end
		if previous.SetHighlightLocked then
			previous:SetHighlightLocked(false)
		end
		previous:OnMouseLeave()
	end
	if pin then
		pin:SetHighlighted(true)
		if pin.SetHighlightLocked then
			pin:SetHighlightLocked(true)
		end
		pin:OnMouseEnter()
	end
end

-- The pin nearest the gamepad's map cursor, within reach, among the ones that take the mouse.
---@param view SPFCanvasView
---@return SPFCanvasPin?
local function PinAtCursor(view)
	local cursor = SoftCursor
	if not (cursor and cursor:IsShown()) then
		return nil
	end
	local left, bottom, width, height = cursor:GetRect()
	if not left then
		return nil
	end
	local cursorScale = cursor:GetEffectiveScale()
	local cx, cy = (left + width / 2) * cursorScale, (bottom + height / 2) * cursorScale
	local reach = CURSOR_REACH * cursorScale
	local best, bestDistance = nil, reach * reach
	for _, pool in pairs(view.pools) do
		for pin in pool:EnumerateActive() do
			if pin.takesMouse and pin:IsVisible() then
				local x, y = pin:GetCenter()
				if x then
					local scale = pin:GetEffectiveScale()
					local dx, dy = x * scale - cx, y * scale - cy
					local distance = dx * dx + dy * dy
					if distance <= bestDistance then
						best, bestDistance = pin, distance
					end
				end
			end
		end
	end
	return best
end

local Hide, ShowFrozen

-- The frame the view draws on: OpenMap's controller canvas while it shows the map, else the map's own canvas.
---@param view SPFCanvasView
---@param canvas Frame
local function DrawOn(view, canvas)
	if view.canvas == canvas then
		return
	end
	view.canvas = canvas
	view.host:SetParent(canvas)
	view.host:SetAllPoints(canvas)
	ResetPending(view)
end

---@param view SPFCanvasView
local function Update(view)
	if not view.map:IsVisible() then
		Hide(view)
		return
	end
	local padCanvas, padMapID = ns.OpenMapAddon.PadMap()
	local canvas = padCanvas or view.map:GetCanvas()
	local padChanged = (padCanvas ~= nil) ~= view.pad or canvas ~= view.canvas
	view.pad = padCanvas ~= nil
	DrawOn(view, canvas)
	local mapID, width, height, scale, zoom, pinScale, stitched = Read(view, padCanvas, padMapID)
	local first, changedMap = not view.shown, mapID ~= view.mapID
	local stitchedChanged = stitched ~= view.stitched
	local sized = width ~= view.width or height ~= view.height
	local scaled = scale ~= view.scale or zoom ~= view.zoom or pinScale ~= view.pinScale
	-- A drag moves the view without changing any of the above. A size or zoom redraws with the new view already.
	local left, right, top, bottom = Canvas.ViewRect(view.map)
	local moved = left ~= view.viewLeft or right ~= view.viewRight or top ~= view.viewTop or bottom ~= view.viewBottom
	local companionLayers = ns.CompanionMaps.Scan(view.map, sized or scaled or moved)
	local companionsChanged = companionLayers ~= view.companionLayers
	view.companionLayers = companionLayers
	view.mapID, view.width, view.height, view.scale, view.zoom, view.pinScale, view.stitched =
		mapID, width, height, scale, zoom, pinScale, stitched
	view.viewLeft, view.viewRight, view.viewTop, view.viewBottom = left, right, top, bottom
	if view.frozen then
		ShowFrozen(view, view.frozen)
	end
	if first then
		view.shown = true
		view.gamepad = ns.GamepadUI()
		clicks:RegisterEvent("GLOBAL_MOUSE_DOWN")
		clicks:RegisterEvent("GLOBAL_MOUSE_UP")
		ResetPending(view)
		Fire(view, "show", sized, scaled)
	elseif changedMap or stitchedChanged or padChanged or companionsChanged then
		-- The pins over OpenMap's stitched art, or its controller canvas, are lifted over it (or put back under
		-- Blizzard's own), then the layers redraw: that view places a point by the world, not by the map underneath.
		if stitchedChanged or padChanged then
			for _, pool in pairs(view.pools) do
				for pin in pool:EnumerateActive() do
					pin:ApplyFrameLevel()
				end
			end
		end
		ResetPending(view)
		Fire(view, "map", sized, scaled)
	elseif sized or scaled or moved then
		if view.settling then
			-- The same gesture is still moving: pins follow it now, and the layers hear it once it stops.
			ApplyPins(view, sized, scaled)
			view.pendingSize = view.pendingSize or sized
			view.pendingScale = view.pendingScale or scaled
			view.pendingMoved = (view.pendingMoved or moved) and not (sized or scaled)
		else
			if sized then
				Fire(view, "size", true, false)
			end
			if scaled then
				Fire(view, "scale", false, true)
			end
			if moved and not (sized or scaled) then
				Fire(view, "moved")
			end
			view.settling = true
		end
	elseif view.settling then
		TellPending(view)
	end
	-- The map cursor hovers a pin within reach, and lets go of one it hovered; a pin the mouse is on stays hovered.
	if view.gamepad and (not hovered or hoveredByCursor) then
		local pin = PinAtCursor(view)
		if pin ~= hovered then
			SetHovered(pin)
			hoveredByCursor = pin ~= nil
		end
	end
end

---@param view SPFCanvasView
function Hide(view)
	if hovered and hovered.view == view then
		SetHovered(nil)
	end
	if pressed then
		pressed:SetPressed(false)
	end
	pressed = nil
	local open = false
	for _, other in pairs(views) do
		open = open or (other ~= view and other.shown)
	end
	if not open then
		clicks:UnregisterEvent("GLOBAL_MOUSE_DOWN")
		clicks:UnregisterEvent("GLOBAL_MOUSE_UP")
	end
	if view.shown then
		view.shown = false
		ResetPending(view)
		Fire(view, "hide")
	end
end

-- Called by the panel manager after it hides a panel, with the frame as it was passed to HideUIPanel.
---@param _ table
---@param frame Frame
local function PanelHidden(_, frame)
	local view = views[frame]
	if view then
		Hide(view)
	end
end

local panelHidden
local function WatchPanelHides()
	if panelHidden then
		return
	end
	panelHidden = true
	-- The same two the gamepad's FrameControlsManager listens for: an explicit hide, and one panel replacing another.
	EventRegistry:RegisterCallback("UIParentPanelManager.HideUIPanel", PanelHidden, Canvas)
	EventRegistry:RegisterCallback("UIParentPanelManager.ForcePanelHide", PanelHidden, Canvas)
end

-- A frame with no parent, then set under `parent`: the gamepad interface follows CreateFrame calls whose parent is
-- in an open window.
---@param frameType string
---@param parent Frame
---@param template? string
---@return Frame
local function FrameUnder(frameType, parent, template)
	local frame = CreateFrame(frameType, nil, nil, template)
	frame:SetParent(parent)
	return frame
end
Canvas.FrameUnder = FrameUnder

-- The view of `map`, made the first time it is asked for; `listener`, when given, hears what changes.
---@param map SPFMapCanvas
---@param listener? fun(view: SPFCanvasView, what: string)
---@return SPFCanvasView
function Canvas.Watch(map, listener)
	local view = views[map]
	if not view then
		local canvas = map:GetCanvas()
		view = setmetatable({
			map = map,
			canvas = canvas,
			shown = false,
			marksShown = true,
			stitched = false,
			pad = false,
			settling = false,
			width = 0,
			height = 0,
			scale = 1,
			zoom = 0,
			pinScale = 1,
			gamepad = false,
			listeners = {},
			pools = {},
		}, View)
		local host = FrameUnder("Frame", canvas)
		host:SetAllPoints(canvas)
		host:EnableMouse(false)
		host:SetScript("OnUpdate", function()
			Update(view)
		end)
		local layer = FrameUnder("Frame", host)
		layer:SetAllPoints(host)
		layer:EnableMouse(false)
		local marks = FrameUnder("Frame", layer)
		marks:SetAllPoints(layer)
		marks:EnableMouse(false)
		marks:SetShown(next(holds) == nil)
		local line = FrameUnder("Frame", host)
		line:SetAllPoints(host)
		line:EnableMouse(false)
		view.host, view.layer, view.marks, view.line = host, layer, marks, line
		views[map] = view
		WatchPanelHides()
	end
	if listener then
		view.listeners[#view.listeners + 1] = listener
	end
	return view
end

-- Runs the view's check now, as its next frame would. The UI checks drive the map with it.
---@param map SPFMapCanvas
function Canvas.Update(map)
	local view = views[map]
	if view then
		Update(view)
	end
end

---@param view SPFCanvasView
---@param frozen { mapID?: number, stitched?: boolean }
function ShowFrozen(view, frozen)
	view.layer:SetShown(view.marksShown and view.mapID == frozen.mapID and view.stitched == frozen.stitched)
end

---@param view SPFCanvasView
local function LetGo(view)
	if hovered and hovered.view == view then
		SetHovered(nil)
	end
	if pressed and pressed.view == view then
		pressed:SetPressed(false)
		pressed = nil
	end
end

-- The addon's pins on this map: shown, or hidden by the Show Shortest Path marks switch.
---@param map SPFMapCanvas
---@param shown boolean
function Canvas.SetShown(map, shown)
	local view = views[map]
	if view then
		if not shown then
			LetGo(view)
		end
		view.marksShown = shown
		if view.frozen then
			ShowFrozen(view, view.frozen)
		else
			view.layer:SetShown(shown)
		end
		view.line:SetShown(shown)
	end
end

-- ShortestPathForever.API.SuspendMapPins and ResumeMapPins (docs/api.md), published by Core/API.lua: every map's marks
-- hide while any owner holds them, and the journey's pools stay.
---@param held boolean
---@return fun(owner: string): boolean?, ForeverCoreAPIInvalid?
local function MarkHold(held)
	return function(owner)
		if not ns.APIInput.Owner(owner) then
			return ForeverCore.APIKit.Invalid()
		end
		holds[owner] = held or nil
		local shown = next(holds) == nil
		for _, view in pairs(views) do
			if not shown then
				LetGo(view)
			end
			view.marks:SetShown(shown)
		end
		return true
	end
end
ns.SuspendMapPins, ns.ResumeMapPins = MarkHold(true), MarkHold(false)

-- Interactive pins stay as drawn in combat (#1302). Their tooltips and clicks can reach native tracking, and
-- acquiring one sets the protected SetPassThroughButtons. Hide them when the map's projection no longer matches.
---@param map SPFMapCanvas
---@param frozen boolean
function Canvas.SetFrozen(map, frozen)
	local view = views[map]
	if not view then
		return
	end
	if frozen then
		LetGo(view)
		view.frozen = { mapID = view.mapID, stitched = view.stitched }
	elseif view.frozen then
		view.frozen = nil
		view.layer:SetShown(view.marksShown)
		if map:IsVisible() then
			Notify(view, "thaw")
		end
	end
end

--[[ Pins ]]

-- A frame that can show the stock pushed look: the art regions that move while it is held.
---@class SPFPressable : Frame
---@field pressed? boolean
---@field pressRegions? Region[]

-- The stock pushed look: `regions` move down and right by one pixel while the button is held, and back on release,
-- as POIButtonMixin's display layer and a super-tracked pin do. An owner that is pressed again is left alone, so a
-- release after a leave never moves the art twice.
---@param owner SPFPressable
---@param regions? Region[]
---@param down boolean
function Canvas.Press(owner, regions, down)
	if (owner.pressed or false) == down then
		return
	end
	owner.pressed = down
	local dx, dy = down and 1 or -1, down and -1 or 1
	for _, region in ipairs(regions or {}) do
		region:AdjustPointsOffset(dx, dy)
	end
end

-- The base of every pin: MapCanvasPinMixin's placing and scaling, worked out from the view rather than asked of the
-- map. A pin is placed at map fractions (SetPosition) and keeps a constant size on screen, between startScale zoomed
-- out and endScale zoomed in, times the map's pin scale unless it ignores it (ApplyCurrentScale). A pin with no limits
-- that ignores the pin scale grows with the terrain.
---@class SPFCanvasPin : SPFPressable
---@field view SPFCanvasView
---@field pool SPFCanvasPool
---@field mapX? number
---@field mapY? number
---@field scaleFactor? number
---@field startScale? number
---@field endScale? number
---@field ignoreGlobalPinScale? boolean
---@field levelType? string
---@field levelIndex? number
---@field takesMouse? boolean
---@field marker? string
---@field HighlightTexture? Texture
---@field highlighted? boolean
---@field OnMouseClickAction? fun(self: SPFCanvasPin, button: string)
local Pin = {}
Canvas.PinMixin = Pin

function Pin.OnLoad() end
-- Given what the pool's Acquire was given.
---@type fun(self: SPFCanvasPin, ...: any)
Pin.OnAcquired = function() end
function Pin.OnReleased() end
function Pin.OnMouseEnter() end
function Pin.OnMouseLeave() end
function Pin.OnCanvasScaleChanged() end
function Pin.OnCanvasSizeChanged() end

-- The stock highlight (BaseHighlightableMapPoiPinTemplate): the pin's own art on the HIGHLIGHT layer, drawn with ADD.
---@param shown boolean
function Pin:SetHighlighted(shown)
	self.highlighted = shown
	local highlight = self.HighlightTexture
	-- The UI fixture answers an unknown name with a function; a frame without a highlight has none.
	if highlight and type(highlight) ~= "function" then
		highlight:SetShown(shown)
	end
end

-- The stock pushed look (POIButtonMixin, SuperTrackablePinMixin): the pin's art moves down and right by one while the
-- button is held, and comes back on release or leave. The frame keeps its anchor, size and hit rect.
---@param down boolean
function Pin:SetPressed(down)
	Canvas.Press(self, self.pressRegions, down)
end

---@return SPFMapCanvas
function Pin:GetMap()
	return self.view.map
end

-- Whether a press of `button` goes through to the canvas, set again at each acquire: the right button, to zoom out,
-- unless the pin says not.
---@param button string
---@return boolean
function Pin.ShouldMouseButtonBePassthrough(_, button)
	return button == "RightButton"
end

---@param x number
---@param y number
function Pin:SetPosition(x, y)
	self.mapX, self.mapY = x, y
	self:ApplyPosition()
end

---@return number?, number?
function Pin:GetPosition()
	return self.mapX, self.mapY
end

---@param factor number
---@param startScale number
---@param endScale number
function Pin:SetScalingLimits(factor, startScale, endScale)
	self.scaleFactor, self.startScale, self.endScale = factor, math.max(startScale, 0.01), math.max(endScale, 0.01)
end

---@param ignore boolean
function Pin:SetIgnoreGlobalPinScale(ignore)
	self.ignoreGlobalPinScale = ignore
end

---@param levelType string
---@param index? number
function Pin:UseFrameLevelType(levelType, index)
	self.levelType, self.levelIndex = levelType, index
end

function Pin:ApplyFrameLevel()
	self:SetFrameLevel(self.view:Level(self.levelType, self.levelIndex))
end

function Pin:ApplyScale()
	local view = self.view
	local scale
	if self.startScale and self.endScale then
		scale = Lerp(self.startScale, self.endScale, Saturate(self.scaleFactor * view.zoom)) / view.scale
	elseif not self.ignoreGlobalPinScale then
		scale = 1
	end
	if scale then
		if not self.ignoreGlobalPinScale then
			scale = scale * view.pinScale
		end
		self:SetScale(scale)
	end
end

function Pin:ApplyPosition()
	local x, y = self.mapX, self.mapY
	if not (x and y) then
		return
	end
	local view, scale = self.view, self:GetScale()
	self:ClearAllPoints()
	self:SetPoint("CENTER", view.canvas, "TOPLEFT", view.width * x / scale, -view.height * y / scale)
end

--[[ Pools ]]

---@class SPFCanvasPool
---@field view SPFCanvasView
---@field mixin table
---@field frameType string
---@field template? string
---@field marker? string
---@field parent Frame
---@field passive? boolean the single journey line, outside the frozen layer
---@field active SPFCanvasPin[]
---@field free SPFCanvasPin[]
local Pool = {}
Pool.__index = Pool

local function OnEnter(pin)
	hoveredByCursor = false
	SetHovered(pin)
end

local function OnLeave(pin)
	if hovered == pin then
		SetHovered(nil)
	end
end

-- SetPassThroughButtons is a client method with restrictions: called from tainted code the client refuses it, and a
-- pin is acquired from executions that are tainted through no fault of the pin (a journey started from one of the
-- game's menus, a search whose cost refresh settled one) (#645). The client's secure delegate runs the call as the
-- client itself, as ForeverCore's openers run the client's own; the pin then keeps the stock
-- passthrough: a dock or portal passes the right button to the canvas to zoom out, a flight point above a zone its
-- left to zoom in, and the goal pin keeps both, so its right click clears the journey. A build without the delegate
-- (cjber/adventure-guide-forever#592) leaves the pin taking every button, as that addon's own pins do.
local securePassThrough
local function PassThrough(pin)
	if not securePassThrough then
		if type(CreateSecureDelegate) ~= "function" or type(pin.SetPassThroughButtons) ~= "function" then
			return
		end
		securePassThrough = CreateSecureDelegate(pin.SetPassThroughButtons)
	end
	local through = {}
	for _, button in ipairs({ "LeftButton", "RightButton" }) do
		if pin:ShouldMouseButtonBePassthrough(button) then
			through[#through + 1] = button
		end
	end
	securePassThrough(pin, unpack(through))
end

local function NewPin(pool)
	local pin = FrameUnder(pool.frameType, pool.parent, pool.template) --[[@as SPFCanvasPin]]
	Mixin(pin, pool.mixin)
	pin.view, pin.pool, pin.marker = pool.view, pool, pool.marker
	pin:OnLoad()
	pin:EnableMouse(pin.takesMouse == true)
	if pin.takesMouse then
		pin:SetScript("OnEnter", OnEnter)
		pin:SetScript("OnLeave", OnLeave)
	end
	return pin
end

---@return SPFCanvasPin
function Pool:Acquire(...)
	local pin = table.remove(self.free) or NewPin(self)
	self.active[#self.active + 1] = pin
	pin:SetHighlighted(false)
	pin:SetPressed(false)
	pin:Show()
	pin:OnAcquired(...)
	pin:ApplyFrameLevel()
	pin:ApplyScale()
	pin:ApplyPosition()
	if pin.takesMouse then
		PassThrough(pin)
	end
	return pin
end

---@param pin SPFCanvasPin
local function Release(pin)
	if hovered == pin then
		SetHovered(nil)
	end
	if pressed == pin then
		pressed = nil
	end
	pin:SetPressed(false)
	pin:Hide()
	pin:ClearAllPoints()
	pin:OnReleased()
	pin.mapX, pin.mapY = nil, nil
end

function Pool:ReleaseAll()
	for index = #self.active, 1, -1 do
		local pin = self.active[index]
		self.active[index] = nil
		Release(pin)
		self.free[#self.free + 1] = pin
	end
end

---@param pin SPFCanvasPin
function Pool:Release(pin)
	for index, candidate in ipairs(self.active) do
		if candidate == pin then
			table.remove(self.active, index)
			Release(pin)
			self.free[#self.free + 1] = pin
			return
		end
	end
end

---@return fun(): SPFCanvasPin?
function Pool:EnumerateActive()
	local index, active = 0, self.active
	return function()
		index = index + 1
		return active[index]
	end
end

---@return integer
function Pool:GetNumActive()
	return #self.active
end

-- A pool of pins on `map`'s view, under `key`. The pins are frames of `frameType` (a Frame by default) from
-- `template`, wearing `mixin`, which builds on Canvas.PinMixin. A pool with a `marker` kind lists its pins for the
-- other Forever addons (ForeverMapMarkers, below). A `journey` pool draws the journey under way and stays through a
-- hold (ns.SuspendMapPins). The passive journey line is made at load so repainting during combat uses its own
-- existing frame without reparenting it.
---@param map SPFMapCanvas
---@param key string
---@param mixin table
---@param options? {frameType?: string, template?: string, marker?: string, journey?: boolean, passive?: boolean}
---@return SPFCanvasPool
function Canvas.Pool(map, key, mixin, options)
	local view = Canvas.Watch(map)
	local pool = view.pools[key]
	if not pool then
		options = options or {}
		pool = setmetatable({
			view = view,
			mixin = mixin,
			frameType = options.frameType or "Frame",
			template = options.template,
			marker = options.marker,
			parent = options.passive and view.line or options.journey and view.layer or view.marks,
			passive = options.passive,
			active = {},
			free = {},
		}, Pool)
		view.pools[key] = pool
		if pool.passive then
			local pin = NewPin(pool)
			pin:Hide()
			pool.free[1] = pin
		end
	end
	return pool
end

-- The pools on `map`, by key, for the UI checks.
---@param map SPFMapCanvas
---@return table<string, SPFCanvasPool>
function Canvas.Pools(map)
	local view = views[map]
	return view and view.pools or {}
end

--[[ Clicks ]]

-- `filter(pin, button)` sees a pin's click before the pin does, and takes it by returning true (a click with the
-- journey key plans a journey there, JourneyInput.lua).
---@param filter fun(pin: SPFCanvasPin, button: string): boolean?
function Canvas.OnClick(filter)
	clickFilters[#clickFilters + 1] = filter
end

---@param pin SPFCanvasPin
---@param button string
function Canvas.Click(pin, button)
	if pin:ShouldMouseButtonBePassthrough(button) then
		return
	end
	for _, filter in ipairs(clickFilters) do
		if filter(pin, button) then
			return
		end
	end
	if pin.OnMouseClickAction then
		pin:OnMouseClickAction(button)
	end
end

-- Whether the pointer is on the pin where it takes the mouse. IsMouseOver tests the frame's rect, not its hit rect: the
-- goal pin's art and hit rect rise half a pin above its frame (StopPin.lua), so a click on the top half of the art
-- was dropped. The client's own mouse focus follows the hit rect.
---@param pin SPFCanvasPin
---@return boolean
local function UnderMouse(pin)
	if pin.IsMouseMotionFocus then
		return pin:IsMouseMotionFocus() == true
	end
	return pin:IsMouseOver()
end

clicks = CreateFrame("Frame")
clicks:SetScript("OnEvent", function(_, event, button)
	if event == "GLOBAL_MOUSE_DOWN" then
		pressed, pressedButton = nil, button
		if hovered and hovered:IsVisible() and UnderMouse(hovered) then
			pressed = hovered
			pressed:SetPressed(true)
		end
		return
	end
	local pin = pressed
	pressed = nil
	if pin then
		pin:SetPressed(false)
	end
	if pin and pin == hovered and button == pressedButton and pin:IsVisible() and UnderMouse(pin) then
		ns.core.SafeCall("map pin click", Canvas.Click, pin, button)
	end
end)

--[[ ForeverMapMarkers ]]

-- The Forever addons' markers on the world map, for each other: Tweaks Forever keeps its dungeon entrances clear of
-- them. With every addon drawing on frames of its own, none can find another's through the map's pin pools any more.
-- Each addon publishes a copy of the global table with one function of its own added under its folder name (a
-- field written into a table another addon made would be a write into that addon's state), and readers look the
-- global up each time:
--   ForeverMapMarkers[addonName] = function(map) -> { { x = number, y = number, kind = string }... }
-- `map` is the map frame (WorldMapFrame); x and y are the shown markers' fractions on map:GetMapID(), in a fresh table
-- the caller may keep. A function never errors and returns an empty table for a map it does not draw on.
-- The table is the family's own, not Blizzard's: this addon adds its function to a copy it then publishes.
local markers = {}
for name, fn in pairs(ForeverMapMarkers or {}) do
	markers[name] = fn
end
ForeverMapMarkers = markers
markers.ShortestPathForever = function(map)
	local list, view = {}, views[map]
	if not (view and view.shown and view.layer:IsShown()) then
		return list
	end
	for _, pool in pairs(view.pools) do
		if pool.marker and pool.parent:IsShown() then
			for pin in pool:EnumerateActive() do
				local x, y = pin:GetPosition()
				if x and pin:IsShown() then
					list[#list + 1] = { x = x, y = y, kind = pool.marker }
				end
			end
		end
	end
	return list
end
