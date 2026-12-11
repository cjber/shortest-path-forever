-- Real Journey + nav data, one pump per simulated client frame. Optional args: a baseline source directory, then
-- "continent", "ingame", "orgrimmar", "sched" or "stormwind" for cases kept out of the default set Speedpatrol times.
-- Each case runs once, lazily, measuring only the walk the player is on. With SPF_BENCH_ROUTES=1 it also runs through
-- Walks.eager and checks both plans against tests/fixtures/route_golden.lua. SPF_BENCH_RECORD=1 writes that file from
-- today's eager plans. The metrics printed are the lazy run's.
local observer, root, mode = ...
if type(observer) ~= "function" then
	observer, root, mode = nil, arg[1] or ".", arg[2]
end
-- CI sets this so every route is checked; Speedpatrol times the one lazy pass.
local routes = os.getenv("SPF_BENCH_ROUTES") == "1"
-- A deliberate route change re-records the golden; nothing checks the file it writes.
local record = os.getenv("SPF_BENCH_RECORD") == "1"
-- The client this projects to, from the in-game timing of the Stormwind -> Lakeshire plan beside this bench under
-- luajit -joff: the rest of the game spent about 26 ms a frame, and the client's Lua ran the plan's 2.7 s here in
-- 14.2 s.
local GAME_FRAME, CLIENT_LUA = 26, 5
local sets
do
	local trade = { map = 0, x = -8849, y = 647.9, z = 98 }
	local goldshire = { map = 0, x = -9459, y = 43 }
	local orgrimmar = { map = 1, x = 1630, y = -4420, z = 15 }
	sets = {
		{
			name = "default",
			edges = {
				["Auberdine -> Tanaris"] = 18,
				["Auberdine -> Eastern Plaguelands"] = 13,
				["Crossroads -> Thunder Bluff"] = 18,
				["Ironforge -> Menethil"] = 9,
			},
			cases = {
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
			},
		},
		{
			-- The in-game comparison's routes: its goals are map clicks, here at the world points they name.
			name = "ingame",
			edges = {
				["Stormwind -> Darkshire"] = 8,
				["Stormwind -> Lakeshire"] = 10,
				["Stormwind -> Sentinel Hill"] = 7,
				["Trade District -> Dwarven District"] = 2,
				["Darkshore -> Astranaar"] = 7,
			},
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
			},
		},
		{
			name = "sched",
			edges = {
				["Stormwind -> Sentinel Hill"] = 7,
				["Goldshire -> Darkshore"] = 7,
				["Goldshire -> Darkshire"] = 3,
			},
			cases = {
				{
					"Stormwind -> Sentinel Hill",
					trade,
					{ map = 0, x = -10628.89, y = 1036.68, z = 34.06 },
					"Alliance",
				},
				{ "Goldshire -> Darkshore", goldshire, { map = 1, x = 6341.38, y = 557.68, z = 16.29 }, "Alliance" },
				{
					"Goldshire -> Darkshire",
					goldshire,
					{ map = 0, x = -10515.46, y = -1261.65, z = 41.34 },
					"Alliance",
				},
			},
		},
		{
			-- A goal search over most of Kalimdor: the Auberdine boat stays a contender until about 13.5k yards (#1074).
			name = "continent",
			edges = { ["Stormwind -> Feralas"] = 11 },
			cases = {
				{
					"Stormwind -> Feralas",
					{ map = 0, x = -8849, y = 647.9, z = 98 },
					{ map = 1, x = -4450, y = 1350, z = 0 },
					"Alliance",
				},
			},
		},
		{
			-- Neither goal is ground the baked walking mesh can reach from Orgrimmar: the first snaps to a disconnected
			-- steep island, the second lies in a pocket with no floor. Kept for its batch count, out of the golden until
			-- the mesh joins them.
			name = "orgrimmar",
			golden = false,
			cases = {
				{ "Orgrimmar -> Azshara 2600", orgrimmar, { map = 1, x = 2600, y = -4300 }, "Horde" },
				{ "Orgrimmar -> Azshara 3900", orgrimmar, { map = 1, x = 3900, y = -4200 }, "Horde" },
			},
		},
		{
			name = "stormwind",
			stormwind = true,
			cases = {
				{
					"SW Canals -> Dwarven District",
					{ map = 0, x = -8692, y = 694.1, z = 95 },
					{ map = 0, x = -8344.6, y = 681.9, z = 95 },
					"Alliance",
				},
			},
		},
	}
end
local selected
for _, set in ipairs(sets) do
	if record or set.name == (mode or "default") then
		selected = selected or {}
		selected[#selected + 1] = set
	end
end
selected = selected or { sets[1] }
package.path = "tests/?.lua;" .. package.path
local meshEnv = require("mesh_env")
local hazardsFixture = assert(loadfile("tests/hazards_fixture.lua"))()
-- SPF_BENCH_ENDS=1 reports how each case's end searches were priced: store hits and new spreads.
local endsReport = os.getenv("SPF_BENCH_ENDS") == "1"
-- The client holds the compressed terrain of the continent the player is on, loaded behind its loading screen; no
-- search changes it, so cases starting on one continent share one load. Search timings include inflation and decoding
-- as needed.
local loadMS, loadedMap

-- A plan's identity: every leg's mode, ends and time, and the plan's time from now. The time from now uses the first
-- leg's departure and wait, because plan.arrive is on the client's clock.
local function Record(plan)
	local legs = {}
	for i, leg in ipairs(plan and plan.legs or {}) do
		assert(leg.arrive and leg.depart, string.format("leg %d %s has no time", i, tostring(leg.mode)))
		legs[#legs + 1] = {
			mode = leg.mode,
			from = { map = leg.from.map, x = leg.from.x, y = leg.from.y },
			to = { map = leg.to.map, x = leg.to.x, y = leg.to.y },
			cost = leg.duration or (leg.arrive - leg.depart),
		}
	end
	local first = plan and plan.legs[1]
	local now = first and first.depart - (first.wait or 0)
	return { total = plan and plan.arrive - now, legs = legs }
end

-- The first field two records disagree on, with both values. identityOnly compares the route laziness must keep:
-- leg count, modes and ends. Costs are the eager record's alone, because a lazy plan has not measured every walk.
local function Difference(want, got, identityOnly)
	if not identityOnly and want.total ~= got.total then
		return "total", want.total, got.total
	end
	if #want.legs ~= #got.legs then
		return "leg count", #want.legs, #got.legs
	end
	for i = 1, #want.legs do
		local a, b = want.legs[i], got.legs[i]
		if a.mode ~= b.mode then
			return string.format("leg %d mode", i), a.mode, b.mode
		end
		for _, side in ipairs({ "from", "to" }) do
			for _, field in ipairs({ "map", "x", "y" }) do
				if a[side][field] ~= b[side][field] then
					return string.format("leg %d %s %s", i, side, field), a[side][field], b[side][field]
				end
			end
		end
		if not identityOnly and a.cost ~= b.cost then
			return string.format("leg %d cost", i), a.cost, b.cost
		end
	end
end

local function Check(golden, plan, label, identityOnly)
	local got = Record(plan)
	local field, want, actual = Difference(golden, got, identityOnly)
	if field then
		error(
			string.format(
				"%s: %s differs: golden %s, plan %s",
				label,
				field,
				string.format("%.17g", want),
				string.format("%.17g", actual)
			),
			2
		)
	end
end

local function Number(value)
	return string.format("%.17g", value)
end

local function FormatRecord(recorded)
	local legs = {}
	for _, leg in ipairs(recorded.legs) do
		legs[#legs + 1] = string.format(
			'{ mode = "%s", from = { map = %d, x = %s, y = %s }, to = { map = %d, x = %s, y = %s }, cost = %s }',
			leg.mode,
			leg.from.map,
			Number(leg.from.x),
			Number(leg.from.y),
			leg.to.map,
			Number(leg.to.x),
			Number(leg.to.y),
			Number(leg.cost)
		)
	end
	return string.format("{ total = %s, legs = { %s } }", Number(recorded.total), table.concat(legs, ", "))
end

-- One case with Walks.eager set or not: its plan record, and its client milliseconds to the shaped walk and to settle.
-- hazard names the variant: nil is the bench's own profile, true is the profile tests/hazards_spec.lua plans with.
local function run(case, set, eager, watch, hazard)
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
		"Routing/MeshBatch.lua",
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
	if set.stormwind then
		ns.teleports = {
			{ map = 0, x = -8867.8, y = 673.4, z = 97.9, spell = 8690, item = 6948, bind = true, cast = 10000 },
		}
		ns.teleportReady = { ns.NowMs() }
	end
	-- Level 15 with high zones avoided, the default: every walk is weighed by the zones on its way. In the client each
	-- zone the shipped cells do not cover is several C_Map calls, so the bench counts them.
	ns.db.avoidHighZones, ns.level = true, 15
	if hazard then
		-- The synthetic strip tests/hazards_spec.lua plans with, at its own level and the case's side.
		local fixture = hazardsFixture.New(10, case[4])
		ns.Hazards.Profile = function(origin, goal)
			return fixture.Hazards.Profile(origin, goal)
		end
	end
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
		local planned, needed = plan(options, job)
		plannerCPU = plannerCPU + (os.clock() - started) * 1000
		return planned, needed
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
	local many, probes, measured = 0, 0, 0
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
			if job.costs and job.reason ~= "nodata" then
				for i = 1, #job.targets do
					if job.costs[i] ~= nil then
						measured = measured + 1
					end
				end
			end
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
	assert(driver.shown(), "expected reachable journey: " .. case[1])
	if not eager then
		print(
			string.format(
				"%s: %d searches (%d many, %d probes), %d planner calls, %d settle rounds, %d frames, "
					.. "%.1f ms search, %.1f ms planner, %d straight resets, first drawn frame %s, "
					.. "first shaped walk frame %s, first followable frame %s, %.3f ms worst frame, "
					.. "%d measured edges, %d client zone lookups, %.1f ms index load, %.1f MB Lua heap after it, "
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
				measured,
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
	-- The proof asks for only the walks its labels reach: pricing every endpoint target shows here.
	assert(resets == 0, "drawn walks cannot revert to straight lines")
	if not eager and not hazard and set.edges then
		local expected = assert(set.edges[case[1]], case[1] .. ": no expected walk count")
		assert(measured == expected, string.format("expected %d requested walks, measured %d", expected, measured))
	end
	local planned = ns.JourneyPlan()
	if watch then
		watch(case[1], driver.shown(), planned)
	end
	ns.ClearJourney()
	return planned, clientShaped or clientMS, clientMS
end

if record then
	local goldens = {}
	for _, set in ipairs(selected) do
		if set.golden ~= false then
			local started = os.clock()
			goldens[set.name] = {}
			for _, case in ipairs(set.cases) do
				local entry = {}
				for _, variant in ipairs({ "plain", "hazard" }) do
					entry[variant] = Record(run(case, set, true, nil, variant == "hazard"))
				end
				goldens[set.name][case[1]] = entry
			end
			print(string.format("recorded %s in %.1f s", set.name, os.clock() - started))
		end
	end
	local lines = {
		"-- Generated by SPF_BENCH_RECORD=1 tests/journey_bench.lua: the eager plan's legs and costs for every bench set,",
		"-- plain and with the profile tests/hazards_spec.lua plans with. Re-record after a deliberate route change.",
		"return {",
	}
	for _, set in ipairs(selected) do
		if set.golden ~= false then
			lines[#lines + 1] = string.format('\t["%s"] = {', set.name)
			for _, case in ipairs(set.cases) do
				lines[#lines + 1] = string.format('\t\t["%s"] = {', case[1])
				lines[#lines + 1] = "\t\t\tplain = " .. FormatRecord(goldens[set.name][case[1]].plain) .. ","
				lines[#lines + 1] = "\t\t\thazard = " .. FormatRecord(goldens[set.name][case[1]].hazard) .. ","
				lines[#lines + 1] = "\t\t},"
			end
			lines[#lines + 1] = "\t},"
		end
	end
	lines[#lines + 1] = "}"
	local file = assert(io.open("tests/fixtures/route_golden.lua", "w"))
	file:write(table.concat(lines, "\n"), "\n")
	file:close()
	os.exit(0)
end

-- Every case's client seconds, summed for Speedpatrol's planner.client, from the lazy run.
local clientShapedTotal, clientTotal = 0, 0
local golden = routes and assert(loadfile("tests/fixtures/route_golden.lua"))() or nil
for _, set in ipairs(selected) do
	for _, case in ipairs(set.cases) do
		if routes and set.golden ~= false then
			for _, variant in ipairs({ "plain", "hazard" }) do
				local label = set.name .. " / " .. case[1] .. " / " .. variant
				local entry = assert(golden[set.name], label .. ": no golden set")
				entry = assert(entry[case[1]], label .. ": no golden case")
				entry = assert(entry[variant], label .. ": no golden variant")
				local lazy, shaped, total =
					run(case, set, false, variant == "plain" and observer or nil, variant == "hazard")
				Check(entry, lazy, label .. " lazy", true)
				if variant == "plain" then
					clientShapedTotal, clientTotal = clientShapedTotal + shaped, clientTotal + total
				end
				local eager = run(case, set, true, nil, variant == "hazard")
				Check(entry, eager, label .. " eager")
			end
		else
			local _, shaped, total = run(case, set, false, observer, nil)
			clientShapedTotal, clientTotal = clientShapedTotal + shaped, clientTotal + total
		end
	end
end
print(
	string.format('{"metrics": {"client_shaped_ms": %.0f, "client_settled_ms": %.0f}}', clientShapedTotal, clientTotal)
)
