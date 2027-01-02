---@class SPFNamespace
local ns = select(2, ...)
-- rule-ignore: file-size-no-growth - the arrow and compass share the active walk and its progress

if ns.broken then
	return
end
local L = ns.L

-- Guide follows the walking path, aiming ahead where the ground is clear. Journey places Blizzard's native
-- navigation marker at that aim, or at the destination in direct mode. Stop-only map marks let this arrow lead
-- the walk while the native marker stays at the step's end.
-- This arrow is also the fallback when the marker is unavailable or the player owns tracking. Camelot omits the
-- navigation setting, but its native super-tracked marker does work while its CVar is on.

-- Polled this often while still; every frame while you move or turn, and while the arrow eases round.
local POLL_EVERY = 0.1
-- How fast the arrow swings to a new bearing, as the compass eases its heading (Compass.lua), and when it has settled.
local TURN, EASE, SETTLED = 2 * math.pi, 18, 0.001
-- The native marker's arrow sits this far from its icon.
local RADIUS = 36
-- The arrow turns around the next step's marker at its native 64 pixels, 32 units, inside the arrow's 36-unit orbit;
-- an arrived stop's goal pin is the pin's own square 36.
local ICON_SIZE, STEP_SIZE = 36, 32
-- The distance starts clear of the arrow at the bottom of its orbit, where it points when the way is behind you: its
-- 22 by 18 art reaches 11 units past the orbit at most, turned a little to one side.
local LABEL_DROP = RADIUS + 11 - STEP_SIZE / 2
-- How much lower that is than right under the marker: the screen's edge and the placing hint keep as clear of it.
local LABEL_ROOM = LABEL_DROP - 8
-- A bend this close on the same floor counts as passed, and the arrow turns to the next one.
local PASSED = 25
-- Heights this close are one floor (Floor.lua's SAME); stacked switchback bends are further apart.
local SAME_FLOOR = 3
-- A smoothed walk may have many bends. Keep guidance work independent of its length, even while moving.
local AIM_AHEAD = 4
-- The stock place, under the top of the screen; the cast prompt stands there too.
local TOP = -120
-- The stop's title and objective lines beneath the pin, wrapped and capped so they stay a summary. The arrow's own
-- lines under the distance use the same cap, so the two surfaces say the same few things.
local ARRIVAL_WIDTH, ARRIVAL_TITLE_LINES, ARRIVAL_LINE_LIMIT = 240, 2, 3
---@class SPFArrowFrame : Frame
---@field Icon Texture
---@field iconFile? string the art drawn at the centre, so it is only reset when the step changes
---@field Arrow Texture
---@field Distance FontString
---@field Progress FontString
---@field Lines FontString
---@field ArrivalTitle FontString
---@field ArrivalLines FontString
---@field linesFor? SPFPoint the goal the travel lines were built from
---@field linesDirty? boolean the next draw reads the quest log again
---@field linesOff? boolean the travel objectives are disabled
---@field linesInstruction? string the last walk instruction drawn
---@field travelObjectives? string the travelling objective text read from the quest log
---@field arrivalFor? SPFPoint the stop the arrival lines were built from
---@field arrivalText? string the arrival lines already joined for the pin
---@field arrival? boolean the arrived stop's pin and lines show, with the arrow and distance hidden
---@field behind boolean
---@field Mover Texture
---@field MoverHint FontString
---@field metres? boolean
---@field yards? number
---@field label? string the text last shown under the arrow
---@field labelAt? number the second the time in that label was read
---@field labelMode? string the arrowLabel setting it was built for
---@field angle? number the bearing drawn, easing towards the true one
---@field layout? string the Edit Mode layout it was last placed for
---@field ticker? FunctionContainer
---@field markerTicker? FunctionContainer
---@field updating? boolean
---@field idle number
---@field x? number
---@field y? number
---@field map? number
---@field facing? number
---@type SPFArrowFrame
local frame
local source, path, index, target, placeTarget, native, shared
local bearingOnly
local caveTarget, caveInstruction
-- suffix[i] is the walking distance from path[i] to the last bend along the bends, built when the guide's stops
-- refresh so a moving frame reads it instead of re-walking every remaining segment (WFA-13).
local suffix, suffixCount = {}, 0
local function BuildSuffix()
	suffix, suffixCount = {}, #(path or {})
	local total = 0
	suffix[suffixCount] = 0
	for i = suffixCount, 2, -1 do
		local a, b = path[i - 1], path[i]
		total = total + math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2)
		suffix[i - 1] = total
	end
end
local stepEnd, destination
local revision = 0
local renderedRevision, renderedMetres, renderedMode, renderedSecond, renderedNative, renderedShared
local renderedPoint, renderedDirections
local moving = false
local OnUpdate
---@type SPFCastPromptFrame?
local castPrompt
---@type SPFTeleportPlace?
local castTarget
-- The stop whose area the player is in, drawn as a pin with what to do there (#627).
---@type SPFPoint?
local arrival
local ShowArrival, RefreshTravelLines, NotifyLead
-- Set while the route has a bend but nothing of ours points at it: no position to point from, or a bend on another
-- map with no marker leading there.
local unseen = false
local function Unseen(value)
	if unseen ~= value then
		unseen = value
		NotifyLead()
	end
end

-- Guidance changes that are not a new journey stop or leg: a bend passed, the source walk replaced, or the
-- guideStops setting collapsing what the arrow draws. Core/API.lua turns it into the public Subscribe notice.
local function NotifyGuidance()
	if ns.GuideGuidanceChanged then
		ns.GuideGuidanceChanged()
	end
end

-- Counter-clockwise from north, like GetPlayerFacing: UnitPosition's first value grows north, its second west.
local function Bearing(x, y, point)
	return math.atan2(point.y - y, point.x - x)
end

-- The player's settled floor height, or nil while unknown, missing or on an old map without Floor data.
local function PlayerHeight(map, x, y)
	local floor = ns.Floor
	return floor and floor.Height and floor.Height(map, x, y) or nil
end

-- A bend on another floor is not passed by horizontal proximity. Unknown heights keep the old horizontal progress.
local function SameFloor(height, z)
	return height == nil or z == nil or math.abs(height - z) <= SAME_FLOOR
end

local function SegmentHeight(a, b, t)
	local az, bz = a.z or a.ground, b.z or b.ground
	if az and bz then
		return az + t * (bz - az)
	end
	return az or bz
end

-- Distance to the closest point on this leg, its interpolated floor height, and the point.
local function ProjectLeg(a, b, x, y)
	local dx, dy = b.x - a.x, b.y - a.y
	local length = dx * dx + dy * dy
	local t = length > 0 and math.max(0, math.min(1, ((x - a.x) * dx + (y - a.y) * dy) / length)) or 0
	local px, py = a.x + t * dx, a.y + t * dy
	return (px - x) ^ 2 + (py - y) ^ 2, SegmentHeight(a, b, t), px, py
end

-- The shorter way round from a to b, between -pi and pi.
local function Difference(b, a)
	return (b - a + math.pi) % TURN - math.pi
end

-- Whether the game draws its marker. With showInGameNavigation off, which Camelot gives no setting for, the client
-- still has a navigation frame but keeps the marker at no alpha, so the arrow has to lead.
local function NativeMarkerShown()
	return C_Navigation.GetFrame() ~= nil and GetCVarBool("showInGameNavigation")
end

-- The client can draw a quest marker even when Guide owns no waypoint. Compare its actual navigation target
-- with the active bend, since a shared journey destination does not mean the marker can lead the next turn.
---@param point SPFPoint
local function NativeMarkerAt(point)
	local nextWaypoint = C_Navigation.GetNextWaypointForMap
	local uiMap = nextWaypoint and C_Map.GetBestMapForUnit("player")
	if not (uiMap and canaccessvalue(uiMap)) then
		return false
	end
	local state = C_Navigation.GetTargetState()
	if
		(state ~= Enum.NavigationState.InRange and state ~= Enum.NavigationState.Occluded)
		or not C_Navigation.HasValidScreenPosition()
	then
		return false
	end
	local x, y = nextWaypoint(uiMap)
	if not (x and y and canaccessvalue(x) and canaccessvalue(y)) then
		return false
	end
	local map, world = C_Map.GetWorldPosFromMapPos(uiMap, CreateVector2D(x, y))
	if not (map and world and canaccessvalue(map) and canaccessvalue(world)) then
		return false
	end
	local worldX, worldY = world:GetXY()
	-- Map projections can round the same location differently. Allow the same one yard as Guide's waypoint
	-- read-back, comparing locations in world space rather than distances from the player.
	if
		not (canaccessvalue(worldX) and canaccessvalue(worldY))
		or map ~= point.map
		or (worldX - point.x) ^ 2 + (worldY - point.y) ^ 2 > 1
	then
		return false
	end
	-- Waypoint UI's step-end handover intentionally keeps both its marker and the route arrow (#1124).
	return not (C_SuperTrack.IsSuperTrackingUserWaypoint() and ns.WaypointUIPinOwned())
end

-- The index of the turn at or after path[i]. A grade point only holds the ground's height on the straight way to it, so
-- the guide's index never rests on one.
local function Turn(i)
	while path[i] and path[i].grade do
		i = i + 1
	end
	return i
end

-- Direct bearing uses the destination on this map. Across maps, use the active leg's endpoint.
local function Pointing(direct, map)
	return direct and ((destination and destination.map == map and destination) or path[#path]) or target
end

-- Yards left: straight to the pointed-at place in direct mode, else along every bend that remains. Nil when the
-- measured point is on another map.
---@param x number
---@param y number
---@param map number
---@param direct boolean
---@return integer?
local function RemainingYards(x, y, map, direct)
	local measured = Pointing(direct, map)
	if measured.map ~= map then
		return nil
	end
	local distance = math.sqrt((measured.x - x) ^ 2 + (measured.y - y) ^ 2)
	if not direct then
		-- A path that grew or shrank since the stops last refreshed gets its distances again rather than a nil.
		if #path ~= suffixCount then
			BuildSuffix()
		end
		distance = distance + (suffix[index] or 0)
	end
	return math.floor(distance)
end

-- The distance our own arrow shows, for TomTom's arrow while it is driven.
---@return integer?
function ns.GuideDistance()
	ns.AdvanceGuide()
	local x, y, _, map = ns.JourneyPosition()
	if not (path and target and x and y and map) then
		return nil
	end
	return RemainingYards(x, y, map, bearingOnly or ns.db.arrowDirect == true)
end

-- A shortcut still has to pass the canonical bends in order and stay within the walk's replan tolerance.
local function PassesBends(x, y, point, last)
	local dx, dy = point.x - x, point.y - y
	local length = dx * dx + dy * dy
	if length == 0 then
		return false
	end
	local reach = math.min(PASSED, ns.db.offPathTolerance or PASSED) ^ 2
	local previous = 0
	for i = index, last - 1 do
		local bx, by = path[i].x - x, path[i].y - y
		local t = (bx * dx + by * dy) / length
		if t < previous or t > 1 or (bx - t * dx) ^ 2 + (by - t * dy) ^ 2 > reach then
			return false
		end
		previous = t
	end
	return true
end

-- Cave entry is a boundary on the active walking segment. Proximity to the bend alone can pass it too early.
local function BeforeCave(a, b, x, y, map)
	if not (a and b and a.map == map and b.map == map and not a.jump and not a.depth and b.depth) then
		return false
	end
	local dx, dy = b.x - a.x, b.y - a.y
	local along = (x - a.x) * dx + (y - a.y) * dy
	return along < (a.depthCut or 0.5) * (dx * dx + dy * dy)
end

local function SightAim(x, y, map)
	if not (x and y and map == target.map and target.z and index < #path - 1 and ns.PathGrid and ns.Floor) then
		return nil
	end
	local isOutdoors = IsOutdoors
	local outdoors = isOutdoors and isOutdoors()
	if not (canaccessvalue(outdoors) and outdoors) then
		return nil
	end
	local height = ns.Floor.Height(map, x, y)
	local before = path[index - 1]
	if BeforeCave(before, target, x, y, map) then
		return nil
	end
	if not height or height ~= target.z or (before and (before.map ~= map or before.z and before.z ~= height)) then
		return nil
	end
	-- The last point is the walk's stop or boarding point. Height changes and map changes end the window early.
	local last = index
	for i = index + 1, math.min(#path - 1, index + AIM_AHEAD) do
		local point = path[i]
		if point.map ~= map or point.z ~= height or (point.depth == nil) ~= (target.depth == nil) then
			break
		end
		last = i
	end
	for i = last, index + 1, -1 do
		local point = path[i]
		if not point.grade and PassesBends(x, y, point, i) and ns.PathGrid.Sight(map, x, y, height, point) then
			return point, i
		end
	end
end

local function Draw(angle)
	frame.Arrow:SetRotation(angle)
	frame.Arrow:SetPoint("CENTER", frame.Icon, "CENTER", -math.sin(angle) * RADIUS, math.cos(angle) * RADIUS)
end

-- The arrow turns around the step it is walking to, wearing that step's numbered marker, the same art the compass
-- shows for it. A target with no step number (a corpse run, a leg with no stop) wears ForeverCore's ring and diamond
-- (#817).
local function StepIcon()
	local file = (stepEnd and ns.NumberFile(stepEnd.number)) or ForeverCore.Art.Diamond()
	if frame.iconFile ~= file then
		frame.iconFile = file
		ns.Art.Icon(frame.Icon, file, STEP_SIZE)
	end
end

-- What the label under the arrow says: the distance to walk, the journey's time left as the tracker's header gives it,
-- or both, time first. Until the journey has a time, every choice shows the distance.
---@param yards number
---@param mode? string
---@return string
local function ArrowLabel(yards, mode)
	local distance = ns.FormatDistance(yards)
	if mode == "time" or mode == "both" then
		local time = ns.JourneyLeft and ns.JourneyLeft()
		if time then
			if mode == "time" then
				return time
			end
			return string.format(L["%s · %s"], time, distance)
		end
	end
	return distance
end

local function SetUpdating(running)
	if frame.updating ~= running then
		frame.updating = running
		frame:SetScript("OnUpdate", running and OnUpdate or nil)
	end
end

local MarkerPoll
-- The marker-only poll keeps the native marker following the bends while our own frame is hidden for another arrow
-- (#1265). The shown frame's own ticker does that job then, so only one update loop ever runs.
local function SetMarkerPolling(running)
	if not frame then
		return
	end
	if running then
		if not frame.markerTicker then
			frame.markerTicker = C_Timer.NewTicker(POLL_EVERY, MarkerPoll)
		end
	elseif frame.markerTicker then
		frame.markerTicker:Cancel()
		frame.markerTicker = nil
	end
end

-- Every frame while you move or turn and while the arrow eases; once still for a moment, only the slow poll runs.
local function Settle(elapsed, easing, moved)
	frame.idle = moved and 0 or frame.idle + elapsed
	SetUpdating(easing or frame.idle < 0.15)
end

-- The user's own setting: whether directions may place the native marker at all.
local function ArrowShown()
	return ns.db.arrow ~= false and not (ns.TomTomArrowActive and ns.TomTomArrowActive())
end

-- Owners drawing their own arrow (API.SetArrowShown). Memory only, so a reload clears them.
local companions = {}

-- RestedXP keeps corpse guidance. For a living player, the marker follows the bend in every arrow mode.
local function ArrowOurs()
	local mode = ns.db.restedxpArrow
	return ArrowShown()
		and (
			not ns.JourneyOwner
			or ns.JourneyOwner() ~= "RestedXP"
			or ((mode == "shortestPath" or mode == "both") and not UnitIsDeadOrGhost("player"))
		)
end

-- Our frame draws the directions unless a companion's arrow stands in for it; the marker follows either way.
local function DirectionsShown()
	return ArrowOurs() and next(companions) == nil
end

-- When another addon draws the arrow our frame stays hidden, so its own ticker is gone and the marker-only poll takes
-- over the journey. While our frame is shown, its ticker places the marker: only one update loop ever runs.
local function SyncMarkerPolling()
	SetMarkerPolling(
		ArrowShown() and not DirectionsShown() and not moving and ((path and target) ~= nil or arrival ~= nil)
	)
end

---@param elapsed number seconds since the last update
local function Update(elapsed)
	-- Timers and already queued frame ticks outlive hiding the frame. Keep the route for the compass,
	-- but never let disabled directions place the native marker again (#881).
	if not ArrowShown() then
		frame:SetShown(moving)
		SetUpdating(false)
		SetMarkerPolling(false)
		NotifyLead()
		return
	end
	local directions = DirectionsShown()
	-- RestedXP keeps its own arrow; our frame stays hidden while the marker is placed below (#1254).
	if not directions and not moving then
		frame:Hide()
	elseif directions and ((path and target) ~= nil or arrival ~= nil) and not frame:IsShown() then
		frame:Show()
	end
	-- A hidden frame cannot run its own ticker, so the marker-only poll must place the marker on every bend (#1265).
	SyncMarkerPolling()
	-- Arrived: the pin stands until the player leaves the stop's area, then the arrow or nothing takes over.
	if arrival then
		if ns.StopInside and not ns.StopInside(arrival) then
			ns.PointArrivalPin(nil)
			return
		end
		if directions then
			ShowArrival(arrival)
			frame.behind = false
			frame:SetAlpha(1)
			frame.angle = nil
			SetUpdating(false)
			NotifyLead()
			return
		end
	end
	-- The client may already have queued this tick when another callback stopped guidance.
	if not path or not target then
		frame.behind = false
		SetUpdating(false)
		NotifyLead()
		return
	end
	local updating = revision
	local x, y, _, map = ns.JourneyPosition()
	local facing = GetPlayerFacing()
	if not (x and y and map) or not canaccessvalue(facing) then
		-- No position to point from (an instance): nothing drawn, only the slow poll runs.
		frame.behind = false
		if directions then
			frame:SetAlpha(moving and 1 or 0)
		end
		frame.angle = nil
		SetUpdating(false)
		-- A marker that led before the position went still leads: Guide keeps it through a frame with no map (#826).
		Unseen(not ((native or shared) and NativeMarkerShown()))
		return
	end
	local moved = x ~= frame.x or y ~= frame.y or map ~= frame.map or facing ~= frame.facing
	-- The slow poll detects mouse turns, passive transport motion and sight opening when terrain is decoded.
	local markerShown = not bearingOnly and NativeMarkerShown()
	local direct = bearingOnly or ns.db.arrowDirect == true
	ns.AdvanceGuide()
	if revision ~= updating then
		return
	end
	local pointing = (not direct and SightAim(x, y, map)) or Pointing(direct, map)
	-- A marker Guide placed already leads; only a marker someone else drew needs reading back.
	local sharedMarker = markerShown and not native and NativeMarkerAt(pointing)
	local mode = not bearingOnly and ns.db.arrowLabel or nil
	local second = (mode == "time" or mode == "both") and math.floor(GetTime()) or nil
	if
		not frame.updating
		and not moved
		and renderedPoint == pointing
		and renderedDirections == directions
		and renderedRevision == revision
		and renderedMetres == ns.db.metres
		and renderedMode == mode
		and renderedSecond == second
		and renderedNative == markerShown
		and renderedShared == sharedMarker
	then
		return
	end
	renderedRevision, renderedMetres, renderedMode, renderedSecond = revision, ns.db.metres, mode, second
	renderedNative, renderedPoint, renderedDirections = markerShown, pointing, directions
	StepIcon()
	frame.x, frame.y, frame.map, frame.facing = x, y, map, facing
	local placed = placeTarget and placeTarget(pointing, false)
	-- Waypoint callbacks can stop or replace guidance synchronously.
	if revision ~= updating then
		return
	end
	if native and not placed then
		-- Guide's marker led last frame and no longer does, so the read above was skipped.
		sharedMarker = markerShown and NativeMarkerAt(pointing)
	end
	renderedShared = sharedMarker
	native, shared = placed, sharedMarker
	if not directions then
		-- Another arrow draws: the native marker still follows the bend, without our frame (#1254, #1308). A
		-- companion's arrow stands where ours would, so it can point at a bend on this map that has no marker.
		frame.behind = false
		frame.angle = nil
		SetUpdating(false)
		Unseen(not (((native or shared) and markerShown) or (facing and map == pointing.map)))
		NotifyLead()
		return
	end
	local markerLeads = (native or shared) and markerShown
	if not (facing and map == pointing.map) or markerLeads then
		-- The native marker leads; nothing to draw, so only the slow poll runs, moving or not.
		frame.behind = false
		frame:SetAlpha(moving and 1 or 0)
		frame.angle = nil
		SetUpdating(false)
		Unseen(not markerLeads)
		NotifyLead()
		return
	end
	Unseen(false)
	NotifyLead()
	local angle = Difference(Bearing(x, y, pointing), facing)
	-- The arrow still points the way, and by default dims with the compass when that way is behind you.
	frame.behind = ns.TurnAround.Behind(angle, frame.behind)
	frame:SetAlpha(frame.behind and not moving and ns.db.arrowDim ~= false and ns.BEHIND_ALPHA or 1)
	-- Exponential decay is frame-rate independent and swings by the shortest arc.
	local delta = frame.angle and Difference(angle, frame.angle) or 0
	local easing = math.abs(delta) > SETTLED
	frame.angle = easing and (frame.angle + delta * (1 - math.exp(-EASE * elapsed))) % TURN or angle
	Draw(frame.angle)
	local yards = RemainingYards(x, y, map, direct)
	-- The time counts down every second while the distance may not move, so read it with the header's own tick. The
	-- final label is cached as a whole, and only written when it changes.
	if
		yards
		and (
			yards ~= frame.yards
			or frame.metres ~= ns.db.metres
			or frame.labelMode ~= mode
			or (second and second ~= frame.labelAt)
		)
	then
		frame.metres = ns.db.metres
		frame.yards = yards
		frame.labelMode = mode
		frame.labelAt = second
		local text = ArrowLabel(yards, mode)
		if text ~= frame.label then
			frame.label = text
			frame.Distance:SetText(text)
		end
	end
	RefreshTravelLines(destination, x, y, map)
	Settle(elapsed, easing, moved)
end

OnUpdate = function(_, elapsed)
	Update(elapsed)
end

-- The marker-only ticker's update half: no Mover.Stock, which is pointless while our frame is hidden.
MarkerPoll = function()
	if not frame.updating then
		Update(POLL_EVERY)
	end
end

-- The text under the arrow and the stop's pin, wider than the frame, which the stock place keeps clear too.
local parts
local function Parts()
	parts = parts or { frame.Distance, frame.Progress, frame.Lines, frame.ArrivalTitle, frame.ArrivalLines }
	return parts
end

-- Where it was dragged (screen pixels from the bottom left), else the stock place under the top of the screen, beside
-- the quest tracker and ForeverCore's column when they reach it (Mover.Stock).
local function Anchor()
	frame.layout = ns.Mover.LayoutKey()
	local x, y = ns.Mover.GetPlace("arrow")
	if x and y then
		local scale = frame:GetEffectiveScale() / UIParent:GetEffectiveScale()
		scale = scale > 0 and scale or 1
		frame:ClearAllPoints()
		frame:SetPoint("CENTER", UIParent, "BOTTOMLEFT", x / scale, y / scale)
	else
		ns.Mover.Stock(frame, TOP, Parts(), true)
	end
end

-- Another Edit Mode layout, picked by hand or by a specialization change, has its own place. The column grows, moves
-- and hides as its sections change; a stock-placed arrow follows it. Not while it is being placed: the mouse is on only
-- then, and the drag owns the point.
local function KeepPlace()
	if frame.layout ~= ns.Mover.LayoutKey() then
		Anchor()
	elseif not frame:IsMouseEnabled() and not ns.Mover.GetPlace("arrow") then
		ns.Mover.Stock(frame, TOP, Parts())
	end
end

local function Poll()
	KeepPlace()
	-- Mouse turns and moving transports need not send a player movement event.
	if not frame.updating then
		Update(POLL_EVERY)
	end
end

local function Wake()
	frame.idle = 0
	SetUpdating(true)
end

local function Create()
	local arrow = CreateFrame("Frame", nil, UIParent)
	---@cast arrow SPFArrowFrame
	frame = arrow
	frame.idle = 0
	frame:SetSize(100, 100)
	frame:SetScale((ns.db.arrowScale or 100) / 100)
	frame:SetClampedToScreen(true)
	frame:SetClampRectInsets(0, 0, 0, -LABEL_ROOM)
	Anchor()
	frame:SetFrameStrata("BACKGROUND")
	-- Drag to move, Shift-drag for fine placing (Mover.lua); right-click puts it back.
	ns.Mover.Attach(frame, function()
		local scale = frame:GetEffectiveScale() / UIParent:GetEffectiveScale()
		local x, y = frame:GetCenter()
		ns.Mover.SetPlace("arrow", x * scale, y * scale)
		Anchor()
	end)
	frame:SetScript("OnMouseUp", function(_, button)
		if button == "RightButton" then
			ns.Mover.SetPlace("arrow")
			Anchor()
		end
	end)
	-- Click-through until it is being placed. Last: the client turns a frame's mouse on when it is given a mouse
	-- script or registered for drag.
	frame:EnableMouse(false)
	frame.Mover = frame:CreateTexture(nil, "BACKGROUND", nil, -1)
	frame.Mover:SetAllPoints()
	frame.Mover:SetColorTexture(0, 0, 0, 0.5)
	frame.Mover:Hide()
	frame.MoverHint = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	frame.MoverHint:SetPoint("TOP", frame, "BOTTOM", 0, -2 - LABEL_ROOM)
	frame.MoverHint:SetText(L["Drag to move; Shift-drag or the arrow keys to nudge. Right-click to reset."])
	frame.MoverHint:Hide()
	frame.Icon = frame:CreateTexture(nil, "BACKGROUND")
	-- The next step's numbered marker, or ForeverCore's ring and diamond while it has no number, square at its size.
	frame.iconFile = ForeverCore.Art.Diamond()
	ns.Art.Icon(frame.Icon, frame.iconFile, STEP_SIZE)
	frame.Icon:SetPoint("CENTER")
	frame.Arrow = frame:CreateTexture(nil, "BACKGROUND")
	frame.Arrow:SetAtlas("Navigation-Tracked-Arrow", true)
	Draw(0)
	frame.Distance = frame:CreateFontString(nil, "BACKGROUND", "GameFontNormal")
	frame.Distance:SetPoint("TOP", frame.Icon, "BOTTOM", 0, -LABEL_DROP)
	frame.Progress = frame:CreateFontString(nil, "BACKGROUND", "GameFontNormal")
	frame.Progress:SetPoint("TOP", frame.Distance, "BOTTOM", 0, -4)
	-- The same lines the arrival pin shows, under the distance while the arrow leads to the stop.
	frame.Lines = frame:CreateFontString(nil, "BACKGROUND", "GameFontHighlightSmall")
	frame.Lines:SetPoint("TOP", frame.Progress, "BOTTOM", 0, -4)
	frame.Lines:SetWidth(ARRIVAL_WIDTH)
	frame.Lines:SetJustifyH("CENTER")
	frame.Lines:SetWordWrap(true)
	frame.Lines:SetMaxLines(ARRIVAL_LINE_LIMIT)
	frame.Lines:Hide()
	frame.ArrivalTitle = frame:CreateFontString(nil, "BACKGROUND", "GameFontNormal")
	frame.ArrivalTitle:SetPoint("TOP", frame.Icon, "BOTTOM", 0, -8)
	frame.ArrivalTitle:SetWidth(ARRIVAL_WIDTH)
	frame.ArrivalTitle:SetJustifyH("CENTER")
	frame.ArrivalTitle:SetWordWrap(true)
	frame.ArrivalTitle:SetMaxLines(ARRIVAL_TITLE_LINES)
	frame.ArrivalTitle:Hide()
	frame.ArrivalLines = frame:CreateFontString(nil, "BACKGROUND", "GameFontHighlightSmall")
	frame.ArrivalLines:SetPoint("TOP", frame.ArrivalTitle, "BOTTOM", 0, -4)
	frame.ArrivalLines:SetWidth(ARRIVAL_WIDTH)
	frame.ArrivalLines:SetJustifyH("CENTER")
	frame.ArrivalLines:SetWordWrap(true)
	frame.ArrivalLines:SetMaxLines(ARRIVAL_LINE_LIMIT)
	frame.ArrivalLines:Hide()
	frame:SetScript("OnShow", function()
		KeepPlace()
		frame.ticker = C_Timer.NewTicker(POLL_EVERY, Poll)
		frame:RegisterEvent("PLAYER_STARTED_MOVING")
		frame:RegisterEvent("PLAYER_STARTED_TURNING")
		-- Objectives are live: the client's quest log changes the lines under the arrow and the pin.
		frame:RegisterEvent("QUEST_LOG_UPDATE")
		frame:RegisterUnitEvent("UNIT_QUEST_LOG_CHANGED", "player")
		Wake()
	end)
	frame:SetScript("OnHide", function()
		SetUpdating(false)
		if frame.ticker then
			frame.ticker:Cancel()
			frame.ticker = nil
		end
		frame:UnregisterAllEvents()
		frame.angle = nil
		frame.behind = false
	end)
	frame:SetScript("OnEvent", function(_, event)
		if event == "QUEST_LOG_UPDATE" or event == "UNIT_QUEST_LOG_CHANGED" then
			frame.linesDirty = true
			if arrival then
				ShowArrival(arrival)
			elseif destination then
				RefreshTravelLines(destination)
			end
		end
		Wake()
	end)
	-- Made hidden, so the first Show starts the poll and the movement events.
	frame:Hide()
end

-- The pin, title and lines only while the player stands in the arrived stop's area; the arrow otherwise.
---@param lines? string[]
---@return string
local function Joined(lines)
	if not (lines and lines[1]) then
		return ""
	end
	local shown = {}
	for line = 1, math.min(#lines, ARRIVAL_LINE_LIMIT) do
		shown[line] = lines[line]
	end
	return table.concat(shown, "\n")
end

---@param stop SPFPoint
ShowArrival = function(stop)
	if not frame.arrival then
		frame.arrival = true
		frame.Arrow:Hide()
		frame.Distance:Hide()
		frame.Progress:Hide()
		frame.Lines:Hide()
		-- The same gold goal pin the compass Goal marker and the map draw: arriving puts only the arrow, distance
		-- and progress away, leaving the pin at its normal size.
		frame.iconFile = ns.PIN_FILE
		ns.Art.Icon(frame.Icon, ns.PIN_FILE, ICON_SIZE)
		frame.ArrivalTitle:Show()
		frame.ArrivalLines:Show()
	end
	local title = stop.routeTitle or stop.label or (ns.JourneyTitle and ns.JourneyTitle(stop)) or ""
	if frame.ArrivalTitle:GetText() ~= title then
		frame.ArrivalTitle:SetText(title)
	end
	-- The quest log is read only when the stop or the log changed, not on every tick the pin stands.
	if frame.arrivalFor ~= stop or frame.linesDirty then
		frame.arrivalFor, frame.linesDirty = stop, nil
		frame.arrivalText = Joined(ns.StopObjectiveLines and ns.StopObjectiveLines(stop) or nil)
	end
	local text = frame.arrivalText or ""
	if frame.ArrivalLines:GetText() ~= text then
		frame.ArrivalLines:SetText(text)
	end
	frame.ArrivalLines:SetShown(text ~= "")
end

---@param point SPFPoint
local function CaveInstruction(point)
	local uiMap, position, info = ns.ZoneMap(point.map, point.x, point.y, point.uiMapID)
	local mapType = Enum.UIMapType
	if uiMap and position and not (info and (info.mapType == mapType.Micro or info.mapType == mapType.Dungeon)) then
		info = C_Map.GetMapInfoAtPosition(uiMap, position:GetXY())
	end
	if info and (info.mapType == mapType.Micro or info.mapType == mapType.Dungeon) and info.name ~= "" then
		return L["Descend into %s"]:format(info.name)
	end
	return L["Descend underground"]
end

-- Share the next walking instruction with the tracker without rereading the walking map.
---@param x? number
---@param y? number
---@param map? number
---@return string?
function ns.GuideInstruction(x, y, map)
	local before = index and path and path[index - 1]
	local nextPoint = target
	if not (before and nextPoint and not before.depth and nextPoint.depth) then
		return nil
	end
	if not x then
		local currentX, currentY, _, currentMap = ns.JourneyPosition()
		x, y, map = currentX, currentY, currentMap
	end
	if x and y and BeforeCave(before, nextPoint, x, y, map) then
		if caveTarget ~= nextPoint then
			caveTarget, caveInstruction = nextPoint, CaveInstruction(nextPoint)
		end
		return caveInstruction
	end
	return nil
end

-- Read quest text only when its goal or settings change. A walk instruction is independent of quest objectives.
---@param goal SPFPoint?
---@param x? number
---@param y? number
---@param map? number
RefreshTravelLines = function(goal, x, y, map)
	if not frame then
		return
	end
	local instruction = ns.GuideInstruction(x, y, map)
	local off = ns.db.arrowObjectives == false
	local changed = frame.linesFor ~= goal or frame.linesDirty or frame.linesOff ~= off
	if not changed and frame.linesInstruction == instruction then
		return
	end
	if changed then
		frame.linesFor, frame.linesDirty, frame.linesOff = goal, nil, off
		frame.travelObjectives = off and "" or Joined(ns.StopObjectiveLines and ns.StopObjectiveLines(goal) or nil)
	end
	if frame.linesInstruction ~= instruction then
		frame.linesInstruction = instruction
		frame.Lines:SetMaxLines(ARRIVAL_LINE_LIMIT + (instruction and 1 or 0))
	end
	local text = frame.travelObjectives or ""
	if instruction then
		text = text ~= "" and instruction .. "\n" .. text or instruction
	end
	if frame.Lines:GetText() ~= text then
		frame.Lines:SetText(text)
	end
	frame.Lines:SetShown(text ~= "")
end

-- A guide's step at the same place now stands for other quests: read the lines again without replanning.
function ns.RefreshArrowLines()
	if not frame then
		return
	end
	frame.linesDirty = true
	if arrival then
		ShowArrival(arrival)
	else
		RefreshTravelLines(destination)
		-- A hidden frame runs no update loop, and the marker poll skips its turn while one is marked as running.
		if frame:IsShown() then
			Wake()
		end
	end
end

-- Settings: the travel lines go or come back at once, without a replan. The arrival pin keeps its own lines.
function ns.ArrowObjectivesChanged()
	if not frame then
		return
	end
	frame.linesDirty = true
	RefreshTravelLines(destination)
end

-- Back to the direction arrow, whichever of an arrival, a new stop or leaving the area ended the stop.
local function RestoreArrow()
	if not (frame and frame.arrival) then
		return
	end
	frame.arrival = nil
	-- Back to the step the journey is walking to: its numbered marker, or the ring and diamond while it has no number.
	frame.iconFile = nil
	StepIcon()
	frame.Arrow:Show()
	frame.Distance:Show()
	frame.Progress:Show()
	frame.ArrivalTitle:Hide()
	frame.ArrivalLines:Hide()
	frame.arrivalFor, frame.arrivalText = nil, nil
	-- Leaving the pin rebuilds the travelling lines, whose own stop may have changed while the pin stood.
	frame.linesDirty = true
end

-- End the arrival state without drawing anything else.
local function EndArrival()
	if not arrival then
		return false
	end
	arrival = nil
	RestoreArrow()
	return true
end

-- The arrived stop, if any: the compass keeps its ribbon up and tints it while this is set.
---@return SPFPoint?
function ns.ArrivalStop()
	return arrival
end

-- Journey calls this when the player reaches a held stop's area, and with nil when it leaves or the stop changes.
---@param stop SPFPoint?
function ns.PointArrivalPin(stop)
	if stop and ns.db and (ns.db.arrivalPin == false or not ArrowShown()) then
		stop = nil
	end
	if not stop then
		if EndArrival() then
			if frame and not (path and target) then
				frame:SetShown(moving)
			end
			SyncMarkerPolling()
			if ns.RefreshCompass then
				ns.RefreshCompass()
			end
			NotifyLead()
		end
		return
	end
	arrival = stop
	if not frame then
		Create()
	end
	if DirectionsShown() then
		ShowArrival(stop)
		frame:Show()
		Wake()
	else
		SetUpdating(false)
	end
	Update(0)
	if ns.RefreshCompass then
		ns.RefreshCompass()
	end
	NotifyLead()
end

-- Settings: turning the arrival pin off returns a paused guide to the old hide, at once.
function ns.ArrivalPinChanged()
	if not (ns.db and ns.db.arrivalPin) then
		ns.PointArrivalPin(nil)
	end
end

-- Beside a leg on a hillside the ground is higher or lower than the leg by up to about the distance to it. The walk
-- still counts as followed there (ns.SameFloor), so no new route comes to turn the arrow (#1856). Ground nearer the
-- height of the way in is a switchback's other leg.
local function OnSlope(height, z, off, wayIn)
	local rise = math.abs(height - z)
	return ns.SameFloor(height, z) and rise <= math.sqrt(off) and rise <= math.abs(height - wayIn)
end

-- The nearest of the drawn segments from first to last, grade points included: its squared distance, height and end.
local function NearestLeg(first, last, x, y)
	local nearest, z, segmentEnd = math.huge, nil, nil
	for i = first + 1, last do
		local off, floor = ProjectLeg(path[i - 1], path[i], x, y)
		if off < nearest then
			nearest, z, segmentEnd = off, floor, path[i]
		end
	end
	return nearest, z, segmentEnd
end

-- Off the bend itself, advance a measured turn only when its shortcut is visible or the player has
-- joined its outgoing leg. Comparing both legs keeps a nearby switchback from being passed at its foot.
local function PassedBend(x, y, height)
	local first, last = index - 1, Turn(index + 1)
	while first > 1 and path[first].grade do
		first = first - 1
	end
	local before, after = path[first], path[last]
	local distance = (target.x - x) ^ 2 + (target.y - y) ^ 2
	-- A guide's stop comes without a height, so the walk's last point has only the ground it reached (#1856).
	local from, to = before and (before.z or before.ground), after.z or after.ground
	if distance <= 1 or not (before and before.map == target.map and after.map == target.map and target.z and to) then
		return distance <= PASSED ^ 2 and SameFloor(height, target.z)
	end
	local outgoing, z, segmentEnd = NearestLeg(index, last, x, y)
	local incoming, wayIn = NearestLeg(first, index, x, y)
	local sight = ns.PathGrid and ns.PathGrid.Sight
	local hasData = sight ~= nil and ns.Path ~= nil and ns.Path.HasData(target.map)
	local onNext = outgoing < incoming
		and (
			SameFloor(height, z)
			or OnSlope(height, z, outgoing, wayIn)
			or (
				hasData
				and ns.SameFloor(height, z)
				and not target.jump
				and not target.depth
				and not after.depth
				and segmentEnd ~= nil
				and sight(target.map, x, y, height, segmentEnd)
			)
		)
	if onNext then
		-- On the leg, or along it by four times the distance off it: a corner taken wide is behind the player. A drop
		-- is only behind them once they have taken it.
		if outgoing <= 1 or outgoing * 16 <= distance and not target.jump then
			return true
		end
		-- A missed turn may already be behind the player, even beyond its arrival radius.
		-- The far half of the outgoing leg is past it, and so is anywhere on a long leg beyond the bend's own radius.
		local remaining = (after.x - x) ^ 2 + (after.y - y) ^ 2
		if
			(remaining < distance or distance > PASSED ^ 2)
			and outgoing <= math.min(PASSED, ns.db.offPathTolerance or PASSED) ^ 2
		then
			return true
		end
	end
	if distance > PASSED ^ 2 then
		return false
	end
	local level = from == target.z and target.z == to
	if not hasData then
		return level and SameFloor(height, target.z)
	end
	return (level or onNext)
		and not target.jump
		and not target.depth
		and not after.depth
		and sight(target.map, x, y, height, after)
end

-- Bends are passed one at a time, but the journey keeps a walk while the player is near any part of it (ns.OnWalk).
-- Someone who jumps off a ramp early or cuts across several bends would be pointed back at a bend long behind them
-- for the rest of the walk, with no new route coming. Once they have left the stretch under way and the journey
-- follows them on a later one, the guide rejoins the walk there.
local rejoinAt, joining = {}, {}
local rejoinPath, rejoinIndex

-- The turn a stretch ending at path[i] starts from.
local function TurnBefore(i)
	i = i - 1
	while i > 1 and path[i].grade do
		i = i - 1
	end
	return math.max(i, 1)
end

-- Whether the journey would still count the player as following the walk from path[first] to path[last].
local function Follows(first, last, x, y, map, height, reach)
	for i = first + 1, last do
		local a, b = path[i - 1], path[i]
		if a.map == map and b.map == map then
			local off, z = ProjectLeg(a, b, x, y)
			if off <= reach and ns.SameFloor(height, z) then
				return true
			end
		end
	end
	return false
end

local function Rejoin(x, y, map, height)
	if index >= #path or map ~= target.map then
		return false
	end
	local after = Turn(index + 1)
	if after >= #path then
		return false
	end
	local tolerance = ns.db.offPathTolerance or PASSED
	local reach = tolerance * tolerance
	-- The stretch under way and the next are PassedBend's. Nearly every read finds the player on one of them.
	local first = TurnBefore(index)
	if Follows(first, after, x, y, map, height, reach) then
		return false
	end
	-- A bend can be passed early, so the player may still be on the stretch before this one.
	if Follows(TurnBefore(first), first, x, y, map, height, reach) then
		return false
	end
	-- Looking along the whole walk waits until the player has moved a yard.
	if
		rejoinPath == path
		and rejoinIndex == index
		and rejoinAt.z == height
		and (x - rejoinAt.x) ^ 2 + (y - rejoinAt.y) ^ 2 < 1
	then
		return false
	end
	rejoinPath, rejoinIndex = path, index
	rejoinAt.map, rejoinAt.x, rejoinAt.y, rejoinAt.z = map, x, y, height
	-- The segment the journey follows them on. One behind the guide means they went back, not ahead.
	local found = ns.OnWalk(path, rejoinAt, tolerance)
	if not found or found <= after then
		return false
	end
	-- A drop's own line is in the air: the walk goes on from its landing.
	if path[found - 1].jump then
		found = found + 1
		if found > #path or path[found - 1].jump then
			return false
		end
	end
	for i = index + 1, found do
		if path[i].map ~= map then
			return false
		end
	end
	local off, z, onX, onY = ProjectLeg(path[found - 1], path[found], x, y)
	local _, wayIn = NearestLeg(first, after, x, y)
	if not (z and wayIn) or off > math.min(PASSED, tolerance) ^ 2 then
		return false
	end
	if height then
		-- The same ground PassedBend asks for before it counts the player on the next leg.
		if not (SameFloor(height, z) or OnSlope(height, z, off, wayIn)) then
			return false
		end
	else
		-- Without a height, a later leg above or below may be another turn of the same stairs or the ground under a
		-- walkway, and one across a cave's mouth lies under or over the player.
		if (path[found].depth == nil) ~= (target.depth == nil) or math.abs(z - wayIn) > SAME_FLOOR then
			return false
		end
	end
	-- Off the leg itself, a wall or a ledge may still stand between the player and it.
	local sight = ns.PathGrid and ns.PathGrid.Sight
	if off > 1 and sight and ns.Path and ns.Path.HasData(map) then
		joining.map, joining.x, joining.y, joining.z = map, onX, onY, z
		if not sight(map, x, y, height, joining, SAME_FLOOR) then
			return false
		end
	end
	index = Turn(found)
	target = path[index]
	return true
end

-- Advance the bend under way from where the player stands. This is the guide's one progress step: the arrow, the
-- compass and the public API all read it, so it must not live in a renderer. It runs only from an existing tick or a
-- read, never from a timer of its own.
---@return boolean advanced
function ns.AdvanceGuide()
	if not (path and target) then
		return false
	end
	local x, y, _, map = ns.JourneyPosition()
	if not (x and y) then
		return false
	end
	local height = PlayerHeight(map, x, y)
	local advanced = Rejoin(x, y, map, height)
	while
		index < #path
		and map == target.map
		and PassedBend(x, y, height)
		and not BeforeCave(path[index - 1], target, x, y, map)
	do
		index = Turn(index + 1)
		target = path[index]
		advanced = true
	end
	if advanced then
		NotifyGuidance()
	end
	return advanced
end

-- Guide follows every bend; map marks may show only step ends.
function ns.RefreshGuideStops()
	revision = revision + 1
	local previousPath, previousTarget = path, target
	rejoinPath = nil
	path = source
	BuildSuffix()
	index = 1
	local x, y, _, map = ns.JourneyPosition()
	local height = x and y and map and PlayerHeight(map, x, y) or nil
	local nearest
	-- Include height in the distance so a nearby stacked return leg cannot steal the guide.
	for i = 2, #(path or {}) do
		local a, b = path[i - 1], path[i]
		if x and y and map == a.map and map == b.map then
			local off, z = ProjectLeg(a, b, x, y)
			if height and z then
				off = off + (height - z) ^ 2
			end
			if not nearest or off < nearest then
				index, nearest = i, off
			end
		end
	end
	index = path and Turn(index) or index
	target = path and path[index]
	if path ~= previousPath or target ~= previousTarget then
		caveTarget, caveInstruction = nil, nil
		NotifyGuidance()
	end
	NotifyLead()
end

-- The next tick places the marker again, even while nothing has moved. Safe inside another addon's waypoint write.
function ns.RedrawGuideMarker()
	renderedPoint = nil
end

local function SetProgressTitle()
	frame.Progress:SetText(
		bearingOnly and L["Bearing only (not a route)"] or destination and destination.routeTitle or ""
	)
end

-- Refresh arrow rendering without changing the canonical walk or its progress.
function ns.ArrowBearingChanged()
	-- The frame also runs the marker-only poll, so it is made even while another arrow keeps it hidden.
	if not frame and ArrowShown() and ((path and target) or arrival) then
		Create()
		if arrival then
			ShowArrival(arrival)
		else
			SetProgressTitle()
			frame.linesDirty = true
		end
	end
	if frame then
		if DirectionsShown() and ((path and target) or arrival) then
			frame:Show()
		end
		Wake()
		Update(0)
		NotifyLead()
	end
	if ns.RefreshCompass then
		ns.RefreshCompass()
	end
end

function ns.GuideStopsChanged()
	ns.RefreshGuideStops()
	ns.ArrowBearingChanged()
end

-- placeBend owns waypoint placement and returns whether native tracking is ours. Progress lives only here.
---@param points SPFWalkPoints?
---@param placeBend? fun(point: SPFPoint, fading: boolean): boolean?
---@param stop SPFPlace?
---@param goal SPFPoint?
function ns.PointGuideArrow(points, placeBend, stop, goal, bearing)
	ns.PointCastPrompt(nil)
	-- Any new directions, or none, end an arrival pin: only the stop Journey says was reached wears it.
	EndArrival()
	revision = revision + 1
	if points and #points == 0 then
		points = nil
	end
	bearingOnly = bearing == true
	if points ~= source then
		source = points
		ns.RefreshGuideStops()
	end
	placeTarget = placeBend
	stepEnd, destination = stop, goal
	local updating = revision
	if ns.RefreshCompass then
		ns.RefreshCompass()
	end
	if revision ~= updating then
		return
	end
	if ns.SyncTomTomGuide then
		ns.SyncTomTomGuide(not bearingOnly and points or nil, stop, goal)
		if revision ~= updating then
			return
		end
	end
	if ns.GroundTrailPathChanged then
		ns.GroundTrailPathChanged(not bearingOnly and points or nil)
	end
	if not points or not ArrowShown() then
		native, shared, unseen = nil, nil, false
		if frame then
			SetUpdating(false)
			SetMarkerPolling(false)
			frame:SetShown(moving)
		end
		NotifyLead()
		return
	end
	if not frame then
		Create()
	end
	SetProgressTitle()
	-- Each new leg reads the quest log again: only a leg or a quest event rebuilds the lines, never a frame.
	frame.linesDirty = true
	if DirectionsShown() then
		frame:Show()
		Wake()
	else
		-- RestedXP keeps the arrow: place the marker without showing our frame (#1254).
		SetUpdating(false)
	end
	Update(0)
	NotifyLead()
end

---@return boolean
function ns.ArrowMoving()
	return moving
end

-- "Move the arrow": shows the arrow over a dark box to drag, journey or not.
---@param value boolean
function ns.MoveArrow(value)
	moving = value == true
	if not frame then
		Create()
	end
	frame:EnableMouse(moving)
	frame.Mover:SetShown(moving)
	frame.MoverHint:SetShown(moving)
	if moving then
		frame:SetAlpha(1)
		frame:Show()
	else
		if (not path and not arrival) or not DirectionsShown() then
			frame:Hide()
		end
		ns.ArrowDimChanged()
	end
	-- The frame shows while it is dragged; once it hides again RestedXP's journey still needs the marker poll.
	SyncMarkerPolling()
	if castTarget then
		ns.PointCastPrompt(castTarget)
	end
end

-- "Arrow label": a new choice reads at once, without waiting for its second or the next bend.
---@param value? string
function ns.SetArrowLabel(value)
	if type(value) == "string" then
		ns.db.arrowLabel = value
	end
	if frame then
		frame.labelAt, frame.labelMode = nil, nil
		Update(0)
	end
end

function ns.ArrowDimChanged()
	if frame then
		-- A still arrow skips its redraw until something moves, so forget the facing it was drawn for.
		frame.facing = nil
		Update(0)
	end
end

---@param value number percent
function ns.SetArrowScale(value)
	if type(value) == "number" then
		ns.db.arrowScale = value
	end
	if frame then
		frame:SetScale((ns.db.arrowScale or 100) / 100)
		Anchor()
	end
	if castTarget then
		ns.PointCastPrompt(castTarget)
	end
end

-- What the compass marks: only where the step ends, or with every bend marked the arrow's own turn on a measured walk,
-- including when terrain blocks its look-ahead. The arrow leads round each turn either way.
function ns.GuideTargets()
	if bearingOnly then
		return nil
	end
	ns.AdvanceGuide()
	if path then
		if ns.db.guideStops then
			return path[#path], nil, stepEnd, destination
		end
		if ns.db.arrowDirect ~= true then
			local x, y, _, map = ns.JourneyPosition()
			local aim, last = SightAim(x, y, map)
			if aim or target.z then
				return aim or target, path[Turn((last or index) + 1)], stepEnd, destination
			end
		end
		return target, path[Turn(index + 1)], stepEnd, destination
	end
end

-- What the public guidance read copies: the target, the canonical source walk, its index in that walk, and the stop
-- and goal it leads to. Map marks may show only step ends; guidance keeps the full source walk.
-- The returned points are Guide's own; Core/API.lua makes the public copies.
---@return SPFPoint? target, SPFWalkPoints? source, integer? index, SPFPlace? stop, SPFPoint? goal
function ns.GuideState()
	if bearingOnly then
		return nil
	end
	ns.AdvanceGuide()
	if not (target and source and index) then
		return nil
	end
	local canonical = path == source and index or #source
	return target, source, canonical, stepEnd, destination
end

---@class SPFCastPromptFrame : Frame
---@field Icon Texture
---@field Action FontString
-- Out of combat only: the clickable icon takes the step's action, or drops it while the prompt cannot be clicked.
local function ApplyCastButton()
	local teleport = castTarget
	if not castPrompt or not teleport or teleport.partyMage or moving or not ns.CastPromptShown() then
		ns.CastButton.Apply(nil)
	else
		ns.CastButton.Apply(castPrompt, teleport, (ns.db.arrowScale or 100) / 100)
	end
end

local function RenderCastPrompt()
	if not castPrompt or not castTarget or not ns.CastPromptShown() then
		return
	end
	if ns.CastButton.Applied() and InCombatLockdown() then
		castPrompt:RegisterEvent("PLAYER_REGEN_ENABLED")
		return
	end
	-- Until the client has the item's name and icon it says "Use Unknown"; its own answer for that item redraws.
	if castTarget.item and not C_Item.GetItemNameByID(castTarget.item) then
		castPrompt:RegisterEvent("GET_ITEM_INFO_RECEIVED")
	else
		castPrompt:UnregisterEvent("GET_ITEM_INFO_RECEIVED")
	end
	local action, icon = ns.TeleportAction(castTarget)
	castPrompt.Action:SetText(action)
	ns.Art.Icon(castPrompt.Icon, icon or 134400, 36)
end

-- The prompt shows with the arrow, unless "Show cast prompt" is off; planning never reads this.
---@return boolean
function ns.CastPromptShown()
	return ns.db.arrow ~= false and ns.db.castPrompt ~= false
end

-- Whether the arrow leads now: a bend it or the marker points at, a reached stop's pin or a cast to make. A journey
-- that is still being searched has none of them. A guide addon's own arrow stands down only while this holds
-- (Core/RestedXP.lua, Guidelime.lua), so the player always has one arrow to follow.
---@return boolean
function ns.ArrowLeads()
	if not ns.db then
		return false
	end
	return (ArrowOurs() and ((path ~= nil and target ~= nil and not unseen) or arrival ~= nil))
		or (ns.TomTomArrowActive and ns.TomTomArrowActive() and path ~= nil and target ~= nil)
		or (castTarget ~= nil and ns.CastPromptShown())
end

-- ShortestPathForever.API.SetArrowShown (docs/api.md), published by Core/API.lua. The companion's arrow counts as
-- ours for ns.ArrowLeads, so a guide addon's arrow stays down beside it.
---@param owner string
---@param shown boolean
---@return boolean?, ForeverCoreAPIInvalid?
function ns.SetArrowShown(owner, shown)
	if not (ns.APIInput.Owner(owner) and canaccessvalue(shown) and type(shown) == "boolean") then
		return ForeverCore.APIKit.Invalid()
	end
	companions[owner] = not shown or nil
	if ns.db then
		ns.ArrowBearingChanged()
	end
	return true
end

-- The guide bridges hook this to hand their addon's arrow back or take it over again.
function ns.ArrowLeadChanged() end

local leads = false
NotifyLead = function()
	local now = ns.ArrowLeads()
	if now ~= leads then
		leads = now
		ns.ArrowLeadChanged()
	end
end

-- Casting needs an action rather than a bearing, shown in the arrow's usual place.
---@param teleport? SPFTeleportPlace
function ns.PointCastPrompt(teleport)
	castTarget = teleport
	NotifyLead()
	ns.CastButton.Shows(ns.CastPromptShown() and teleport or nil)
	local locked = InCombatLockdown()
	if locked and ns.CastButton.Applied() and castPrompt then
		-- Keep the displayed label and icon paired with the action the button still performs.
		castPrompt:RegisterEvent("PLAYER_REGEN_ENABLED")
		return
	end
	if not teleport or not ns.CastPromptShown() then
		if castPrompt then
			castPrompt:UnregisterAllEvents()
			castPrompt:Hide()
		end
		if not locked then
			ApplyCastButton()
		end
		return
	end
	if not castPrompt then
		-- The arrow's frame first: the prompt stands in its place.
		if not frame then
			Create()
		end
		local created = CreateFrame("Frame", nil, UIParent)
		---@cast created SPFCastPromptFrame
		castPrompt = created
		created:SetSize(320, 70)
		created:SetClampedToScreen(true)
		created:SetFrameStrata("MEDIUM")
		created.Icon = created:CreateTexture(nil, "ARTWORK")
		created.Icon:SetPoint("TOP", created, "TOP")
		created.Action = created:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
		created.Action:SetPoint("TOP", created.Icon, "BOTTOM", 0, -6)
		created.Action:SetWidth(320)
		created:SetScript("OnEvent", function(_, event, itemID)
			-- Item answers arrive for every item any addon asks about: only the prompt's own redraws it.
			if event == "PLAYER_REGEN_ENABLED" then
				ns.PointCastPrompt(castTarget)
			elseif event ~= "GET_ITEM_INFO_RECEIVED" or castTarget and itemID == castTarget.item then
				RenderCastPrompt()
				ns.CastButton.Refresh()
			end
		end)
	end
	-- In the arrow's place, wherever it was dragged, and kept on screen though it is wider.
	castPrompt:SetScale((ns.db.arrowScale or 100) / 100)
	castPrompt:ClearAllPoints()
	castPrompt:SetPoint("TOP", frame, "TOP")
	castPrompt:RegisterEvent("SPELLS_CHANGED")
	RenderCastPrompt()
	castPrompt:Show()
	if locked then
		castPrompt:RegisterEvent("PLAYER_REGEN_ENABLED")
	else
		castPrompt:UnregisterEvent("PLAYER_REGEN_ENABLED")
		ApplyCastButton()
	end
end
