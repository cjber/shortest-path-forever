-- The Trade District (#1511): every street cell there also holds the ground under the city, z 60, and the walking map
-- has a way along both, so a walk from a login or a reload on the street never tells them apart and a walk from
-- "player" starts on the ground, straight through the buildings. The range checks to the vendors around you are the
-- client's evidence of your height: one reading puts you on the street, and Floor keeps that as you walk on.
local ns = {}
assert(loadfile("tools/load_nav.lua"))(0)
ns.Init = function(fn)
	fn()
end
_G.CreateFrame = function()
	return { RegisterEvent = function() end, SetScript = function() end }
end

-- The client: a mage who knows Arcane Intellect (30 yd, an ally), and a range check that measures the 3D distance to
-- the player's real height, on the street at z 97.
local INTELLECT = 1459
local player = { x = 0, y = 0, z = 97 }
local units = {}
_G.UnitOnTaxi = function()
	return false
end
_G.InCombatLockdown = function()
	return false
end
_G.IsSwimming = function()
	return false
end
_G.IsFalling = function()
	return false
end
_G.canaccessvalue = function()
	return true
end
_G.Enum = { SpellBookSpellBank = { Player = 0, Pet = 1 } }
_G.C_NamePlate = {
	GetNamePlates = function()
		return {}
	end,
}
_G.C_SpellBook = {
	GetNumSpellBookSkillLines = function()
		return 1
	end,
	GetSpellBookSkillLineInfo = function()
		return { itemIndexOffset = 0, numSpellBookItems = 1 }
	end,
	GetSpellBookItemInfo = function()
		return { spellID = INTELLECT }
	end,
}
_G.C_Spell = {
	GetSpellInfo = function()
		return { minRange = 0, maxRange = 30 }
	end,
	IsSpellInRange = function(_, token)
		local unit = units[token]
		if not unit then
			return nil
		end
		return (unit.x - player.x) ^ 2 + (unit.y - player.y) ^ 2 + (unit.z - player.z) ^ 2 <= 30 * 30
	end,
}
_G.C_Item = {
	GetItemCount = function()
		return 0
	end,
	IsItemInRange = function()
		return nil
	end,
}
_G.UnitExists = function(token)
	return units[token] ~= nil
end
_G.UnitIsUnit = function(a, b)
	return a == b
end
_G.UnitIsPlayer = function()
	return false
end
_G.UnitIsDeadOrGhost = function()
	return false
end
_G.UnitCanAttack = function()
	return false
end
_G.UnitGUID = function(token)
	return units[token] and units[token].guid
end

for _, file in ipairs({
	"Routing/PathGrid.lua",
	"Routing/Path.lua",
	"Routing/PathJobs.lua",
	"Routing/Floor.lua",
	"Data/IdleSpawns.lua",
	"Data/SpellTargets.lua",
	"Routing/Band.lua",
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

-- Stormwind City (uiMap 1453) fractions in world yards.
local function world(mx, my)
	return { x = -7996 - my * 1158, y = 1723 - mx * 1738 }
end
local START, GOAL = world(0.6070, 0.6973), world(0.6136, 0.7306)
local WALL, BACK = world(0.6090, 0.7210), world(0.6036, 0.7071) -- the reported walk pinned at WALL
-- A Trade District vendor on the street, 14 yd from START, with its one idle spawn.
local VENDOR = 15659
do
	local x, y, z = ns.IdleSpawns[0][VENDOR]:match("^(%S+) (%S+) (%S+)$")
	units.vendor = { x = tonumber(x), y = tonumber(y), z = tonumber(z), guid = "Creature-0-0-0-0-15659-0000000001" }
	assert(units.vendor.z > 94 and (units.vendor.x - START.x) ^ 2 + (units.vendor.y - START.y) ^ 2 < 15 ^ 2)
end

-- Walk START to WALL and back to BACK a yard at a time, as the travel tick would, the decode jobs drained after
-- each sample; each(point) is called after every sample.
local function walk(each)
	for _, leg in ipairs({ { START, WALL }, { WALL, BACK } }) do
		local a, b = leg[1], leg[2]
		local steps = math.ceil(math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2))
		for i = 0, steps do
			player.x, player.y = a.x + i / steps * (b.x - a.x), a.y + i / steps * (b.y - a.y)
			Floor.Sample(0, player.x, player.y)
			drain()
			Floor.Sample(0, player.x, player.y)
			each(player)
		end
	end
end

-- With no height the walk runs straight along the ground under the street; from the street it bends round the
-- buildings.
do
	local straight = assert(Path.FindSync(0, START, GOAL))
	assert(#straight == 2, "with no height the walk runs straight under the street")
	local street = assert(Path.FindSync(0, { x = START.x, y = START.y, z = 99 }, GOAL))
	assert(#street > 2, "from the street the walk bends round the buildings")
end

-- Where a search from "player" starts (JourneySearch.lua's Here): the followed floor's height, or the heights Floor
-- holds you may be on.
local function here(p)
	local z = Floor.Height(0, p.x, p.y)
	return { x = p.x, y = p.y, z = z, band = not z and Floor.Band(0, p.x, p.y) or nil }
end

-- No NPC in range: the walking map alone never settles the floor here, and the ground stays a surface you may be on.
do
	Floor.Forget()
	walk(function(p)
		assert(Floor.Height(0, p.x, p.y) == nil, "two floors run side by side the whole walk")
		assert(Floor.Band(0, p.x, p.y).lo < 60, "the ground under the city is held")
	end)
end

-- The vendor in range for the first few yards only: the band rules out the ground, and only the street is held to
-- the end of the walk, long after the vendor is out of range and out of the mouseover.
do
	Floor.Forget()
	local samples, ruled = 0, false
	walk(function(p)
		samples = samples + 1
		units.mouseover = samples <= 3 and units.vendor or nil
		local band = assert(Floor.Band(0, p.x, p.y))
		ruled = ruled or band.lo > 85
		if ruled then
			assert(band.lo > 85, "the ground stays ruled out: " .. band.lo)
		end
	end)
	assert(ruled, "one reading rules out the ground")
	local route = assert(Path.FindSync(0, here(player), GOAL))
	for _, p in ipairs(route) do
		assert(not p.z or p.z > 85, "the walk from the street stays on the streets: " .. tostring(p.z))
	end
	assert(#route > 2, "and bends round the buildings")
	-- A later reading that holds none of the floors kept is newer evidence: the cell's own surfaces inside it are taken.
	-- Here a reading that bounds you to the ground under the city, as a fall through the street would.
	local measure = ns.Band.Measure
	ns.Band.Measure = function(map)
		return { map = map, lo = 55, hi = 65, anchors = {} }
	end
	player.x = player.x + 4
	Floor.Sample(0, player.x, player.y)
	drain()
	Floor.Sample(0, player.x, player.y)
	ns.Band.Measure = measure
	local band = assert(Floor.Band(0, player.x, player.y))
	assert(band.hi < 70, "the ground is taken back: " .. band.lo .. " to " .. band.hi)
end

-- The reported walk: just after a login at START, a vendor in range, and the walk to GOAL bends round the buildings.
do
	Floor.Forget()
	player.x, player.y = START.x, START.y
	units.mouseover = units.vendor
	Floor.Sample(0, START.x, START.y)
	drain()
	Floor.Sample(0, START.x, START.y)
	units.mouseover = nil
	local route = assert(Path.FindSync(0, here(START), GOAL))
	assert(#route > 2 and route[2].z > 85, "the walk starts on the street and bends round the buildings")
end
print("floor_band_spec: ok")
