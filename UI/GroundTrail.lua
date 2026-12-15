---@class SPFNamespace
local ns = select(2, ...)
if ns.broken then
	return
end

local STEP, COUNT = 3, 9 -- yards between lights, at most 27 yards of the current walk
local DOT = "Interface\\AddOns\\ShortestPathForever\\media\\Dot"
local frame, subscribed
---@type Texture[]
local dots = {}
local shown, elapsed = 0, 0
---@type SPFTrailCamera
local camera = { width = 0, height = 0, zoom = 0, focal = 0, cosYaw = 0, sinYaw = 0, cosPitch = 0, sinPitch = 0 }

local function HideFrom(count)
	for i = count + 1, shown do
		dots[i]:Hide()
	end
	shown = count
end

local function CurrentWalk()
	if not ns.db.groundTrail or not ns.IsJourneyGuided() or ns.JourneyGuide.Paused() or ns.JourneyGuide.Yielded() then
		return nil
	end
	local plan, i = ns.JourneyPlan()
	local leg = plan and plan.legs[i]
	return leg and leg.mode == "walk" and leg.walkDrawn and not leg.walkPlaceholder and leg.walkPoints or nil
end

-- Only a single surface can supply a missing height. Reading an already decoded cell never schedules a search.
local function Height(st, point)
	if point.z then
		return point.z
	end
	if st then
		local k, cell = ns.PathGrid.locate(st, point.x, point.y)
		if k and cell and st.val[k] and st.val[k][cell + 1] ~= 0 and not st.at[k][-(cell + 1)] then
			return st.z[k][cell + 1]
		end
	end
	return nil
end

local function Calibrate(x, y, pivot, pin, st)
	local marker = C_Navigation.GetFrame()
	if not (marker and C_Navigation.HasValidScreenPosition()) or C_Navigation.WasClampedToScreen() then
		return false
	end
	if C_Navigation.GetTargetState() ~= Enum.NavigationState.InRange or not ns.NativeMarkerAtPoint(pin) then
		return false
	end
	local z, zoom = Height(st, pin), GetCameraZoom()
	local px, py = marker:GetCenter()
	local fov = tonumber(GetCVar("cameraFov"))
	-- The ordinary orbit camera points at its pivot. ActionCam can shift it sideways or offset the aim itself.
	if
		(tonumber(GetCVar("test_cameraOverShoulder")) or 0) ~= 0
		or (tonumber(GetCVar("test_cameraDynamicPitch")) or 0) ~= 0
	then
		return false
	end
	if
		not (
			z
			and canaccessvalue(px)
			and canaccessvalue(py)
			and px
			and py
			and fov
			and fov > 0
			and fov < 180
			and zoom > 0
		)
	then
		return false
	end
	-- cameraFov is measured across the diagonal of the game's 16:9 reference view. WorldFrame can be inset
	-- and its UI scale can differ from the native marker's. Transform both into our overlay's local units.
	local scale = marker:GetEffectiveScale() / frame:GetEffectiveScale()
	px, py = px * scale - frame:GetLeft(), py * scale - frame:GetBottom()
	camera.width, camera.height, camera.zoom = frame:GetWidth(), frame:GetHeight(), zoom
	camera.focal = camera.height * math.sqrt(16 ^ 2 + 9 ^ 2) / (18 * math.tan(math.rad(fov) / 2))
	return ns.GroundProjection.Calibrate(camera, pin.x - x, pin.y - y, z - pivot, px, py)
end

local function Dot(i, x, y, z)
	if x * x + y * y > (COUNT * STEP) ^ 2 then
		return false
	end
	local px, py, depth = ns.GroundProjection.Point(camera, x, y, z)
	if not (px and py and depth) then
		return false
	end
	local dot = dots[i]
	if not dot then
		dot = frame:CreateTexture(nil, "ARTWORK")
		ns.Art.Icon(dot, DOT, 8)
		dot:SetVertexColor(NORMAL_FONT_COLOR:GetRGB())
		dot:SetBlendMode("ADD")
		dots[i] = dot
	end
	local size = math.min(14, math.max(3, 0.16 * camera.focal / depth))
	dot:SetSize(size, size)
	dot:ClearAllPoints()
	dot:SetPoint("CENTER", frame, "BOTTOMLEFT", px, py)
	dot:Show()
	return true
end

local function Paint()
	local walk = CurrentWalk()
	local pin = walk and ns.JourneyGuide.TrailWaypoint()
	if not pin or not IsOutdoors() or IsSwimming() or IsFalling() or IsMounted() then
		return 0
	end
	local _, source, index = ns.GuideState()
	local x, y, _, map = ns.JourneyPosition()
	if not (x and y and map == pin.map and source == walk and index) then
		return 0
	end
	local st = ns.PathGrid.State(map)
	local floor = ns.Floor.Height(map, x, y)
	if not floor then
		return 0
	end
	-- The standing third-person camera turns about the torso. The native marker calibrates its actual yaw and
	-- pitch. The 1.8 yard standing pivot approximates that height across player models.
	local pivot = floor + 1.8
	if not Calibrate(x, y, pivot, pin, st) then
		return 0
	end
	local first = math.max(2, index)
	local used, distance, samples = 0, STEP, 0
	for i = first, #walk do
		local a, b = walk[i - 1], walk[i]
		if a.jump or a.depth or b.depth or a.map ~= map or b.map ~= map then
			break
		end
		local dx, dy = b.x - a.x, b.y - a.y
		local length = math.sqrt(dx * dx + dy * dy)
		if length > 0 then
			-- Start on the active segment read from Guide, even where a later loop passes closer to the player.
			local start = i == first and math.max(0, math.min(length, ((x - a.x) * dx + (y - a.y) * dy) / length)) or 0
			local za, zb =
				Height(st, a) or ns.Floor.Height(map, a.x, a.y), Height(st, b) or ns.Floor.Height(map, b.x, b.y)
			if not (za and zb) then
				break
			end
			distance = distance + start
			while distance <= length do
				local t = distance / length
				if Dot(used + 1, a.x - x + t * dx, a.y - y + t * dy, za - pivot + t * (zb - za)) then
					used = used + 1
				end
				samples = samples + 1
				if samples == COUNT then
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
	if elapsed >= 1 / 30 then
		elapsed = 0
		HideFrom(Paint())
	end
end

function ns.RefreshGroundTrail()
	-- Each API subscription owns a client frame. Subscribe once on first use, keeping repeat toggles allocation-free.
	if ns.db.groundTrail and not subscribed then
		subscribed = true
		ShortestPathForever.API.Subscribe(function()
			if ns.db.groundTrail then
				ns.RefreshGroundTrail()
			end
		end)
	end
	local active = CurrentWalk()
	if active and not frame then
		frame = CreateFrame("Frame", nil, UIParent)
		frame:SetAllPoints(WorldFrame)
		frame:SetFrameStrata("BACKGROUND")
		frame:EnableMouse(false)
		frame:SetScript("OnEvent", ns.RefreshGroundTrail)
	end
	if frame then
		if active then
			frame:RegisterEvent("PLAYER_REGEN_DISABLED")
			frame:RegisterEvent("PLAYER_REGEN_ENABLED")
		else
			frame:UnregisterAllEvents()
		end
		if active and not InCombatLockdown() then
			frame:Show()
			frame:SetScript("OnUpdate", Update)
			elapsed = 1
		else
			frame:SetScript("OnUpdate", nil)
			HideFrom(0)
			frame:Hide()
		end
	end
end

ns.Init(function()
	if ns.db.groundTrail then
		ns.RefreshGroundTrail()
	end
end)
