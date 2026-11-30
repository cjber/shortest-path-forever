-- The route line draws through ForeverMinimap's far-zoom view when that addon offers one, and through the game's
-- view radius otherwise; the minimap's click point and transport pins keep the game's view.
local foreverRadius, foreverFacing = nil, nil
local ns = {
	L = {},
	Canvas = { PinMixin = {} },
	Strokes = { New = function() end },
	Init = function() end,
	JourneyPosition = function()
		return 1000, 2000, 0, 1
	end,
}
local env = setmetatable({
	CreateColor = function()
		return {}
	end,
	WorldMapFrame = {},
	CreateFromMixins = function(mixin)
		return setmetatable({}, { __index = mixin })
	end,
	C_Minimap = {
		GetViewRadius = function()
			return 100
		end,
	},
	GetCVar = function()
		return "1"
	end,
	GetPlayerFacing = function()
		return 1.5
	end,
}, { __index = _G })
setfenv(assert(loadfile("UI/Route.lua")), env)("ShortestPathForever", ns)

local radius, facing = ns.MinimapRouteView()
assert(radius == 100 and facing == 1.5, "without ForeverMinimap the route uses the game's turning view")

env.ForeverMinimap = {
	routeView = function()
		return foreverRadius, foreverFacing
	end,
}
radius, facing = ns.MinimapRouteView()
assert(radius == 100 and facing == 1.5, "at the game's own zoom ForeverMinimap answers nil and the game's view stays")

foreverRadius, foreverFacing = 2400, 0
radius, facing = ns.MinimapRouteView()
assert(radius == 2400 and facing == 0, "on ForeverMinimap's far map the route covers its whole view, north up")
radius = ns.MinimapView()
assert(radius == 100, "the click point and transport pins keep the game's view")

foreverFacing = nil
radius, facing = ns.MinimapRouteView()
assert(radius == 2400 and facing == 0, "a missing facing means north up")

env.ForeverMinimap.routeView = function()
	error("broken")
end
radius = ns.MinimapRouteView()
assert(radius == 100, "an error in ForeverMinimap falls back to the game's view")

print("minimap route view checks passed")
