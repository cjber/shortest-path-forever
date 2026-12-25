-- Real Journey + nav data, one pump per simulated 60 Hz frame. Optional args: a baseline source directory, then
-- "continent", "ingame", "orgrimmar", "sched" or "stormwind" for cases kept out of the default set Speedpatrol times.
-- SPF_BENCH_RECORD=1 writes tests/fixtures/route_golden.lua for the set this run selects (run each mode to record
-- them all); any other run against this tree checks its set against the golden, so a planner change that moves a route
-- fails the bench. A baseline root is not this tree's planner and is not checked.
local observer, root, mode = ...
if type(observer) ~= "function" then
	observer, root, mode = nil, arg[1] or ".", arg[2]
end
-- A deliberate route change re-records the golden; nothing checks the file it writes.
local record = os.getenv("SPF_BENCH_RECORD") == "1"
-- The in-game cases project to the client: the game spends GAME_FRAME ms between pumps and the client's Lua runs
-- CLIENT_LUA times slower than luajit -joff here (measured on Stormwind -> Lakeshire), so the slicers read a clock
-- scaled by that and each slice does the work it does in the game. A frame costs GAME_FRAME plus its scaled work.
local GAME_FRAME, CLIENT_LUA = 26, 5
local trade = { map = 0, x = -8849, y = 647.9, z = 98 }
local goldshire = { map = 0, x = -9459, y = 43 }
-- Each set outside the default one is kept out of Speedpatrol's timing: a mode names it.
local sets = {
	{
		name = "default",
		cases = {
			{ "Auberdine -> Tanaris", 26, 39, "Alliance" },
			{ "Auberdine -> Eastern Plaguelands", 26, 67, "Alliance" },
			{ "Crossroads -> Thunder Bluff", 25, 22, "Horde" },
			{ "Ironforge -> Menethil", 6, 7, "Alliance" },
		},
	},
	{
		-- A goal search over most of Kalimdor: the Auberdine boat stays a contender until about 13.5k yards (#1074).
		name = "continent",
		probe = true,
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
		-- The in-game comparison's routes: map clicks from the Trade District, here at the world points they name.
		name = "ingame",
		ingame = true,
		cases = {
			{ "Stormwind -> Lakeshire", trade, { map = 0, x = -9226.6, y = -2267.2 }, "Alliance" },
			{ "Stormwind -> Sentinel Hill", trade, { map = 0, x = -10496.5, y = 1057 }, "Alliance" },
			{ "Stormwind -> Darkshire", trade, { map = 0, x = -10563, y = -1192 }, "Alliance" },
		},
	},
	{
		-- A cross-continent goal beside a flight master: the landmark bounds rule out the other docks before the wide
		-- endpoint searches run, and the route follows while the long goal walk is proved.
		name = "moonglade",
		ingame = true,
		probe = true,
		cases = {
			{
				"Elwynn -> Moonglade",
				{ map = 0, x = -9127.1, y = 421.1 },
				{ map = 1, x = 7799, y = -2397 },
				"Alliance",
			},
		},
	},
	{
		name = "sched",
		cases = {
			{ "Stormwind -> Sentinel Hill", trade, { map = 0, x = -10628.89, y = 1036.68, z = 34.06 }, "Alliance" },
			{ "Goldshire -> Darkshore", goldshire, { map = 1, x = 6341.38, y = 557.68, z = 16.29 }, "Alliance" },
			{ "Goldshire -> Darkshire", goldshire, { map = 0, x = -10515.46, y = -1261.65, z = 41.34 }, "Alliance" },
		},
	},
	{
		name = "orgrimmar",
		batches = 4,
		cases = {
			{
				"Orgrimmar -> Azshara 2600",
				{ map = 1, x = 1630, y = -4420, z = 15 },
				{ map = 1, x = 2600, y = -4300 },
				"Horde",
			},
			{
				"Orgrimmar -> Azshara 3900",
				{ map = 1, x = 1630, y = -4420, z = 15 },
				{ map = 1, x = 3900, y = -4200 },
				"Horde",
			},
		},
	},
	{
		name = "stormwind",
		stormwind = true,
		batches = 3,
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
local selected
for _, set in ipairs(sets) do
	if set.name == (mode or "default") then
		selected = selected or {}
		selected[#selected + 1] = set
	end
end
assert(selected, "unknown bench set: " .. tostring(mode))
local eplEarly
local function run(case, set, watch)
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
		"Routing/PathGrid.lua",
		"Routing/Path.lua",
		"Routing/PathJobs.lua",
	}) do
		driver.load(file)
	end
	local loadStarted = os.clock()
	for _, map in ipairs({ 0, 1, 2991 }) do
		-- Packed, as the client loads them: each cluster is inflated and decoded when a search first reads it, so
		-- the search times include that work.
		assert(loadfile("tools/load_nav.lua"))(map, nil, driver.env, true)
	end
	local loadMS = (os.clock() - loadStarted) * 1000
	local fromName, toName = case[1]:match("^(.-) %-> (.+)$")
	local from, to = case[2], case[3]
	if type(from) == "number" then
		from, to = ns.TaxiNodes[from], ns.TaxiNodes[to]
		assert(from.name:find(fromName, 1, true), "wrong benchmark origin")
		assert(to.name:find(toName, 1, true), "wrong benchmark destination")
	end
	ns.faction, ns.db.debug = case[4], true
	if set.stormwind then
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
	local jobs, nextFrame, rounds, resets, plannerCPU = {}, nil, 0, 0, 0
	local frames, worst, worstMoving = 0, 0, 0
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
	for _, method in ipairs({ "Find", "FindCoarse", "FindMany" }) do
		local find = ns.Path[method]
		ns.Path[method] = function(...)
			local job = find(...)
			job.method = method
			jobs[#jobs + 1] = job
			return job
		end
	end
	ns.Path.after = function(fn)
		nextFrame = fn
	end
	local offset, clientMS, clientAt = 0, 0, {}
	-- A journey keeps the first route it shows unless another gains 30 s, so which of two near equal routes is shown
	-- depends on the order the searches finish in, and that follows where each slice ends. The golden sets run on a
	-- clock that ticks per read, so every host slices at the same places; the ingame set times real work on purpose.
	if not set.ingame then
		local ticks = 0
		ns.Path.clock = function()
			ticks = ticks + 0.002
			return ticks
		end
	end
	if set.ingame then
		ns.Path.clock = function()
			return offset + os.clock() * 1000 * CLIENT_LUA
		end
	end
	driver.begin(from, to)
	while nextFrame do
		local fn = nextFrame
		nextFrame = nil
		frames = frames + 1
		offset = offset + (set.ingame and GAME_FRAME or 0)
		local started = os.clock()
		fn()
		driver.update(watch and 0 or (set.ingame and GAME_FRAME or 1000 / 60) / 1000)
		local spent = (os.clock() - started) * 1000
		worst = math.max(worst, spent)
		if usable then
			worstMoving = math.max(worstMoving, spent)
		end
		clientMS = clientMS + GAME_FRAME + spent * CLIENT_LUA
		-- The golden sets keep the driver's one rate, as their clock keeps one speed.
		ns.framerate = set.ingame and 1000 / (GAME_FRAME + spent * CLIENT_LUA) or nil
		clientAt[frames] = clientMS
		assert(frames < 20000, "journey did not settle")
	end
	local cpu, many, probes, sketches = 0, 0, 0, 0
	for _, job in ipairs(jobs) do
		cpu = cpu + job.cpu
		if job.costOnly then
			probes = probes + 1
			if set.probe then
				print(
					string.format(
						"  probe map %d (%.0f, %.0f) to (%.0f, %.0f): %.1f ms, %d expansions",
						job.map,
						job.from.x,
						job.from.y,
						job.to.x,
						job.to.y,
						job.cpu,
						job.expansions or 0
					)
				)
			end
		elseif job.method == "FindCoarse" then
			sketches = sketches + 1
		end
		if job.method == "FindMany" then
			many = many + 1
			print(string.format("  FindMany map %d: %.1f ms, %d slices", job.map, job.cpu, job.frames))
		end
	end
	collectgarbage("collect")
	local residentKB = collectgarbage("count")
	local settling, round = ns.JourneyStatus()
	assert(not settling)
	assert(driver.shown(), "expected reachable journey: " .. case[1])
	print(
		string.format(
			"%s: %d searches (%d many, %d probes, %d sketches), %d planner calls, %d settle rounds, %d frames, "
				.. "%.1f ms search, %.1f ms planner, %d straight resets, first drawn frame %s, "
				.. "first shaped walk frame %s, first followable frame %s, %.3f ms worst frame, %.3f ms worst moving frame, "
				.. "%d client zone lookups, %.1f ms map load, %.1f MB Lua heap after it",
			case[1],
			#jobs,
			many,
			probes,
			sketches,
			rounds,
			round,
			frames,
			cpu,
			plannerCPU,
			resets,
			tostring(firstDraw),
			tostring(firstShape),
			tostring(usable),
			worst,
			worstMoving,
			lookups,
			loadMS,
			residentKB / 1024
		)
	)
	if set.ingame then
		local by = { FindMany = 0, probe = 0, walk = 0, FindCoarse = 0 }
		for _, job in ipairs(jobs) do
			local kind = job.costOnly and "probe" or job.method == "Find" and "walk" or job.method
			by[kind] = by[kind] + job.cpu
		end
		local function at(frame)
			return frame and clientAt[frame] / 1000 or 0 / 0
		end
		print(
			string.format(
				"  client seconds: %.1f to first drawn, %.1f to first shaped walk, %.1f to first followable, %.1f to settle; "
					.. "search ms by kind: many %.1f, probes %.1f, walks %.1f, coarse %.1f, planner %.1f",
				at(firstDraw),
				at(firstShape),
				at(usable),
				clientMS / 1000,
				by.FindMany,
				by.probe,
				by.walk,
				by.FindCoarse,
				plannerCPU * CLIENT_LUA
			)
		)
		if os.getenv("SPF_BENCH_STRICT") == "1" then
			assert(usable, case[1] .. ": no followable frame")
			local followable = at(usable)
			assert(followable < 3.5, string.format("%s: followable at %.2f client s, over 3.5", case[1], followable))
			assert(worstMoving < 3, string.format("%s: worst moving frame %.3f ms, over 3", case[1], worstMoving))
		end
	end
	-- These clicks are on isolated ground. Moving the goal replaces both endpoint searches once.
	assert(many == (set.batches or 2), "expected endpoint batches")
	assert(round == 1 and rounds >= 2, "one completed proof")
	assert(resets == 0, "drawn walks cannot revert to straight lines")
	-- Hazards.Profile asks for the zone of each of the journey's own ends (at most four); every walk reads the cells.
	assert(lookups <= 4, lookups .. " zone lookups reach the client")
	local planned = ns.JourneyPlan()
	if watch then
		watch(case[1], driver.shown(), planned)
	end
	if case[3] == 67 then
		eplEarly = usable ~= nil and usable <= 0.75 * frames
	end
	ns.ClearJourney()
	return planned
end

-- A route signature: each leg's mode, ends and whole-millisecond cost. No times or geometry, so replaying the same
-- plan writes the same golden; a planner change that picks another route changes a mode, an end or a cost.
local function Millis(value)
	return math.floor(value + 0.5)
end
local function Signature(plan)
	local legs = {}
	for _, leg in ipairs(plan and plan.legs or {}) do
		assert(leg.arrive and leg.depart, "leg has no times: " .. tostring(leg.mode))
		legs[#legs + 1] = {
			mode = leg.mode,
			from = { map = leg.from.map, x = leg.from.x, y = leg.from.y },
			to = { map = leg.to.map, x = leg.to.x, y = leg.to.y },
			cost = Millis(leg.arrive - leg.depart),
		}
	end
	return legs
end

-- Points are compared and written to a thousandth of a yard, so the file round-trips to the same signature.
local function Coord(value)
	return string.format("%.3f", value)
end
local function SamePoint(a, b)
	return a.map == b.map and Coord(a.x) == Coord(b.x) and Coord(a.y) == Coord(b.y)
end
local function Check(want, plan, label)
	local got = Signature(plan)
	if #want ~= #got then
		error(string.format("%s: golden has %d legs, the plan %d", label, #want, #got), 2)
	end
	for index, expected in ipairs(want) do
		local actual = got[index]
		if expected.mode ~= actual.mode then
			error(
				string.format("%s: leg %d mode differs: golden %s, plan %s", label, index, expected.mode, actual.mode),
				2
			)
		end
		for _, side in ipairs({ "from", "to" }) do
			if not SamePoint(expected[side], actual[side]) then
				error(
					string.format(
						"%s: leg %d %s differs: golden map %d (%.3f, %.3f), plan map %d (%.3f, %.3f)",
						label,
						index,
						side,
						expected[side].map,
						expected[side].x,
						expected[side].y,
						actual[side].map,
						actual[side].x,
						actual[side].y
					),
					2
				)
			end
		end
		if expected.cost ~= actual.cost then
			error(
				string.format(
					"%s: leg %d cost differs: golden %d ms, plan %d ms",
					label,
					index,
					expected.cost,
					actual.cost
				),
				2
			)
		end
	end
end

local function FormatPoint(point)
	return string.format("{ map = %d, x = %.3f, y = %.3f }", point.map, point.x, point.y)
end
local function FormatLeg(leg)
	return string.format(
		"\t\t\t{\n\t\t\t\tmode = %q,\n\t\t\t\tfrom = %s,\n\t\t\t\tto = %s,\n\t\t\t\tcost = %d,\n\t\t\t},",
		leg.mode,
		FormatPoint(leg.from),
		FormatPoint(leg.to),
		leg.cost
	)
end

if record then
	-- The other sets stay: each mode records its own set, so a route change in one does not need every bench to run.
	local existing = loadfile("tests/fixtures/route_golden.lua")
	local goldens = existing and existing() or {}
	for _, set in ipairs(selected) do
		local started = os.clock()
		goldens[set.name] = {}
		for _, case in ipairs(set.cases) do
			goldens[set.name][case[1]] = Signature(run(case, set, nil))
		end
		print(string.format("recorded %s in %.1f s", set.name, os.clock() - started))
	end
	local lines = {
		"-- Generated by SPF_BENCH_RECORD=1 tests/journey_bench.lua: every bench set and case as the planned route's",
		"-- legs, their ends and whole-millisecond costs. Re-record after a deliberate route change.",
		"return {",
	}
	for _, set in ipairs(sets) do
		local records = goldens[set.name]
		if records then
			lines[#lines + 1] = string.format('\t["%s"] = {', set.name)
			for _, case in ipairs(set.cases) do
				local legs = records[case[1]]
				if legs then
					lines[#lines + 1] = string.format('\t\t["%s"] = {', case[1])
					for _, leg in ipairs(legs) do
						lines[#lines + 1] = FormatLeg(leg)
					end
					lines[#lines + 1] = "\t\t},"
				end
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

-- A baseline root is another source tree, so its routes are not this tree's golden.
local golden = root == "." and assert(loadfile("tests/fixtures/route_golden.lua"))() or nil
for _, set in ipairs(selected) do
	for _, case in ipairs(set.cases) do
		local planned = run(case, set, observer)
		if golden then
			local wanted = assert(golden[set.name], set.name .. ": no golden set")
			wanted = assert(wanted[case[1]], set.name .. " / " .. case[1] .. ": no golden case")
			Check(wanted, planned, set.name .. " / " .. case[1])
		end
	end
end
assert(eplEarly ~= false, "Eastern Plaguelands must be followable before the proof settles")
