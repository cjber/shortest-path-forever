-- Real Journey + nav data, one pump per simulated 60 Hz frame. Optional args: a baseline source directory, then
-- "continent", "orgrimmar", "sched" or "stormwind" for cases kept out of the default set Speedpatrol times.
local observer, root, mode = ...
if type(observer) ~= "function" then
	observer, root, mode = nil, arg[1] or ".", arg[2]
end
local cases = {
	-- A crossing case lists its land walk: from the dock it lands at to the destination.
	{
		"Auberdine -> Tanaris",
		26,
		39,
		"Alliance",
		{ { { map = 1, x = -4008, y = -4732 }, { map = 1, x = -7224, y = -3735 } } },
	},
	{
		"Auberdine -> Eastern Plaguelands",
		26,
		67,
		"Alliance",
		{ { { map = 0, x = -1087, y = -553 }, { map = 0, x = 2271, y = -5341 } } },
	},
	{ "Crossroads -> Thunder Bluff", 25, 22, "Horde" },
	{ "Ironforge -> Menethil", 6, 7, "Alliance" },
}
if mode == "continent" then
	-- A goal search over most of Kalimdor: the Auberdine boat stays a contender until about 13.5k yards (#1074).
	cases = {
		{
			"Stormwind -> Feralas",
			{ map = 0, x = -8849, y = 647.9, z = 98 },
			{ map = 1, x = -4450, y = 1350, z = 0 },
			"Alliance",
		},
	}
elseif mode == "sched" then
	local trade = { map = 0, x = -8849, y = 647.9, z = 98 }
	local goldshire = { map = 0, x = -9459, y = 43 }
	cases = {
		{ "Stormwind -> Sentinel Hill", trade, { map = 0, x = -10628.89, y = 1036.68, z = 34.06 }, "Alliance" },
		{ "Goldshire -> Darkshore", goldshire, { map = 1, x = 6341.38, y = 557.68, z = 16.29 }, "Alliance" },
		{ "Goldshire -> Darkshire", goldshire, { map = 0, x = -10515.46, y = -1261.65, z = 41.34 }, "Alliance" },
	}
elseif mode == "orgrimmar" then
	local from = { map = 1, x = 1630, y = -4420, z = 15 }
	cases = {
		{ "Orgrimmar -> Azshara 2600", from, { map = 1, x = 2600, y = -4300 }, "Horde" },
		{ "Orgrimmar -> Azshara 3900", from, { map = 1, x = 3900, y = -4200 }, "Horde" },
	}
end
local stormwind = mode == "stormwind"
if stormwind then
	cases = {
		{
			"SW Canals -> Dwarven District",
			{ map = 0, x = -8692, y = 694.1, z = 95 },
			{ map = 0, x = -8344.6, y = 681.9, z = 95 },
			"Alliance",
		},
	}
end
local eplEarly
-- Level ground within `reach` tiles of each spot, on the spots' maps: each tile's gate graph prices a crossing to the
-- facing side at the tile's width and to a side it meets at a corner at nothing.
package.path = "tests/?.lua;" .. package.path
local meshEnv, build = require("mesh_env"), require("mesh_build")
local TILE = 1600 / 3
local function ground(spots)
	local byMap = {}
	for _, spot in ipairs(spots) do
		local point, reach = spot[1], spot[2]
		local tiles = byMap[point.map] or {}
		byMap[point.map] = tiles
		local row, col = 31 - math.floor(point.x / TILE), 31 - math.floor(point.y / TILE)
		for r = row - reach, row + reach do
			for c = col - reach, col + reach do
				if not tiles[r * 100 + c] then
					local tile = build.tile(r, c)
					build.grid(tile, { x0 = 16, y0 = 16, n = 4, m = 4, s = 2000 })
					tiles[r * 100 + c] = tile
				end
			end
		end
	end
	for map, tiles in pairs(byMap) do
		build.gates(tiles)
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
end
for _, case in ipairs(cases) do
	local driver = assert(loadfile("tests/journey_driver.lua"))(root)
	local ns = driver.ns
	for _, file in ipairs({
		"Data/Routes.lua",
		"Data/Transports.lua",
		"Data/Taxi.lua",
		"Data/Portals.lua",
		"Data/Walks.lua",
		"Data/TownAreas.lua",
		"Data/Zones.lua",
		"Data/ZoneCells.lua",
		"Data/WalkZones.lua",
		"Routing/MeshTile.lua",
		"Routing/MeshGeometry.lua",
		"Routing/MeshPoly.lua",
		"Routing/MeshPortalDecode.lua",
		"Routing/MeshGraph.lua",
		"Routing/MeshFalls.lua",
		"Routing/MeshRecords.lua",
		"Routing/Mesh.lua",
		"Routing/MeshQueue.lua",
		"Routing/MeshCorridor.lua",
		"Routing/MeshWalk.lua",
		"Routing/MeshSight.lua",
		"Routing/MeshPath.lua",
		"Routing/Path.lua",
	}) do
		driver.load(file)
	end
	local fromName, toName = case[1]:match("^(.-) %-> (.+)$")
	local from, to = case[2], case[3]
	if type(from) == "number" then
		from, to = ns.TaxiNodes[from], ns.TaxiNodes[to]
		assert(from.name:find(fromName, 1, true), "wrong benchmark origin")
		assert(to.name:find(toName, 1, true), "wrong benchmark destination")
	end
	-- Level walking tiles around both ends, packed as the client loads them: each tile is inflated and decoded when a
	-- search first reads it, so the search times include that work.
	local loadStarted = os.clock()
	ns.MeshTile.inflate = meshEnv.inflate
	ShortestPathForeverMesh = nil
	-- Ground around both ends, every flight master and every dock, and a strip three tiles wide along the case's land
	-- walks: from end to end on one map, else its listed ones. The sea between stays open.
	local spots = { { from, 2 }, { to, 2 } }
	for _, node in pairs(ns.TaxiNodes) do
		spots[#spots + 1] = { node, 1 }
	end
	for _, dock in ipairs(ns.Docks) do
		spots[#spots + 1] = { dock.walk or dock, 1 }
	end
	for _, way in ipairs(case[5] or from.map == to.map and { { from, to } } or {}) do
		local a, b = way[1], way[2]
		local steps = math.ceil(math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2) / (TILE / 2))
		for i = 0, steps do
			local t = i / steps
			spots[#spots + 1] = { { map = a.map, x = a.x + (b.x - a.x) * t, y = a.y + (b.y - a.y) * t }, 1 }
		end
	end
	ground(spots)
	driver.env.ShortestPathForeverMesh = ShortestPathForeverMesh
	local loadMS = (os.clock() - loadStarted) * 1000
	ns.faction, ns.db.debug = case[4], true
	if stormwind then
		ns.teleports = {
			{ map = 0, x = -8867.8, y = 673.4, z = 97.9, spell = 8690, item = 6948, bind = true, cast = 10000 },
		}
		ns.teleportReady = { ns.NowMs() }
	end
	-- Level 15 with high zones avoided, the default: every walk is weighed by the zones on its way. In the client each
	-- zone the shipped cells do not cover is several C_Map calls, so the bench counts them.
	ns.db.avoidHighZones, ns.level = true, 15
	local lookups = 0
	ns.zoneAt = function(map, x, y)
		lookups = lookups + 1
		local best, size
		for id, zone in pairs(ns.Zones) do
			if zone.map == map and x >= zone.minX and x <= zone.maxX and y >= zone.minY and y <= zone.maxY then
				local area = (zone.maxX - zone.minX) * (zone.maxY - zone.minY)
				if not size or area < size then
					best, size = id, area
				end
			end
		end
		return best
	end
	ns.Print = function(message)
		error(message)
	end
	local jobs, queued, rounds, resets, plannerCPU, walkCPU = {}, {}, 0, 0, 0, 0
	local frames, worst = 0, 0
	local firstDraw, firstShape, usable
	local drawn = {}
	local draw = ns.SetJourneyRoute
	ns.SetJourneyRoute = function(g, r)
		if r and #r.legs > 0 then
			firstDraw = firstDraw or frames
		end
		local followed = ns.JourneyPlan()
		local first = followed and followed.legs[1]
		if usable == nil and first and (first.mode ~= "walk" or first.measured) then
			usable = frames
		end
		for _, leg in ipairs(r and r.legs or {}) do
			if leg.mode == "walk" then
				local key = table.concat({ leg.from.map, leg.from.x, leg.from.y, leg.to.x, leg.to.y }, ":")
				if drawn[key] and #ns.Planner.LegPoints(leg, ns.Routes) == 2 then
					resets = resets + 1
				end
				if leg.walkPoints and #leg.walkPoints > 2 then
					firstShape = firstShape or frames
				end
				if leg.measured and #leg.walkPoints > 2 then
					drawn[key] = true
				end
			end
		end
		draw(g, r)
	end
	local plan = ns.Planner.Plan
	ns.Planner.Plan = function(options, job)
		rounds = rounds + 1
		local started = os.clock()
		local planned = plan(options, job)
		plannerCPU = plannerCPU + (os.clock() - started) * 1000
		return planned
	end
	for _, method in ipairs({ "Find", "FindCost", "FindMany" }) do
		local find = ns.Path[method]
		ns.Path[method] = function(...)
			local job = find(...)
			job.method, job.where = method, { ... }
			jobs[#jobs + 1] = job
			return job
		end
	end
	-- Both queues run on the next frame: plain jobs, and walks, whose frames are the search time.
	ns.Path.after = function(fn)
		queued[#queued + 1] = fn
	end
	ns.Mesh.after = function(fn)
		queued[#queued + 1] = function()
			local started = os.clock()
			fn()
			walkCPU = walkCPU + (os.clock() - started) * 1000
		end
	end
	driver.begin(from, to)
	while #queued > 0 do
		local due = queued
		queued = {}
		frames = frames + 1
		local started = os.clock()
		for _, fn in ipairs(due) do
			fn()
		end
		driver.update(observer and 0 or 1 / 60)
		worst = math.max(worst, (os.clock() - started) * 1000)
		assert(frames < 20000, "journey did not settle")
	end
	local many, probes = 0, 0
	for _, job in ipairs(jobs) do
		if job.method == "FindCost" then
			probes = probes + 1
			if mode == "continent" then
				print(
					string.format(
						"  probe map %d (%.0f, %.0f) to (%.0f, %.0f): %.1f ms",
						job.where[1],
						job.where[2].x,
						job.where[2].y,
						job.where[3].x,
						job.where[3].y,
						job.cpu
					)
				)
			end
		end
		if job.method == "FindMany" then
			many = many + 1
			print(string.format("  FindMany map %d: %d targets", job.map, #job.targets))
		end
	end
	collectgarbage("collect")
	local residentKB = collectgarbage("count")
	local settling, round = ns.JourneyStatus()
	assert(not settling)
	assert(driver.shown(), "expected reachable journey")
	print(
		string.format(
			"%s: %d searches (%d many, %d probes), %d planner calls, %d settle rounds, %d frames, "
				.. "%.1f ms search, %.1f ms planner, %d straight resets, first drawn frame %s, "
				.. "first shaped walk frame %s, first followable frame %s, %.3f ms worst frame, "
				.. "%d client zone lookups, %.1f ms ground build, %.1f MB Lua heap after it",
			case[1],
			#jobs,
			many,
			probes,
			rounds,
			round,
			frames,
			walkCPU,
			plannerCPU,
			resets,
			tostring(firstDraw),
			tostring(firstShape),
			tostring(usable),
			worst,
			lookups,
			loadMS,
			residentKB / 1024
		)
	)
	-- These clicks are on isolated ground. Moving the goal replaces both endpoint searches once.
	local batches = mode == "orgrimmar" and 4 or stormwind and 3 or 2
	assert(many == batches, "expected endpoint batches")
	assert(round == 1 and rounds >= 2, "one completed proof")
	assert(resets == 0, "drawn walks cannot revert to straight lines")
	-- Hazards.Profile asks for the zone of each of the journey's own ends (at most four); every walk reads the cells.
	assert(lookups <= 4, lookups .. " zone lookups reach the client")
	if observer then
		observer(case[1], driver.shown(), ns.JourneyPlan())
	end
	if case[3] == 67 then
		eplEarly = usable ~= nil and usable <= 0.75 * frames
	end
	ns.ClearJourney()
end
assert(eplEarly ~= false, "Eastern Plaguelands must be followable before the proof settles")
