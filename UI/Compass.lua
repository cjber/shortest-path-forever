---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end
local L = ns.L

-- A thin ribbon of the game's own parchment ticks across the top of the screen: no panel, no border, the
-- ticks and their letters fading out towards its ends, the destination drawn as the addon's own gold goal pin.
local WIDTH, HEIGHT, POLL_EVERY = 360, 65, 0.1
local TURN, EASE, SETTLED = 2 * math.pi, 18, 0.001
local OVERLAP = 6
-- Pixels over which a tick fades from full strength to nothing at the ribbon's end.
local FADE = 80
-- While the player stands in an arrived stop's area the ribbon tints, quietly, with no glow: the same parchment,
-- nudged towards the green of a finished objective.
local TICK_COLOR = { 0.72, 0.67, 0.55, 0.9 }
local ARRIVED_TICK_COLOR = { 0.6, 0.76, 0.58, 0.9 }
local CENTER_COLOR = { 1, 0.82, 0, 1 }
local ARRIVED_CENTER_COLOR = { 0.62, 0.9, 0.55, 1 }
---@class SPFCompassFrame : Frame
---@field ticks SPFCompassTick[]
---@field markers SPFCompassMarker[]
---@field Goal SPFCompassMarker
---@field Stop SPFCompassMarker
---@field Next SPFCompassMarker
---@field Bend SPFCompassMarker
---@field Center Texture
---@field Distance FontString
---@field behind boolean
---@field arrived? boolean tints the ribbon while the player is in an arrived stop's area
---@field Time FontString
---@field timeAt? number
---@field timeText? string
---@field updating? boolean
---@field facing? number
---@field rawFacing? number
---@field x? number
---@field y? number
---@field map? number
---@field metres? boolean
---@field distance? number
---@field distanceOwner? SPFCompassMarker
---@field dirty? boolean
---@field idle number
---@field ticker? FunctionContainer
---@field Backdrop Texture
---@field Mover Texture
---@field MoverHint FontString
---@type SPFCompassFrame
local frame
local OnUpdate
-- Being placed (Settings: Move the compass): shown without a journey and taking the mouse it otherwise ignores.
local moving = false
local TRANSPORTS = { boat = true, zeppelin = true, lift = true, tram = true, portal = true }

local function Difference(angle, facing)
	return (angle - facing + math.pi) % TURN - math.pi
end

-- Facing and bearings both increase westward; east belongs on the right of the strip.
local function Offset(angle, facing)
	return -Difference(angle, facing) * WIDTH / math.pi
end

-- The icon is a transport kind (drawn as the map draws it), a file path, or an atlas name.
local function SetIcon(marker, icon, grey)
	grey = grey == true
	if marker.icon == icon and marker.grey == grey then
		return false
	end
	marker.icon, marker.grey = icon, grey
	marker:SetDesaturated(grey)
	if TRANSPORTS[icon] then
		ns.SetTransportIcon(marker, icon, marker.size)
	elseif icon:find("\\", 1, true) then
		ns.Art.Icon(marker, icon, marker.size)
	else
		ns.Art.Fit(marker, icon, marker.size, marker.size)
	end
	return true
end

-- The numbered marker a route stop carries, when it has art; any other stop wears the goal pin.
local function StopNumber(stop)
	return ns.NumberFile(stop and stop.number) or ns.PIN_FILE
end

local function StopIcon(stop)
	if stop and stop.kind == "dock" then
		local kind = ns.DockKind(stop.id)
		return TRANSPORTS[kind] and kind or StopNumber(stop), true
	elseif stop and stop.kind == "taxi" then
		local taxi = ns.TaxiNodes[stop.id]
		-- An undiscovered point is its side's boot in grey, as on the map (#1725).
		return ns.Art.FlightAtlas(taxi and taxi.faction), true, stop.undiscovered
	end
	return StopNumber(stop), false
end

local function SamePlace(a, b)
	return a == b
		or (a.map == b.map and (a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 <= 1 and not (a.z and b.z and math.abs(a.z - b.z) > 1))
end

-- The ribbon's colour for the journey's state: the parchment gold, or the quieter green of having arrived.
---@param arrived boolean
local function Paint(arrived)
	local tick = arrived and ARRIVED_TICK_COLOR or TICK_COLOR
	for _, mark in ipairs(frame.ticks) do
		mark:SetColorTexture(tick[1], tick[2], tick[3], tick[4])
	end
	local center = arrived and ARRIVED_CENTER_COLOR or CENTER_COLOR
	frame.Center:SetColorTexture(center[1], center[2], center[3], center[4])
end

local function Place(marker, x, y, map, facing, index)
	local point = marker.target
	if point and point.kind == "dock" then
		point = ns.DockPoint(point.id)
	end
	marker.point, marker.visible, marker.replacement = point, false, nil
	-- Coordinates on opposite sides of a loading screen have no shared bearing.
	if not point or point.map ~= map then
		marker:Hide()
		return
	end
	local offset = Offset(math.atan2(point.y - y, point.x - x), facing)
	marker.offset = math.max(-WIDTH / 2, math.min(WIDTH / 2, offset))
	for i = 1, index - 1 do
		local other = frame.markers[i]
		if other.visible and (SamePlace(point, other.point) or math.abs(marker.offset - other.offset) <= OVERLAP) then
			marker.replacement = other
			marker:Hide()
			return
		end
	end
	-- The row hangs low enough that the 14-unit letters under the major ticks clear its top edge: the ticks and their
	-- gap end 20 units under the frame's top and the letters at 34, so the tallest marker (Bend, 20) is centred at 45,
	-- a unit clear. The distance, 2 under that marker, ends 2 units past the frame, which the clamp keeps on screen.
	marker:SetPoint("CENTER", frame, "CENTER", marker.offset, -12.5)
	marker:Show()
	marker.visible = true
end

local function Render(x, y, map)
	for _, tick in ipairs(frame.ticks) do
		local offset = Offset(tick.angle, frame.facing)
		local visible = math.abs(offset) <= WIDTH / 2
		-- A smooth ramp rather than a cutoff: the ribbon has no edges of its own, so it dissolves into the world.
		local edge = math.max(0, math.min(1, (WIDTH / 2 - math.abs(offset)) / FADE))
		local alpha = edge * edge * (tick.major and 1 or 0.65)
		tick:SetShown(visible)
		if visible then
			tick:SetPoint("TOP", frame, "TOP", offset, -6)
			tick:SetAlpha(alpha)
		end
		if tick.label then
			tick.label:SetShown(visible)
			tick.label:SetAlpha(alpha)
		end
	end
	for i, marker in ipairs(frame.markers) do
		Place(marker, x, y, map, frame.facing, i)
	end
	local bend = frame.Bend
	local owner = bend.visible and bend or bend.replacement
	local point = bend.point
	if owner and point then
		local distance = math.floor(math.sqrt((point.x - x) ^ 2 + (point.y - y) ^ 2))
		if distance ~= frame.distance or frame.metres ~= ns.db.metres then
			frame.metres = ns.db.metres
			frame.distance = distance
			frame.Distance:SetText(ns.FormatDistance(distance))
		end
		-- A merged bend keeps its distance under the surviving destination or transport icon.
		if owner ~= frame.distanceOwner then
			frame.distanceOwner = owner
			frame.Distance:ClearAllPoints()
			frame.Distance:SetPoint("TOP", owner, "BOTTOM", 0, -2)
		end
		frame.Distance:Show()
	else
		frame.Distance:Hide()
	end
	-- Facing away dims every marker and the distance under the next point; the turn after hides, so two markers never
	-- stack at the strip's edge. A merged bend keeps pointing with the marker that survived it.
	local behind = false
	local cue = owner and owner.point
	if cue then
		local angle = Difference(math.atan2(cue.y - y, cue.x - x), frame.facing)
		behind = ns.TurnAround.Behind(angle, frame.behind)
	end
	frame.behind = behind
	local alpha = behind and ns.BEHIND_ALPHA or 1
	frame.Goal:SetAlpha(alpha)
	frame.Stop:SetAlpha(alpha)
	frame.Bend:SetAlpha(alpha)
	frame.Next:SetAlpha(behind and alpha or 0.6)
	frame.Distance:SetAlpha(alpha)
	if behind then
		frame.Next:Hide()
		frame.Next.visible = false
	end
end

-- Beside the distance, with "Show the time left" on: the time left exactly as the tracker's header gives it (the corpse
-- run's while you run back, none while a plan is being worked out). Read once per second of GetTime, the header's own
-- tick, or when the journey changes; written only when it changes, so a turning compass costs nothing.
local function HideTime()
	if frame.timeText ~= nil or frame.timeAt ~= nil then
		frame.Time:Hide()
	end
	frame.timeText, frame.timeAt = nil, nil
end

local function RenderTime(changed)
	if not (ns.db.compassTime and frame.Distance:IsShown()) then
		HideTime()
		return
	end
	local second = math.floor(GetTime())
	if not changed and second == frame.timeAt then
		return
	end
	frame.timeAt = second
	local text = ns.JourneyLeft()
	if text ~= frame.timeText then
		frame.timeText = text
		if text then
			frame.Time:SetText(text)
		end
	end
	frame.Time:SetShown(text ~= nil)
end

local function SetUpdating(running)
	if frame.updating ~= running then
		frame.updating = running
		frame:SetScript("OnUpdate", running and OnUpdate or nil)
	end
end

local function Guidance()
	if ns.db.compass and ns.db.journey and ns.IsJourneyGuided() then
		local bend, nextBend, stop, goal = ns.GuideTargets()
		local arrived = ns.ArrivalStop and ns.ArrivalStop()
		if bend or arrived then
			return bend, nextBend, stop, goal, arrived
		end
	end
end

local function HeadingEnabled()
	return ns.db.compass and ns.db.compassWithoutJourney
end

local function Update(elapsed)
	local bend, nextBend, stop, goal, arrived = Guidance()
	local guided = bend or arrived
	if not (guided or HeadingEnabled()) then
		HideTime()
		frame.behind = false
		frame:SetShown(moving)
		frame:SetAlpha(1)
		SetUpdating(false)
		return
	end
	local x, y, map
	if guided then
		local _
		x, y, _, map = ns.JourneyPosition()
	end
	local facing = GetPlayerFacing()
	if not (canaccessvalue(facing) and facing) or (guided and not (x and y and map)) then
		frame.behind = false
		frame:SetAlpha(0)
		frame.facing = nil
		SetUpdating(false)
		return
	end
	local moved = x ~= frame.x or y ~= frame.y or map ~= frame.map or facing ~= frame.rawFacing
	-- The goal pin leaves the compass while a turn stands between you and it, so the turn's 1 is the only thing to
	-- aim for; it returns when the bend has merged into the goal.
	local goalTarget = bend and goal and SamePlace(goal, bend) and goal or nil
	local changed = frame.dirty
		or not frame.facing
		or bend ~= frame.Bend.target
		or nextBend ~= frame.Next.target
		or stop ~= frame.Stop.target
		or goalTarget ~= frame.Goal.target
	local icon, specific, grey = StopIcon(stop)
	changed = SetIcon(frame.Stop, icon, grey) or changed
	frame.Goal.target, frame.Stop.target, frame.Bend.target, frame.Next.target = goalTarget, stop, bend, nextBend
	-- A named transport is more useful than a generic pin; the final destination outranks walking bends.
	frame.markers[1], frame.markers[2] = specific and frame.Stop or frame.Goal, specific and frame.Goal or frame.Stop
	if (arrived ~= nil) ~= frame.arrived then
		frame.arrived = arrived ~= nil
		Paint(frame.arrived)
		changed = true
	end
	frame.x, frame.y, frame.map, frame.rawFacing = x, y, map, facing
	frame.facing = frame.facing or facing
	local delta = Difference(facing, frame.facing)
	local easing = math.abs(delta) > SETTLED
	if easing then
		-- Exponential decay is frame-rate independent and crosses north by the shortest arc.
		frame.facing = (frame.facing + delta * (1 - math.exp(-EASE * elapsed))) % TURN
	else
		frame.facing = facing
	end
	if moved or changed or delta ~= 0 then
		frame:SetAlpha(1)
		Render(x, y, map)
	end
	RenderTime(changed)
	frame.dirty = false
	frame.idle = moved and 0 or frame.idle + elapsed
	SetUpdating(easing or frame.idle < 0.15)
end

OnUpdate = function(_, elapsed)
	Update(elapsed)
end

local TOP = -42

local function Placed()
	return ns.Mover.GetPlace(ns.db, "compass") ~= nil
end

local function Poll()
	if not Placed() and not frame:IsMouseEnabled() then
		ns.Mover.Stock(frame, TOP)
	end
	-- Mouse turns and moving transports need not send a player movement event.
	if not frame.updating then
		Update(0)
	end
end

local function Wake()
	frame.idle = 0
	SetUpdating(true)
end

local function OnShow()
	frame.ticker = C_Timer.NewTicker(POLL_EVERY, Poll)
	frame:RegisterEvent("PLAYER_STARTED_MOVING")
	frame:RegisterEvent("PLAYER_STARTED_TURNING")
	frame:RegisterEvent("PLAYER_ENTERING_WORLD")
	-- Each Edit Mode layout has its own place: picked while shown here, or while hidden, caught on this show.
	pcall(frame.RegisterEvent, frame, "EDIT_MODE_LAYOUTS_UPDATED")
	if frame.layout ~= ns.Mover.LayoutKey() then
		Anchor()
	end
	Wake()
end

local function OnHide()
	SetUpdating(false)
	if frame.ticker then
		frame.ticker:Cancel()
		frame.ticker = nil
	end
	frame:UnregisterAllEvents()
	frame.facing = nil
	frame.behind = false
	HideTime()
end

-- Where the player dragged it, else the stock place under the top of the screen. The client keeps a clamped frame
-- on screen, so a place saved at another resolution or scale cannot strand it. Saved points and the stock offset
-- are in screen pixels, so both are converted into the scaled frame's own units.
local function RelativeScale()
	local scale = frame:GetEffectiveScale() / UIParent:GetEffectiveScale()
	return scale > 0 and scale or 1
end

-- The stock place stands beside the quest tracker and ForeverCore's column when they reach it (Mover.Stock).
local function Anchor()
	frame.layout = ns.Mover.LayoutKey()
	if Placed() then
		local scale = RelativeScale()
		frame:ClearAllPoints()
		local x, y = ns.Mover.GetPlace(ns.db, "compass")
		---@cast x number
		---@cast y number
		frame:SetPoint("CENTER", UIParent, "BOTTOMLEFT", x / scale, y / scale)
	else
		ns.Mover.Stock(frame, TOP, nil, true)
	end
end

local function ApplyScale()
	frame:SetScale((ns.db.compassScale or 100) / 100)
end

-- A dark band behind the marks for ground whose colours swallow them; none by default, so the compass floats.
local function ApplyBackground()
	local opacity = math.max(0, math.min(100, tonumber(ns.db.compassBackground) or 0))
	frame.Backdrop:SetColorTexture(0, 0, 0, opacity / 100)
	frame.Backdrop:SetShown(opacity > 0)
end

local function Create()
	local compass = CreateFrame("Frame", "ShortestPathForeverCompass", UIParent)
	---@cast compass SPFCompassFrame
	frame = compass
	frame:SetSize(WIDTH, HEIGHT)
	ApplyScale()
	frame:SetClampedToScreen(true)
	Anchor()
	frame:SetFrameStrata("LOW")
	-- Drag to move, Shift-drag for fine placing (Mover.lua).
	ns.Mover.Attach(frame, function()
		local scale = RelativeScale()
		local x, y = frame:GetCenter()
		ns.Mover.SetPlace(ns.db, "compass", x * scale, y * scale)
		Anchor()
	end)
	frame:SetScript("OnMouseUp", function(_, button)
		if button == "RightButton" then
			ns.Mover.SetPlace(ns.db, "compass", nil, nil)
			Anchor()
		end
	end)
	-- Click-through until it is being placed. Last: the client turns a frame's mouse on when it is given a mouse
	-- script or registered for drag.
	frame:EnableMouse(false)
	frame.Backdrop = frame:CreateTexture(nil, "BACKGROUND", nil, -1)
	frame.Backdrop:SetAllPoints()
	ApplyBackground()
	frame.Mover = frame:CreateTexture(nil, "BACKGROUND")
	frame.Mover:SetAllPoints()
	frame.Mover:SetColorTexture(0, 0, 0, 0.5)
	frame.Mover:Hide()
	frame.MoverHint = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	frame.MoverHint:SetPoint("BOTTOM", frame, "BOTTOM", 0, 4)
	frame.MoverHint:SetText(L["Drag to move; Shift-drag or the arrow keys to nudge. Right-click to reset."])
	frame.MoverHint:Hide()
	frame.ticks = {}
	local directions = { L["N"], L["W"], L["S"], L["E"] }
	for index = 0, 23 do
		---@class SPFCompassTick : Texture
		---@field angle number
		---@field major boolean
		---@field label? FontString
		local tick = frame:CreateTexture(nil, "ARTWORK")
		tick.angle = index * TURN / 24
		tick.major = index % 6 == 0
		-- The parchment gold the map's own marks are drawn in, bold enough to read over stone or snow, with no
		-- panel behind it.
		tick:SetColorTexture(TICK_COLOR[1], TICK_COLOR[2], TICK_COLOR[3], TICK_COLOR[4])
		tick:SetSize(2, tick.major and 10 or 6)
		if tick.major then
			-- The game's own medium label font: Friz 14 in the gold it gives its interface text, with the shadow
			-- that keeps the letters legible over snow or sand, instead of a panel behind them (FontStyles.xml,
			-- SystemFont_Shadow_Med3).
			tick.label = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalMed3")
			tick.label:SetText(directions[index / 6 + 1])
			tick.label:SetPoint("TOP", tick, "BOTTOM", 0, -4)
		end
		frame.ticks[#frame.ticks + 1] = tick
	end
	frame.Center = frame:CreateTexture(nil, "OVERLAY")
	-- Straight ahead of you, in the gold the game marks your own place in the world with.
	frame.Center:SetColorTexture(CENTER_COLOR[1], CENTER_COLOR[2], CENTER_COLOR[3], CENTER_COLOR[4])
	frame.Center:SetSize(2, 12)
	frame.Center:SetPoint("TOP", frame, "TOP", 0, -3)
	for _, name in ipairs({ "Goal", "Stop", "Next", "Bend" }) do
		---@class SPFCompassMarker : Texture
		---@field size number
		---@field icon? string
		---@field target? SPFPoint|SPFPlace
		---@field point? SPFPoint
		---@field visible boolean
		---@field replacement? SPFCompassMarker
		---@field offset number
		local marker = frame:CreateTexture(nil, "OVERLAY")
		marker.size = name == "Bend" and 20 or name == "Next" and 16 or 18
		-- The goal wears the addon's own pin; the turns wear numbered markers, 1 for the next and 2 for the one after.
		SetIcon(marker, name == "Goal" and ns.PIN_FILE or ns.NumberFile(name == "Next" and 2 or 1) --[[@as string]])
		frame[name] = marker
	end
	-- The goal and stop at full strength; the turn after the next one is dimmer still.
	frame.Goal:SetAlpha(1)
	frame.Stop:SetAlpha(1)
	frame.Bend:SetAlpha(1)
	frame.Next:SetAlpha(0.6)
	frame.markers = { frame.Goal, frame.Stop, frame.Bend, frame.Next }
	frame.Distance = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	frame.Time = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	-- Beside the distance rather than under it, inside the compass's band and its clamp to the screen.
	frame.Time:SetPoint("LEFT", frame.Distance, "RIGHT", 6, 0)
	frame.Time:Hide()
	frame.behind = false
	frame.idle = 0
	frame:SetScript("OnShow", OnShow)
	frame:SetScript("OnHide", OnHide)
	frame:SetScript("OnEvent", function(_, event)
		if event == "EDIT_MODE_LAYOUTS_UPDATED" then
			Anchor()
		end
		Wake()
	end)
	frame:Hide()
end

function ns.RefreshCompass()
	local bend, _, _, _, arrived = Guidance()
	if moving or bend or arrived or HeadingEnabled() then
		if not frame then
			Create()
		end
		frame.dirty = true
		frame:Show()
		Update(0)
	elseif frame then
		frame:Hide()
	end
end

---@return boolean
function ns.CompassMoving()
	return moving
end

---@param value number
function ns.SetCompassScale(value)
	if type(value) == "number" then
		ns.db.compassScale = value
	end
	if frame then
		ApplyScale()
		Anchor()
	end
	ns.RefreshCompass()
end

---@param value number
function ns.SetCompassBackground(value)
	if type(value) == "number" then
		ns.db.compassBackground = value
	end
	if frame then
		ApplyBackground()
	end
end

---@param value boolean
function ns.MoveCompass(value)
	moving = value
	ns.RefreshCompass()
	if frame then
		frame:EnableMouse(moving)
		frame.Mover:SetShown(moving)
		frame.MoverHint:SetShown(moving)
	end
end
