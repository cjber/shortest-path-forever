---@class SPFNamespace
local ns = select(2, ...)
if ns.broken then
	return
end

-- The game projects its tracked waypoint into WorldFrame, but exposes no projector for arbitrary world points.
-- Looking from the camera toward its pivot, a marker at depth d has coordinates (sx*d, sy*d, d-zoom)
-- relative to that pivot. Its known world distance to the pivot gives d without assuming player or camera facing.
---@class SPFGroundProjection
local Projection = {}
ns.GroundProjection = Projection

---@class SPFTrailCamera
---@field width number
---@field height number
---@field focal number
---@field zoom number
---@field cosYaw number
---@field sinYaw number
---@field cosPitch number
---@field sinPitch number

---@param cam SPFTrailCamera
---@param x number marker world north from pivot, yards
---@param y number marker world west from pivot, yards
---@param z number marker world height above pivot, yards
---@param screenX number marker screen position in viewport units from bottom left
---@param screenY number
---@return boolean calibrated
function Projection.Calibrate(cam, x, y, z, screenX, screenY)
	local sx = (screenX - cam.width / 2) / cam.focal
	local sy = (screenY - cam.height / 2) / cam.focal
	local a = 1 + sx * sx + sy * sy
	local radius2 = x * x + y * y + z * z
	-- Inside the camera boom both intersections of the ray with the marker's sphere can be in view.
	if radius2 <= cam.zoom ^ 2 then
		return false
	end
	local depth = (cam.zoom + math.sqrt(cam.zoom ^ 2 + a * (radius2 - cam.zoom ^ 2))) / a
	local right, up, forward = sx * depth, sy * depth, depth - cam.zoom
	local horizontal2 = x * x + y * y - right * right
	if horizontal2 <= 0 then
		return false
	end
	local along = math.sqrt(horizontal2)
	local viewAngle = math.atan2(up, forward)
	-- A camera looking down at the ground has pitch between level and straight down. If the marker fits two
	-- such views (in front of the player and behind), or only an upward view, it cannot place the ground.
	local pitch = viewAngle - math.atan2(z, along)
	local other = viewAngle - math.atan2(z, -along)
	other = (other + math.pi) % (2 * math.pi) - math.pi
	local first = math.abs(pitch) < math.pi / 2
	local second = math.abs(other) < math.pi / 2
	if first == second then
		return false
	end
	if second then
		pitch, along = other, -along
	end
	if pitch < 0 then
		return false
	end
	local yaw = math.atan2(y, x) + math.atan2(right, along)
	cam.cosYaw, cam.sinYaw = math.cos(yaw), math.sin(yaw)
	cam.cosPitch, cam.sinPitch = math.cos(pitch), math.sin(pitch)
	return true
end

---@param cam SPFTrailCamera
---@param x number world north from pivot
---@param y number world west from pivot
---@param z number world height above pivot
---@return number? screenX
---@return number? screenY
---@return number? depth
function Projection.Point(cam, x, y, z)
	local along = x * cam.cosYaw + y * cam.sinYaw
	local depth = cam.zoom + along * cam.cosPitch - z * cam.sinPitch
	if depth <= 0 then
		return nil, nil, nil
	end
	local right = x * cam.sinYaw - y * cam.cosYaw
	local up = along * cam.sinPitch + z * cam.cosPitch
	local px = cam.width / 2 + cam.focal * right / depth
	local py = cam.height / 2 + cam.focal * up / depth
	if px < 0 or py < 0 or px > cam.width or py > cam.height then
		return nil, nil, nil
	end
	return px, py, depth
end
