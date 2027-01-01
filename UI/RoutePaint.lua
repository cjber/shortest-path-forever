---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- Copies Strokes.lua's strokes onto pooled regions, for the map's line, the minimap's and RouteTransports.lua's.

local DOT_TEXTURE, MARK_TEXTURE = "Interface\\AddOns\\ShortestPathForever\\media\\Dot", "Interface\\Buttons\\WHITE8X8"
local UNDER_ALPHA = 0.5
-- Strokes painted between reads of the clock.
local PAINT_STEP = 8

local RoutePaint = {}
ns.RoutePaint = RoutePaint

---@alias SPFLinePool { core: Line[], under: Line[], n: integer, shown: integer }
---@alias SPFSpritePool { core: Texture[], under: Texture[], dots: boolean[], n: integer, shown: integer }

---@return { line: SPFLinePool, sprite: SPFSpritePool }
function RoutePaint.Pools()
	return {
		line = { core = {}, under = {}, n = 0, shown = 0 },
		sprite = { core = {}, under = {}, dots = {}, n = 0, shown = 0 },
	}
end

-- A painting starts over. One cut short has shown regions past the last whole painting's, so the larger count stands.
local function StartPool(pool)
	pool.shown, pool.n = math.max(pool.shown, pool.n), 0
end

-- Hides the regions the last painting showed and this one did not use.
local function HidePool(pool)
	for index = pool.n + 1, pool.shown do
		pool.core[index]:Hide()
		pool.under[index]:Hide()
	end
	pool.shown = pool.n
end

local function PlaceSprite(region, owner, w, h, cx, cy, alpha)
	region:SetAlpha(alpha)
	region:SetSize(w, h)
	region:SetPoint("CENTER", owner, "TOPLEFT", cx, cy)
	region:Show()
end

local function PlaceLine(region, owner, thickness, x1, y1, x2, y2, alpha)
	region:SetAlpha(alpha)
	region:SetThickness(thickness)
	region:SetStartPoint("TOPLEFT", owner, x1, y1)
	region:SetEndPoint("TOPLEFT", owner, x2, y2)
	region:Show()
end

-- Breadcrumbs and jump marks paint as centred Textures (preserving shape under overlays and zoom); continuous segments
-- paint as Lines. Starts at `first` and yields once `finish` passes on debugprofilestop's clock.
---@param owner SPFRoutePin|SPFMinimapRoute
---@param strokes SPFStrokes
---@param first integer
---@param finish? number
---@return integer?
function RoutePaint.Paint(owner, strokes, first, finish)
	local linePool, spritePool = owner.paint.line, owner.paint.sprite
	if first == 1 then
		StartPool(linePool)
		StartPool(spritePool)
	end
	local layer = owner.strokeLayer or owner
	for index = first, strokes.n do
		if finish and index % PAINT_STEP == 0 and debugprofilestop() >= finish then
			owner.used = math.max(owner.used, index - 1)
			return index
		end
		local x1, y1, x2, y2 = strokes.x1[index], strokes.y1[index], strokes.x2[index], strokes.y2[index]
		local alpha, isDot = strokes.alpha[index], strokes.dot[index]
		if isDot or strokes.mark[index] then
			local slot = spritePool.n + 1
			spritePool.n = slot
			local sprite, underline = spritePool.core[slot], spritePool.under[slot]
			if not sprite then
				underline, sprite = layer:CreateTexture(nil, "ARTWORK", nil, -1), layer:CreateTexture(nil, "ARTWORK")
				underline:SetVertexColor(0.04, 0.04, 0.04)
				if underline.SetSnapToPixelGrid then
					underline:SetSnapToPixelGrid(false)
					sprite:SetSnapToPixelGrid(false)
				end
				spritePool.core[slot], spritePool.under[slot] = sprite, underline
			end
			if spritePool.dots[slot] ~= isDot then
				spritePool.dots[slot] = isDot
				local file = isDot and DOT_TEXTURE or MARK_TEXTURE
				sprite:SetTexture(file) -- art-ok: a route breadcrumb dot or jump cross bar
				underline:SetTexture(file) -- art-ok: the same mark's dark outline
			end
			local cx, cy = (x1 + x2) / 2, (y1 + y2) / 2
			local w, h, uw, uh = strokes.width[index], strokes.width[index], strokes.under[index], strokes.under[index]
			if not isDot then
				local dx, dy = math.abs(x2 - x1), math.abs(y2 - y1)
				w, h, uw, uh = dx >= dy and dx or w, dx >= dy and h or dy, dx >= dy and dx or uw, dx >= dy and uh or dy
			end
			PlaceSprite(underline, owner, uw, uh, cx, cy, alpha * UNDER_ALPHA)
			sprite:SetVertexColor(strokes.color[index]:GetRGBA())
			PlaceSprite(sprite, owner, w, h, cx, cy, alpha)
		else
			local slot = linePool.n + 1
			linePool.n = slot
			local line, underline = linePool.core[slot], linePool.under[slot]
			if not line then
				underline, line = layer:CreateLine(nil, "ARTWORK", nil, -1), layer:CreateLine(nil, "ARTWORK")
				underline:SetColorTexture(0.04, 0.04, 0.04, 1)
				line:SetColorTexture(1, 1, 1, 1)
				linePool.core[slot], linePool.under[slot] = line, underline
			end
			local ux, uy = strokes.ux[index], strokes.uy[index]
			PlaceLine(underline, owner, strokes.under[index], x1 - ux, y1 - uy, x2 + ux, y2 + uy, alpha * UNDER_ALPHA)
			line:SetVertexColor(strokes.color[index]:GetRGBA())
			PlaceLine(line, owner, strokes.width[index], x1, y1, x2, y2, alpha)
		end
	end
	HidePool(linePool)
	HidePool(spritePool)
	owner.used = strokes.n
end
