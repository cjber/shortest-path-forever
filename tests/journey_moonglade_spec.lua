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
local rawPlan, plans = ns.Planner.Plan, 0
local options
ns.Planner.Plan = function(o, ...)
	plans = plans + 1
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
local frames, usable = 0, nil
local setRoute = ns.SetJourneyRoute
ns.SetJourneyRoute = function(g, route)
	local followed = ns.JourneyPlan()
	local first = followed and followed.legs[1]
	if usable == nil and first and (first.mode ~= "walk" or first.measured) then
		usable = frames
	end
	return setRoute(g, route)
end
driver.begin({ map = 0, x = -9127.1, y = 421.1 }, { map = 1, x = 7799, y = -2397 })
while nextFrame do
	local fn = nextFrame
	nextFrame = nil
	frames = frames + 1
	fn()
	driver.update(0.026)
	assert(frames < 20000, "the journey did not settle")
end
assert(not ns.JourneyStatus(), "the proof did not settle")
local shown = driver.shown()
assert(shown and not shown.provisional, "the proof settles the offered route")
assert(usable and usable * 2 < frames, string.format("followable at frame %s, settled at %d", tostring(usable), frames))
assert(plans < 40, "the wide searches ran beside the goal walk's probe: " .. plans .. " plans")
assert(usable < 200, "the trip should be followable within 200 frames, got " .. tostring(usable))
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
		assert(
			leg[side].map == want[side].map
				and math.abs(leg[side].x - want[side].x) < 1e-4
				and math.abs(leg[side].y - want[side].y) < 1e-4,
			"leg " .. i .. " " .. side .. " differs"
		)
	end
	assert(math.abs((leg.arrive - leg.depart) - (want.arrive - want.depart)) < 1e-3, "leg " .. i .. " cost differs")
end
print(
	string.format(
		"journey_moonglade_spec: followable at frame %d of %d, final %d legs match the unrestricted plan: ok",
		usable,
		frames,
		#shown.legs
	)
)
