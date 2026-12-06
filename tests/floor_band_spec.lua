-- The Trade District (#1511): every street there also stands over the ground under the city, z 60, and the walking
-- mesh has a way along both, so a walk from a login or a reload on the street never tells them apart and a walk from
-- "player" starts on the ground, straight through the buildings. The range checks to the vendors around you are the
-- client's evidence of your height: one reading puts you on the street, and Floor keeps that as you walk on.
-- Built here as one tile of two stacked floors: the street at z 97 with a wall across it, the ground at z 60 under it.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()

local MAP, ROW, COL, Q, SIDE = 0, 40, 40, 75, 26 -- the tile, the quad side in steps (5 yd), quads a side
local STREET, GROUND = 97, 60

local now = 0
_G.GetTime = function()
	return now
end
ns.Init = function(fn)
	fn()
end
_G.CreateFrame = function()
	return { RegisterEvent = function() end, SetScript = function() end }
end

-- The client: a mage who knows Arcane Intellect (30 yd, an ally), and a range check that measures the 3D distance to
-- the player's real height, on the street.
local INTELLECT = 1459
local player = { x = 0, y = 0, z = STREET }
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

for _, file in ipairs({ "Data/SpellTargets.lua", "Routing/Band.lua" }) do
	assert(loadfile(file))("ShortestPathForever", ns)
end
ns.Mesh.after = function(fn)
	fn()
end
assert(loadfile("Routing/MeshFloor.lua"))("ShortestPathForever", ns)
local Floor, Mesh = ns.Floor, ns.Mesh

-- Quad (i, j) of the street is a wall: a line across the tile with a way round either end.
local function wall(i, j)
	return i == 12 and j >= 4 and j <= 22
end

-- The two floors as quads on a lattice of Q steps, each floor's vertices its own, so the floors share no edge.
do
	local tile = build.tile(ROW, COL)
	for _, z in ipairs({ GROUND, STREET }) do
		local vid = {}
		local function v(i, j)
			local key = i * 100 + j
			if not vid[key] then
				tile.verts[#tile.verts + 1] = { 16 + i * Q, 16 + j * Q, z * 2 }
				vid[key] = #tile.verts
			end
			return vid[key]
		end
		for i = 0, SIDE - 1 do
			for j = 0, SIDE - 1 do
				if not (z == STREET and wall(i, j)) then
					local a, b, c, d = v(i, j), v(i + 1, j), v(i + 1, j + 1), v(i, j + 1)
					for _, tri in ipairs({ { a, b, d }, { b, c, d } }) do
						tile.tris[#tile.tris + 1] = tri
						tile.cls[#tile.cls + 1] = 0
						tile.piece[#tile.piece + 1] = 0
					end
				end
			end
		end
	end
	local tiles = { [ROW * build.ROW + COL] = tile }
	build.gates(tiles)
	build.install(env, MAP, tiles)
end

-- World yards of lattice position (i, j) in quads.
local function world(i, j)
	local x, y = build.world(ROW, COL, 16 + i * Q, 16 + j * Q)
	return { x = x, y = y }
end
local START, GOAL = world(4.5, 13.5), world(20.5, 13.5)
local WALL, BACK = world(11.5, 13.5), world(6.5, 18.5) -- the reported walk pinned at WALL, short of the wall
-- A vendor on the street, 10 yd from START, with its one idle spawn.
local VENDOR = 15659
do
	local p = world(4.5, 15.5)
	ns.IdleSpawns = { [MAP] = { [VENDOR] = string.format("%.2f %.2f %d", p.x, p.y, STREET) } }
	units.vendor = { x = p.x, y = p.y, z = STREET, guid = "Creature-0-0-0-0-15659-0000000001" }
end

local function sample(x, y)
	now = now + 1
	Floor.Sample(MAP, x, y)
end

-- Walk START to WALL and back to BACK a yard at a time, sampled once a second as the travel tick would; each(point)
-- is called after every sample.
local function walk(each)
	for _, leg in ipairs({ { START, WALL }, { WALL, BACK } }) do
		local a, b = leg[1], leg[2]
		local steps = math.ceil(math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2))
		for i = 0, steps do
			player.x, player.y = a.x + i / steps * (b.x - a.x), a.y + i / steps * (b.y - a.y)
			sample(player.x, player.y)
			each(player)
		end
	end
end

local function route(from)
	return assert(Mesh.Walk(MAP, from, GOAL), "a walk to GOAL").points
end

-- With no height the walk runs straight along the ground under the street; from the street it bends round the wall.
do
	local straight = route({ x = START.x, y = START.y })
	assert(#straight == 2, "with no height the walk runs straight under the street: " .. #straight .. " points")
	local street = route({ x = START.x, y = START.y, z = 99 })
	assert(#street > 2, "from the street the walk bends round the wall")
end

-- Where a search from "player" starts (JourneySearch.lua's Here): the followed floor's height, or the heights Floor
-- holds you may be on.
local function here(p)
	local z = Floor.Height(MAP, p.x, p.y)
	return { x = p.x, y = p.y, z = z, band = not z and Floor.Band(MAP, p.x, p.y) or nil }
end

-- No NPC in range: the walking mesh alone never settles the floor here, and the ground stays a floor you may be on.
do
	Floor.Forget()
	walk(function(p)
		assert(Floor.Height(MAP, p.x, p.y) == nil, "two floors run side by side the whole walk")
		assert(Floor.Band(MAP, p.x, p.y).lo < GROUND, "the ground under the city is held")
		assert(Floor.Split(MAP, p.x, p.y) == true, "the floors here are split")
	end)
end

-- The vendor in range for the first few yards only: the reading rules out the ground, and the street is followed to
-- the end of the walk, long after the vendor is out of range and out of the mouseover.
do
	Floor.Forget()
	local samples, ruled = 0, false
	walk(function(p)
		samples = samples + 1
		units.mouseover = samples <= 3 and units.vendor or nil
		local from = here(p)
		ruled = ruled or from.z ~= nil and from.z > 85
		if ruled then
			assert(from.z and from.z > 85, "the ground stays ruled out: " .. tostring(from.z))
		end
	end)
	assert(ruled, "one reading rules out the ground")
	local points = route(here(player))
	for _, p in ipairs(points) do
		assert(p.z > 85, "the walk from the street stays on the street: " .. p.z)
	end
	assert(#points > 2, "and bends round the wall")
	-- A later reading that holds only the other floor is newer evidence: here one that bounds you to the ground under
	-- the city, as a fall through the street would.
	local measure = ns.Band.Measure
	ns.Band.Measure = function(map)
		return { map = map, lo = 55, hi = 65, anchors = {} }
	end
	player.x = player.x + 4
	for _ = 1, 3 do
		sample(player.x, player.y)
	end
	ns.Band.Measure = measure
	local z = assert(Floor.Height(MAP, player.x, player.y), "the reading names a floor")
	assert(z < 70, "the ground is taken back: " .. z)
end

-- The reported walk: just after a login at START, a vendor in range, and the walk to GOAL bends round the wall.
do
	Floor.Forget()
	player.x, player.y = START.x, START.y
	units.mouseover = units.vendor
	sample(START.x, START.y)
	units.mouseover = nil
	local points = route(here(START))
	assert(#points > 2 and points[2].z > 85, "the walk starts on the street and bends round the wall")
end
print("floor_band_spec: ok")
