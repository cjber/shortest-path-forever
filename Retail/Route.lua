---@type string, SPFNamespace
local _, ns = ...
if ns.broken then
	return
end

function ns.RetailRoute(paint, colors, goalArt)
	local canvas = ns.Canvas
	local view, layer, pin, goal
	local paths, strokes = {}, ns.Strokes.New()
	colors.fly = colors.walk

	local function Draw()
		if not layer then
			return
		end
		layer:Hide()
		if not goal or not view.shown or view.width <= 0 or view.height <= 0 or not ns.RetailNumber(view.mapID) then
			return
		end
		local mapID = view.mapID
		local x, y = ns.ProjectToMap(goal, mapID)
		pin:Hide()
		if x and x >= 0 and x <= 1 and y >= 0 and y <= 1 then
			goalArt(pin, false, 29 / view.scale)
			pin:SetPoint("BOTTOM", layer, "TOPLEFT", x * view.width, -y * view.height)
			pin:Show()
		end
		ns.Strokes.Map(strokes, ns.db.mapLine and paths or {}, {
			mapID = mapID,
			position = ns.ProjectToMap,
			colors = colors,
			current = 1,
			width = view.width,
			height = view.height,
			scale = layer:GetEffectiveScale(),
			zoom = view.scale,
		})
		paint(layer, strokes, 1)
		layer:Show()
	end

	local function Attach()
		if not layer and WorldMapFrame and WorldMapFrame:GetCanvas() then
			view = canvas.Watch(WorldMapFrame, Draw)
			layer = canvas.FrameUnder("Frame", view.layer)
			layer:SetAllPoints(view.layer)
			layer:SetFrameLevel(view:Level())
			layer:EnableMouse(false)
			layer.lines, layer.underlines, layer.dots, layer.used = {}, {}, {}, 0
			pin = layer:CreateTexture(nil, "OVERLAY")
		end
	end

	function ns.SetJourneyRoute(destination, plan, first)
		goal, paths = destination, {}
		if goal then
			Attach()
		end
		if plan then
			for i = first, #plan.legs do
				local leg = plan.legs[i]
				paths[#paths + 1] = { mode = leg.travel or leg.mode, points = ns.PlanContext.LegPoints(leg) }
			end
		end
		Draw()
	end

	ns.RefreshRouteLines = Draw
	local events = CreateFrame("Frame")
	events:RegisterEvent("WORLD_MAP_OPEN")
	events:SetScript("OnEvent", function()
		if goal then
			Attach()
			Draw()
		end
	end)
end
