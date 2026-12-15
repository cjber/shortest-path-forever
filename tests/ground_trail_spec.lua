-- A camera orbits east of the character, who still faces north. A bent walking route turns in the world as seen
-- from that camera. The fixture independently projects world points with a look-at basis and a perspective divide.
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns, env = driver.ns, driver.env
local width, height, zoom, yaw, pitch = 1280, 720, 12, 0.28, 0.46
local focal = height * math.sqrt(16 ^ 2 + 9 ^ 2) / 18
local function screen(x, y, z)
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
local refresh, frame, first, subscriptions = nil, nil, true, 0
local textures = {}
env.ShortestPathForever = {
	API = {
		Subscribe = function(fn)
			subscriptions = subscriptions + 1
			refresh = fn
			return function()
				refresh = nil
			end
		end,
	},
}
ns.JourneyPlan = function()
	return current, 1
end
ns.IsJourneyGuided = function()
	return guided
end
ns.JourneyPosition = function()
	return 0, 0, nil, 1
end
ns.GuideState = function()
	return walk[2], walk, 2
end
ns.NativeMarkerAtPoint = function(p)
	return matched and p == pin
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
ns.Floor = {
	Height = function(_, x, y)
		return x == 0 and y == 0 and 0 or nil
	end,
}
ns.PathGrid = {
	State = function()
		return nil
	end,
}
env.IsOutdoors = function()
	return true
end
env.IsMounted, env.IsSwimming, env.IsFalling =
	function()
		return false
	end, function()
		return false
	end, function()
		return false
	end
env.InCombatLockdown = function()
	return locked
end
env.GetCVar = function(key)
	return key == "cameraFov" and "90" or "0"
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
local marker = {
	GetEffectiveScale = function()
		return 2
	end,
	GetCenter = function()
		local x, y = screen(pin.x, pin.y, pin.z)
		-- Frame:GetCenter is in the native marker's UI scale. The overlay viewport is inset 30,20.
		return (x + 30) / 2, (y + 20) / 2
	end,
}
env.Enum.NavigationState = { InRange = 0, Occluded = 1 }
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
		return occluded and env.Enum.NavigationState.Occluded or env.Enum.NavigationState.InRange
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
	function frame:CreateTexture(...)
		local t = texture(self, ...)
		t.Show = function(drawn)
			drawn.visible = true
		end
		t.Hide = function(drawn)
			drawn.visible = false
		end
		t.SetPoint = function(drawn, _, _, _, x, y)
			drawn.x, drawn.y = x, y
		end
		textures[#textures + 1] = t
		return t
	end
	return frame
end
driver.load("UI/Art.lua")
driver.load("UI/GroundProjection.lua")
driver.load("UI/GroundTrail.lua")
assert(not frame and not refresh, "off by default, no frame or subscription")
ns.db.groundTrail = true
ns.RefreshGroundTrail()
local function paint()
	frame:OnUpdate(1)
end
local function visible()
	local n = 0
	for _, t in ipairs(textures) do
		if t.visible then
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
where(1, 3, 0, 0)
where(4, 12, 0, 0)
where(5, 12, 3, 0.5)
yaw, pitch, zoom = -0.41, 0.61, 16
paint()
where(1, 3, 0, 0)
where(5, 12, 3, 0.5)
walk[2].jump = 1
paint()
assert(visible() == 4, "no line across a jump")
walk[2].jump = nil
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
leg.walkPlaceholder = true
refresh()
assert(rawget(frame, "OnUpdate") == nil and visible() == 0, "unmeasured straight placeholder is hidden")
leg.walkPlaceholder = nil
leg.mode = "boat"
refresh()
assert(rawget(frame, "OnUpdate") == nil)
leg.mode = "walk"
guided = false
refresh()
assert(rawget(frame, "OnUpdate") == nil, "stopping guidance stops camera sampling")
guided = true
refresh()
paint()
ns.db.groundTrail = false
ns.RefreshGroundTrail()
assert(visible() == 0 and rawget(frame, "OnUpdate") == nil and not frame:IsEventRegistered("PLAYER_REGEN_ENABLED"))
ns.db.groundTrail = true
ns.RefreshGroundTrail()
paint()
assert(visible() == 9 and subscriptions == 1 and #textures == 9, "toggle reuses every frame and texture")
