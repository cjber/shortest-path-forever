-- Elwynn Forest to Moonglade is followable from its first measured walk while the long goal walk is still being
-- proved, and the proof settles on the same legs, modes and exact costs as an unrestricted plan.
local driver = assert(loadfile("tests/journey_driver.lua"))()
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
for _, map in ipairs({ 0, 1, 2991 }) do
	assert(loadfile("tools/load_nav.lua"))(map, nil, driver.env, true)
end
ns.NowMs = function()
	return 123456
end
-- Each clock read costs enough that the short first probe alone spends the probe budget, as on a slow client.
local ticks = 0
ns.Path.clock = function()
	ticks = ticks + 0.1
	return ticks
end
local nextFrame
ns.Path.after = function(fn)
	nextFrame = fn
end
-- What one plan of this trip costs a slow client, over what its own clock reads add.
local PLAN_MS = 20
local rawPlan, plans = ns.Planner.Plan, 0
local options
ns.Planner.Plan = function(o, ...)
	plans = plans + 1
	ticks = ticks + PLAN_MS
	options = {}
	for key, value in pairs(o) do
		options[key] = value
	end
	options.feasibleOnly, options.incumbent, options.incumbentPlan = nil, nil, nil
	return rawPlan(o, ...)
end
ns.faction, ns.db.avoidHighZones, ns.level = "Alliance", true, 15
ns.zoneAt = function(map, x, y)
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
		local costs = ns.Path.FindManySync(point.map, point, targets, o.waterCost, reverse, o.hazards)
		for i, target in ipairs(targets) do
			walks[#walks + 1] = {
				from = reverse and target or point,
				to = reverse and point or target,
				cost = costs[i],
			}
		end
	end
	o.walks, o.exactMaps = walks, { [0] = true, [1] = true }
	return rawPlan(o)
end
local frames, usable, offered = 0, nil, nil
local setRoute = ns.SetJourneyRoute
ns.SetJourneyRoute = function(g, route)
	local followed = ns.JourneyPlan()
	local first = followed and followed.legs[1]
	if usable == nil and first and (first.mode ~= "walk" or first.measured) then
		usable = frames
		offered = {
			offerOnly = followed.offerOnly,
			provisional = followed.provisional,
			first = first,
			totalEstimated = ns.JourneyEstimated and ns.JourneyEstimated(followed.legs, 1),
		}
		for _, leg in ipairs(followed.legs) do
			if leg.mode == "walk" and not leg.measured then
				offered.walk = leg
				offered.walkEstimated = leg.estimated
				offered.walkTime = ns.LegTime(leg)
			end
		end
	end
	return setRoute(g, route)
end
local from = { map = 0, x = -9127.1, y = 421.1 }
local goal = { map = 1, x = 7799, y = -2397 }
driver.begin(from, goal)
while nextFrame do
	local fn = nextFrame
	nextFrame = nil
	frames = frames + 1
	fn()
	driver.update(0.026)
	assert(frames < 20000, "the journey did not settle")
end
assert(not ns.JourneyStatus(), "the proof did not settle")
-- A plan with no new cost waits for the search to earn it, however little each of a slow client's slices covers.
assert(
	plans * PLAN_MS < ns.Path.work.cpu / 4,
	string.format("%d plans took %d of %.0f ms", plans, plans * PLAN_MS, ns.Path.work.cpu)
)
local shown = driver.shown()
assert(shown and not shown.provisional, "the proof settles the offered route")
assert(usable and usable * 2 < frames, string.format("followable at frame %s, settled at %d", tostring(usable), frames))
assert(usable < 200, "the trip should be followable within 200 frames, got " .. tostring(usable))
local function SamePoint(a, b)
	return a.map == b.map and math.abs(a.x - b.x) < 1e-4 and math.abs(a.y - b.y) < 1e-4
end
assert(ns.JourneyEstimated({ { mode = "flight", estimated = true } }, 1) == false, "a flight does not mark the total")
assert(ns.JourneyEstimated({ { mode = "boat", estimated = true } }, 1) == false, "a boat does not mark the total")
assert(ns.JourneyEstimated({ { mode = "walk", estimated = true } }, 1) == true, "an estimated walk marks the total")
assert(offered and offered.offerOnly and offered.provisional, "the first route is the marked provisional estimate")
local offeredFirst, settledFirst = offered.first, shown.legs[1]
assert(
	offeredFirst.mode == settledFirst.mode
		and SamePoint(offeredFirst.from, settledFirst.from)
		and SamePoint(offeredFirst.to, settledFirst.to),
	"the offered first walk is the settled plan's first walk"
)
assert(offered.walk, "the offer holds a later walk unmeasured")
assert(offered.walkEstimated, "an offer's later walk is marked estimated")
assert(offered.totalEstimated, "the offer total is estimated")
assert((offered.walkTime or ""):find("about", 1, true), "an estimated walk step is marked about")
local exact = full(options)
assert(exact and math.abs(shown.arrive - exact.arrive) < 1e-4, "final arrival differs from the unrestricted plan")
assert(#shown.legs == #exact.legs, "final legs differ from the unrestricted plan")
for i, leg in ipairs(shown.legs) do
	local want = exact.legs[i]
	assert(
		leg.mode == want.mode,
		"leg " .. i .. " mode differs: " .. tostring(leg.mode) .. " vs " .. tostring(want.mode)
	)
	for _, side in ipairs({ "from", "to" }) do
		assert(SamePoint(leg[side], want[side]), "leg " .. i .. " " .. side .. " differs")
	end
	assert(math.abs((leg.arrive - leg.depart) - (want.arrive - want.depart)) < 1e-3, "leg " .. i .. " cost differs")
end
local settledFirstWalk = shown.legs[1].yards
local settledLastWalk = shown.legs[#shown.legs].yards
ns.ClearJourney()

-- A companion portal policy change cancels the search while its offer is followed. When the proof keeps that
-- offer, its held-back walk must still be measured and start from the settled yards, not the old estimate.
local Walks = ns.JourneySearch.Walks
local Continue = Walks.Continue
local continued = {}
Walks.Continue = function(plan)
	local leg = plan.legs[#plan.legs]
	local before = { yards = leg.yards, walkCost = leg.walkCost, measured = leg.measured }
	local result = Continue(plan)
	continued[#continued + 1] = {
		beforeYards = before.yards,
		beforeWalkCost = before.walkCost,
		beforeMeasured = before.measured,
		yards = leg.yards,
		walkCost = leg.walkCost,
		measured = leg.measured,
		points = #(leg.walkPoints or {}),
	}
	return result
end
local portals = ns.PortalProviders
local providers = {}
local frames2, poked = 0, false
driver.begin(from, goal)
while nextFrame do
	local fn = nextFrame
	nextFrame = nil
	frames2 = frames2 + 1
	fn()
	driver.update(0.026)
	local followed = ns.JourneyPlan()
	if not poked and followed and followed.provisional and followed.offerOnly then
		poked = true
		ns.PortalProviders = {
			Snapshot = function()
				return providers
			end,
		}
		ns.JourneySearch.Replan(nil, nil, false, false)
	end
	assert(frames2 < 30000, "the replanned journey did not settle")
end
assert(poked and nextFrame == nil and not ns.JourneyStatus(), "the replanned journey settled")
local replanned = driver.shown()
assert(replanned and math.abs(replanned.legs[1].yards - settledFirstWalk) < 1e-4, "the first walk changed")
local lastLeg = replanned.legs[#replanned.legs]
assert(lastLeg.measured and #lastLeg.walkPoints > 2, "the held-back walk stayed an unmeasured line")
assert(math.abs(lastLeg.yards - settledLastWalk) < 1e-4, "the held-back walk keeps settled yards")
assert(#continued > 0, "Continue ran for the kept offer")
local atContinue = continued[#continued]
assert(
	not atContinue.beforeMeasured and math.abs((atContinue.beforeWalkCost or -1) - settledLastWalk) < 2,
	"Retime set the held-back walk's walkCost to the settled yards: " .. tostring(atContinue.beforeWalkCost)
)
assert(
	math.abs((atContinue.walkCost or -1) - settledLastWalk) < 2,
	"the held-back walk started from the settled yards, not the estimate: " .. tostring(atContinue.walkCost)
)
Walks.Continue = Continue
ns.PortalProviders = portals
ns.ClearJourney()
print(
	string.format(
		"journey_moonglade_spec: followable at frame %d of %d, offered first walk matches, final %d legs match, "
			.. "held-back walk continues after a replan: ok",
		usable,
		frames,
		#shown.legs
	)
)
