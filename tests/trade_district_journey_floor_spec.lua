-- #1518, #1526: a journey from the reported Trade District spot has no floor it can trust. It still plans from the
-- surfaces you may be on, since the range check that settles the floor may never come, and a later sample that settles
-- it plans again by itself, through the journey driver's own Poll, with no new Start from the caller.
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns, env = driver.ns, driver.env
env.ShortestPathForeverPathData = { [0] = assert(loadfile("tests/stacked_street.lua"))() }
for _, file in ipairs({
	"Routing/PathCeiling.lua",
	"Routing/PathGrid.lua",
	"Routing/Path.lua",
	"Routing/PathJobs.lua",
	"Data/IdleSpawns.lua",
	"Data/SpellTargets.lua",
	"Routing/Band.lua",
	"Routing/Floor.lua",
}) do
	driver.load(file)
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

-- Auctioneer Fitch's one idle spawn.
local x, y, z = ns.IdleSpawns[map][8719]:match("^(%S+) (%S+) (%S+)$")
local fitch = {
	x = tonumber(x),
	y = tonumber(y),
	z = tonumber(z),
	guid = "Creature-0-0-0-0-8719-0000000001",
}
units.target = fitch

local function world(mx, my)
	return { x = -7996 - my * 1158, y = 1723 - mx * 1738 }
end
local WALK7 = world(0.6037, 0.7069) -- Hunter's Mark only: the band holds the street and the ground
local WALK8 = world(0.6124, 0.7012) -- Linen Bandage answers: the band holds the street
local GOAL = world(0.6136, 0.7306)
GOAL.map, GOAL.routeTitle = map, "Goal"

local Floor, Search = ns.Floor, ns.JourneySearch
local function equal(actual, expected, label)
	assert(actual == expected, label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
end

local function upvalue(fn, wanted)
	for index = 1, 60 do
		local name, value = debug.getupvalue(fn, index)
		if name == wanted then
			return value
		end
	end
	error("no upvalue " .. wanted)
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

-- A range check that rules out the ground settles the street without moving cells: the followed surfaces narrow on
-- the same state, and the next Poll plans again from them.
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

	-- What Floor.Sample's Inside keeps for a range check that holds only the street surface.
	local floorHere = upvalue(upvalue(Floor.Height, "Current"), "here")
	assert(floorHere and floorHere.nodes, "the followed surfaces")
	local street = {}
	for _, surface in ipairs(floorHere.nodes) do
		if math.abs(surface.z - 96) <= 3 then
			street[#street + 1] = surface
		end
	end
	assert(#street > 0, "the street surface is one the range check keeps")
	floorHere.nodes = street

	-- The same here and band, with the surfaces narrowed in place: the cached answer must not outlive them.
	equal(Floor.Split(map, WALK7.x, WALK7.y, band), false, "the narrowed floor is not split")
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
end

-- A cold start before any sample: the first decode is still pending. When it lands, the saved floor is read and the
-- journey plans on the street.
do
	ns.ClearJourney()
	Search.Reset()
	Floor.Forget()
	units.target = nil
	ns.charDB.floor = { map = map, x = WALK7.x, y = WALK7.y, z = 96 }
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
	local band = Floor.Band(map, WALK8.x, WALK8.y)
	assert(Floor.Height(map, WALK8.x, WALK8.y), "the fresh bandage spot has one floor")
	assert(not Floor.Split(map, WALK8.x, WALK8.y, band), "and it is not split")
	ns.StartJourney(GOAL)
	assert(plan(), "the unsplit journey plans as before")
end

print("trade_district_journey_floor_spec: ok")
