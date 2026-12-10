-- Real Journey + nav data, one pump per simulated client frame. Optional args: a baseline source directory, then
-- "continent", "ingame", "orgrimmar", "sched" or "stormwind" for cases kept out of the default set Speedpatrol times.
-- Each case runs once, lazily, measuring only the walk the player is on. With SPF_BENCH_ROUTES=1 it runs again through
-- Walks.eager, and the chosen routes must name the same legs. The metrics printed are the lazy run's.
local observer, root, mode = ...
if type(observer) ~= "function" then
	observer, root, mode = nil, arg[1] or ".", arg[2]
end
-- CI sets this so the eager route is checked; Speedpatrol times the one lazy pass.
local routes = os.getenv("SPF_BENCH_ROUTES") == "1"
-- The client this projects to, from the in-game timing of the Stormwind -> Lakeshire plan beside this bench under
-- luajit -joff: the rest of the game spent about 26 ms a frame, and the client's Lua ran the plan's 2.7 s here in
-- 14.2 s.
local GAME_FRAME, CLIENT_LUA = 26, 5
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
elseif mode == "ingame" then
	-- The in-game comparison's routes: its goals are map clicks, here at the world points they name.
	local trade = { map = 0, x = -8849, y = 647.9, z = 98 }
	cases = {
		{ "Stormwind -> Darkshire", trade, { map = 0, x = -10563, y = -1192 }, "Alliance" },
		{ "Stormwind -> Lakeshire", trade, { map = 0, x = -9226.6, y = -2267.2 }, "Alliance" },
		{ "Stormwind -> Sentinel Hill", trade, { map = 0, x = -10496.5, y = 1057 }, "Alliance" },
		{ "Trade District -> Dwarven District", trade, { map = 0, x = -8378.1, y = 628.1 }, "Alliance" },
		{
			"Darkshore -> Astranaar",
			{ map = 1, x = 6206.8, y = -156.2 },
			{ map = 1, x = 2751, y = -376.1 },
			"Alliance",
		},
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
package.path = "tests/?.lua;" .. package.path
local meshEnv = require("mesh_env")
-- SPF_BENCH_ENDS=1 reports how each case's end searches were priced: store hits and new spreads.
local endsReport = os.getenv("SPF_BENCH_ENDS") == "1"
-- The client holds the compressed terrain of the continent the player is on, loaded behind its loading screen; no
-- search changes it, so cases starting on one continent share one load. Search timings include inflation and decoding
-- as needed.
local loadMS, loadedMap

-- The chosen legs as a route signature: mode and both ends, which laziness must never change.
local function Signature(plan)
	local legs = {}
	for _, leg in ipairs(plan and plan.legs or {}) do
		legs[#legs + 1] = string.format(
			"%s|%d:%.17g:%.17g|%d:%.17g:%.17g",
			leg.mode,
			leg.from.map,
			leg.from.x,
			leg.from.y,
			leg.to.map,
			leg.to.x,
			leg.to.y
		)
	end
	return table.concat(legs, "\n")
end

-- One case with Walks.eager set or not: its route signature, and its client milliseconds to the shaped walk and to
-- settle.
local function run(case, eager, watch)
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
		"Routing/MeshCoarse.lua",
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
	if from.map ~= loadedMap then
		local loadStarted = os.clock()
		meshEnv.unpack(root, from.map)
		loadMS, loadedMap = (os.clock() - loadStarted) * 1000, from.map
	end
	ns.MeshTile.inflate = meshEnv.inflate
	driver.env.ShortestPathForeverMesh = ShortestPathForeverMesh
	ns.faction, ns.db.debug = case[4], true
	ns.JourneySearch.Walks.eager = eager or nil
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
	-- The client's frame: the slicers read a clock on which the rest of the game spends GAME_FRAME ms between pumps
	-- and Lua runs CLIENT_LUA times slower than here, so each slice gets the allowance and does the work it does in the
	-- client. A frame takes GAME_FRAME plus its scaled work; the client times sum those.
	local offset = 0
	local function clientClock()
		return offset + os.clock() * 1000 * CLIENT_LUA
	end
	ns.MeshTile.clock, ns.Path.clock = clientClock, clientClock
	local clientMS, clientShaped = 0, nil
	if endsReport then
		ns.MeshEnds.ResetStats()
	end
	driver.begin(from, to)
	while #queued > 0 do
		local due = queued
		queued = {}
		frames = frames + 1
		offset = offset + GAME_FRAME
		local started = os.clock()
		for _, fn in ipairs(due) do
			fn()
		end
		driver.update(watch and 0 or GAME_FRAME / 1000)
		local spent = (os.clock() - started) * 1000
		worst = math.max(worst, spent)
		clientMS = clientMS + GAME_FRAME + spent * CLIENT_LUA
		if firstShape and not clientShaped then
			clientShaped = clientMS
		end
		assert(frames < 200000, "journey did not settle")
	end
	local many, probes = 0, 0
	for _, job in ipairs(jobs) do
		if job.method == "FindCost" then
			probes = probes + 1
			if not eager then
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
			if not eager then
				print(string.format("  FindMany map %d: %d targets", job.map, #job.targets))
			end
		end
	end
	-- Where the walks' time went (/path phases): each phase's milliseconds and its longest unsplit stretch.
	local phases, Phase = {}, ns.MeshPhase
	for name, ms in pairs(Phase.ms) do
		phases[#phases + 1] = string.format("%s %.0f/%.1f", name, ms, Phase.most[name] or 0)
	end
	table.sort(phases)
	if not eager then
		print("  phases (ms/longest): " .. table.concat(phases, ", "))
	end
	collectgarbage("collect")
	local residentKB = collectgarbage("count")
	local settling, round = ns.JourneyStatus()
	assert(not settling)
	assert(driver.shown(), "expected reachable journey")
	if not eager then
		print(
			string.format(
				"%s: %d searches (%d many, %d probes), %d planner calls, %d settle rounds, %d frames, "
					.. "%.1f ms search, %.1f ms planner, %d straight resets, first drawn frame %s, "
					.. "first shaped walk frame %s, first followable frame %s, %.3f ms worst frame, "
					.. "%d client zone lookups, %.1f ms index load, %.1f MB Lua heap after it, "
					.. "client %.1f s to the shaped walk, %.1f s to settle",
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
				residentKB / 1024,
				(clientShaped or clientMS) / 1000,
				clientMS / 1000
			)
		)
	end
	if endsReport and not eager then
		local ends = ns.MeshEnds.stats
		print(string.format("  ends: %d store hits, %d new spreads", ends.hit, ends.miss))
	end
	-- These clicks are on isolated ground. Moving the goal replaces both endpoint searches once.
	local batches = mode == "orgrimmar" and 4 or stormwind and 3 or 2
	assert(many == batches, "expected endpoint batches")
	assert(round == 1 and rounds >= 2, "one completed proof")
	assert(resets == 0, "drawn walks cannot revert to straight lines")
	-- Hazards.Profile asks for the zone of each of the journey's own ends (at most four); every walk reads the cells.
	assert(lookups <= 4, lookups .. " zone lookups reach the client")
	local signature = Signature(ns.JourneyPlan())
	if watch then
		watch(case[1], driver.shown(), ns.JourneyPlan())
	end
	ns.ClearJourney()
	return signature, clientShaped or clientMS, clientMS
end

-- Every case's client seconds, summed for Speedpatrol's planner.client, from the lazy run.
local clientShapedTotal, clientTotal = 0, 0
for _, case in ipairs(cases) do
	local lazy, shaped, total = run(case, false, observer)
	if routes then
		local eager = run(case, true)
		assert(lazy == eager, "lazily measured route differs from the eager route: " .. case[1])
	end
	clientShapedTotal, clientTotal = clientShapedTotal + shaped, clientTotal + total
end
print(
	string.format('{"metrics": {"client_shaped_ms": %.0f, "client_settled_ms": %.0f}}', clientShapedTotal, clientTotal)
)
