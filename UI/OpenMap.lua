---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- OpenMap (the seamless world map addon) offers other addons a small read-only API, OpenMapAPI: major 1, version 2
-- and up. It says where a point in the game's world sits on the stitched map's canvas (CanvasFromWorldPos, in
-- canvas fractions that run past 0..1 wherever the stitched view does), how high its stitched art reaches
-- (ArtTopLevel), whether the map on screen is stitched (IsStitched), and where the cursor is on that map.
-- UI/Canvas.lua watches the canvas while the map is shown, including when stitching starts or stops.
--
-- Version 7 adds the controller view: with the gamepad interface up OpenMap draws its stitched world on a canvas of
-- its own over Blizzard's see-through map (PadView.lua). GetPadMap gives that canvas, the stitched world's map ID,
-- its centre u, v and zoom, and WorldFromMap gives the u, v of a point on any uiMap there. On it this addon draws on
-- OpenMap's canvas, which pans and scales with the view, rather than on the hidden map underneath.
--
-- Every call is a read: nothing here writes to OpenMap, to its settings or to Blizzard's map. An OpenMap that is
-- absent, older than version 2, or of another major version leaves every caller on its own map fractions, exactly
-- as before, and the same applies whenever OpenMap is loaded but not stitching (dungeons and battlegrounds, or the
-- player turned stitching off), including its controller view where it is older than version 7.

local OpenMap = {}
ns.OpenMapAddon = OpenMap
-- OpenMap also submits Shift-clicks directly as "OpenMap". Only its TomTom handoff has a pin of its own.
OpenMap.PinOwner = "OpenMap:Pin"

-- The API version CanvasFromWorldPos and ArtTopLevel arrived in, and the one GetPadMap and WorldFromMap did.
local CANVAS_VERSION, PAD_VERSION = 2, 7

-- OpenMapAPI when it is loaded and new enough for the stitched canvas; nil otherwise.
---@return OpenMapAPI?
function OpenMap.API()
	local api = OpenMapAPI
	if type(api) ~= "table" or api.major ~= 1 or (api.version or 0) < CANVAS_VERSION then
		return nil
	end
	return api
end

-- Whether the world map is showing OpenMap's stitched map now.
---@return boolean
function OpenMap.Stitched()
	local api = OpenMap.API()
	return api ~= nil and api.IsStitched ~= nil and api.IsStitched() == true
end

-- OpenMap's controller view, while it is the map on screen: the canvas it draws the stitched world on, that
-- world's map ID, and its centre u, v and zoom. nil when the view isn't up, or an older OpenMap answers.
---@return Frame? canvas, number? mapID, number? u, number? v, number? zoom
function OpenMap.PadMap()
	local api = OpenMap.API()
	if not (api and api.GetPadMap and (api.version or 0) >= PAD_VERSION) then
		return nil
	end
	if api.Showing and api.Showing() ~= "pad" then
		return nil
	end
	local ok, canvas, mapID, u, v, zoom = pcall(api.GetPadMap)
	if
		ok
		and type(canvas) == "table"
		and type(canvas.GetWidth) == "function"
		and type(u) == "number"
		and type(v) == "number"
	then
		return canvas, mapID, u, v, zoom
	end
end

---@return boolean
function OpenMap.PadActive()
	return OpenMap.PadMap() ~= nil
end

-- The map the journey's drawings are placed on: the controller view's own while it is up, else the map frame's. A
-- point OpenMap cannot place falls back to this map's fractions, so the line and its stops must read the same one.
---@param map SPFMapCanvas
---@return number?
function OpenMap.MapID(map)
	local _, mapID = OpenMap.PadMap()
	return mapID or map:GetMapID()
end

-- What grouping pins reads of a map, answered for the controller view's canvas, where pins wear their zoomed-in size.
local padSurface = {
	GetCanvas = function()
		return (OpenMap.PadMap())
	end,
	GetCanvasScale = function()
		return OpenMap.PadMap():GetScale()
	end,
	GetCanvasZoomPercent = function()
		return 1
	end,
}

-- The canvas pins are drawn on now, whose size and scale say which of them overlap: the controller view's while it is
-- up, never that of the map hidden beneath it.
---@param map SPFMapCanvas
---@return { GetCanvas: (fun(): Frame), GetCanvasScale: (fun(): number), GetCanvasZoomPercent: (fun(): number) }
function OpenMap.Surface(map)
	return OpenMap.PadActive() and padSurface or map
end

-- Whether the map as drawn runs past the host map's rectangle: OpenMap's stitched map or its controller view.
---@return boolean
function OpenMap.Wide()
	return OpenMap.Stitched() or OpenMap.PadActive()
end

-- What of the controller view is on screen, in its canvas fractions (the stitched world's u, v): the view's frame
-- around the canvas's centre, as the map's scroll frame gives its own view.
---@return number? left, number? right, number? top, number? bottom
function OpenMap.PadRect()
	local canvas, _, u, v = OpenMap.PadMap()
	if not canvas then
		return nil
	end
	local view = canvas:GetParent()
	local width, height = canvas:GetWidth(), canvas:GetHeight()
	local scale = canvas:GetScale()
	local viewWidth = view and view:GetWidth()
	local viewHeight = view and view:GetHeight()
	if
		not (
			width
			and height
			and scale
			and viewWidth
			and viewHeight
			and width > 0
			and height > 0
			and scale > 0
			and viewWidth > 0
			and viewHeight > 0
		)
	then
		return nil
	end
	local halfX, halfY = viewWidth / 2 / (width * scale), viewHeight / 2 / (height * scale)
	return u - halfX, u + halfX, v - halfY, v + halfY
end

function OpenMap.ShowsFollowedPin()
	return ns.JourneyOwner() == OpenMap.PinOwner and OpenMap.Stitched()
end

-- Whether the cursor is off the host map's rectangle, the canvas. Unknown, and so false, while there is no canvas
-- or it is not laid out yet. The rectangle, not IsMouseOver: that is false under any frame drawn over the canvas,
-- a tooltip or menu on the map among them, while the cursor is still on the map.
---@param map SPFMapCanvas
---@return boolean
local function OffCanvas(map)
	local canvas = map:GetCanvas()
	if not canvas then
		return false
	end
	local left, bottom, width, height = canvas:GetRect()
	if not (left and bottom and width and height) then
		return false
	end
	local scale = canvas:GetEffectiveScale()
	local x, y = GetCursorPosition()
	x, y = x / scale - left, y / scale - bottom
	return x < 0 or x > width or y < 0 or y > height
end

-- Blizzard clamps its cursor fractions to the host map. On a stitched view the cursor can be
-- over a different zone even when that host map stays where it was.
---@param map SPFMapCanvas
---@return number? uiMapID, number? x, number? y
function OpenMap.CursorMapPoint(map)
	local api = OpenMap.API()
	if api and api.CursorPosition and api.MapAt and api.MapFromWorld and OpenMap.Stitched() then
		local u, v = api.CursorPosition()
		if u == nil or v == nil then
			return nil
		end
		local uiMapID = api.MapAt(u, v)
		if uiMapID then
			local x, y = api.MapFromWorld(uiMapID, u, v)
			return uiMapID, x, y
		end
		return nil
	end
	-- Without OpenMap's cursor the clamp still applies: past the host map's edge, where another addon has scrolled the
	-- view beyond it, the cursor reads as a spot on that edge. A cursor off the canvas is on no map this addon can read.
	if OffCanvas(map) then
		return nil
	end
	local x, y = map:GetNormalizedCursorPosition()
	return map:GetMapID(), x, y
end

-- At the same point, ownership can change while the journey keeps its drawn route.
---@param refresh fun()
function OpenMap.WatchPinOwner(refresh)
	local followed = false
	ShortestPathForever.API.Subscribe(function(changes)
		if changes.stop then
			local current = ns.JourneyOwner() == OpenMap.PinOwner
			if current ~= followed then
				followed = current
				refresh()
			end
		end
	end)
end

-- The frame level OpenMap's stitched art reaches, or nil when it is not stitching (or not built yet): a frame of
-- ours at a fixed level shows over the art only above this.
---@return number?
function OpenMap.TopLevel()
	local api = OpenMap.API()
	if not (api and api.ArtTopLevel and OpenMap.Stitched()) then
		return nil
	end
	return api.ArtTopLevel()
end

-- OpenMap's controller view builds its stitched art in its own canvas up to 80 frame levels over it (PadView.lua's
-- ART_RANGE). A pin there has to stand above that art, and the API gives no art level for this view.
local PAD_ART_LEVEL = 82

-- The frame level a pin takes on the controller view's canvas, over OpenMap's art built beside our frames.
---@param canvas Frame
---@param index? number
---@return number
function OpenMap.PadLevel(canvas, index)
	local base = canvas.GetFrameLevel and canvas:GetFrameLevel() or 0
	return base + PAD_ART_LEVEL + (index or 1)
end

-- What the controller view shows, as Canvas reads a map: its canvas is the whole stitched world, sized and scaled
-- by OpenMap, so a stop's pin wears its zoomed-in size.
---@param map SPFMapCanvas
---@param canvas Frame
---@param mapID? number
---@return number? mapID, number width, number height, number scale, number zoom, number pinScale, boolean stitched
function OpenMap.PadView(map, canvas, mapID)
	local scale = canvas:GetScale()
	if not scale or scale <= 0 then
		scale = 1
	end
	return mapID or map:GetMapID(),
		canvas:GetWidth() or 0,
		canvas:GetHeight() or 0,
		scale,
		1,
		map:GetGlobalPinScale() or 1,
		false
end

-- Places a journey's world point (continent and yards) on the canvas OpenMap draws now: the controller view's
-- stitched world, or the stitched map's canvas past the host map. Returns nil when OpenMap draws neither, or
-- cannot place the point.
---@param point SPFPoint
---@return number?, number?
function OpenMap.Canvas(point)
	if type(point) ~= "table" then
		return nil
	end
	local map, x, y = point.map, point.x, point.y
	if type(map) ~= "number" or type(x) ~= "number" or type(y) ~= "number" then
		return nil
	end
	local pad = OpenMap.PadMap()
	if pad then
		-- The controller view's own canvas is the whole stitched world: a map point goes through WorldFromMap.
		local api = OpenMap.API()
		if not (api and api.WorldFromMap) then
			return nil
		end
		local projected, uiMap, position = pcall(C_Map.GetMapPosFromWorldPos, map, CreateVector2D(x, y))
		if not (projected and uiMap and position) then
			return nil
		end
		local px, py = position:GetXY()
		local placed, u, v = pcall(api.WorldFromMap, uiMap, px, py)
		if placed and type(u) == "number" and type(v) == "number" then
			return u, v
		end
		return nil
	end
	local api = OpenMap.API()
	if not (api and api.IsStitched and api.IsStitched()) then
		return nil
	end
	-- The API is another addon's code: a failure there leaves this addon on its own map fractions.
	local placed, canvasX, canvasY = pcall(api.CanvasFromWorldPos, map, x, y)
	if placed and type(canvasX) == "number" and type(canvasY) == "number" then
		return canvasX, canvasY
	end
	return nil
end
