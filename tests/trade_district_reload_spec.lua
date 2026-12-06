-- The reported Trade District start (#1518): a level 21 hunter targets Auctioneer Fitch. The only checks are Linen
-- Bandage's 15 yd and Hunter's Mark's 100 yd, so the band holds the street and the ground beneath it, and a walk from
-- "player" used to start on the ground, straight through the Auction House. A settled floor saved at logout keeps the
-- street across the reload; when even that cannot tell, the API refuses.
-- Built here as one tile of two stacked floors: the street at z 97 with a wall across it, the ground at z 60 under it.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()
ns.db, ns.charDB = {}, {}

local MAP, ROW, COL, Q, SIDE = 0, 40, 40, 75, 26 -- the tile, the quad side in steps (5 yd), quads a side
local STREET, GROUND = 97, 60

ns.Init = function(fn)
	fn()
end
local frames = {}
_G.CreateFrame = function()
	local frame = { events = {} }
	function frame:RegisterEvent(event)
		self.events[event] = true
	end
	function frame:SetScript(name, fn)
		if name == "OnEvent" then
			self.OnEvent = fn
		end
	end
	frames[#frames + 1] = frame
	return frame
end

local now = 0
_G.GetTime = function()
	return now
end
local player = { map = MAP, x = 0, y = 0, z = STREET }
local inCombat, swimming, falling = false, false, false
local watching, onTaxi, nearLift = false, false, nil
local units = {}
local INTELLECT, HUNTERS_MARK, BANDAGE = 1459, 1130, 1251
local function distance(unit)
	return math.sqrt((unit.x - player.x) ^ 2 + (unit.y - player.y) ^ 2 + (unit.z - player.z) ^ 2)
end
_G.UnitOnTaxi = function()
	return onTaxi
end
_G.InCombatLockdown = function()
	return inCombat
end
_G.IsSwimming = function()
	return swimming
end
_G.IsFalling = function()
	return falling
end
_G.IsInInstance = function()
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
		return { itemIndexOffset = 0, numSpellBookItems = 2 }
	end,
	GetSpellBookItemInfo = function(slot)
		return { spellID = slot == 1 and HUNTERS_MARK or INTELLECT }
	end,
}
_G.C_Spell = {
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
_G.C_Item = {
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
_G.ForeverCore = { APIKit = {
	NotReady = function(reason)
		return nil, reason
	end,
} }

ns.JourneyPosition = function()
	return player.x, player.y, nil, player.map
end
ns.IsObservingRide = function()
	return watching
end
ns.NearestDockSpot = function()
	return nearLift, nearLift and 1 or nil
end
ns.PlanContext = {}

-- Tile decodes wait for drain, as the client runs them on later frames.
local queued = {}
ns.Mesh.after = function(fn)
	queued[#queued + 1] = fn
end
local function drain()
	while #queued > 0 do
		table.remove(queued, 1)()
	end
end

for _, file in ipairs({
	"Routing/Path.lua",
	"Data/SpellTargets.lua",
	"Routing/Band.lua",
	"Routing/MeshFloor.lua",
	"Journey/JourneyEstimate.lua",
	"Journey/JourneyBatches.lua",
	"Journey/JourneySearch.lua",
	"Core/APIInput.lua",
	"Core/APIWalks.lua",
}) do
	assert(loadfile(file))("ShortestPathForever", ns)
end
local Floor, Input, Mesh = ns.Floor, ns.APIInput, ns.Mesh

-- Quad (i, j) of the street is a wall: a line across the tile with a way round either end.
local function wall(i, j)
	return i == 12 and j >= 4 and j <= 22
end
-- The street's height at lattice point (i, j): a yard up over a few quads, a step the walk takes on the same floor.
local function street(i, j)
	return (i >= 18 and i <= 20 and j >= 18 and j <= 20) and STREET + 1 or STREET
end

-- The two floors as quads on a lattice of Q steps, each floor's vertices its own, so the floors share no edge.
do
	local tile = build.tile(ROW, COL)
	for _, floor in ipairs({ "ground", "street" }) do
		local vid = {}
		local function v(i, j)
			local key = i * 100 + j
			if not vid[key] then
				local z = floor == "street" and street(i, j) or GROUND
				tile.verts[#tile.verts + 1] = { 16 + i * Q, 16 + j * Q, z * 2 }
				vid[key] = #tile.verts
			end
			return vid[key]
		end
		for i = 0, SIDE - 1 do
			for j = 0, SIDE - 1 do
				if not (floor == "street" and wall(i, j)) then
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
local WALK7 = world(14.5, 9.5) -- 25 yd from Fitch: Hunter's Mark only, the band holds both floors
local WALK8 = world(14.5, 6.5) -- 10 yd from Fitch: Linen Bandage answers, the band holds the street
local GOAL = world(6.5, 13.5) -- across the wall
-- Auctioneer Fitch's one idle spawn, on the street.
local FITCH = 8719
local fitch = {}
do
	local p = world(14.5, 4.5)
	ns.IdleSpawns = { [MAP] = { [FITCH] = string.format("%.2f %.2f %d", p.x, p.y, STREET) } }
	fitch.x, fitch.y, fitch.z = p.x, p.y, STREET
	fitch.guid = "Creature-0-0-0-0-8719-0000000001"
	units.target = fitch
end

local function equal(actual, expected, label)
	assert(actual == expected, label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
end

local function sample(at)
	now = now + 1
	player.x, player.y = at.x, at.y
	Floor.Sample(MAP, player.x, player.y)
	drain()
	Floor.Sample(MAP, player.x, player.y)
end

-- The walk from point to GOAL, which must stay on the street.
local function onStreet(point, label)
	local w = assert(Mesh.Walk(MAP, point, GOAL), "a walk to GOAL")
	assert(#w.points > 2, label .. " bends round the wall")
	for _, step in ipairs(w.points) do
		assert(step.z > 85, label .. " stays on the street: " .. step.z)
	end
end

local function logout()
	for index = #frames, 1, -1 do
		local frame = frames[index]
		if frame.events.PLAYER_LOGOUT then
			frame.OnEvent(frame, "PLAYER_LOGOUT")
			return
		end
	end
	error("no PLAYER_LOGOUT handler")
end

-- A reload starts the module fresh: no followed floor, and the saved record read again at its first sample.
local function reload()
	frames = {}
	assert(loadfile("Routing/MeshFloor.lua"))("ShortestPathForever", ns)
	Floor = ns.Floor
	-- Core/Core.lua's PLAYER_ENTERING_WORLD handler calls exactly this; this small client does not load Core.lua.
	-- The first world entry after load keeps the floor saved at logout.
	Floor.EnterWorld()
end

-- A settled street at WALK7, saved by the registered PLAYER_LOGOUT handler.
local function saveStreet()
	Floor.Forget()
	units.target = fitch
	sample(WALK8)
	units.target = nil
	sample(WALK7)
	assert(Floor.Height(MAP, WALK7.x, WALK7.y), "a settled street to save")
	logout()
	return assert(ns.charDB.floor, "the floor is saved")
end

local function refuse(call, label)
	local cancel, reason = call()
	equal(cancel, nil, label .. " returns no cancel")
	equal(reason, "floor", label .. " reason")
end

local function noCallback()
	error("a refused player search called back")
end

local function place(x, y)
	return { map = 1453, x = x, y = y }
end

-- No saved floor: the band holds both floors, and the walk refuses rather than start under the city.
do
	Floor.Forget()
	units.target = fitch
	sample(WALK7)
	equal(Floor.Height(MAP, WALK7.x, WALK7.y), nil, "the street and the ground are both still possible")
	local point, reason = Input.PlayerStart()
	equal(point, nil, "the reported start has no height")
	equal(reason, "floor", "the reported start refuses")
	refuse(function()
		return ns.WalkPath("TradeDistrict", "player", place(0.6136, 0.7306), noCallback)
	end, "WalkPath")
	refuse(function()
		return ns.EstimateWalks("TradeDistrict", "player", { place(0.6136, 0.7306) }, noCallback)
	end, "EstimateWalks")
	refuse(function()
		return ns.PlanRoute("TradeDistrict", "player", place(0.6136, 0.7306), noCallback)
	end, "PlanRoute")
end

-- A cold start before any sample: the decode is pending, so the floor is not known yet and both APIs refuse.
do
	reload()
	units.target = fitch
	player.x, player.y = WALK7.x, WALK7.y
	local point, reason = Input.PlayerStart()
	equal(point, nil, "a cold start has no floor yet")
	equal(reason, "floor", "the cold start refuses")
	local cancel, why = ns.WalkPath("TradeDistrict", "player", place(0.6136, 0.7306), noCallback)
	equal(cancel, nil, "WalkPath refuses while the decode is pending")
	equal(why, "floor", "WalkPath gives the floor reason")
	drain()
end

-- The bandage answers here, the band holds the street alone, and the walk starts and stays on it.
do
	Floor.Forget()
	units.target = fitch
	sample(WALK8)
	local height = assert(Floor.Height(MAP, WALK8.x, WALK8.y), "the bandage settles the street")
	assert(height > 85, "the settled floor is the street: " .. tostring(height))
	local point, reason = Input.PlayerStart()
	equal(reason, nil, "the narrow band does not refuse")
	assert(point and point.z and point.z > 85, "the walk starts on the street")
	onStreet(point, "the route")
end

-- Across the reload: settle on the street at walk 8, walk to the reported spot while Floor follows it, save at
-- logout, and the first fresh sample there starts on the street again.
do
	Floor.Forget()
	units.target = fitch
	sample(WALK8)
	units.target = nil
	-- The street is followed to the reported spot; no range check can settle it there.
	sample(WALK7)
	local settled = assert(Floor.Height(MAP, WALK7.x, WALK7.y), "the street is followed to the reported spot")
	assert(settled > 85, "and it is the street: " .. tostring(settled))
	logout()
	local record = assert(ns.charDB.floor, "logout saves the settled floor")
	equal(record.map, MAP, "saved map")
	equal(record.z, settled, "saved height")
	equal(record.nav, ns.NavVersion(), "saved walking data")

	reload()
	sample(WALK7)
	local point, reason = Input.PlayerStart()
	equal(reason, nil, "the saved floor is not refused after a reload")
	assert(point and point.z and point.z > 85, "the walk starts on the saved street: " .. tostring(point and point.z))
	onStreet(point, "the reloaded route")
	equal(ns.charDB.floor, nil, "the saved floor is spent by its first fresh sample")
end

-- The travel tick's Forget when no position is readable yet (common in the first frames after login) leaves the
-- saved floor for the first real sample.
do
	saveStreet()
	reload()
	Floor.Forget() -- a tick with no position yet
	sample(WALK7)
	local point, reason = Input.PlayerStart()
	equal(reason, nil, "the saved floor survives an early Forget")
	assert(point and point.z and point.z > 85, "and the walk starts on the street")
end

-- A logout before the first sample keeps the unspent record; the next world entry (a hearth or portal) drops it.
do
	saveStreet()
	reload()
	local saved = ns.charDB.floor
	assert(saved, "the first world entry keeps the saved floor")
	logout() -- a second logout, still before any sample
	equal(ns.charDB.floor, saved, "a logout before the first sample keeps it")
	Floor.EnterWorld() -- the second world entry after load, as a hearth or portal
	equal(ns.charDB.floor, nil, "a later loading screen clears it")
end

-- A lift or taxi changes the floor without a sample that follows it: the unspent record is not yours there.
do
	saveStreet()
	reload()
	nearLift = 1001
	player.x, player.y = WALK7.x, WALK7.y
	Floor.Sample(MAP, player.x, player.y)
	nearLift = nil
	equal(ns.charDB.floor, nil, "a lift clears the unspent floor")
	Floor.Forget()

	saveStreet()
	reload()
	onTaxi = true
	player.x, player.y = WALK7.x, WALK7.y
	Floor.Sample(MAP, player.x, player.y)
	onTaxi = false
	equal(ns.charDB.floor, nil, "a taxi clears the unspent floor")
	Floor.Forget()
end

-- A different walking version, a different spot, combat and a floor Floor never settled all drop the record.
do
	-- Walking data changed since the logout.
	saveStreet()
	local nav = ns.NavVersion
	ns.NavVersion = function()
		return "other"
	end
	reload()
	sample(WALK7)
	equal(ns.charDB.floor, nil, "a saved floor is spent even when the version differs")
	equal(Floor.Height(MAP, WALK7.x, WALK7.y), nil, "a different walking version leaves the floor unknown")
	refuse(function()
		return Input.PlayerStart()
	end, "a different version")
	ns.NavVersion = nav

	-- The same floor saved at another spot: WALK7 is 15 yd from WALK8, past the record's reach.
	saveStreet()
	reload()
	units.target = nil
	sample(WALK8)
	equal(ns.charDB.floor, nil, "a saved floor is spent away from its spot")
	refuse(function()
		return Input.PlayerStart()
	end, "a different spot")

	-- In combat, a settled floor is not saved.
	Floor.Forget()
	units.target = fitch
	sample(WALK8)
	assert(Floor.Height(MAP, WALK8.x, WALK8.y))
	ns.charDB.floor = { map = MAP, x = player.x, y = player.y, z = 99, nav = ns.NavVersion() }
	inCombat = true
	logout()
	inCombat = false
	equal(ns.charDB.floor, nil, "combat clears the saved floor")

	-- A floor Floor never settled is not saved.
	Floor.Forget()
	units.target = nil
	sample(WALK7)
	equal(Floor.Height(MAP, WALK7.x, WALK7.y), nil, "no floor settled here")
	ns.charDB.floor = { map = MAP, x = player.x, y = player.y, z = 99, nav = ns.NavVersion() }
	logout()
	equal(ns.charDB.floor, nil, "an unknown floor clears the saved floor")
end

-- Where the street steps up a yard over the ground, the street's two heights are one floor the walk joins: with the
-- ground banded out the floor is not split, and with no band the street and the ground are.
do
	local at = world(19, 19)
	Floor.Forget()
	units.target = nil
	sample(at)
	equal(Floor.Split(MAP, at.x, at.y), true, "the street over the ground is split")
	local band = { map = MAP, lo = 85, hi = 200, anchors = {} }
	equal(Floor.Split(MAP, at.x, at.y, band), false, "the street's two heights a step apart are one floor")
end

print("trade_district_reload_spec: ok")
