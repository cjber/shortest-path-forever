-- A fight on the way into Timbermaw Hold keeps the tunnel's floor: the hillside above the Felwood entrance is another
-- surface near you, and a walk started on it goes over the mountain (#1814).
local ns = {}
assert(loadfile("tools/load_nav.lua"))(1)
ns.Init = function(fn)
	fn()
end
_G.CreateFrame = function()
	return { RegisterEvent = function() end, SetScript = function() end }
end
local combat = false
_G.UnitOnTaxi = function()
	return false
end
_G.InCombatLockdown = function()
	return combat
end
for _, file in ipairs({
	"Transport/Model.lua",
	"Routing/PathGrid.lua",
	"Routing/Path.lua",
	"Routing/PathJobs.lua",
	"Routing/Floor.lua",
}) do
	assert(loadfile(file))("ShortestPathForever", ns)
end
local Path, Floor = ns.Path, ns.Floor
local frames = {}
Path.after = function(fn)
	frames[#frames + 1] = fn
end
local function drain()
	while #frames > 0 do
		table.remove(frames, 1)()
	end
end

local OUTSIDE = { x = 6790, y = -2098, z = 626 }
local EVERLOOK = { x = 6722, y = -4642, z = 721 }

-- Points every five yards along the walk's first yards, with the drawn height.
local points, walked = {}, 0
local route = assert(Path.FindSync(1, OUTSIDE, EVERLOOK))
for i = 2, #route do
	local a, b = route[i - 1], route[i]
	local length = math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2)
	local steps = math.max(1, math.ceil(length / 5))
	for j = 1, steps do
		local t = j / steps
		points[#points + 1] = { x = a.x + t * (b.x - a.x), y = a.y + t * (b.y - a.y), z = a.z + t * (b.z - a.z) }
	end
	walked = walked + length
	if walked > 450 then
		break
	end
end

-- Walk in, fighting from the mouth to the given x, and settle there after the fight.
local function fightTo(x)
	Path.ClearCaches()
	Floor.Forget()
	drain()
	combat = false
	for _, p in ipairs(points) do
		combat = p.x > 6845
		if p.x >= x then
			combat = false
			for _ = 1, 30 do
				Floor.Sample(1, p.x, p.y)
				drain()
			end
			return p, Floor.Height(1, p.x, p.y)
		end
		Floor.Sample(1, p.x, p.y)
		assert(not combat or #frames == 0, "no walking map work is queued in combat")
		drain()
	end
end

for _, x in ipairs({ 6886, 6895, 6905, 7000 }) do
	local at, height = fightTo(x)
	assert(
		height and math.abs(height - at.z) <= 8,
		("after a fight to %.0f, %.0f the floor is %s, not the tunnel's %.0f"):format(
			at.x,
			at.y,
			tostring(height),
			at.z
		)
	)
	local _, cost = Path.FindSync(1, { x = at.x, y = at.y, z = height }, EVERLOOK)
	local _, tunnel = Path.FindSync(1, at, EVERLOOK)
	assert(math.abs(cost - tunnel) <= 20, ("the walk from %.0f, %.0f leaves the tunnel"):format(at.x, at.y))
end

-- Still walking while the points of a long fight are weighed, at the travel clock's one sample a second: the floor is
-- known again, and no other floor is named on the way.
do
	Path.ClearCaches()
	Floor.Forget()
	drain()
	local wakes = 0
	ns.WakeTravel = function()
		wakes = wakes + 1
	end
	local fought, height = 0, nil
	for _, p in ipairs(points) do
		combat = p.x > 6845 and fought < 50
		fought = fought + (combat and 1 or 0)
		Floor.Sample(1, p.x, p.y)
		drain()
		height = Floor.Height(1, p.x, p.y)
		assert(not height or math.abs(height - p.z) <= 8, "catching up names another floor")
	end
	assert(fought == 50 and height, "the floor is unknown after a long fight and a walk on")
	assert(wakes > 0, "catching up keeps the travel clock awake")
end

print("floor_combat_spec: ok")
