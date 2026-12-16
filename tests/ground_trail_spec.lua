-- A camera orbits east of the character, who still faces north. A bent walking route turns in the world as seen
-- from that camera. The fixture independently projects world points with a look-at basis and a perspective divide.
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns, env = driver.ns, driver.env
local width, height, zoom, yaw, pitch = 1280, 720, 12, 0.28, 0.46
local fov = 90
local playerX, playerY, playerZ = 0, 0, 0
local function screen(x, y, z)
	local focal = height * math.sqrt(16 ^ 2 + 9 ^ 2) / (18 * math.tan(math.rad(fov / 2)))
	x, y, z = x - playerX, y - playerY, z - playerZ
	local f = { math.cos(yaw) * math.cos(pitch), math.sin(yaw) * math.cos(pitch), -math.sin(pitch) }
	local r = { math.sin(yaw), -math.cos(yaw), 0 }
	local u = { math.cos(yaw) * math.sin(pitch), math.sin(yaw) * math.sin(pitch), math.cos(pitch) }
	local world = { x + zoom * f[1], y + zoom * f[2], z - 1.8 + zoom * f[3] }
	local function dot(v)
		return world[1] * v[1] + world[2] * v[2] + world[3] * v[3]
	end
	return width / 2 + focal * dot(r) / dot(f), height / 2 + focal * dot(u) / dot(f)
end
local function near(a, b)
	assert(math.abs(a - b) < 1e-6, ("%s ~= %s"):format(a, b))
end
local function point(x, y, z)
	return { map = 1, x = x, y = y, z = z }
end
local walk = { point(-4, 0, 0), point(12, 0, 0), point(12, 18, 3), point(0, 0, 0) }
local pin = point(100, -3, 2)
local leg = { mode = "walk", walkDrawn = true, walkPoints = walk }
local current = { legs = { leg } }
local guided, owned, valid, clamped, occluded, locked, matched = true, true, true, false, false, false, true
local frame, first = nil, true
local textures, cores = {}, {}
ns.JourneyPlan = function()
	return current, 1
end
ns.IsJourneyGuided = function()
	return guided
end
ns.JourneyPosition = function()
	return playerX, playerY, nil, 1
end
ns.JourneyGuide = {
	Paused = function()
		return false
	end,
	Yielded = function()
		return false
	end,
	TrailWaypoint = function()
		return owned and pin or nil
	end,
}
local observedFloor = true
ns.Floor = {
	Height = function(_, x, y)
		return observedFloor and x == playerX and y == playerY and playerZ or nil
	end,
}
local cell = { val = { [0] = { 1 }, { 1 } }, at = { [0] = {}, {} }, z = { [0] = { pin.z }, { 0 } } }
local decodeRequests = {}
ns.PathGrid = {
	State = function()
		return cell
	end,
	locate = function(_, x, y)
		return x == playerX and y == playerY and 1 or 0, 0
	end,
	Ready = function(st, k)
		return st.val[k] ~= nil
	end,
}
ns.Path.Decode = function(map, clusters, done)
	assert(map == 1 and #clusters == 1 and clusters[1] == 0)
	local job = { done = done }
	decodeRequests[#decodeRequests + 1] = job
	return job
end
ns.Path.Cancel = function(job)
	job.cancelled = true
end
env.C_Texture = {
	GetAtlasInfo = function(name)
		assert(name == "evergreen-weeklyrewards-reward-unlocked-fx-sparkle01")
		return { width = 65, height = 67 }
	end,
}
local mounted, outdoors, markerShown = false, true, nil
env.GetCVarBool = function(key)
	return key == "showInGameNavigation" and markerShown
end
env.IsOutdoors = function()
	return outdoors
end
env.IsMounted = function()
	return mounted
end
env.IsSwimming = function()
	return false
end
env.IsFalling = function()
	return false
end
env.InCombatLockdown = function()
	return locked
end
env.GetCVar = function(key)
	if key == "showInGameNavigation" then
		if markerShown == nil then
			return nil
		end
		return markerShown and "1" or "0"
	end
	return key == "cameraFov" and tostring(fov) or "0"
end
env.GetCameraZoom = function()
	return zoom
end
env.NORMAL_FONT_COLOR = {
	GetRGB = function()
		return 1, 0.82, 0
	end,
}
env.WorldFrame = {}
local edgeX, edgeY, facing = 0, 0, 0
env.GetPlayerFacing = function()
	return facing
end
local marker = {
	IsShown = function()
		return true
	end,
	GetEffectiveScale = function()
		return 2
	end,
	GetCenter = function()
		local x, y = screen(pin.x, pin.y, pin.z)
		if clamped then
			x, y = edgeX, edgeY
		end
		-- Frame:GetCenter is in the native marker's UI scale. The overlay viewport is inset 30,20.
		return (x + 30) / 2, (y + 20) / 2
	end,
}
env.Enum.NavigationState = { Invalid = 0, InRange = 2, Occluded = 1, Disabled = 3 }
env.C_Navigation = {
	GetFrame = function()
		return marker
	end,
	HasValidScreenPosition = function()
		return valid
	end,
	WasClampedToScreen = function()
		return clamped
	end,
	GetTargetState = function()
		return occluded and env.Enum.NavigationState.Occluded or env.Enum.NavigationState.Invalid
	end,
}
local create = env.CreateFrame
env.CreateFrame = function(...)
	assert(first, "reused the trail frame")
	frame, first = create(...), false
	frame.GetLeft, frame.GetBottom = function()
		return 30
	end, function()
		return 20
	end
	frame:SetSize(width, height)
	local texture = frame.CreateTexture
	function frame:CreateTexture(name, layer)
		local t = texture(self, name, layer)
		t.SetSize = function(drawn, w, h)
			drawn.w, drawn.h = w, h
		end
		t.GetSize = function(drawn)
			return drawn.w, drawn.h
		end
		t.Show = function(drawn)
			drawn.visible = true
		end
		t.Hide = function(drawn)
			drawn.visible = false
		end
		t.SetPoint = function(drawn, _, parent, _, x, y)
			drawn.parent, drawn.x, drawn.y = parent, x, y
		end
		local pool = layer == "OVERLAY" and cores or textures
		pool[#pool + 1] = t
		return t
	end
	return frame
end
local createTrail = env.CreateFrame
env.CreateFrame = create
-- Load the actual arrow's progress on a route that crosses back over its start.
ns.db.arrow = false
driver.load("UI/CastButton.lua")
driver.load("UI/Arrow.lua")
env.CreateFrame = createTrail
driver.load("UI/Art.lua")
driver.load("UI/GroundProjection.lua")
driver.load("UI/GroundTrail.lua")
env.C_Navigation.GetNextWaypointForMap = function()
	if not matched then
		return 0.1, 0.2
	end
end
ns.WorldPoint = function()
	return point(-100, 0, 0)
end
ns.PointGuideArrow(walk)
local target, actualWalk, actualIndex = ns.GuideState()
assert(actualWalk == walk and actualIndex == 2 and target == walk[2], "keep the outbound bend at the crossing")
-- Walk both bends, then return to the crossing. The trail starts from the player even with the arrow ahead.
for i = 2, 3 do
	local bend = walk[i]
	playerX, playerY, playerZ = bend.x, bend.y, bend.z
	assert(ns.GuideState() == walk[i + 1], "reaching the bend advances the arrow")
end
playerX, playerY, playerZ = 0, 0, 0
assert(not frame, "off by default, no frame")
ns.db.groundTrail = true
ns.RefreshGroundTrail()
local function paint()
	frame:OnUpdate(1)
end
local function visible()
	local n = 0
	assert(#textures == #cores and #cores <= 9)
	for i, t in ipairs(textures) do
		local core = cores[i]
		assert(core.visible == t.visible and core.parent == t and core.x == 0 and core.y == 0)
		if t.visible then
			near(core.w, math.max(5, math.max(t.w, t.h) / 3))
			assert(core.h == core.w)
			n = n + 1
		end
	end
	return n
end
local function where(i, x, y, z)
	assert(textures[i] and textures[i].visible)
	local px, py = screen(x, y, z)
	near(textures[i].x, px)
	near(textures[i].y, py)
end
paint()
assert(visible() == 9)
for _, dot in ipairs(textures) do
	assert(dot.h >= 10 and dot.h <= 24, "the sparkle halo stays legible as depth changes")
end
where(1, 3, 0, 0)
where(4, 12, 0, 0)
where(5, 12, 3, 0.5)
-- A later return passes directly under the player while the active outbound segment is still nearby.
playerX, playerY = 1, 1.5
paint()
where(1, 4, 0, 0)
playerX, playerY, playerZ = 12, 6, 1
paint()
where(1, 12, 9, 1.5)
-- A replacement at this position starts a new cursor before the old segment.
local replacement = { point(12, 6, 1), point(45, 6, 1) }
leg.walkPoints = replacement
ns.PointGuideArrow(replacement)
paint()
where(1, 15, 6, 1)
leg.walkPoints = walk
playerX, playerY, playerZ = 0, 0, 0
ns.PointGuideArrow(walk)
width, fov = 1680, 74
frame:SetSize(width, height)
frame:OnEvent("CVAR_UPDATE", "cameraFov")
paint()
where(1, 3, 0, 0)
width, fov = 1280, 90
frame:SetSize(width, height)
frame:OnEvent("CVAR_UPDATE", "cameraFov")
yaw, pitch, zoom = -0.41, 0.61, 16
paint()
where(1, 3, 0, 0)
where(5, 12, 3, 0.5)
-- Measured 1834x768 viewport: a native center at (919,795) in 0.96 scale sits just below the top.
local savedX, savedY = pin.x, pin.y
width, height = 1834, 768
frame:SetSize(width, height)
clamped, edgeX, edgeY = true, 919 * 0.96, 795 * 0.96
for _, sample in ipairs({ { 25, 10 }, { 47, 26 } }) do
	pin.x, pin.y, zoom = sample[1], 0, sample[2]
	paint()
	assert(visible() == 4, "upper clamp shows just the four near lights")
end
facing = math.pi
paint()
assert(visible() == 0, "upper pin behind the player")
facing, edgeX, edgeY = 0, width, height / 2
paint()
assert(visible() == 0, "side clamp")
edgeX, edgeY = width / 2, 0
paint()
assert(visible() == 0, "bottom clamp")
width, height, pin.x, pin.y, zoom, clamped = 1280, 720, savedX, savedY, 16, false
frame:SetSize(width, height)
paint()
where(5, 12, 3, 0.5)
local priorPitch = pitch
pitch = -0.15
paint()
where(1, 3, 0, 0)
pitch = priorPitch
walk[2].jump = 1
paint()
assert(visible() == 4, "no line across a jump")
walk[2].jump = nil
yaw, pitch, zoom = 0.28, 0.46, 12
-- The native marker only has x and y: an explicit route z cannot select between a bridge and the path below.
pin.x = 101
cell.at[0][-1] = 1
paint()
assert(visible() == 0)
-- A camera pin with no explicit height at a measured walk endpoint takes that endpoint's height.
local endpoint = point(pin.x, pin.y, 2)
local endpointWalk = { walk[1], walk[2], endpoint }
leg.walkPoints = endpointWalk
ns.PointGuideArrow(endpointWalk)
paint()
assert(visible() > 0)
endpoint.z = nil
local locate = ns.PathGrid.locate
local endCell = 1615
ns.PathGrid.locate = function(_, x)
	return 0, x < 10 and 1622 or x >= 100 and endCell or 1615
end
observedFloor = false
local start = point(-4, 0)
local measuredStart = point(2, 0, 0)
local measuredEnd = point(98, -3, 2)
endpointWalk = { start, measuredStart, walk[2], measuredEnd, endpoint }
leg.walkPoints = endpointWalk
ns.PointGuideArrow(endpointWalk)
paint()
assert(visible() > 0, "both missing endpoint heights inherit the adjacent measured surface in their own cell")
endCell = 1616
paint()
assert(visible() == 0, "a measured height on another cell cannot resolve the pin")
endCell = 1615
measuredEnd.jump = 1
paint()
assert(visible() == 0, "a jump cannot carry the departure height onto its landing")
observedFloor = true
ns.PathGrid.locate = locate
leg.walkPoints = walk
ns.PointGuideArrow(walk)
cell.at[0][-1] = nil
pin.x = 100
paint()
assert(visible() == 9)
-- The idle sweep drops the distant destination cell, while the player's cell stays available. The anchor
-- remains calibrated without a fresh decode. A new destination queues only one decode even while clamped.
cell.val[0] = nil
observedFloor = false
paint()
assert(
	visible() == 9 and #decodeRequests == 0,
	"cached pin survives eviction and unique ground supplies the local height"
)
cell.at[1][-1] = 1
paint()
assert(visible() == 9, "measured segment supplies the underfoot height on stacked ground")
cell.at[1][-1] = nil
pin.x, clamped = 101, true
paint()
paint()
assert(#decodeRequests == 1)
pin.x = 102
paint()
assert(#decodeRequests == 2 and decodeRequests[1].cancelled)
cell.val[0] = { 1 }
decodeRequests[1].done(nil, nil)
clamped = false
paint()
assert(visible() == 0, "a cancelled request cannot supply the replacement pin")
decodeRequests[2].done(nil, nil)
cell.val[0] = nil
paint()
assert(visible() == 9 and #decodeRequests == 2, "decoded height survives a second eviction")
pin.x = 103
paint()
ns.db.groundTrail = false
ns.RefreshGroundTrail()
assert(decodeRequests[3].cancelled)
decodeRequests[3].done(nil, nil)
cell.val[0], observedFloor, pin.x, ns.db.groundTrail = { 1 }, true, 100, true
ns.RefreshGroundTrail()
for _, state in ipairs({ "foreign", "intermediate", "clamped", "invalid", "occluded", "near" }) do
	owned, matched, clamped, valid, occluded =
		state ~= "foreign", state ~= "intermediate", state == "clamped", state ~= "invalid", state == "occluded"
	pin.x = state == "near" and 2 or 100
	paint()
	assert(visible() == 0, state)
end
owned, valid, matched, clamped, occluded, pin.x = true, true, true, false, false, 100
yaw, pitch, zoom = 0.28, 0.46, 12
locked = true
frame:OnEvent("PLAYER_REGEN_DISABLED")
assert(rawget(frame, "OnUpdate") == nil and visible() == 0)
locked = false
frame:OnEvent("PLAYER_REGEN_ENABLED")
paint()
assert(visible() == 9)
mounted = true
frame:OnEvent("PLAYER_MOUNT_DISPLAY_CHANGED")
assert(rawget(frame, "OnUpdate") == nil and visible() == 0, "mounting stops the painter")
mounted, outdoors = false, false
frame:OnEvent("ZONE_CHANGED_INDOORS")
assert(rawget(frame, "OnUpdate") == nil, "no sampling indoors")
outdoors = true
frame:OnEvent("ZONE_CHANGED")
paint()
assert(visible() == 9)
markerShown = false
frame:OnEvent("CVAR_UPDATE", "showInGameNavigation")
assert(rawget(frame, "OnUpdate") == nil and visible() == 0)
markerShown = true
frame:OnEvent("CVAR_UPDATE", "showInGameNavigation")
paint()
assert(visible() == 9)
leg.walkPlaceholder = true
ns.PointGuideArrow(walk)
assert(rawget(frame, "OnUpdate") == nil and visible() == 0, "unmeasured straight placeholder is hidden")
leg.walkPlaceholder = nil
leg.mode = "boat"
ns.PointGuideArrow(walk)
assert(rawget(frame, "OnUpdate") == nil)
leg.mode = "walk"
guided = false
ns.PointGuideArrow(nil)
assert(rawget(frame, "OnUpdate") == nil, "stopping guidance stops camera sampling")
guided = true
ns.PointGuideArrow(walk)
paint()
ns.db.groundTrail = false
ns.RefreshGroundTrail()
assert(visible() == 0 and rawget(frame, "OnUpdate") == nil and not frame:IsEventRegistered("PLAYER_REGEN_ENABLED"))
ns.db.groundTrail = true
ns.RefreshGroundTrail()
paint()
assert(visible() == 9 and #textures == 9, "toggle reuses every frame and texture")
