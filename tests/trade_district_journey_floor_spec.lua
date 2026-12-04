-- #1518: a journey from the reported Trade District spot has no floor it can trust, so it waits with a tracker
-- message instead of planning under the city. A later sample that settles the floor starts the search again by
-- itself, through the journey driver's own Poll, with no new Start from the caller.
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns, env = driver.ns, driver.env
assert(loadfile("tools/load_nav.lua"))(0, nil, env, true)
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

-- Auctioneer Fitch's one idle spawn.
local x, y, z = ns.IdleSpawns[map][8719]:match("^(%S+) (%S+) (%S+)$")
units.target = {
	x = tonumber(x),
	y = tonumber(y),
	z = tonumber(z),
	guid = "Creature-0-0-0-0-8719-0000000001",
}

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

local FLOOR_WAIT = ns.L["Finding your floor: walk a few steps or point at a nearby NPC."]

-- The reported start: the journey waits and the tracker says why. The floor settles while walking to walk 8, and the
-- journey plans on its own from a later Poll.
do
	Search.Reset()
	Floor.Forget()
	sample(WALK7)
	local band = assert(Floor.Band(map, WALK7.x, WALK7.y))
	equal(Floor.Height(map, WALK7.x, WALK7.y), nil, "the reported start has two possible floors")
	assert(Floor.Split(map, WALK7.x, WALK7.y, band), "the reported start is split")

	local starts, start = 0, Search.Start
	Search.Start = function(...)
		starts = starts + 1
		return start(...)
	end
	ns.StartJourney(GOAL)
	equal(starts, 1, "the journey starts one search")
	for _ = 1, 50 do
		driver.update(0.1)
	end
	equal(ns.JourneyPlan(), nil, "no route is planned from the split start")
	assert(Search.Waiting(), "the journey waits for its floor")
	local _, rows = ns.JourneyInfo()
	assert(rows and rows[1], "the tracker has a line while the journey waits")
	equal(rows[1].key, "floor", "the line is the floor wait")
	equal(rows[1].text, FLOOR_WAIT, "the line says why the journey waits")

	-- Walk to the reported bandage spot a yard at a time, as the travel tick would.
	local steps = math.ceil(math.sqrt((WALK8.x - WALK7.x) ^ 2 + (WALK8.y - WALK7.y) ^ 2))
	for step = 1, steps do
		player.x = WALK7.x + step / steps * (WALK8.x - WALK7.x)
		player.y = WALK7.y + step / steps * (WALK8.y - WALK7.y)
		Floor.Sample(map, player.x, player.y)
		for _ = 1, 5 do
			driver.update(0.05)
		end
		Floor.Sample(map, player.x, player.y)
		if ns.JourneyPlan() then
			break
		end
	end
	for _ = 1, 500 do
		driver.update(0.1)
		if ns.JourneyPlan() then
			break
		end
	end
	local plan = assert(ns.JourneyPlan(), "the journey plans once the floor settles")
	equal(Search.Waiting(), false, "the journey no longer waits")
	equal(starts, 1, "the later plan needs no new Start")
	local walk = assert(plan.legs[1] and plan.legs[1].mode == "walk" and plan.legs[1].walkPoints, "the planned walk")
	local heights = 0
	for _, point in ipairs(walk) do
		if point.z then
			heights = heights + 1
			assert(point.z > 85, "the planned walk stays on the streets: " .. tostring(point.z))
		end
	end
	assert(heights > 0, "the planned walk has the street's height")
end

-- A range check that rules out the ground settles the street without moving cells: the followed surfaces narrow on
-- the same state, and the next Poll plans from them.
do
	ns.ClearJourney()
	Search.Reset()
	Floor.Forget()
	sample(WALK7)
	local band = assert(Floor.Band(map, WALK7.x, WALK7.y))
	local refreshes, refreshTracker = 0, ns.RefreshTracker
	ns.RefreshTracker = function()
		refreshes = refreshes + 1
	end
	ns.StartJourney(GOAL)
	assert(refreshes > 0, "starting the wait redraws the tracker")
	for _ = 1, 20 do
		driver.update(0.1)
	end
	equal(ns.JourneyPlan(), nil, "the journey still waits for its floor")
	assert(Search.Waiting(), "and still says so")
	local waitingRefreshes = refreshes

	-- What Floor.Sample's Inside keeps for a range check that holds only the street surface.
	local _, floorHere = debug.getupvalue(Floor.Height, 1)
	assert(floorHere and floorHere.nodes, "the followed surfaces")
	assert(Floor.Split(map, WALK7.x, WALK7.y, band), "the split answer is cached")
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
	for _ = 1, 500 do
		driver.update(0.1)
		if ns.JourneyPlan() then
			break
		end
	end
	local plan = assert(ns.JourneyPlan(), "the next Poll plans on the street")
	equal(Search.Waiting(), false, "the wait ends without a new Start")
	local walk = assert(plan.legs[1] and plan.legs[1].walkPoints, "the planned walk")
	local heights = 0
	for _, point in ipairs(walk) do
		if point.z then
			heights = heights + 1
			assert(point.z > 85, "the walk stays on the street: " .. tostring(point.z))
		end
	end
	assert(heights > 0, "the planned walk has the street's height")
	assert(refreshes > waitingRefreshes, "ending the wait redraws the tracker")
	ns.RefreshTracker = refreshTracker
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
	equal(Search.Waiting(), false, "an unsplit start does not wait")
	for _ = 1, 500 do
		driver.update(0.1)
		if ns.JourneyPlan() then
			break
		end
	end
	assert(ns.JourneyPlan(), "the unsplit journey plans as before")
end

print("trade_district_journey_floor_spec: ok")
