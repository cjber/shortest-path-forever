-- #1518, #1526: a journey from the reported Trade District spot has no floor it can trust. It still plans from the
-- surfaces you may be on, since the range check that settles the floor may never come, and a later sample that settles
-- it plans again by itself, through the journey driver's own Poll, with no new Start from the caller.
-- Built here as one tile of two stacked floors: the street at z 97 with a wall across it, the ground at z 60 under it.
package.path = "tests/?.lua;" .. package.path
local mesh, build = require("mesh_env"), require("mesh_build")
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns, env = driver.ns, driver.env
for _, file in ipairs({
	"Routing/MeshPhase.lua",
	"Routing/MeshTile.lua",
	"Routing/MeshGeometry.lua",
	"Routing/MeshPoly.lua",
	"Routing/MeshPortalDecode.lua",
	"Routing/MeshGates.lua",
	"Routing/MeshGraph.lua",
	"Routing/MeshFalls.lua",
	"Routing/MeshRecords.lua",
	"Routing/MeshEdges.lua",
	"Routing/Mesh.lua",
	"Routing/MeshQueue.lua",
	"Routing/MeshCorridor.lua",
	"Routing/MeshWalk.lua",
	"Routing/MeshSight.lua",
	"Routing/MeshEnds.lua",
	"Routing/MeshPath.lua",
	"Routing/MeshBatch.lua",
	"Routing/MeshCoarse.lua",
	"Routing/Path.lua",
	"Data/SpellTargets.lua",
	"Routing/Band.lua",
	"Routing/MeshFloor.lua",
}) do
	driver.load(file)
end
ns.MeshTile.inflate = mesh.inflate
-- Every clock read costs a tenth of the drawn-route allowance, so slices end alike however loaded the machine is.
do
	local now = 0
	ns.Path.clock = function()
		now = now + ns.Mesh.shown / 10
		return now
	end
	ns.MeshTile.clock = ns.Path.clock
end

local MAP, ROW, COL, Q, SIDE = 0, 40, 40, 75, 26 -- the tile, the quad side in steps (5 yd), quads a side
local STREET, GROUND = 97, 60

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
	build.install(mesh, MAP, tiles)
	env.ShortestPathForeverMesh = ShortestPathForeverMesh
end

-- World yards of lattice position (i, j) in quads.
local function world(i, j)
	local x, y = build.world(ROW, COL, 16 + i * Q, 16 + j * Q)
	return { x = x, y = y }
end

local map, player = 0, { map = 0, x = 0, y = 0, z = 97 }
local units = {}
local HUNTERS_MARK, INTELLECT, BANDAGE = 1130, 1459, 1251
local function distance(unit)
	return math.sqrt((unit.x - player.x) ^ 2 + (unit.y - player.y) ^ 2 + (unit.z - player.z) ^ 2)
end

env.UnitPosition = function()
	return player.x, player.y, nil, player.map
end
env.Enum.SpellBookSpellBank = { Player = 0, Pet = 1 }
env.C_NamePlate = {
	GetNamePlates = function()
		return {}
	end,
}
env.IsSwimming = function()
	return false
end
env.IsFalling = function()
	return false
end
env.IsInInstance = function()
	return false
end
env.C_SpellBook = {
	GetNumSpellBookSkillLines = function()
		return 1
	end,
	GetSpellBookSkillLineInfo = function()
		return { itemIndexOffset = 0, numSpellBookItems = 2 }
	end,
	GetSpellBookItemInfo = function(slot)
		return { spellID = slot == 1 and HUNTERS_MARK or INTELLECT }
	end,
	IsSpellKnown = function()
		return false
	end,
}
env.C_Spell = {
	GetSpellInfo = function(spell)
		return { minRange = 0, maxRange = spell == HUNTERS_MARK and 100 or 30 }
	end,
	IsSpellInRange = function(spell, token)
		local unit = units[token]
		if not unit or spell ~= HUNTERS_MARK then
			return nil
		end
		return distance(unit) <= 100
	end,
}
env.C_Item = {
	GetItemCount = function(item)
		return item == BANDAGE and 1 or 0
	end,
	IsItemInRange = function(item, token)
		local unit = units[token]
		if not unit or item ~= BANDAGE then
			return nil
		end
		return distance(unit) <= 15
	end,
}
env.UnitExists = function(token)
	return units[token] ~= nil
end
env.UnitIsUnit = function(a, b)
	return a == b
end
env.UnitIsPlayer = function()
	return false
end
env.UnitIsDeadOrGhost = function()
	return false
end
env.UnitCanAttack = function()
	return false
end
env.UnitGUID = function(token)
	return units[token] and units[token].guid
end

-- Auctioneer Fitch and a vendor, each with its one idle spawn on the street.
local function npc(id, at)
	ns.IdleSpawns[map][id] = string.format("%.2f %.2f %d", at.x, at.y, STREET)
	return { x = at.x, y = at.y, z = STREET, guid = "Creature-0-0-0-0-" .. id .. "-0000000001" }
end
ns.IdleSpawns = { [map] = {} }
local fitch = npc(8719, world(14.5, 4.5))
local vendor = npc(15659, world(14.5, 12)) -- 12.5 yd from WALK7: inside Linen Bandage's range
units.target = fitch

local WALK7 = world(14.5, 9.5) -- 25 yd from Fitch: Hunter's Mark only, the band holds the street and the ground
local WALK8 = world(14.5, 6.5) -- 10 yd from Fitch: Linen Bandage answers, the band holds the street
local GOAL = world(6.5, 13.5) -- across the wall
GOAL.map, GOAL.routeTitle = map, "Goal"

local Floor, Search = ns.Floor, ns.JourneySearch
local function equal(actual, expected, label)
	assert(actual == expected, label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
end

-- Decode the cells around `point`, then read the floor there in the shapes a journey start sees.
local function sample(point)
	player.x, player.y = point.x, point.y
	Floor.Sample(map, player.x, player.y)
	for _ = 1, 200 do
		driver.update(0.1)
		if Floor.Band(map, player.x, player.y) then
			break
		end
	end
	Floor.Sample(map, player.x, player.y)
	for _ = 1, 50 do
		if Floor.Band(map, player.x, player.y) then
			break
		end
		driver.update(0.1)
	end
end

local function plan()
	for _ = 1, 500 do
		driver.update(0.1)
		if ns.JourneyPlan() then
			break
		end
	end
	return ns.JourneyPlan()
end

-- Every height the walk carries is the street's.
local function onStreet(walk, label)
	local heights = 0
	for _, point in ipairs(walk) do
		if point.z then
			heights = heights + 1
			assert(point.z > 85, label .. " stays on the street: " .. tostring(point.z))
		end
	end
	assert(heights > 0, label .. " has the street's height")
end

-- The reported start with no NPC to measure: the floor never settles, and the journey plans anyway (#1526).
do
	Search.Reset()
	Floor.Forget()
	units.target = nil
	sample(WALK7)
	equal(Floor.Height(map, WALK7.x, WALK7.y), nil, "the reported start has two possible floors")
	assert(Floor.Split(map, WALK7.x, WALK7.y, Floor.Band(map, WALK7.x, WALK7.y)) ~= false, "the floor is not known")
	local starts, start = 0, Search.Start
	Search.Start = function(...)
		starts = starts + 1
		return start(...)
	end
	ns.StartJourney(GOAL)
	assert(plan(), "a start whose floor never settles still plans")
	equal(starts, 1, "with one Start")
	Search.Start = start
	units.target = fitch
end

-- A range check that rules out the ground settles the street without moving cells, and the next Poll plans again from
-- it.
do
	ns.ClearJourney()
	Search.Reset()
	Floor.Forget()
	sample(WALK7)
	local band = assert(Floor.Band(map, WALK7.x, WALK7.y))
	assert(Floor.Split(map, WALK7.x, WALK7.y, band), "the reported start is split")
	local starts, start = 0, Search.Start
	Search.Start = function(...)
		starts = starts + 1
		return start(...)
	end
	ns.StartJourney(GOAL)
	local first = assert(plan(), "the split start plans from both floors")

	-- The unsure floor is looked at once a second, not on every driver tick.
	local measurements, at = 0, ns.Band.At
	ns.Band.At = function(...)
		measurements = measurements + 1
		return at(...)
	end
	for _ = 1, 10 do
		driver.update(0.1)
	end
	assert(measurements <= 2, "ten ticks in a second measure at most twice: " .. measurements)
	ns.Band.At = at

	-- Pointing at the vendor beside you: Linen Bandage reaches it, so the range check holds only the street.
	units.mouseover = vendor
	local street = assert(ns.Band.At(map, WALK7.x, WALK7.y), "the vendor's reading")
	assert(street.lo > GROUND, "the reading rules out the ground: " .. street.lo)
	equal(Floor.Split(map, WALK7.x, WALK7.y, street), false, "the street alone is not split")
	local settled
	for _ = 1, 500 do
		driver.update(0.1)
		settled = ns.JourneyPlan()
		if settled and settled ~= first then
			break
		end
	end
	assert(settled and settled ~= first, "the settled floor plans again")
	equal(starts, 1, "the new plan needs no new Start")
	onStreet(assert(settled.legs[1] and settled.legs[1].walkPoints, "the planned walk"), "the settled walk")
	Search.Start = start
	units.mouseover = nil
end

-- A cold start before any sample: the first decode is still pending. When it lands, the saved floor is read and the
-- journey plans on the street.
do
	ns.ClearJourney()
	Search.Reset()
	Floor.Forget()
	units.target = nil
	ns.charDB.floor = { map = map, x = WALK7.x, y = WALK7.y, z = STREET, nav = ns.NavVersion and ns.NavVersion() }
	player.x, player.y = WALK7.x, WALK7.y
	ns.StartJourney(GOAL)
	local settled
	for _ = 1, 500 do
		driver.update(0.1)
		settled = ns.JourneyPlan()
		local walk = settled and settled.legs[1] and settled.legs[1].walkPoints
		if walk and walk[1] and walk[1].z and walk[1].z > 85 then
			break
		end
	end
	equal(ns.charDB.floor, nil, "the saved floor is spent")
	onStreet(
		assert(settled and settled.legs[1] and settled.legs[1].walkPoints, "the cold start's walk"),
		"the cold start"
	)
	units.target = fitch
end

-- A start the walking map tells apart plans at once, as it did before.
do
	ns.ClearJourney()
	Floor.Forget()
	sample(WALK8)
	assert(Floor.Height(map, WALK8.x, WALK8.y), "the fresh bandage spot has one floor")
	local band = assert(ns.Band.At(map, WALK8.x, WALK8.y), "the bandage's reading")
	assert(not Floor.Split(map, WALK8.x, WALK8.y, band), "and its band is not split")
	ns.StartJourney(GOAL)
	assert(plan(), "the unsplit journey plans as before")
end

print("trade_district_journey_floor_spec: ok")
