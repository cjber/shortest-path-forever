---@class SPFNamespace
local ns = select(2, ...)
if ns.broken then
	return
end

local STEP, COUNT = 3, 9 -- yards between lights, at most 27 yards of the current walk
-- The individual additive sparkle in Blizzard_WeeklyRewards.xml (65 by 67 on the Forever build).
local SPARKLE = "evergreen-weeklyrewards-reward-unlocked-fx-sparkle01"
local CORE = "Interface\\AddOns\\ShortestPathForever\\media\\Dot"
local sparkleWidth, sparkleHeight
local frame, guidePath, focalScale
---@type { halo: Texture, core: Texture }[]
local dots = {}
local shown, elapsed = 0, 0
---@type SPFTrailCamera
local camera = { width = 0, height = 0, zoom = 0, focal = 0, cosYaw = 0, sinYaw = 0, cosPitch = 0, sinPitch = 0 }

local function HideFrom(count)
	for i = count + 1, shown do
		dots[i].halo:Hide()
		dots[i].core:Hide()
	end
	shown = count
end

local function CurrentWalk()
	if not ns.db.groundTrail or not ns.IsJourneyGuided() or ns.JourneyGuide.Paused() or ns.JourneyGuide.Yielded() then
		return nil
	end
	local plan, i = ns.JourneyPlan()
	local leg = plan and plan.legs[i]
	return leg
			and leg.mode == "walk"
			and leg.walkDrawn
			and not leg.walkPlaceholder
			and leg.walkPoints == guidePath
			and guidePath
		or nil
end

-- Only a single surface can supply a missing height. Reading an already decoded cell never schedules a search.
local function SingleSurface(st, k, cell)
	if not (k and cell and st.val[k]) then
		return nil
	end
	local base = st.val[k][cell + 1] ~= 0 and cell
	local floors = st.at[k]
	local upper = floors[-(cell + 1)]
	if upper and (base or floors[upper + 2] == cell) then
		return nil
	end
	local node = base or upper
	return node and st.z[k][node + 1] or nil
end

local function SurfaceAt(st, x, y)
	if st then
		local k, cell = ns.PathGrid.locate(st, x, y)
		return SingleSurface(st, k, cell)
	end
	return nil
end

-- Each baked surface has one height per cell. The unsnapped first or last point can lack z even though
-- its neighboring route node identifies the surface in that same cell, including stacked city streets.
local function SegmentHeights(st, a, b)
	local za, zb = a.z, b.z
	if st and a.map == b.map and not a.jump and (za == nil) ~= (zb == nil) then
		local ak, ac = ns.PathGrid.locate(st, a.x, a.y)
		local bk, bc = ns.PathGrid.locate(st, b.x, b.y)
		if ak and ac and ak == bk and ac == bc then
			return za or zb, zb or za
		end
	end
	return za or SurfaceAt(st, a.x, a.y) or ns.Floor.Height(a.map, a.x, a.y),
		zb or SurfaceAt(st, b.x, b.y) or ns.Floor.Height(b.map, b.x, b.y)
end

---@class SPFTrailPinSample
---@field map number
---@field x number
---@field y number
---@field height? number
---@field job? SPFPathJob
---@type SPFTrailPinSample?
local pinSample

local function ForgetPin()
	local sample = pinSample
	pinSample = nil
	if sample and sample.job then
		ns.Path.Cancel(sample.job)
	end
end

-- The walking search evicts distant clusters once idle. Keep just this native pin's measured height across
-- eviction. A new pin outside the resident cells queues one budgeted decode without claiming Floor's tile pins.
local function PinHeight(st, pin)
	if pinSample and pinSample.map == pin.map and pinSample.x == pin.x and pinSample.y == pin.y then
		return pinSample.height
	end
	ForgetPin()
	if not st then
		return nil
	end
	---@type SPFTrailPinSample
	local sample = { map = pin.map, x = pin.x, y = pin.y }
	pinSample = sample
	local k, cell = ns.PathGrid.locate(st, pin.x, pin.y)
	if k and cell then
		if ns.PathGrid.Ready(st, k) then
			sample.height = SingleSurface(st, k, cell)
		else
			sample.job = ns.Path.Decode(pin.map, { k }, function(_, reason)
				if pinSample ~= sample then
					return
				end
				sample.job = nil
				local owned = CurrentWalk() and ns.JourneyGuide.TrailWaypoint()
				if not owned or owned.map ~= sample.map or owned.x ~= sample.x or owned.y ~= sample.y then
					pinSample = nil
				elseif not reason then
					sample.height = SingleSurface(st, k, cell)
				end
			end)
		end
	end
	return sample.height
end

-- Seed from the journey's height-aware segment match once per new walk. After joining, only the next adjacent
-- segment can take over: the arrow's 25-yard advance can skip several real corners, and a later crossing may
-- be closer to the player than the path they are following.
local trackedWalk, segment
local window, feet = {}, {}
local function OnSegment(walk, limit, x, y, z, map)
	feet.x, feet.y, feet.z, feet.map = x, y, z, map
	limit = math.max(2, limit)
	if trackedWalk ~= walk then
		trackedWalk = walk
		local nearest = ns.OnWalk(walk, feet)
		segment = nearest and nearest <= limit and nearest or 2
	end
	while segment <= #walk do
		window[1], window[2] = walk[segment - 1], walk[segment]
		window[3] = segment < limit and walk[segment + 1] or nil
		local found, along = ns.OnWalk(window, feet)
		if not found then
			return nil
		end
		if not window[3] or (found == 2 and along < 1) then
			return segment, along
		end
		segment = segment + 1
	end
	return nil
end

local function Calibrate(x, y, pivot, pin, z)
	local marker = C_Navigation.GetFrame() --[[@as Frame?]]
	if not (marker and marker:IsShown() and marker.GetEffectiveScale and C_Navigation.HasValidScreenPosition()) then
		return nil
	end
	local state = C_Navigation.GetTargetState()
	if state == Enum.NavigationState.Occluded or state == Enum.NavigationState.Disabled then
		return nil
	end
	-- Forever can show the owned pin without reporting an intermediate waypoint or an InRange state.
	local uiMap = C_Map.GetBestMapForUnit("player")
	if uiMap and canaccessvalue(uiMap) and C_Navigation.GetNextWaypointForMap then
		local nx, ny = C_Navigation.GetNextWaypointForMap(uiMap)
		if not (canaccessvalue(nx) and canaccessvalue(ny)) then
			return nil
		end
		if nx or ny then
			local point = nx and ny and ns.WorldPoint(uiMap, nx, ny)
			if not point or point.map ~= pin.map or (point.x - pin.x) ^ 2 + (point.y - pin.y) ^ 2 > 1 then
				return nil
			end
		end
	end
	local zoom = GetCameraZoom()
	local px, py = marker:GetCenter()
	if not (z and canaccessvalue(px) and canaccessvalue(py) and px and py and zoom > 0) then
		return nil
	end
	-- cameraFov is measured across the diagonal of the game's 16:9 reference view. WorldFrame can be inset
	-- and its UI scale can differ from the native marker's. Transform both into our overlay's local units.
	local scale = marker:GetEffectiveScale() / frame:GetEffectiveScale()
	px, py = px * scale - frame:GetLeft(), py * scale - frame:GetBottom()
	camera.width, camera.height, camera.zoom = frame:GetWidth(), frame:GetHeight(), zoom
	camera.focal = camera.height * focalScale
	local dx, dy = pin.x - x, pin.y - y
	local clamped = C_Navigation.WasClampedToScreen()
	if clamped then
		-- Compare normalized distances to choose the edge on any viewport aspect. A forward waypoint above
		-- the view bounds the downward tilt; side and bottom clamps give no such ground reference.
		local facing = GetPlayerFacing()
		if not canaccessvalue(facing) or not facing or dx * math.cos(facing) + dy * math.sin(facing) <= 0 then
			return nil
		end
		if 2 * py / camera.height - 1 <= math.abs(2 * px / camera.width - 1) then
			return nil
		end
		py = camera.height
	end
	if not ns.GroundProjection.Calibrate(camera, dx, dy, z - pivot, px, py) then
		return nil
	end
	if clamped then
		-- This is the least tilt that puts the pin over the edge. Restrict its approximation to the feet.
		return camera.sinPitch > 0 and 4 or nil
	end
	return COUNT
end

local function Dot(i, x, y, z, limit)
	if x * x + y * y > (limit * STEP) ^ 2 then
		return false
	end
	local px, py, depth = ns.GroundProjection.Point(camera, x, y, z)
	if not (px and py and depth) then
		return false
	end
	local dot = dots[i]
	if not dot then
		if not ns.Art.Info(SPARKLE) then
			return false
		end
		local halo = frame:CreateTexture(nil, "ARTWORK")
		ns.Art.Fit(halo, SPARKLE, 1, 1)
		sparkleWidth, sparkleHeight = halo:GetSize()
		halo:SetVertexColor(NORMAL_FONT_COLOR:GetRGB())
		halo:SetBlendMode("ADD")
		local core = frame:CreateTexture(nil, "OVERLAY")
		ns.Art.Icon(core, CORE, 5)
		core:SetVertexColor(NORMAL_FONT_COLOR:GetRGB())
		core:SetBlendMode("BLEND")
		core:SetPoint("CENTER", halo, "CENTER", 0, 0)
		dot = { halo = halo, core = core }
		dots[i] = dot
	end
	local size = math.min(24, math.max(10, 0.6 * camera.focal / depth))
	local diameter = math.max(5, size / 3)
	dot.halo:SetSize(size * sparkleWidth, size * sparkleHeight)
	dot.core:SetSize(diameter, diameter)
	dot.halo:ClearAllPoints()
	dot.halo:SetPoint("CENTER", frame, "BOTTOMLEFT", px, py)
	dot.halo:Show()
	dot.core:Show()
	return true
end

local function Paint()
	local walk = CurrentWalk()
	local pin = walk and ns.JourneyGuide.TrailWaypoint()
	if not walk or not pin then
		ForgetPin()
		return 0
	end
	if IsSwimming() or IsFalling() then
		return 0
	end
	local _, source, index = ns.GuideState()
	local x, y, _, map = ns.JourneyPosition()
	if not (map and x and y and map == pin.map and source == walk and index) then
		return 0
	end
	local st = ns.PathGrid.State(map)
	local pinZ = PinHeight(st, pin)
	local floor = ns.Floor.Height(map, x, y) or SurfaceAt(st, x, y)
	local first, along = OnSegment(walk, index, x, y, floor, map)
	if not first then
		return 0
	end
	local startPoint, turn = walk[first - 1], walk[index]
	local startZ, nextZ = SegmentHeights(st, startPoint, walk[first])
	if not floor and startZ and nextZ and not startPoint.jump then
		floor = startZ + along * (nextZ - startZ)
	end
	-- A measured endpoint can identify the pin's level where several surfaces share its map position.
	if not pinZ then
		local last = walk[#walk]
		if last.map == pin.map and last.x == pin.x and last.y == pin.y then
			local _, endZ = SegmentHeights(st, walk[#walk - 1], last)
			pinZ = endZ
		elseif turn.map == pin.map and turn.x == pin.x and turn.y == pin.y then
			local _, turnZ = SegmentHeights(st, walk[index - 1], turn)
			pinZ = turnZ
		end
	end
	if not floor then
		return 0
	end
	-- The standing camera turns about the torso, approximately 1.8 yards above the feet.
	local pivot = floor + 1.8
	local limit = Calibrate(x, y, pivot, pin, pinZ)
	if not limit then
		return 0
	end
	local used, distance, samples = 0, STEP, 0
	for i = first, #walk do
		local a, b = walk[i - 1], walk[i]
		if a.jump or a.depth or b.depth or a.map ~= map or b.map ~= map then
			break
		end
		local dx, dy = b.x - a.x, b.y - a.y
		local length = math.sqrt(dx * dx + dy * dy)
		if length > 0 then
			local start = i == first and along * length or 0
			local za, zb = SegmentHeights(st, a, b)
			if not (za and zb) then
				break
			end
			distance = distance + start
			while distance <= length do
				local t = distance / length
				if Dot(used + 1, a.x - x + t * dx, a.y - y + t * dy, za - pivot + t * (zb - za), limit) then
					used = used + 1
				end
				samples = samples + 1
				if samples == limit then
					return used
				end
				distance = distance + STEP
			end
			distance = distance - length
		end
	end
	return used
end

local function Update(_, dt)
	elapsed = elapsed + dt
	-- A missing camera measurement only needs a retry. A visible trail follows changes of view smoothly.
	if elapsed >= (shown > 0 and 1 / 30 or 0.2) then
		elapsed = 0
		HideFrom(Paint())
	end
end

local function CameraSettings()
	-- ActionCam moves the pivot sideways or offsets the aim. The ordinary orbit model does not describe it.
	local fov = tonumber(GetCVar("cameraFov"))
	focalScale = nil
	if
		-- Forever can expose the native navigation frame without offering this CVar.
		GetCVar("showInGameNavigation") ~= "0"
		and fov
		and fov > 0
		and fov < 180
		and (tonumber(GetCVar("test_cameraOverShoulder")) or 0) == 0
		and (tonumber(GetCVar("test_cameraDynamicPitch")) or 0) == 0
	then
		focalScale = math.sqrt(16 ^ 2 + 9 ^ 2) / (18 * math.tan(math.rad(fov) / 2))
	end
end

local function Changed(_, event, name)
	if
		event == "CVAR_UPDATE"
		and name ~= "showInGameNavigation"
		and name ~= "cameraFov"
		and name ~= "test_cameraOverShoulder"
		and name ~= "test_cameraDynamicPitch"
	then
		return
	end
	ns.RefreshGroundTrail()
end

function ns.RefreshGroundTrail()
	local active = CurrentWalk()
	if not active then
		trackedWalk = nil
	end
	if active and not frame then
		frame = CreateFrame("Frame", nil, UIParent)
		frame:SetAllPoints(WorldFrame)
		frame:SetFrameStrata("BACKGROUND")
		frame:EnableMouse(false)
		frame:SetScript("OnEvent", Changed)
	end
	if frame then
		if active then
			frame:RegisterEvent("PLAYER_REGEN_DISABLED")
			frame:RegisterEvent("PLAYER_REGEN_ENABLED")
			frame:RegisterEvent("PLAYER_MOUNT_DISPLAY_CHANGED")
			frame:RegisterEvent("ZONE_CHANGED")
			frame:RegisterEvent("ZONE_CHANGED_INDOORS")
			frame:RegisterEvent("ZONE_CHANGED_NEW_AREA")
			frame:RegisterEvent("CVAR_UPDATE")
			CameraSettings()
		else
			frame:UnregisterAllEvents()
		end
		if active and focalScale and IsOutdoors() and not IsMounted() and not InCombatLockdown() then
			frame:Show()
			frame:SetScript("OnUpdate", Update)
			elapsed = 1
		else
			frame:SetScript("OnUpdate", nil)
			ForgetPin()
			HideFrom(0)
			frame:Hide()
		end
	end
end

-- The arrow owns the source walking points. Its start, replacement and stop already arrive here in order.
function ns.GroundTrailPathChanged(points)
	guidePath = points
	if ns.db and ns.db.groundTrail then
		ns.RefreshGroundTrail()
	end
end

ns.Init(function()
	if ns.db.groundTrail then
		ns.RefreshGroundTrail()
	end
end)
