---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- The ways the minimap is looked through: the game's own view, the one the route line draws through, and the face a
-- click lands on.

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
-- The route line is drawn to the same face (UI/Route.lua).
ns.IsSquareMinimap = IsSquareMinimap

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
