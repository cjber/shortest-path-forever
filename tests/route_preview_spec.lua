-- A route through Darkshore, Redridge and back draws every later hop along its planned way: walks on the walking
-- map, crossings as their real boat, never a line at sea. Straight dots stand in only until a hop is ready.
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns, env, checks = driver.ns, driver.env, 0
for _, file in ipairs({
	"Data/Routes.lua",
	"Data/Transports.lua",
	"Data/Taxi.lua",
	"Data/Portals.lua",
	"Data/Walks.lua",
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
	"Routing/MeshPath.lua",
	"Routing/Path.lua",
	"UI/Looks.lua",
	"Core/APIInput.lua",
	"Core/APIStops.lua",
	"Core/API.lua",
	"Journey/Itinerary.lua",
}) do
	driver.load(file)
end
-- Level ground on both continents wherever this route walks, coarse so the walks stay quick; neither map is
-- decoded until a walk needs it.
package.path = "tests/?.lua;" .. package.path
local meshEnv, build = require("mesh_env"), require("mesh_build")
ns.MeshTile.inflate = meshEnv.inflate
local TILE = ns.MeshTile.TILE
local function ground(map, x1, y1, x2, y2)
	local tiles = {}
	for row = 31 - math.floor(math.max(x1, x2) / TILE), 31 - math.floor(math.min(x1, x2) / TILE) do
		for col = 31 - math.floor(math.max(y1, y2) / TILE), 31 - math.floor(math.min(y1, y2) / TILE) do
			local tile = build.tile(row, col)
			build.grid(tile, { x0 = 16, y0 = 16, n = 4, m = 4, s = 2000 })
			tiles[row * 100 + col] = tile
		end
	end
	build.gates(tiles)
	-- Each tile's gate graph: a gate to the facing side costs the tile's width run, to a side it meets at a corner
	-- nothing.
	local edges = {}
	for key, tile in pairs(tiles) do
		local list = {}
		for i, g in ipairs(tile.gates) do
			for j, h in ipairs(tile.gates) do
				if i ~= j then
					local across = math.floor(g.side / 2) == math.floor(h.side / 2)
					list[#list + 1] = { i - 1, j - 1, across and math.floor(8000 * 100 / (15 * 7)) or 0, 0 }
				end
			end
		end
		edges[key] = list
	end
	build.install(meshEnv, map, tiles, edges)
end
ground(1, 6000, 200, 6700, 1100)
ground(0, -9500, -2400, -8600, 1400)
env.ShortestPathForeverMesh = ShortestPathForeverMesh
env.C_AddOns = {
	LoadAddOn = function()
		error("bundled terrain must not load helper addons")
	end,
}
local function check(value, label)
	checks = checks + 1
	assert(value, label)
end
local frames = {}
ns.Path.after = function(fn)
	frames[#frames + 1] = fn
end
-- The walk queue's frames, told apart from the plain job queue's.
local meshFrames = setmetatable({}, { __mode = "k" })
ns.Mesh.after = function(fn)
	meshFrames[fn] = true
	frames[#frames + 1] = fn
end
local slowest, frame = 0, 0
local function step()
	local due, started = frames, os.clock()
	frames, frame = {}, frame + 1
	for _, fn in ipairs(due) do
		fn()
	end
	slowest = math.max(slowest, (os.clock() - started) * 1000)
	return #due > 0
end
local function drain()
	local count = 0
	while step() do
		count = count + 1
		assert(count < 20000, "the itinerary never settled")
	end
end
local refreshed, planned, searched, plannedIn = 0, {}, 0, nil
local plan = ns.Planner.Plan
ns.Planner.Plan = function(options)
	local started = os.clock()
	local result = plan(options)
	-- Only the itinerary's estimates plan without endpoint walks.
	if not options.walks then
		planned[#planned + 1] = string.format("%.2f", (os.clock() - started) * 1000)
		plannedIn = frame
	end
	return result
end
local find = ns.Path.Find
-- The frames each later walk was queued and finished in.
local walked = {}
ns.Path.Find = function(map, from, to, callback, waterWalking)
	searched = searched + 1
	if not debug.traceback():find("Journey/Itinerary.lua", 1, true) then
		return find(map, from, to, callback, waterWalking)
	end
	local entry = { queued = frame }
	walked[#walked + 1] = entry
	return find(map, from, to, function(...)
		entry.finished = frame
		return callback(...)
	end, waterWalking)
end
-- Redrawing every later hop is a frame's work of its own: never inside a search slice's callback, nor after a plan.
ns.RefreshJourneyPreview = function()
	refreshed = refreshed + 1
	check(not debug.traceback():find("Routing/Path.lua", 1, true), "no redraw inside a search callback")
	check(plannedIn ~= frame, "no redraw in a hop plan's frame")
end
ns.faction, ns.speed, ns.known = "Alliance", 7, {}
local API = env.ShortestPathForever.API
-- Kalimdor is continent 1 on uiMap 1439 (Darkshore); the Eastern Kingdoms are continent 0 on uiMap 49 (Redridge).
local project = env.C_Map.GetWorldPosFromMapPos
env.C_Map.GetWorldPosFromMapPos = function(map, point)
	local _, world = project(map, point)
	return map == 49 and 0 or map == 1439 and 1 or map, world
end
local function stop(node, dx, dy)
	return { map = node.map == 0 and 49 or 1439, x = 0.5 - (node.y + dy) / 50000, y = 0.5 - (node.x + dx) / 50000 }
end
local auberdine, lakeshire = ns.TaxiNodes[26], ns.TaxiNodes[5]
local stops = {
	stop(auberdine, 60, 40),
	stop(auberdine, -80, 60),
	stop(lakeshire, 40, 20),
	stop(auberdine, 100, -50),
}

-- Boats between continents, straight preview segments across them, and walks still drawn as placeholders.
local function count(paths)
	local boats, straight, placeholders, walks = 0, 0, 0, 0
	for _, path in ipairs(paths) do
		for index = 2, #path.points do
			if path.preview and path.points[index - 1].map ~= path.points[index].map then
				straight = straight + 1
			end
		end
		if path.mode == "boat" and path.points[1].map ~= path.points[#path.points].map then
			boats = boats + 1
		end
		if path.preview then
			placeholders = placeholders + 1
		elseif path.mode == "walk" then
			walks = walks + 1
		end
	end
	return boats, straight, placeholders, walks
end

driver.move({ map = 1, x = auberdine.x + 20, y = auberdine.y + 10, z = auberdine.z })
check(API.NavigateRoute("Spec", stops), "route starts")
local boats, straight, placeholders = count(ns.JourneyPreview())
check(boats == 0 and straight == 2 and placeholders == 1, "one straight placeholder until any hop is planned")
local busy = ns.Path.Busy
ns.Path.Busy = function()
	return true
end
step()
check(refreshed == 0, "no hop planned while searches hold frames")
ns.Path.Busy = busy
env.InCombatLockdown = function()
	return true
end
while step() do
end
check(refreshed == 0 and #frames == 0, "combat stops itinerary planning without polling")
env.InCombatLockdown = function() end
driver.fire("PLAYER_REGEN_ENABLED")
check(#frames > 0, "leaving combat resumes itinerary planning")
-- The journey's own search for the first stop settles before any later hop is planned.
while refreshed == 0 do
	check(step(), "the itinerary waits for the journey, then plans")
end
check(not ns.JourneyStatus(), "the current leg settled first")
local first = ns.JourneyPreview()[1]
check(first.mode == "walk" and first.preview and #first.points == 2, "the first hop's walk starts straight")
check(first.points[1].map == first.points[2].map, "a same-continent hop is planned, not left as a chain")
local before = searched
drain()
check(searched > before, "later walks were searched")
for index = 2, #walked do
	check(walked[index].queued == walked[index - 1].finished, "each later walk is queued as the one before finishes")
end
check(refreshed == 2, "within a second, drawn once for the first hop and once when every hop is ready")
-- The replaced hop draws the walking map's own path between its two stops, not a straight stand-in line.
local atStops, stopAt = ns.JourneyStops()
local hopPath
ns.Path.Find(atStops[stopAt].map, atStops[stopAt], atStops[stopAt + 1], function(points)
	hopPath = points
end)
drain()
assert(hopPath, "the hop's own walk is found")
local replaced = #first.points == #hopPath
for at = 1, #hopPath do
	local drawn, found = first.points[at], hopPath[at]
	replaced = replaced and drawn.map == found.map and drawn.x == found.x and drawn.y == found.y
end
check(not first.preview and replaced, "the placeholder is replaced by the walking-map path")
check(ns.JourneyPreview()[1] == first, "the planned hop draws in place of its placeholder")
check(ns.Path.IsLoaded(0), "Redridge's walks decode bundled terrain on demand")
local walks
boats, straight, placeholders, walks = count(ns.JourneyPreview())
check(straight == 0, "no preview segment spans continents")
check(boats == 2, "both later crossings draw as boat legs")
check(placeholders == 0, "every later walk follows its walking-map path")
check(walks >= 3, "each hop's walks are drawn")

-- Replanning the current leg, or sending the same stops again, reuses every later hop.
local plans, searches, drawn = #planned, searched, ns.JourneyPreview()
driver.update(0.1)
ns.StartJourney((ns.JourneyStops())[1])
check(API.NavigateRoute("Spec", stops), "the same stops again")
local again = ns.JourneyPreview()
check(#again == #drawn and again[1] == drawn[1] and again[#again] == drawn[#drawn], "later hops kept")
drain()
check(#planned == plans and searched - searches <= 2, "no later hop planned or searched again")

-- A changed stop plans only the hops it touches.
local moved = { stops[1], stops[2], stops[3], stop(auberdine, 140, -90) }
check(API.NavigateRoute("Spec", moved), "one stop moved")
check(ns.JourneyPreview()[1] == drawn[1], "the unchanged hops are reused")
drain()
check(#planned == plans + 1, "only the changed hop is planned again")

-- A changed travel policy invalidates even hops whose coordinates stayed the same.
local previous = ns.JourneyPreview()[1]
local policyPlans = #planned
ns.db.hearthMinimumSavings = 600
ns.TravelPolicyChanged()
driver.update(0.2)
drain()
check(#planned >= policyPlans + 3, "every later hop replans after Hearthstone savings changes")
check(ns.JourneyPreview()[1] ~= previous, "a cached hop cannot survive a travel policy change")

-- Cancelling mid-search drops the in-flight walk and every hop.
local jobs = {}
ns.Path.Find = function(...)
	local job = find(...)
	if debug.traceback():find("Journey/Itinerary.lua", 1, true) then
		jobs[#jobs + 1] = job
	end
	return job
end
check(API.NavigateRoute("Spec", { stops[2], stops[1], stops[2] }), "a fresh route")
while #jobs == 0 do
	check(step(), "the fresh route searches")
end
local job = jobs[#jobs]
-- While the journey replans, a later walk not yet started pauses; it resumes once the journey settles.
local status = ns.JourneyStatus
ns.JourneyStatus = function()
	return true
end
-- The walk queue's own frame waits, so the itinerary's step sees the walk still queued.
local due = frames
frames = {}
for _, fn in ipairs(due) do
	if meshFrames[fn] then
		frames[#frames + 1] = fn
	else
		fn()
	end
end
check(job.paused and not job.started, "a later walk yields to the journey's search")
ns.JourneyStatus = status
step()
check(not job.paused, "then resumes")
ns.ClearJourney()
check(job.cancelled, "cancelling the journey cancels the later walk")
check(#ns.JourneyPreview() == 0, "a cancelled route previews nothing")
refreshed = 0
drain()
check(refreshed == 0, "nothing is drawn for a cancelled route")
ns.Path.Find = find

-- A crossing the planner cannot route is remembered as such: it keeps its end marks and is never asked again.
local reachable = ns.Planner.Plan
ns.Planner.Plan = function(options)
	if not options.walks then
		return nil
	end
	return reachable(options)
end
check(API.NavigateRoute("Spec", { stops[1], stops[3] }), "unreachable route starts")
refreshed = 0
drain()
check(refreshed == 1, "an unreachable crossing is planned once")
ns.JourneyPreview()
drain()
boats, straight = count(ns.JourneyPreview())
check(refreshed == 1 and #frames == 0, "an unreachable crossing is not planned again")
check(boats == 0 and straight == 1, "an unreachable crossing keeps its two-point hop")
ns.Planner.Plan = reachable

-- A later hop is never planned in, or just before, a frame the journey's timed replan plans in.
check(API.NavigateRoute("Spec", { stops[1], stops[2], stop(auberdine, 200, 30) }), "a route near a timed replan")
plans = #planned
driver.update(4.8)
for _ = 1, 50 do
	step()
end
check(not ns.JourneyStatus() and #planned == plans, "no hop planned as the timed replan comes due")
driver.update(0.3)
step()
check(#planned == plans, "nor in the replan's frame")
driver.update(0.1)
drain()
check(#planned > plans, "the hops are planned after it")
print(
	string.format(
		"route_preview_spec: %d checks passed; hop plans %s ms, slowest frame %.2f ms",
		checks,
		table.concat(planned, " / "),
		slowest
	)
)
