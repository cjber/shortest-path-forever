-- Run from the repository root: luajit tests/openmap_spec.lua
-- UI/OpenMap.lua against OpenMap's published API (release v0.5.0-beta: OpenMapAPI major 1, version 2): an absent
-- OpenMap, an older one and another major leave the addon on its own map fractions; a stitched one places a world
-- point on the canvas by the API, keeps the fractions past 0..1 that the stitched view reaches, and reports the top
-- of its art. A failing API is the same as none at all.
local checks = 0
local function check(value, message)
	checks = checks + 1
	assert(value, message)
end

-- Journey points are already in the continent's yards.
_G.C_Map = {
	GetWorldPosFromMapPos = function()
		error("a journey's world yards must not be projected again")
	end,
}
_G.CreateVector2D = function(x, y)
	return { x = x, y = y }
end

local ns = {}
assert(loadfile("UI/OpenMap.lua"))("ShortestPathForever", ns)
local OpenMap = ns.OpenMapAddon
check(OpenMap ~= nil, "the module is on the namespace")

-- No OpenMap at all: nothing changes.
_G.OpenMapAPI = nil
check(OpenMap.API() == nil, "no API")
check(OpenMap.Stitched() == false, "not stitched")
check(OpenMap.TopLevel() == nil, "no art level")
check(OpenMap.Canvas({ map = 1, x = 1, y = 2 }) == nil, "no canvas placement")

-- Version 1 has no canvas or art level, and another major is not ours to read.
_G.OpenMapAPI = {
	major = 1,
	version = 1,
	IsStitched = function()
		return true
	end,
}
check(OpenMap.API() == nil, "version 1 is too old")
_G.OpenMapAPI = {
	major = 2,
	version = 2,
	IsStitched = function()
		return true
	end,
}
check(OpenMap.API() == nil, "a new major version is not read")

-- Version 2, loaded but not stitching: still the addon's own map fractions.
_G.OpenMapAPI = {
	major = 1,
	version = 2,
	IsStitched = function()
		return false
	end,
	ArtTopLevel = function()
		return 4000
	end,
	CanvasFromWorldPos = function()
		return 0.25, 0.75
	end,
}
check(OpenMap.API() ~= nil, "version 2 is read")
check(OpenMap.Stitched() == false, "loaded but not stitching")
check(OpenMap.TopLevel() == nil, "no art level while not stitching")
check(OpenMap.Canvas({ map = 1, x = 1, y = 2 }) == nil, "no canvas placement while not stitching")

-- Stitching: OpenMap places the world point on its canvas.
local given = {}
_G.OpenMapAPI = {
	major = 1,
	version = 2,
	IsStitched = function()
		return true
	end,
	ArtTopLevel = function()
		return 4000
	end,
	CanvasFromWorldPos = function(continent, cx, cy)
		given[#given + 1] = { continent = continent, x = cx, y = cy }
		if continent == 1 then
			return -0.5, 1.25
		end
	end,
}
check(OpenMap.Stitched() == true, "stitching")
check(OpenMap.TopLevel() == 4000, "the top of the art")
local x, y = OpenMap.Canvas({ map = 1, x = 3, y = 4 })
check(given[1] and given[1].continent == 1, "the continent the world point is on")
check(given[1].x == 3 and given[1].y == 4, "the world yards are passed through")
check(x == -0.5 and y == 1.25, "canvas fractions past the host map are kept, so neighbours draw")
-- Version 7's controller view: OpenMap's own canvas over Blizzard's see-through map. A point goes through the
-- client's projection to its uiMap and WorldFromMap onto the stitched world, and the view's frame gives its bounds.
local padParent = {
	GetWidth = function()
		return 1000
	end,
	GetHeight = function()
		return 700
	end,
}
local padCanvas = {
	GetWidth = function()
		return 2000
	end,
	GetHeight = function()
		return 1000
	end,
	GetScale = function()
		return 2
	end,
	GetParent = function()
		return padParent
	end,
}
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
		return padCanvas, 947, 0.5, 0.5, 4
	end,
	WorldFromMap = function(uiMap, u, v)
		if uiMap == 1414 then
			return u, v
		end
	end,
}
local projection = _G.C_Map
_G.C_Map = {
	GetMapPosFromWorldPos = function()
		return 1414, {
			GetXY = function()
				return 0.52, 0.5
			end,
		}
	end,
}
check(OpenMap.Stitched() == false, "the controller view is not the stitched map")
check(OpenMap.PadActive(), "the controller view is seen")
local pad, padMapID, pu, pv, padZoom = OpenMap.PadMap()
check(pad == padCanvas and padMapID == 947 and pu == 0.5 and pv == 0.5 and padZoom == 4, "its canvas and view")
check(OpenMap.Wide(), "the controller view runs past the host map")
local left, right, top, bottom = OpenMap.PadRect()
check(left == 0.375 and right == 0.625, "the view's horizontal bounds")
check(top == 0.5 - 350 / 2000 and bottom == 0.5 + 350 / 2000, "the view's vertical bounds")
local padX, padY = OpenMap.Canvas({ map = 1, x = 3, y = 4 })
check(padX == 0.52 and padY == 0.5, "a world point lands on OpenMap's controller canvas")
-- The controller view arrived in version 7: an older OpenMap keeps the map underneath, and the view hidden
-- leaves every caller there too.
_G.OpenMapAPI.version = 6
check(OpenMap.PadActive() == false and OpenMap.Canvas({ map = 1, x = 3, y = 4 }) == nil, "an older version has none")
_G.OpenMapAPI.version, _G.OpenMapAPI.GetPadMap = 7, function()
	return padCanvas, 947, 0.5, 0.5, 4
end
_G.OpenMapAPI.Showing = function()
	return false
end
check(OpenMap.PadActive() == false, "a hidden controller view is not read")
_G.OpenMapAPI.Showing = function()
	return "pad"
end
_G.C_Map = projection
_G.OpenMapAPI = {
	major = 1,
	version = 2,
	IsStitched = function()
		return true
	end,
	ArtTopLevel = function()
		return 4000
	end,
	CanvasFromWorldPos = function(continent, cx, cy)
		given[#given + 1] = { continent = continent, x = cx, y = cy }
		if continent == 1 then
			return -0.5, 1.25
		end
	end,
}
-- A point the client cannot place, a point of the wrong shape, and one the API fails on.
check(OpenMap.Canvas({ map = 2, x = 1, y = 1 }) == nil, "a point off the world")
check(OpenMap.Canvas({ map = 1 }) == nil, "a point without its yards")
check(OpenMap.Canvas("nowhere") == nil, "not a point at all")
_G.OpenMapAPI.CanvasFromWorldPos = function()
	error("OpenMap broke")
end
check(OpenMap.Canvas({ map = 1, x = 3, y = 4 }) == nil, "an API that fails leaves the addon on its own map")

print(("openmap_spec: %d checks: API gating, canvas placement, art level, failures ok"):format(checks))
