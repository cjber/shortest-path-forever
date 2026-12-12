-- A frozen timetable makes the bounded proof and a full endpoint search directly comparable.
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns = driver.ns
for _, file in ipairs({
	"Data/Routes.lua",
	"Data/Transports.lua",
	"Data/Taxi.lua",
	"Data/Portals.lua",
	"Data/Walks.lua",
	"Data/TownAreas.lua",
	"Routing/PathGrid.lua",
	"Routing/Path.lua",
	"Routing/PathJobs.lua",
}) do
	driver.load(file)
end
for _, map in ipairs({ 0, 1, 2991 }) do
	assert(loadfile("tools/load_nav.lua"))(map)
end
ns.NowMs = function()
	return 123456
end
-- Which of two near equal routes is shown follows where each search slice ends (#1630), so the slices end by a clock
-- that ticks per read: the same places on every host, however loaded.
local ticks = 0
ns.Path.clock = function()
	ticks = ticks + 0.002
	return ticks
end
local nextFrame, options
ns.Path.after = function(fn)
	nextFrame = fn
end
local plan = ns.Planner.Plan
-- The last plan as the journey asked for it, without the feasible-only and incumbent limits of the proof's own plans.
ns.Planner.Plan = function(o)
	options = {}
	for key, value in pairs(o) do
		options[key] = value
	end
	options.feasibleOnly, options.incumbent, options.incumbentPlan = nil, nil, nil
	return plan(o)
end
-- Record the sketch at publication time: the rough route gains walk points in place.
local published = {}
local start = ns.JourneySearch.Start
ns.JourneySearch.Start = function(point, route, state, listener)
	return start(point, route, state, function(planned, news)
		if (news == "route" or news == "rough") and planned then
			local sketched = false
			if news == "rough" then
				for _, leg in ipairs(planned.legs) do
					if leg.mode == "walk" and leg.walkPoints then
						sketched = true
						break
					end
				end
			end
			published[#published + 1] = {
				rough = news == "rough" and planned.rough,
				arrive = planned.arrive,
				provisional = planned.provisional,
				sketched = sketched,
				leg = planned.legs[1],
				legs = planned.legs,
			}
		end
		return listener(planned, news)
	end)
end
local seed = 23781
local function random(n)
	seed = seed * 16807 % 2147483647
	return seed % n + 1
end
local function drain()
	local frames = 0
	while nextFrame do
		local fn = nextFrame
		nextFrame = nil
		fn()
		frames = frames + 1
		assert(frames < 20000, "bounded search did not settle")
	end
	assert(not ns.JourneyStatus())
end
local function full(o)
	local places = ns.Planner.Places(o)
	local walks = {}
	for _, reverse in ipairs({ false, true }) do
		local point, targets = reverse and o.to or o.from, {}
		local mass = ns.Planner.Landmass(point, o.landmasses)
		for _, place in ipairs(places) do
			if place.map == point.map and ns.Planner.Landmass(place, o.landmasses) == mass then
				targets[#targets + 1] = place
			end
		end
		if not reverse and o.to.map == point.map and ns.Planner.Landmass(o.to, o.landmasses) == mass then
			targets[#targets + 1] = o.to
		end
		-- The same hazards as the journey's own searches: the other faction's towns are on every continent.
		local costs = ns.Path.FindManySync(point.map, point, targets, o.waterWalking, reverse, o.hazards)
		for i, target in ipairs(targets) do
			walks[#walks + 1] =
				{ from = reverse and target or point, to = reverse and point or target, cost = costs[i] }
		end
	end
	o.walks, o.exactMaps = walks, { [0] = true, [1] = true }
	return plan(o)
end
-- Theramore to Feralas (#1062): the goal's search settles the walk from Theramore's flight master before the start's
-- reaches Feralas. The route shown meanwhile walks there through that flight master, not by boat and back by air.
do
	local master = ns.TaxiNodes[32]
	ns.faction, ns.water, ns.speed, ns.known = "Alliance", false, 7, { [32] = true, [26] = true }
	driver.begin(
		{ map = 1, x = master.x + 40, y = master.y - 20, z = master.z },
		{ map = 1, x = -4450, y = -500, z = 0 }
	)
	drain()
	assert(#published >= 1)
	for _, route in ipairs(published) do
		for _, leg in ipairs(route.legs) do
			assert(leg.mode == "walk", "a route shown from Theramore to Feralas walks: " .. leg.mode)
		end
	end
	published = {}
	ns.ClearJourney()
	print("journey_optimal_spec: Theramore to Feralas shows walks only: ok")
end

local reachable, findCost = 0, ns.Path.FindCost
-- A probe that learns nothing and spends the whole probe budget: the endpoint searches must prove the route alone.
local function spent(map, from, to, callback, water)
	return findCost(map, from, to, function(_, _, job)
		job.cpu = math.huge
		callback(nil, "spent", job)
	end, water)
end
for i = 1, 30 do
	local map = i % 2
	ns.Path.FindCost = i % 3 ~= 0 and findCost or spent
	ns.faction, ns.water, ns.speed = i % 3 == 0 and "Horde" or "Alliance", i % 4 < 2, i % 3 == 0 and 14 or 7
	local points = {}
	for _, point in ipairs(ns.Planner.Places({ docks = ns.Docks, taxiNodes = ns.TaxiNodes, faction = ns.faction })) do
		if point.map == map then
			points[#points + 1] = point
		end
	end
	ns.known = {}
	if i % 3 == 0 then
		for id in pairs(ns.TaxiNodes) do
			ns.known[id] = true
		end
	end
	local a, b = points[random(#points)], points[random(#points)]
	while (a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 < 1000000 do
		b = points[random(#points)]
	end
	local from = { map = map, x = a.x + random(101) - 51, y = a.y + random(101) - 51 }
	local to = { map = map, x = b.x + random(101) - 51, y = b.y + random(101) - 51 }
	driver.begin(from, to)
	drain()
	local bounded, exact = driver.shown(), full(options)
	assert((bounded ~= nil) == (exact ~= nil), "reachability differs for pair " .. i)
	local offered = false
	local sketched = false
	for at, route in ipairs(published) do
		if route.rough then
			if at > 1 then
				assert(
					published[1].rough and not offered and not sketched and route.sketched,
					"only one sketch may update the rough route before a followable route"
				)
				sketched = true
			else
				assert(not route.sketched, "the rough estimate is drawn before the sketch")
			end
		elseif route.provisional then
			assert(not offered and (route.leg.mode == "walk" and route.leg.measured), "only one measured offer")
			offered = true
		else
			assert(at == #published, "the proved route is published last")
		end
	end
	local settled = ns.JourneyPlan()
	assert(not (settled and settled.provisional), "the proof settles the followed route")
	published = {}
	if bounded then
		reachable = reachable + 1
		assert(
			math.abs(bounded.arrive - exact.arrive) < 1e-5,
			string.format("pair %d map %d: bounded %.9f, full %.9f", i, map, bounded.arrive, exact.arrive)
		)
	end
	ns.ClearJourney()
end
assert(reachable >= 15, "the random sample needs enough reachable pairs")
print(
	string.format("journey_optimal_spec: 30 seeded EK/Kalimdor pairs, %d reachable, exact full-search costs", reachable)
)

ns.Path.FindCost = findCost

-- Reissuing a goal, or refreshing while stationary, must retain both settled costs and drawn points.
local many, batches = ns.Path.FindMany, {}
ns.Path.FindMany = function(...)
	local job = many(...)
	batches[#batches + 1] = job
	return job
end
ns.faction, ns.water, ns.speed, ns.known = "Alliance", false, 7, {}
local from, destination = ns.TaxiNodes[26], ns.TaxiNodes[39]
-- Floor.lua keeps the player's own cluster decoded, so a reuse asked in the frame can answer there.
ns.Path.Pin(from.map, { [ns.PathGrid.locate(ns.PathGrid.State(from.map), from.x, from.y)] = true })
driver.begin(from, destination)
drain()
local count = #batches
local points = driver.shown().legs[1].walkPoints
for _, batch in ipairs(batches) do
	assert(
		not batch.co and not batch.scratch and not batch.callback and not batch.progress,
		"a settled journey must release its endpoint frontiers and callbacks"
	)
end
assert(count == 2 and #points >= 2)
driver.begin(from, destination)
drain()
assert(#batches == count and driver.shown().legs[1].walkPoints[2] == points[2])
driver.update(60)
drain()
assert(#batches == count, "stationary refresh must reuse both searches")
local nearby = { map = from.map, x = from.x + 0.1, y = from.y, z = from.z }
assert(not ns.Path.ReuseMany(batches[1], nearby), "a moved source has different connector costs")
driver.begin(nearby, destination)
drain()
assert(#batches == count + 1 and not batches[#batches].reverse, "a sub-yard move invalidates only the start")
count = #batches
nearby.x = from.x + 30
driver.begin(nearby, destination)
drain()
assert(#batches == count + 1 and not batches[#batches].reverse, "movement invalidates only the start")
ns.water = true
driver.update(5)
drain()
assert(#batches == count + 3 and batches[#batches].waterWalking, "water mode invalidates both searches")
ns.ClearJourney()
driver.begin(nearby, destination)
drain()
assert(#batches == count + 5, "clearing a journey releases both endpoint caches")
ns.ClearJourney()
print("journey cache: repeated goal, stationary refresh, movement and water invalidation: ok")

-- Rounded baked walks may strengthen bounds at a fixed endpoint, including clicks with no height.
-- They must never replace its exact forward/reverse cost or change the proved optimum.
for _, pair in ipairs({ { 26, 39 }, { 26, 67 }, { 25, 22 }, { 6, 7 } }) do
	for _, water in ipairs({ false, true }) do
		ns.faction, ns.water = pair[1] == 25 and "Horde" or "Alliance", water
		driver.begin(ns.TaxiNodes[pair[1]], ns.TaxiNodes[pair[2]])
		drain()
		local bounded, exact = driver.shown(), full(options)
		assert(
			bounded and exact and math.abs(bounded.arrive - exact.arrive) < 1e-5,
			("baked endpoint bounds must preserve the full-search optimum: %d to %d, water %s, %s against %s"):format(
				pair[1],
				pair[2],
				tostring(water),
				tostring(bounded and bounded.arrive),
				tostring(exact and exact.arrive)
			)
		)
		ns.ClearJourney()
	end
end
print("baked endpoint bounds: four journeys, both water modes, exact full-search costs: ok")

ns.faction, ns.water, ns.speed, ns.known = "Horde", false, 7, {}
local notices, notice = {}, ns.Notice
ns.Notice = function(message)
	notices[#notices + 1] = message
end
ns.db.flightPathReminder = true
local undercity, sepulcher = ns.TaxiNodes[11], ns.TaxiNodes[10]
driver.begin(
	{ map = 0, x = undercity.x, y = undercity.y, z = undercity.z },
	{ map = 0, x = sepulcher.x + 30, y = sepulcher.y }
)
drain()
local unsynced = false
for _, row in ipairs((select(2, ns.JourneyInfo()))) do
	unsynced = unsynced or row.key == "no-flight-points-0"
end
assert(unsynced, "a walk kept as the same journey still says a flight would be quicker")
assert(
	#notices == 1 and notices[1]:find("Eastern Kingdoms", 1, true),
	"the notice says once that a flight would be quicker"
)
driver.update(5)
drain()
assert(#notices == 1, "a replan of the same journey does not repeat it")
ns.known = { [11] = true }
ns.ClearJourney()
driver.begin(
	{ map = 0, x = undercity.x, y = undercity.y, z = undercity.z },
	{ map = 0, x = sepulcher.x + 30, y = sepulcher.y }
)
drain()
assert(#notices == 1, "nothing is said once a flight point there is known")
ns.known = {}
ns.ClearJourney()
ns.db.flightPathReminder = false
driver.begin(
	{ map = 0, x = undercity.x, y = undercity.y, z = undercity.z },
	{ map = 0, x = sepulcher.x + 30, y = sepulcher.y }
)
drain()
assert(#notices == 1, "the new flight master reminder setting silences it")
ns.ClearJourney()
ns.Notice = notice
print("unknown flight: a kept walk keeps the proof that a flight would be quicker: ok")

-- The Deeprun Tram's instance has no world map, so a step there cannot fall back to a zone name.
local locate = ns.Locate
driver.env.UNKNOWN = "Unknown"
ns.Locate = function(point)
	return point.map ~= 369 and locate(point) or nil
end
ns.faction, ns.water, ns.speed, ns.known = "Alliance", false, 7, {}
driver.begin(ns.TaxiNodes[6], ns.TaxiNodes[2])
drain()
local modes = {}
for _, leg in ipairs(driver.shown().legs) do
	modes[leg.mode] = true
end
assert(modes.tram and modes.passage, "Ironforge to Stormwind should ride the Deeprun Tram")
for _, row in ipairs((select(2, ns.JourneyInfo()))) do
	assert(not row.text:find("Unknown", 1, true), "unnamed step: " .. row.text)
end
ns.ClearJourney()
ns.Locate = locate
-- Docks inside instances (the tram's stations) need a name and a pin on a mapped continent.
for id, dock in pairs(ns.Docks) do
	local mapped = { [0] = true, [1] = true, [2991] = true }
	assert(mapped[dock.map] or dock.name and dock.pin and mapped[dock.pin.map], "dock " .. id .. " has no place name")
end
print("tram journey: every step is named: ok")

-- Bound beside Gadgetzan's flight master, a ready hearth from Auberdine is the first step, and still the optimum.
do
	local arrow
	ns.PointGuideArrow = function(drawn)
		arrow = drawn
	end
	local gadgetzan = ns.TaxiNodes[39]
	driver.env.C_Item = {
		GetItemNameByID = function(id)
			return id == 6948 and "Hearthstone" or nil
		end,
		GetItemIconByID = function(id)
			return id == 6948 and 134414 or nil
		end,
	}
	ns.teleports = {
		{
			map = gadgetzan.map,
			x = gadgetzan.x + 20,
			y = gadgetzan.y,
			spell = 8690,
			item = 6948,
			cast = 10000,
			bind = true,
		},
	}
	ns.teleportReady = { 123456 }
	driver.begin(ns.TaxiNodes[26], gadgetzan)
	drain()
	local shown, exact = driver.shown(), full(options)
	assert(shown.legs[1].mode == "teleport" and math.abs(shown.arrive - exact.arrive) < 1e-5)
	ns.db.hearthMinimumSavings = 100000
	ns.TravelPolicyChanged()
	driver.update(0.2)
	drain()
	assert(driver.shown().legs[1].mode ~= "teleport", "a hearth below the minimum saving is rejected")
	ns.db.hearthMinimumSavings = 0
	ns.TravelPolicyChanged()
	driver.update(0.2)
	drain()
	local rows = select(2, ns.JourneyInfo())
	assert(rows[1].text:find("^1%. |T134414:0|t Use Hearthstone"), rows[1].text)
	-- An icon the client cannot give leaves the plain words.
	driver.env.C_Item.GetItemIconByID = function() end
	driver.env.C_Spell = {
		GetSpellTexture = function() end,
	}
	assert(select(2, ns.JourneyInfo())[1].text:find("^1%. Use Hearthstone"), "no icon, no gap")
	driver.env.C_Spell = nil
	-- Cast where you stand: no arrow or marker points across the world at the landing.
	assert(ns.IsJourneyGuided() and arrow == nil and driver.waypoint() == nil, "a teleport step points nowhere")
	-- Cast from anywhere: landing moves on to the next step.
	driver.move({ map = gadgetzan.map, x = gadgetzan.x + 20, y = gadgetzan.y, z = gadgetzan.z })
	driver.update(0.2)
	assert(select(4, ns.JourneyInfo()) == 2, "the hearth step is done on landing")
	assert(arrow, "the next step is guided again")
	ns.ClearJourney()
	-- An hour's cooldown loses to flying.
	ns.teleportReady = { 123456 + 3600000 }
	driver.begin(ns.TaxiNodes[26], gadgetzan)
	drain()
	assert(driver.shown().legs[1].mode ~= "teleport")
	ns.ClearJourney()
	-- A new bind point's walks are searched once; only a hearth that could win waits for them.
	local findMany, held = ns.Path.FindMany, nil
	ns.Path.FindMany = function(map, point, targets, callback, ...)
		if point == ns.teleports[1] then
			local water = ...
			held = function()
				callback(ns.Path.FindManySync(map, point, targets, water))
			end
			return { radius = 0 }
		end
		return findMany(map, point, targets, callback, ...) -- multi-value: the batch's job
	end
	ns.teleports[1] =
		{ map = gadgetzan.map, x = gadgetzan.x + 30, y = gadgetzan.y, spell = 8690, cast = 10000, bind = true }
	driver.begin(ns.TaxiNodes[26], gadgetzan)
	drain()
	assert(held and driver.shown().legs[1].mode ~= "teleport", "an hour's cooldown settles without the bind's walks")
	ns.ClearJourney()
	ns.teleportReady = { 123456 }
	driver.begin(ns.TaxiNodes[26], gadgetzan)
	while nextFrame do
		local fn = nextFrame
		nextFrame = nil
		fn()
	end
	assert(ns.JourneyStatus(), "a ready hearth waits for its bind point's walks")
	held()
	drain()
	assert(driver.shown().legs[1].mode == "teleport")
	ns.ClearJourney()
	-- Bound at Auberdine, a ready hearth waits on a 100 yd walk in Gadgetzan only while its walks on have not passed the
	-- 4 s that walk leaves after the 10 s cast: further on, the landing cannot win and the walk settles without its
	-- walks to every flight point on Kalimdor (#1154).
	local landing
	ns.Path.FindMany = function(map, point, targets, callback, water, reverse, progress, ...)
		if point == ns.teleports[1] then
			landing = { radius = 0, progress = progress }
			return landing
		end
		return findMany(map, point, targets, callback, water, reverse, progress, ...) -- multi-value: the batch's job
	end
	local auberdine = ns.TaxiNodes[26]
	ns.teleports[1] = { map = auberdine.map, x = auberdine.x, y = auberdine.y, spell = 8690, cast = 10000, bind = true }
	local near = { map = gadgetzan.map, x = gadgetzan.x - 100, y = gadgetzan.y, z = gadgetzan.z }
	driver.begin(near, gadgetzan)
	while nextFrame do
		local fn = nextFrame
		nextFrame = nil
		fn()
	end
	assert(landing and ns.JourneyStatus(), "a hearth that could still win waits for its bind point's walks")
	landing.radius = 200
	if landing.progress then
		landing.progress({}, nil, landing)
	end
	drain()
	assert(driver.shown().legs[1].mode == "walk", "the walk settles once the bind point's walks cannot beat it")
	ns.Path.FindMany = findMany
	ns.ClearJourney()
	ns.teleports, ns.teleportReady, driver.env.C_Item = nil, nil, nil
end
print("hearth journey: the first step, named by the game: ok")

-- Bound in Dolanaar, a hearth beats the walk in from 250 yd south of town. Walked in anyway to 59 yd from the goal, at
-- Teldrassil (56.3, 62.0), a 10 s cast no longer saves anything: the walk replaces it (#371).
do
	ns.faction, ns.water, ns.speed = "Alliance", false, 7
	local function Teldrassil(x, y)
		local zone = { minX = 8438, minY = -1277, maxX = 11831, maxY = 3815 }
		return { map = 1, x = zone.maxX - y * (zone.maxX - zone.minX), y = zone.maxY - x * (zone.maxY - zone.minY) }
	end
	local inn, here = Teldrassil(0.556, 0.598), Teldrassil(0.563, 0.62)
	local step = { map = 1, x = here.x + 59, y = here.y }
	ns.teleports = { { map = 1, x = inn.x, y = inn.y, spell = 8690, item = 6948, cast = 10000, bind = true } }
	ns.teleportReady = { 123456 }
	local outside = { map = 1, x = here.x - 250, y = here.y }
	driver.begin(outside, step)
	drain()
	assert(driver.shown().legs[1].mode == "teleport", "the hearth wins from outside town")
	for i = 1, 36 do
		driver.move({ map = 1, x = outside.x + (here.x - outside.x) * i / 36, y = here.y })
		driver.update(1)
		drain()
	end
	local shown = driver.shown()
	assert(shown.legs[1].mode == "walk" and #shown.legs == 1, "a 59 yd walk in the bind town needs no hearth")
	ns.ClearJourney()
	ns.teleports, ns.teleportReady = nil, nil
end
print("hearth journey: walked into the bind town, the walk replaces the hearth: ok")

-- Bound at Dolanaar's inn, a goal 60 yd past it and the player 20, 40 or 80 yd short: the walk there is a few seconds,
-- so a fresh plan never starts with the hearth, whatever its 10 s cast alone would say (#402).
do
	ns.faction, ns.water, ns.speed = "Alliance", false, 7
	local function Teldrassil(x, y)
		local zone = { minX = 8438, minY = -1277, maxX = 11831, maxY = 3815 }
		return { map = 1, x = zone.maxX - y * (zone.maxX - zone.minX), y = zone.maxY - x * (zone.maxY - zone.minY) }
	end
	local inn = Teldrassil(0.556, 0.598)
	local goal = { map = 1, x = inn.x + 60, y = inn.y }
	ns.teleports = { { map = 1, x = inn.x, y = inn.y, spell = 8690, item = 6948, cast = 10000, bind = true } }
	ns.teleportReady = { 123456 }
	for _, distance in ipairs({ 20, 40, 80 }) do
		driver.begin({ map = 1, x = inn.x - distance, y = inn.y }, goal)
		drain()
		local shown = driver.shown()
		assert(
			shown.legs[1].mode == "walk",
			string.format("a %d yd walk past the bind point needs no hearth", distance + 60)
		)
		ns.ClearJourney()
	end
	ns.teleports, ns.teleportReady = nil, nil
end
print("hearth journey: a short walk past the bind point needs no hearth: ok")

-- A half-hour walk gives way to boats that arrive within a tenth of its time; a clearly quicker walk does not.
ns.faction, ns.water, ns.speed, ns.known = "Alliance", false, 7, {}
local ironforge = { map = 0, x = -4918, y = -940, z = 502 }
local silverpine = { map = 0, x = 500, y = 1000 }
driver.begin(ironforge, silverpine)
drain()
local boats = {}
for _, leg in ipairs(driver.shown().legs) do
	boats[#boats + 1] = leg.mode == "boat" and leg.route or nil
end
assert(boats[1] == 11167 and not boats[2], "Ironforge to Silverpine takes the one boat")
ns.ClearJourney()
-- A flight master standing where the journey starts is no ride: the walk on from it is still the bare walk.
local master
for _, node in pairs(ns.TaxiNodes) do
	if node.map == 0 and (node.x - ironforge.x) ^ 2 + (node.y - ironforge.y) ^ 2 < 250000 then
		master = node
	end
end
driver.begin({ map = 0, x = master.x, y = master.y, z = master.z }, silverpine)
drain()
assert(#driver.shown().legs > 1, "a start on a flight master still sails")
ns.ClearJourney()
driver.begin(ironforge, { map = 0, x = -2600, y = -2400 })
drain()
local afoot = driver.shown()
assert(#afoot.legs == 1 and afoot.legs[1].mode == "walk" and afoot.arrive - 123456 > 450000)
ns.ClearJourney()
print("long walks: a ride nearly as quick replaces one; a quicker walk stays: ok")
