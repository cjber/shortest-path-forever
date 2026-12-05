-- #1518: a journey from the reported Trade District spot has no floor it can trust, so it waits with a tracker
-- message instead of planning under the city. A later sample that settles the floor starts the search again by
-- itself, through the journey driver's own Poll, with no new Start from the caller.
-- Built here as one tile of two stacked floors: the street at z 97 with a wall across it, the ground at z 60 under it.
package.path = "tests/?.lua;" .. package.path
local mesh, build = require("mesh_env"), require("mesh_build")
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns, env = driver.ns, driver.env
for _, file in ipairs({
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
	"Routing/MeshWalk.lua",
	"Routing/MeshSight.lua",
	"Routing/MeshPath.lua",
	"Routing/Path.lua",
	"Data/SpellTargets.lua",
	"Routing/Band.lua",
	"Routing/MeshFloor.lua",
}) do
	driver.load(file)
end
ns.MeshTile.inflate = mesh.inflate
-- Every clock read costs a tenth of the budget, so slices end alike however loaded the machine is.
do
	local now = 0
	ns.Path.clock = function()
		now = now + ns.Path.budget / 10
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

local FLOOR_WAIT = ns.L["Finding your floor: walk a few steps or point at a nearby NPC."]

-- The reported start: the journey waits, the tracker says why, and the wait needs no new Start (the blocks below settle
-- it by a range check and by a reload).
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
	equal(starts, 1, "the later plan needs no new Start")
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

	-- The wait re-checks the floor once a second, not on every driver tick.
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

	-- A policy change during the wait still re-measures the hazards for the plan that follows.
	local profiles, profile = 0, ns.Hazards.Profile
	ns.Hazards.Profile = function(...)
		profiles = profiles + 1
		return profile(...)
	end
	local beforeProfiles = profiles
	ns.TravelPolicyChanged()
	driver.update(0.1)
	assert(profiles > beforeProfiles, "a policy change during the wait re-measures hazards")
	ns.Hazards.Profile = profile

	-- Pointing at the vendor beside you: Linen Bandage reaches it, so the range check holds only the street.
	assert(Floor.Split(map, WALK7.x, WALK7.y, band), "still split before the reading")
	units.mouseover = vendor
	local street = assert(ns.Band.At(map, WALK7.x, WALK7.y), "the vendor's reading")
	assert(street.lo > GROUND, "the reading rules out the ground: " .. street.lo)
	equal(Floor.Split(map, WALK7.x, WALK7.y, street), false, "the street alone is not split")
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
	units.mouseover = nil
end

-- A cold start before any sample: the first decode is still pending, so the journey waits. When it lands, the saved
-- floor is read and the journey plans on the street with no new Start.
do
	ns.ClearJourney()
	Search.Reset()
	Floor.Forget()
	units.target = nil
	ns.charDB.floor = { map = map, x = WALK7.x, y = WALK7.y, z = STREET, nav = ns.NavVersion and ns.NavVersion() }
	player.x, player.y = WALK7.x, WALK7.y
	local starts, start = 0, Search.Start
	Search.Start = function(...)
		starts = starts + 1
		return start(...)
	end
	ns.StartJourney(GOAL)
	assert(Search.Waiting(), "a cold start waits for its first decode")
	equal(ns.JourneyPlan(), nil, "the cold start has no route yet")
	for _ = 1, 500 do
		driver.update(0.1)
		if ns.JourneyPlan() then
			break
		end
	end
	local plan = assert(ns.JourneyPlan(), "the saved floor plans after the decode")
	equal(starts, 1, "the cold start plans with no new Start")
	equal(ns.charDB.floor, nil, "the saved floor is spent")
	local walk = assert(plan.legs[1] and plan.legs[1].walkPoints, "the cold start's walk")
	local heights = 0
	for _, point in ipairs(walk) do
		if point.z then
			heights = heights + 1
			assert(point.z > 85, "the cold start stays on the street: " .. tostring(point.z))
		end
	end
	assert(heights > 0, "the cold start has the street's height")
end

-- A Replan at a split spot cancels the first search in flight instead of letting its old jobs publish a route.
do
	ns.ClearJourney()
	Search.Reset()
	Floor.Forget()
	sample(WALK7)
	Floor.Forget()
	units.target = fitch
	sample(WALK8)
	assert(Floor.Height(map, WALK8.x, WALK8.y), "the first search starts on one floor")
	local starts, start = 0, Search.Start
	Search.Start = function(...)
		starts = starts + 1
		return start(...)
	end
	ns.StartJourney(GOAL)
	equal(starts, 1, "the first search starts")
	-- Move to the split spot without running the driver's queued search jobs.
	player.x, player.y = WALK7.x, WALK7.y
	-- A fresh follow there waits on its tiles' decode, queued behind the search: the floor is not known yet.
	Floor.Forget()
	Floor.Sample(map, player.x, player.y)
	Floor.Sample(map, player.x, player.y)
	equal(Floor.Split(map, WALK7.x, WALK7.y), nil, "the replan spot's floor is not known yet")
	Search.Replan(nil, nil, false)
	assert(Search.Waiting(), "the replan enters the wait")
	for _ = 1, 300 do
		driver.update(0.1)
		if ns.JourneyPlan() then
			break
		end
	end
	equal(ns.JourneyPlan(), nil, "no route comes from the cancelled first search")
	local band = assert(Floor.Band(map, WALK7.x, WALK7.y), "the replan spot's tiles land")
	assert(Floor.Split(map, WALK7.x, WALK7.y, band), "and it is split")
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
