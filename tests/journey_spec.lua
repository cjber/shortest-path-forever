local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns, walking = driver.ns, driver.path
-- The fake's straight lines are the plane lower bound the real search uses for an unmeasured walk.
walking.bound = function(_, from, to)
	return math.sqrt((from.x - to.x) ^ 2 + (from.y - to.y) ^ 2)
end
local here, target = { map = 1, x = 0, y = 0, z = 0 }, { map = 1, x = 1200, y = 0 }

-- The reminder sits above the steps, names a future undiscovered master accurately, and leaves known plans alone.
ns.LegLabel = function()
	return "Test flight master"
end
local known = { mode = "walk", to = { id = 1 } }
local unknown = { mode = "walk", to = { id = 2, undiscovered = true } }
local reminder = ns.NewFlightPathReminderRow({ legs = { known, unknown } }, 1)
assert(reminder and reminder.text:find("Step 2: discover flight master Test flight master", 1, true))
assert(not ns.NewFlightPathReminderRow({ legs = { known } }, 1), "known flight masters need no reminder row")
assert(ns.NewFlightPathReminderRow({ legs = { unknown } }, 1).text:find("Step 1", 1, true))
local unknownFlight = ns.NewFlightPathReminderRow({ legs = { known }, unknownFlight = true }, 1)
assert(
	unknownFlight and unknownFlight.key == "unknown-flight-path",
	"a walk waiting on an unknown flight point says so"
)
assert(unknownFlight.text:find("flight point", 1, true))
assert(
	not ns.NewFlightPathReminderRow({ legs = { { mode = "flight" } }, unknownFlight = true }, 1),
	"a route that already flies needs no unknown-flight notice"
)
ns.db.flightPathReminder = false
assert(ns.NewFlightPathReminderRow({ legs = { unknown } }, 1), "the tracker note remains when banners are disabled")

ns.TaxiNodes = { [1] = { map = 0 }, [2] = { map = 1 }, [3] = { map = 1 }, [4] = { map = 2991 } }
ns.known = {}
local both = { legs = {}, unknownFlightMaps = { [0] = true, [1] = true, [2991] = true } }
local unsynced = ns.UnsyncedFlightPointRows(both)
assert(#unsynced == 2, "one warning per continent with no known flight point")
assert(unsynced[1].key == "no-flight-points-0" and unsynced[1].text:find("Eastern Kingdoms", 1, true))
assert(unsynced[2].key == "no-flight-points-1" and unsynced[2].text:find("Kalimdor", 1, true))
assert(unsynced[1].warning and unsynced[2].warning and not unsynced[1].grey, "the warning is not a grey note")
assert(#ns.UnsyncedFlightPointRows({ legs = {} }) == 0, "no faster flight, no warning")
unsynced = ns.UnsyncedFlightPointRows({ legs = {}, unknownFlightMaps = { [1] = true } })
assert(#unsynced == 1 and unsynced[1].key == "no-flight-points-1", "only the continent a faster flight would use")
ns.known = { [3] = true }
unsynced = ns.UnsyncedFlightPointRows(both)
assert(#unsynced == 1 and unsynced[1].key == "no-flight-points-0", "one known point clears its continent")
ns.known = { [1] = true, [2] = true }
assert(#ns.UnsyncedFlightPointRows(both) == 0, "every continent known, no warning")
ns.known = {}
assert(
	#ns.UnsyncedFlightPointRows({ legs = {}, unknownFlightMaps = { [2991] = true } }) == 0,
	"only Eastern Kingdoms and Kalimdor are warned about"
)
ns.TaxiNodes, ns.known = {}, nil

-- Journey follows what its search reports: at most the rough route from baked data while it searches, then the one
-- route, from where you stand.
walking.auto = false
driver.begin(here, target)
local settling, round = ns.JourneyStatus()
-- The rough route's walks are straight lines: no walk of it has been searched.
local function rough()
	local route = driver.shown()
	if route then
		for _, leg in ipairs(route.legs) do
			if leg.walkPoints and #leg.walkPoints > 2 then
				return false
			end
		end
	end
	return true
end
assert(settling and round == 0 and rough())
assert(select(2, ns.JourneyInfo())[1].key ~= "unreachable", "a search under way names a step or that it searches")
driver.move({ map = 1, x = 7, y = 0, z = 0 })
driver.update(0.6)
assert(rough(), "searching draws nothing past the rough route while walking")
driver.move(here)
for _, batch in ipairs(walking.batches) do
	walking.costs(batch, 1400)
end
assert(rough(), "wait for all chosen geometry before committing")
local first = walking.finds[1]
local points = { first.from, { map = 1, x = 600, y = 300 }, first.to }
walking.finish(first, points, 1400)
assert(driver.shown().legs[1].walkPoints[2] == points[2] and not ns.JourneyStatus())
assert(select(2, ns.JourneyInfo())[1].text ~= "Finding the fastest way…")
local batchCount = #walking.batches
for _, x in ipairs({ 300, 304, 308 }) do
	here = { map = 1, x = x, y = x / 2 }
	driver.move(here)
	driver.update(0.6)
	local displayed = driver.shown().legs[1].walkPoints
	assert(displayed[1] == points[1] and displayed[2] == points[2], "small moves keep the measured segment anchored")
end
assert(#walking.batches == batchCount, "walking along the measured segment starts no search")
ns.TaxiNodes = { [1] = { map = 0 } }
local walkingPlan = select(3, ns.JourneyInfo())
walkingPlan.unknownFlight, walkingPlan.unknownFlightMaps = true, { [0] = true }
local warned = select(2, ns.JourneyInfo())
assert(
	warned[1].key == "no-flight-points-0" and warned[2].key == 1,
	"the warning replaces the grey note above the steps"
)
walkingPlan.unknownFlight, walkingPlan.unknownFlightMaps = nil, nil
ns.TaxiNodes = {}
ns.ClearJourney()
assert(not driver.shown() and not ns.JourneyInfo() and not ns.JourneyStatus())

-- A start the walking map cannot place, with no other way there, says the walk is why.
driver.begin({ map = 1, x = 40, y = 0, z = 0 }, { map = 1, x = 900, y = 0 })
local endpoints = walking.waiting(walking.batches)
assert(#endpoints == 2 and not endpoints[1].reverse and endpoints[2].reverse)
walking.costs(endpoints[2], 860)
walking.costs(endpoints[1], false, "offmesh")
local _, rows, planned = ns.JourneyInfo()
assert(not planned and #rows == 1 and rows[1].text == ns.WalkFailure.offmesh, rows[1].text)
ns.ClearJourney()

-- A shift-click the minimap cannot place says so, as the same click on the world map does.
local said = {}
ns.Notice = function(message)
	said[#said + 1] = message
end
ns.MinimapPoint = function() end
driver.minimap()
assert(#said == 1 and said[1] == ns.L["no journey can be planned to that spot."] and not ns.JourneyInfo())
ns.MinimapPoint = function()
	return { map = 1, x = 900, y = 0 }
end
driver.minimap()
assert(#said == 1 and ns.JourneyInfo(), "a placed minimap click starts the journey")
ns.ClearJourney()
-- So does a world map click no zone covers: off the map the client names, or on a continent with no zone there.
for _, located in ipairs({ { uiMap = 10, x = 1.2, y = 0.5 }, { uiMap = 10, x = 0.5, y = 0.5 } }) do
	ns.located = located
	assert(driver.click({ map = 1, x = 900, y = 0 }), "the click is still taken from the map")
	assert(said[#said] == ns.L["no journey can be planned to that spot."] and not ns.JourneyInfo())
end
assert(#said == 3)
ns.located = nil
assert(driver.click({ map = 1, x = 900, y = 0 }) and #said == 3 and ns.JourneyInfo(), "a click on a zone plans")
ns.ClearJourney()
ns.Notice = function() end

-- A recent ride remains observed after disembarking; a docked boat must not force a round trip.
walking.auto = true
driver.load("Data/Routes.lua")
local ratchet = ns.Routes[241]
local dock = ns.Docks[ratchet.stops[1].dock]
ns.CurrentRide = function()
	return 241
end
ns.Timetable.Sighted(241, { epoch = 0, seen = 0 })
here = { map = dock.map, x = dock.x, y = dock.y, z = dock.z }
ns.NowMs = function()
	return ratchet.stops[1].arrive + 1000
end
driver.begin(here, { map = here.map, x = here.x + 100, y = here.y })
assert(
	#driver.shown().legs == 1 and driver.shown().legs[1].mode == "walk",
	"a docked Ratchet ride must allow the 100-yard walk"
)
here.x = here.x + 35
driver.update(5)
assert(
	#driver.shown().legs == 1 and driver.shown().legs[1].mode == "walk",
	"walking away must not restore the stale ride"
)
ns.ClearJourney()
ns.NowMs = function()
	return ratchet.stops[1].depart + 55000
end
driver.begin(here, { map = dock.map, x = dock.x + 100, y = dock.y })
assert(
	driver.shown().legs[1].mode == "boat" and driver.shown().legs[1].aboard,
	"a ride in transit must still reach its next dock"
)
ns.ClearJourney()

-- Auberdine on built mesh tiles (Eastern Kingdoms has none) and the actual Guide consumer, with synchronous waypoint
-- notifications.
local MESH = {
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
}
package.path = "tests/?.lua;" .. package.path
local mesh, build = require("mesh_env"), require("mesh_build")
do
	-- Flat ground over Auberdine, its docks and the shore to the south: rows 76 to 83, columns 120 to 127. A wall
	-- south of the town leaves a gap only to the west, so the walk south bends around it.
	local tiles = {}
	for row = 76, 83 do
		for col = 120, 127 do
			local tile = build.tile(row, col)
			build.grid(tile, {
				x0 = 16,
				y0 = 16,
				n = 10,
				m = 10,
				s = 200,
				z = function()
					return 10
				end,
				skip = function(i, j)
					local x, y = build.world(row, col, 16 + (i + 0.5) * 200, 16 + (j + 0.5) * 200)
					return x > 6340 and y > 280 and y < 320
				end,
			})
			tiles[row * build.ROW + col] = tile
		end
	end
	build.gates(tiles)
	build.install(mesh, 1, tiles)
end
do
	-- Flat ground around Menethil Harbor's dock, where the boat from Auberdine lands: rows 39 and 40, columns 33 and 34.
	local tiles = {}
	for row = 39, 40 do
		for col = 33, 34 do
			local tile = build.tile(row, col)
			build.grid(tile, { x0 = 16, y0 = 16, n = 10, m = 10, s = 200 })
			tiles[row * build.ROW + col] = tile
		end
	end
	build.gates(tiles)
	build.install(mesh, 0, tiles)
end
for _, destination in ipairs({ { map = 1, x = 6400, y = 100 }, { map = 0, x = -3900, y = -700 } }) do
	local live = assert(loadfile("tests/journey_driver.lua"))()
	local addon = live.ns
	local create = live.env.CreateFrame
	live.env.CreateFrame = function(...)
		local widget = create(...)
		local show = widget.Show
		widget.Show = function(self)
			local onShow = self.hidden and rawget(self, "OnShow")
			show(self)
			if onShow then
				onShow(self)
			end
		end
		return widget
	end
	-- Movement events wake this test's arrow. The stock arrow also polls for movement without events.
	live.env.C_Timer.NewTicker = function()
		return { Cancel = function() end }
	end
	for _, file in ipairs({
		"Data/Routes.lua",
		"Data/Transports.lua",
		"Data/Taxi.lua",
		"Data/Portals.lua",
		"Data/Walks.lua",
		"UI/Art.lua",
		"UI/Mover.lua",
		"UI/TurnAround.lua",
		"UI/CastButton.lua",
		"UI/Arrow.lua",
	}) do
		live.load(file)
	end
	local due, searches = {}, 0
	-- The real walking engine, its slices run one per frame.
	local function engine()
		for _, file in ipairs(MESH) do
			live.load(file)
		end
		addon.MeshTile.inflate = mesh.inflate
		-- Every clock read costs a tenth of the drawn-route allowance, so slices end alike however loaded the machine is.
		local now = 0
		addon.Path.clock = function()
			now = now + addon.Mesh.shown / 10
			return now
		end
		addon.MeshTile.clock = addon.Path.clock
		addon.Path.after = function(fn)
			due[#due + 1] = fn
		end
		addon.Mesh.after = addon.Path.after
	end
	engine()
	live.env.ShortestPathForeverMesh = ShortestPathForeverMesh
	-- This world holds only the tiles around Auberdine and Menethil; places on it are the only ones the planner can
	-- price, so the synthetic fixture lists only those.
	local function onMesh(point)
		if not addon.Mesh.Has(point.map) then
			return false
		end
		addon.Mesh.Begin(point.map, { falls = true })
		local placed = addon.MeshWalk.place(point.map, point)
		addon.Mesh.Release()
		return placed ~= nil
	end
	for id, point in pairs(addon.TaxiNodes) do
		if not onMesh(point) then
			addon.TaxiNodes[id] = nil
		end
	end
	for id, point in pairs(addon.Docks) do
		if not onMesh(point.walk or point) then
			addon.Docks[id] = nil
		end
	end
	local findMany = addon.Path.FindMany
	addon.Path.FindMany = function(...)
		searches = searches + 1
		return findMany(...)
	end
	local function frame()
		local slices = due
		due = {}
		for _, fn in ipairs(slices) do
			fn()
		end
		live.update(1 / 60)
	end
	local function drain()
		local frames = 0
		while #due > 0 do
			frame()
			frames = frames + 1
			assert(frames < 20000, "Auberdine search must settle")
		end
		assert(not addon.JourneyStatus())
	end
	local position = { map = 1, x = 6407.6, y = 509.8, z = 16 }
	live.begin(position, destination)
	drain()
	local route = live.shown()
	assert(route and route.legs[1].measured)
	local path = route.legs[1].walkPoints
	local initialWaypoint = live.waypoint()
	assert(initialWaypoint and addon.IsJourneyGuided(), "Auberdine must start Guide automatically")
	-- RestedXP and similar guides can briefly report a quest as the highest-priority type while the
	-- client's user waypoint remains super-tracked. That transient must not make Guide yield and
	-- recreate the waypoint, which flickers the arrow and tracker.
	live.setTrackingType("quest")
	live.update(0)
	assert(
		addon.IsJourneyGuided() and live.waypoint() == initialWaypoint,
		"a transient quest priority keeps Guide ownership"
	)
	-- An unavailable sample spanning a replan used to discard the route and permanently stop Guide.
	for _, unavailable in ipairs({ {}, { x = live.secret, y = live.secret, map = live.secret } }) do
		local held = live.shown()
		live.move(unavailable)
		for _ = 1, 360 do
			frame()
		end
		assert(live.shown() == held and addon.IsJourneyGuided(), "unreadable position must preserve the journey")
		live.move(position)
		frame()
	end
	local travelled, changes, previous = 0, 0, live.waypoint()
	-- Setting off wakes the arrow's every-frame update, as the client's movement event does.
	live.fire("PLAYER_STARTED_MOVING")
	for i = 2, #path do
		local a, b = path[i - 1], path[i]
		local length = math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2)
		local frames = math.max(1, math.ceil(length / 7 * 60))
		for step = 1, frames do
			local t = step / frames
			position = {
				map = a.map,
				x = a.x + t * (b.x - a.x),
				y = a.y + t * (b.y - a.y),
				z = a.z and b.z and a.z + t * (b.z - a.z),
			}
			live.move(position)
			frame()
			travelled = travelled + length / frames
			local bend = addon.GuideTargets()
			local marker, tracking = live.waypoint()
			assert(marker and tracking and addon.IsJourneyGuided(), "synchronous writes must retain Guide ownership")
			assert(math.abs(marker.position.x - (0.5 - bend.y / 50000)) < 1e-9)
			assert(math.abs(marker.position.y - (0.5 - bend.x / 50000)) < 1e-9)
			if marker ~= previous then
				changes, previous = changes + 1, marker
			end
			local start = live.shown().legs[1].walkPoints[1]
			assert(start == a or start == b or start == path[math.max(1, i - 2)], "the drawn start is a measured bend")
			if travelled >= 180 then
				break
			end
		end
		if travelled >= 180 then
			break
		end
	end
	-- The local walk exercises bend changes. The cross-continent route can keep one target for this stretch.
	if destination.map == 1 then
		assert(changes >= 1, "the local walk follows at least one bend")
	end
	assert(searches == 2, "following the settled walk starts no new search")
	-- The next timed replan at the new position and the off-route move each replace only the start-side search.
	for _ = 1, 3600 do
		frame()
	end
	drain()
	assert(searches == 3)
	position = { map = 1, x = position.x + 80, y = position.y }
	live.move(position)
	for _ = 1, 360 do
		frame()
	end
	drain()
	assert(searches == 4 and addon.IsJourneyGuided())
	-- Player ownership still wins after removing per-frame ownership polling: the player's pin replaces the guide's.
	live.env.C_SuperTrack.SetSuperTrackedQuestID(99)
	frame()
	local manual = live.env.UiMapPoint.CreateFromCoordinates(1, 0.2, 0.3)
	live.env.C_Map.SetUserWaypoint(manual)
	frame()
	assert(live.waypoint() == manual, "the player's pin stays, and is now the journey's goal (#1336)")
	addon.ClearJourney()
	-- A fresh engine ensures the recovery test cannot pass using an already settled endpoint cache.
	engine()
	live.begin({}, destination)
	assert(addon.IsJourneyGuided() and not live.shown())
	live.move(position)
	live.update(0.1)
	assert(#due > 0 and addon.JourneyStatus())
	-- Finishing endpoint callbacks without a readable player position must not strand pendingCosts.
	live.move({})
	local waitingFrames = 0
	while #due > 0 do
		frame()
		waitingFrames = waitingFrames + 1
		assert(waitingFrames < 20000)
	end
	assert(addon.JourneyStatus() and addon.IsJourneyGuided())
	live.move(position)
	for _ = 1, 7 do
		frame()
	end
	drain()
	assert(live.waypoint() and addon.IsJourneyGuided())
	addon.ClearJourney()
	print(
		"Auberdine -> map " .. destination.map .. ": Guide bends, waypoint events, position recovery and trimming: ok"
	)
end

-- UnitPosition's height is a placeholder 0: the journey plans from an unknown height, never the lowest floor.
driver.move({ map = 0, x = -8876.2, y = 610.9, z = 0 })
local x, _, z, map = ns.JourneyPosition()
assert(x == -8876.2 and z == nil and map == 0, "the placeholder height reached the planner")

-- Updating a stop at the same coordinates keeps its measured walk and refreshes its objective text.
local relabel = assert(loadfile("tests/journey_driver.lua"))()
relabel.path.auto, relabel.path.bound = true, walking.bound
relabel.begin({ map = 1, x = 0, y = 0, z = 0 }, { map = 1, x = 1200, y = 0, z = 0 })
relabel.ns.StartJourney({ map = 1, x = 1200, y = 0, z = 0, label = "Collect 1/6" })
relabel.path.settle()
local measured = relabel.shown().legs[1].walkPoints
relabel.ns.StartJourney({ map = 1, x = 1200, y = 0, z = 0, label = "Collect 5/6" })
assert(select(2, relabel.ns.JourneyInfo())[1].text:find("Collect 5/6", 1, true), "reused walk has stale progress")
assert(relabel.shown().legs[1].walkPoints == measured, "a text update discarded the measured walk")
relabel.path.settle()
assert(select(2, relabel.ns.JourneyInfo())[1].text:find("Collect 5/6", 1, true), "settled walk has stale progress")
relabel.ns.ClearJourney()

print("journey_spec: ok")
