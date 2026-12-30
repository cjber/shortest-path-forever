-- Clicking lower quarters on the Undercity's own map picks the city floor under the spot rather than the Trade
-- Quarter ring above it (#1660), while Trade Quarter spots stay at -43.1 and water or surface ground is never chosen.
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns = driver.ns

assert(loadfile("tools/load_nav.lua"))(0)
for _, file in ipairs({
	"Data/Zones.lua",
	"Data/Routes.lua",
	"Data/Transports.lua",
	"Data/Taxi.lua",
	"Routing/PathGrid.lua",
	"Routing/Path.lua",
	"Routing/PathJobs.lua",
}) do
	driver.load(file)
end

local Path, Grid = ns.Path, ns.PathGrid
local cityBox = assert(ns.Zones[1458], "Undercity map bounds")
local tirisfalBox = assert(ns.Zones[1420], "Tirisfal Glades map bounds")

local function vector(x, y)
	return {
		x = x,
		y = y,
		GetXY = function(self)
			return self.x, self.y
		end,
	}
end

local function worldToMap(box, wx, wy)
	return (box.maxY - wy) / (box.maxY - box.minY), (box.maxX - wx) / (box.maxX - box.minX)
end

local function mapToWorld(box, mx, my)
	return box.maxX - my * (box.maxX - box.minX), box.maxY - mx * (box.maxY - box.minY)
end

local boxes = { [1458] = cityBox, [1420] = tirisfalBox }
driver.env.C_Map.GetWorldPosFromMapPos = function(uiMapID, pos)
	local box = boxes[uiMapID]
	if not box then
		return nil
	end
	local wx, wy = mapToWorld(box, pos.x, pos.y)
	return box.map, vector(wx, wy)
end
driver.env.C_Map.GetMapPosFromWorldPos = function(continent, world, id)
	id = id or 1420 -- the client names the zone above for much of the city
	local box = boxes[id]
	if not box or box.map ~= continent then
		return nil
	end
	local wx, wy = world:GetXY()
	local mx, my = worldToMap(box, wx, wy)
	return id, vector(mx, my)
end

local function clickAt(uiMapID, wx, wy)
	local mx, my = worldToMap(boxes[uiMapID], wx, wy)
	return assert(ns.WorldPoint(uiMapID, mx, my))
end

local function snapInfo(point)
	local st = assert(Grid.State(point.map))
	local k, lc = Grid.locate(st, point.x, point.y)
	assert(k and lc, "point lies on the walking grid")
	local node = assert(Grid.snap(st, k, lc, point.x, point.y, point.z), "point snaps to a walkable surface")
	local cell = Grid.cellOf(st, k, node)
	local C, cs = st.C, st.cs
	local sx = st.x0 + (math.floor(k / st.ny) * C + math.floor(cell / C) + 0.5) * cs
	local sy = st.y0 + ((k % st.ny) * C + (cell % C) + 0.5) * cs
	local sz = st.z[k][node + 1]
	return sx, sy, sz, math.sqrt((sx - point.x) ^ 2 + (sy - point.y) ^ 2)
end

local function pathLength(points)
	local total = 0
	for i = 2, #points do
		local a, b = points[i - 1], points[i]
		total = total + math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2)
	end
	return total
end

-- War Quarter clicked on map 1458 from the Magic Quarter: picks the lower floor and walks the direct passage
-- instead of detouring out through the courtyard onto the Trade Quarter ring above it.
do
	local magic = { map = 0, x = 1720.5, y = 103.0, z = -61 }
	local war = clickAt(1458, 1686.5, 287.5)
	assert(war.z and war.z < -53.1, "War Quarter click picks the lower floor, not Trade Quarter: " .. tostring(war.z))

	local _, _, snapZ, snapDist = snapInfo(war)
	assert(snapZ < -55, "War Quarter goal snaps to the War Quarter floor: " .. tostring(snapZ))
	assert(snapDist < 10, ("War Quarter goal snaps near the click: %.1f yd"):format(snapDist))

	local direct = assert(Path.FindSync(0, magic, war))
	local courtyard = assert(Path.FindSync(0, magic, { map = 0, x = war.x, y = war.y, z = -43.1 }))
	local directLen, courtyardLen = pathLength(direct), pathLength(courtyard)
	assert(
		directLen + 80 < courtyardLen,
		("direct passage (%.1f yd) is much shorter than the courtyard detour (%.1f yd)"):format(directLen, courtyardLen)
	)
end

-- Apothecarium click near Master Apothecary Faranell: snaps right to the click instead of a distant ramp, and
-- shortens walks from both the Magic Quarter and the flight master.
do
	local faranell = clickAt(1458, 1432, 405)
	assert(faranell.z and faranell.z < -53.1, "Apothecarium click picks its own floor: " .. tostring(faranell.z))

	local _, _, _, snapDist = snapInfo(faranell)
	local _, _, _, oldSnapDist = snapInfo({ map = 0, x = faranell.x, y = faranell.y, z = -43.1 })
	assert(snapDist < 8, ("Faranell goal lands near the click: %.1f yd"):format(snapDist))
	assert(snapDist + 15 < oldSnapDist, ("closer than the old -43.1 snap (%.1f yd)"):format(oldSnapDist))

	local magic = { map = 0, x = 1720.5, y = 103.0, z = -61 }
	local fm = assert(ns.TaxiNodes[11], "Undercity flight master")
	for _, start in ipairs({ magic, fm }) do
		local fixed = pathLength(assert(Path.FindSync(0, start, faranell)))
		local old = pathLength(assert(Path.FindSync(0, start, { map = 0, x = faranell.x, y = faranell.y, z = -43.1 })))
		assert(fixed + 20 < old, ("route to Faranell shortened: %.1f vs %.1f yd"):format(fixed, old))
	end
end

-- A click on a wall or a map margin names a guessed floor, so it still routes to the nearest surface: with joined
-- ground farther off (the first two), and with none in reach of its height (the third).
do
	local fm = assert(ns.TaxiNodes[11], "Undercity flight master")
	local st = assert(Grid.State(0))
	for _, spot in ipairs({ { 1790, 172, true }, { 1748, 268, true }, { 1826, 184, false } }) do
		local click = clickAt(1458, spot[1], spot[2])
		local name = ("Undercity click %d, %d"):format(spot[1], spot[2])
		local k, lc = Grid.locate(st, click.x, click.y)
		local joined = Grid.snap(st, k, lc, click.x, click.y, click.z)
		assert((joined ~= nil) == spot[3], name .. ": joined ground in reach")
		assert(Path.FindSync(0, fm, click), name .. " has a route")
		assert(Path.FindManySync(0, fm, { click })[1], name .. " has a route in a batch")
		assert(Path.FindManySync(0, click, { fm }, nil, true)[1], name .. " has a route in a reverse batch")
	end
	-- The planner copies its ends: a new plan, then one that reuses the cached topology.
	local cache = {}
	local click = clickAt(1458, 1826, 184)
	for _ = 1, 2 do
		local plan = assert(ns.Planner.Plan({ from = fm, to = click, now = 0, cache = cache }))
		assert(plan.legs[#plan.legs].to.guessed, "the planned walk keeps the guessed height")
	end
	-- The click reported in #1861.
	local start = { map = 0, x = 1646.6, y = 562.3, z = 34 }
	assert(Path.FindSync(0, start, clickAt(1458, 1803.787, 216.909)), "the reported Undercity click has a route")
end

-- Trade Quarter (flight master, bank, auction house) and all three lift bottoms stay at -43.1.
do
	local fm = assert(ns.TaxiNodes[11], "Undercity flight master")
	local unchanged = {
		{ "flight master", fm.x, fm.y },
		{ "bank centre", 1595, 240 },
		{ "bank teller", 1606, 240 },
		{ "auction ring", 1580, 290 },
	}
	for _, dockID in ipairs({ 1010, 1012, 1014 }) do
		local dock = assert(ns.Docks[dockID], "lift bottom dock " .. dockID)
		unchanged[#unchanged + 1] = { "lift bottom " .. dockID, dock.x, dock.y }
	end
	for _, spot in ipairs(unchanged) do
		local point = clickAt(1458, spot[2], spot[3])
		assert(point.z == -43.1, ("%s stays at -43.1, got %s"):format(spot[1], tostring(point.z)))
	end
end

-- Tirisfal Glades over the city still names the Ruins surface; away from the city names nothing.
-- Surface ground and water inside 1458's bounding box are never chosen as a city floor.
do
	local ruins = clickAt(1420, 1650, 240)
	assert(ruins.z == 55.718, "Tirisfal over the city names the Ruins surface: " .. tostring(ruins.z))

	local open = clickAt(1420, 2100, 240)
	assert(open.z == nil, "Tirisfal away from the city keeps nil height: " .. tostring(open.z))

	local lake = clickAt(1458, 1238, -86)
	assert(lake.z == -43.1, "water inside the map box never overrides the floor: " .. tostring(lake.z))

	local surface = clickAt(1458, 1270, 866)
	assert(surface.z == -43.1, "surface ground above the city never overrides the floor: " .. tostring(surface.z))
end

-- Synthetic water-only and above-city cells on an underground map: water and overhead ground are skipped,
-- falling back to -43.1 when no dry city floor lies within SNAP, and taking a dry city floor in the next ring.
do
	local realGrid = ns.PathGrid
	local C = 4
	local function makeGrid(values, heights, floors)
		local st = { C = C, z = { [0] = heights }, at = { [0] = floors or {} } }
		return {
			SNAP = 2,
			ZTOL = 10,
			State = function()
				return st
			end,
			locate = function()
				return 0, 0
			end,
			Quiet = function(fn, ...)
				return fn(...)
			end,
			grid = function()
				return values
			end,
		}
	end

	-- Only water (v = 2) at z = -60 and Ruins surface (v = 1) at z = 60: must fall back to -43.1.
	local vals, hs, at = {}, {}, {}
	for i = 1, C * C do
		vals[i], hs[i] = 0, 0
	end
	vals[1], hs[1] = 2, -60
	vals[C * C + 1], hs[C * C + 1], at[C * C + 1], at[-1] = 1, 60, 0, C * C
	ns.PathGrid = makeGrid(vals, hs, at)
	local wet = clickAt(1458, 1686.5, 287.5)
	assert(wet.z == -43.1, "water-only and overhead surfaces fall back to -43.1: " .. tostring(wet.z))

	-- Dry city floor one ring away (cell 1) at z = -61: picked over the water at cell 0.
	vals[2], hs[2] = 1, -61
	local ring = clickAt(1458, 1686.5, 287.5)
	assert(ring.z == -61, "adjacent dry city floor is picked past a water cell: " .. tostring(ring.z))

	-- No PathGrid available: falls back to -43.1 cleanly.
	ns.PathGrid = nil
	local noGrid = clickAt(1458, 1686.5, 287.5)
	assert(noGrid.z == -43.1, "without a walking grid it falls back to -43.1: " .. tostring(noGrid.z))

	ns.PathGrid = realGrid
end

-- Decoding a cold cluster through WorldPoint never yields, even under an expired slice deadline (secure hooks).
do
	Path.ClearCaches()
	local origClock = Path.clock
	Path.clock = function()
		return 1000
	end
	Grid.Deadline(0)
	local co = coroutine.create(function()
		return clickAt(1458, 1686.5, 287.5)
	end)
	local ok, point = coroutine.resume(co)
	Grid.Deadline(math.huge)
	Path.clock = origClock
	assert(ok, "WorldPoint did not error: " .. tostring(point))
	assert(coroutine.status(co) == "dead", "WorldPoint never yielded while decoding a cold cluster")
	assert(point and point.z and point.z < -53.1, "cold decode still resolved the War Quarter floor")
end

-- Assembling an Undercity spawn in UI/NearbyIndex.lua uses 2D coordinates and decodes no walking cluster.
do
	driver.load("UI/NearbyIndex.lua")
	Path.ClearCaches()
	Path.decodes = 0
	local origAfter, origProfile, origBit = driver.env.C_Timer.After, driver.env.debugprofilestop, driver.env.bit
	local pending
	driver.env.C_Timer.After = function(_, fn)
		pending = fn
	end
	driver.env.debugprofilestop = function()
		return 0
	end
	driver.env.bit = require("bit")

	local mx, my = worldToMap(cityBox, 1686.5, 287.5)
	local read = {
		items = {},
		flags = { VENDOR = 1 },
		npcs = { [9999] = { name = "War Quarter Vendor", flags = 1, spawns = { { 1458, mx, my } } } },
		objects = {},
	}
	local ctx = {
		Tiered = {},
		VendorGroups = {},
		Services = { { key = "vendor", flag = "VENDOR" } },
		Roles = {
			ClassTrainerIDs = function()
				return {}
			end,
			PlayerClass = function()
				return 1
			end,
			AddKeys = function() end,
		},
		VendorKeys = function()
			return {}
		end,
	}
	local assembled
	ns.NearbyIndex.Assemble(read, ctx, function(_, _, index)
		assembled = index
	end, function(err)
		error(err)
	end)
	while pending and not assembled do
		local fn = pending
		pending = nil
		fn()
	end
	driver.env.C_Timer.After, driver.env.debugprofilestop, driver.env.bit = origAfter, origProfile, origBit

	local place = assert(assembled and assembled.vendor and assembled.vendor[1], "Undercity spawn was indexed")
	assert(place.world and place.world.map == 0, "indexed place keeps continent world coordinates")
	assert(
		math.abs(place.world.x - 1686.5) < 0.1 and math.abs(place.world.y - 287.5) < 0.1,
		"indexed place keeps exact world position"
	)
	assert(Path.decodes == 0, "assembling an Undercity spawn decoded clusters: " .. tostring(Path.decodes))
end

-- Callers that only need 2D map projection use WorldPosition and never call WorldPoint or decode Undercity clusters;
-- callers that need a floor (APIInput without z, and a Follow replan that actually starts a journey) still get it.
do
	local worldPointCalls = 0
	local realWorldPoint = ns.WorldPoint
	ns.WorldPoint = function(...)
		worldPointCalls = worldPointCalls + 1
		return realWorldPoint(...)
	end
	local function resetCounters()
		Path.ClearCaches()
		Path.decodes = 0
		worldPointCalls = 0
	end

	local warMx, warMy = worldToMap(cityBox, 1686.5, 287.5)
	local magicMx, magicMy = worldToMap(cityBox, 1720.5, 103.0)

	-- Core/APIInput.lua Input.Point: explicit z skips floor lookup; nil z resolves the Undercity floor.
	driver.load("Core/APIInput.lua")
	resetCounters()
	local explicit = assert(ns.APIInput.Point(1458, warMx, warMy, -59), "APIInput.Point accepts explicit z")
	assert(explicit.map == 0 and explicit.z == -59, "explicit z is kept")
	assert(
		Path.decodes == 0 and worldPointCalls == 0,
		("APIInput.Point with z decoded %d clusters, called WorldPoint %d times"):format(Path.decodes, worldPointCalls)
	)
	resetCounters()
	local resolved = assert(ns.APIInput.Point(1458, warMx, warMy), "APIInput.Point resolves floor when z is nil")
	assert(
		resolved.z and resolved.z < -53.1,
		"APIInput.Point without z resolves War Quarter floor: " .. tostring(resolved.z)
	)
	assert(worldPointCalls == 1, "APIInput.Point without z called WorldPoint once")

	-- Journey/StopOrder.lua Place validation: skips floor lookup and cluster decode.
	driver.load("Journey/StopOrder.lua")
	resetCounters()
	local orderJob = ns.StopOrder.Begin(
		{ { map = 1458, x = warMx, y = warMy } },
		{ map = 1458, x = magicMx, y = magicMy }
	)
	assert(orderJob and orderJob.status ~= "invalid", "StopOrder accepts Undercity stop")
	assert(
		Path.decodes == 0 and worldPointCalls == 0,
		("StopOrder decoded %d clusters, called WorldPoint %d times"):format(Path.decodes, worldPointCalls)
	)

	-- UI/JourneyStops.lua Copy validation: skips floor lookup and cluster decode.
	driver.load("UI/JourneyStops.lua")
	resetCounters()
	local editor = ns.JourneyStopsEditor.new()
	assert(editor:Add({ map = 1458, x = warMx, y = warMy }), "JourneyStops editor accepts Undercity stop")
	assert(
		Path.decodes == 0 and worldPointCalls == 0,
		("JourneyStops Copy decoded %d clusters, called WorldPoint %d times"):format(Path.decodes, worldPointCalls)
	)

	-- Journey/JourneyInput.lua GoalIsWaypoint: comparing the active goal against a user waypoint skips floor lookup.
	local realGoal = ns.JourneyGoal
	local origUserWaypoint = driver.env.C_Map.GetUserWaypoint
	ns.JourneyGoal = function()
		return { map = 0, x = 1686.5, y = 287.5, z = -59 }
	end
	driver.env.C_Map.GetUserWaypoint = function()
		return { uiMapID = 1458, position = vector(warMx, warMy) }
	end
	resetCounters()
	ns.FocusedTrackingChanged("USER_WAYPOINT_UPDATED", false, true, false)
	assert(
		Path.decodes == 0 and worldPointCalls == 0,
		("GoalIsWaypoint decoded %d clusters, called WorldPoint %d times"):format(Path.decodes, worldPointCalls)
	)
	ns.JourneyGoal = realGoal
	driver.env.C_Map.GetUserWaypoint = origUserWaypoint

	-- Core/TomTom.lua GetClosestWaypoint and GetDistanceToWaypoint: skip floor lookup and cluster decode.
	ns.db.tomtom = true
	driver.load("UI/Looks.lua")
	driver.load("Core/APIStops.lua")
	driver.load("Core/API.lua")
	driver.load("Journey/Itinerary.lua")
	driver.load("Core/TomTom.lua")
	local tomtom = assert(driver.env.TomTom, "TomTom shim installed")
	driver.move({ map = 0, x = 1720.5, y = 103.0, z = -61 })
	local wp = assert(tomtom:AddWaypoint(1458, warMx, warMy, { title = "War Quarter" }), "TomTom waypoint added")
	resetCounters()
	assert(tomtom:GetClosestWaypoint() == wp, "TomTom GetClosestWaypoint finds the Undercity waypoint")
	local dist = tomtom:GetDistanceToWaypoint(wp)
	assert(dist and dist > 150 and dist < 220, "TomTom GetDistanceToWaypoint computes 2D distance: " .. tostring(dist))
	assert(
		Path.decodes == 0 and worldPointCalls == 0,
		("TomTom queries decoded %d clusters, called WorldPoint %d times"):format(Path.decodes, worldPointCalls)
	)
	tomtom:RemoveWaypoint(wp)

	-- Journey/Follow.lua: FollowTick compares on 2D coordinates without calling WorldPoint or decoding clusters,
	-- and resolves the Undercity floor only when a replan actually starts a journey.
	local memberMx, memberMy = magicMx, magicMy
	local origUnitExists, origUnitIsUnit = driver.env.UnitExists, driver.env.UnitIsUnit
	local origBestMap, origPlayerPos = driver.env.C_Map.GetBestMapForUnit, driver.env.C_Map.GetPlayerMapPosition
	local origAfter, origBusy = Path.after, Path.Busy
	local origStartJourney = ns.StartJourney
	local followBusy, followFrames, started = false, {}, {}
	driver.env.UnitExists = function()
		return true
	end
	driver.env.UnitIsUnit = function()
		return false
	end
	driver.env.C_Map.GetBestMapForUnit = function()
		return 1458
	end
	driver.env.C_Map.GetPlayerMapPosition = function()
		return vector(memberMx, memberMy)
	end
	Path.Busy = function()
		return followBusy
	end
	Path.after = function(fn)
		followFrames[#followFrames + 1] = fn
	end
	ns.StartJourney = function(point)
		started[#started + 1] = point
	end

	driver.move({ map = 0, x = 1568.62, y = 267.97, z = -43.1 })
	assert(ns.StartFollowing("party1", 1), "follow started in Undercity")
	assert(started[1] and started[1].z and started[1].z < -53.1, "initial follow resolves Magic Quarter floor")

	-- Standing still: FollowTick compares 2D distance without WorldPoint or cluster decode.
	resetCounters()
	ns.FollowTick(1)
	assert(
		Path.decodes == 0 and worldPointCalls == 0,
		("FollowTick standing still decoded %d clusters, called WorldPoint %d times"):format(
			Path.decodes,
			worldPointCalls
		)
	)

	-- Caught up: FollowTick compares 2D distance without WorldPoint or cluster decode.
	driver.move({ map = 0, x = 1720.5, y = 103.0, z = -61 })
	resetCounters()
	ns.FollowTick(1)
	assert(
		Path.decodes == 0 and worldPointCalls == 0,
		("FollowTick caught up decoded %d clusters, called WorldPoint %d times"):format(Path.decodes, worldPointCalls)
	)

	-- Member moves to War Quarter while Path.Busy is true: tick queues replan without resolving floor yet.
	driver.move({ map = 0, x = 1568.62, y = 267.97, z = -43.1 })
	memberMx, memberMy = warMx, warMy
	followBusy = true
	resetCounters()
	ns.FollowTick(1)
	local due = followFrames
	followFrames = {}
	for _, fn in ipairs(due) do
		fn()
	end
	assert(#started == 1, "busy search deferred the follow replan")
	assert(
		Path.decodes == 0 and worldPointCalls == 0,
		("FollowTick while busy decoded %d clusters, called WorldPoint %d times"):format(Path.decodes, worldPointCalls)
	)

	-- Quiet frame: replan runs and resolves the War Quarter floor.
	followBusy = false
	ns.FollowTick(1)
	due = followFrames
	followFrames = {}
	for _, fn in ipairs(due) do
		fn()
	end
	assert(#started == 2, "quiet frame ran the follow replan")
	assert(worldPointCalls == 1, "follow replan resolved floor once via WorldPoint: " .. tostring(worldPointCalls))
	assert(
		started[2].z and started[2].z < -53.1,
		"follow replan into Undercity War Quarter got its floor: " .. tostring(started[2].z)
	)

	ns.StopFollowing()
	ns.StartJourney = origStartJourney
	Path.after, Path.Busy = origAfter, origBusy
	driver.env.C_Map.GetBestMapForUnit, driver.env.C_Map.GetPlayerMapPosition = origBestMap, origPlayerPos
	driver.env.UnitExists, driver.env.UnitIsUnit = origUnitExists, origUnitIsUnit
	ns.WorldPoint = realWorldPoint
end

-- A place the API returns for a click, sent back to the API, is the same click: its guessed floor is not reported as a
-- height, and it stays on the city's map rather than the zone above.
do
	local Input = ns.APIInput
	local fm = assert(ns.TaxiNodes[11], "Undercity flight master")
	local function returned(point, click, name)
		local place = assert(Input.Place(point), name .. " can be placed")
		assert(place.z == nil, name .. " reports a guessed floor as its height")
		local back = assert(Input.Point(place.map, place.x, place.y, place.z))
		assert(back.z == click.z, name .. " comes back on another floor: " .. tostring(back.z))
		assert(Path.FindSync(0, fm, back), name .. " has no route when sent back")
	end
	for _, spot in ipairs({ { 1826, 184 }, { 1442, -80 }, { 1686.5, 287.5 } }) do
		local click = clickAt(1458, spot[1], spot[2])
		local name = ("Undercity click %.0f, %.0f"):format(spot[1], spot[2])
		returned(click, click, name)
		returned(assert(Path.FindSync(0, click, fm))[1], click, name .. " as a walk's start")
	end
	local war = clickAt(1458, 1686.5, 287.5)
	local walk = assert(Path.FindSync(0, fm, war))
	returned(walk[#walk], war, "a walk's end")
	local known = assert(Input.Place({ map = fm.map, x = fm.x, y = fm.y, z = fm.z }))
	assert(known.z == fm.z, "a known height is still returned")
end

print("undercity_click_spec: ok")
