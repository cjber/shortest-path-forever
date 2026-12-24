---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- Boat and zeppelin routes on the world map, drawn by Route.lua's painter while their dock is hovered. Only the hovered
-- dock's are drawn: painting every route unseen took a frame of its own each time the map opened.
local TRANSPORT_TEMPLATE = "ShortestPathForeverTransportPinTemplate"
---@type SPFCanvasPool
local transportPins
---@type SPFCanvasPin?, table<number, boolean>?
local dockHover, hoveredRoutes

-- One mouse-transparent canvas pin holds the hovered dock's routes.
---@class SPFTransportPin : SPFRoutePin
local TransportPin = CreateFromMixins(ns.RoutePinMixin)
TransportPin.madeAtLoad = true

function TransportPin:OnLoad()
	ns.RoutePinMixin.OnLoad(self)
	self:UseFrameLevelType("PIN_FRAME_LEVEL_FOG_OF_WAR")
end

-- The next dock's routes are painted over these, and would show them until done.
function TransportPin:OnReleased()
	ns.RoutePinMixin.OnReleased(self)
	for index = 1, self.used do
		self.lines[index]:Hide()
		self.underlines[index]:Hide()
	end
	self.used = 0
end

-- Dock-to-dock legs preserve intermediate calls and give overview maps the actual crossing endpoints.
---@param paths SPFDrawPath[]
---@param id number
local function AddRoute(paths, id)
	local route = ns.Routes[id]
	for index, stop in ipairs(route.stops) do
		local onward = route.stops[index % #route.stops + 1]
		local leg = {
			mode = route.kind,
			route = id,
			from = ns.Docks[stop.dock],
			to = ns.Docks[onward.dock],
			boarding = stop,
			alighting = onward,
		}
		paths[#paths + 1] = { mode = route.kind, points = ns.Planner.LegPoints(leg, ns.Routes) }
	end
end

function ns.RefreshTransportRoutes()
	if not transportPins then
		return
	end
	transportPins:ReleaseAll()
	if not (hoveredRoutes and ns.db.mapRoutes and WorldMapFrame:IsVisible()) then
		return
	end
	local paths = {}
	for id in pairs(hoveredRoutes) do
		local route = ns.Routes[id]
		if route and (route.kind == "boat" or route.kind == "zeppelin") and ns.RouteShown(route) then
			AddRoute(paths, id)
		end
	end
	if #paths > 0 then
		transportPins:Acquire(paths)
	end
end

---@param owner SPFCanvasPin
---@param routes table<number, boolean>?
function ns.HoverTransportRoutes(owner, routes)
	if not routes and dockHover ~= owner then
		return
	end
	dockHover, hoveredRoutes = routes and owner or nil, routes
	ns.RefreshTransportRoutes()
end

ns.Init(function()
	transportPins = ns.Canvas.Pool(WorldMapFrame, TRANSPORT_TEMPLATE, TransportPin)
	ns.Canvas.Watch(WorldMapFrame, function(_, what)
		if what == "map" then
			ns.RefreshTransportRoutes()
		end
	end)
end)
