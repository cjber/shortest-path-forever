-- Landmarks only estimate walks for an early offer. They are not lower bounds: endpoints snap to surfaces, so the
-- measured walk between endpoint and landmark can break the triangle inequality. Check the real wiring, selection
-- out to the full reach, and that every estimated cost the proof plans with is at or below the exact walk.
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
	"Routing/PlanBounds.lua",
	"Routing/Planner.lua",
	"Routing/PathGrid.lua",
	"Routing/Path.lua",
	"Routing/PathJobs.lua",
}) do
	driver.load(file)
end
for _, map in ipairs({ 0, 1, 2991 }) do
	assert(loadfile("tools/load_nav.lua"))(map, nil, driver.env, true)
end
local Path, Landmark, Context = ns.Path, ns.JourneySearch.Landmark, ns.PlanContext
ns.faction = "Alliance"
local places = ns.Planner.Places({
	docks = ns.Docks,
	taxiNodes = ns.TaxiNodes,
	portals = ns.Portals,
	faction = "Alliance",
	class = "HUNTER",
	raceID = 1,
})
local byKey, byMap = {}, {}
for _, place in ipairs(places) do
	place.key = place.kind .. place.id
	byKey[place.key] = place
	byMap[place.map] = byMap[place.map] or {}
	byMap[place.map][#byMap[place.map] + 1] = place
end

-- BakedFor keeps false in every direction, including a direct start -> goal walk.
do
	local previous = ns.Walks[999]
	ns.Walks[999] = { ["dockA dockB"] = { false, false, false, 100, 100, 100 } }
	local goalPoint = { map = 999, x = 0, y = 0 }
	local function point()
		return { map = 999, x = 0, y = 0 }
	end
	local reverse = { point = point(), reverse = true, landmark = { key = "dockB" } }
	assert(
		Landmark.BakedFor(reverse, { kind = "dock", id = "A" }, nil, nil, 1) == false,
		"a reverse goal walk with no baked way stays false"
	)
	local directStart = { point = point(), reverse = false, landmark = { key = "dockA" } }
	assert(
		Landmark.BakedFor(directStart, goalPoint, goalPoint, { landmark = { key = "dockB" } }, 1) == false,
		"a direct start to goal walk with no baked way stays false"
	)
	local start = { point = point(), reverse = false, landmark = { key = "dockB" } }
	assert(
		Landmark.BakedFor(start, { kind = "dock", id = "A" }, nil, nil, 1) == 100,
		"a start walk reads the forward baked direction"
	)
	ns.Walks[999] = previous
end

-- Selection finds the nearest fixed place on the endpoint's map and landmass within the full 500 yard reach.
local seed = 1816
local function random(n)
	seed = seed * 16807 % 2147483647
	return seed % n + 1
end
local selected = 0
for sample = 1, 160 do
	local map = sample % 2
	local source = byMap[map][random(#byMap[map])]
	local dx, dy = random(1001) - 501, random(1001) - 501
	local point = { map = map, x = source.x + dx, y = source.y + dy }
	local mass = Context.Landmass(point)
	local best, bestDistance
	for _, place in ipairs(byMap[map]) do
		if Context.Landmass(place) == mass then
			local distance = (place.x - point.x) ^ 2 + (place.y - point.y) ^ 2
			if distance <= 500 * 500 and (not best or distance < bestDistance) then
				best, bestDistance = place.key, distance
			end
		end
	end
	local landmark = Landmark.Select(point, places)
	if best then
		selected = selected + 1
		assert(landmark and landmark.key == best, "landmark selection missed the nearest place")
		assert(
			(landmark.point.x - point.x) ^ 2 + (landmark.point.y - point.y) ^ 2 <= 500 * 500,
			"selected landmark is outside the reach"
		)
	else
		assert(landmark == nil, "landmark selected with no place within reach")
	end
end
assert(selected > 40, "the reach sample needs places inside 500 yards")

-- Selection skips a nearer fixed place with no baked walks, such as an unbaked Hearthstone bind.
do
	local source = byKey.dock10
	local point = { map = source.map, x = source.x + 1, y = source.y + 1 }
	local unbaked = { kind = "teleport", id = 8690, map = source.map, x = point.x, y = point.y, z = source.z }
	local withUnbaked = { unbaked }
	for _, place in ipairs(byMap[source.map]) do
		withUnbaked[#withUnbaked + 1] = place
	end
	local landmark = Landmark.Select(point, withUnbaked)
	assert(landmark and landmark.key == source.key, "nearest place with baked walks was not selected")
end

-- Proof plans may only price unmeasured walks by bounds, never by a landmark estimate. The lift point beside
-- dock1017 and the Kalimdor slope beside dock1024 both showed estimates above the true walk on 46c3ead.
ns.NowMs = function()
	return 123456
end
local ticks = 0
ns.Path.clock = function()
	ticks = ticks + 0.1
	return ticks
end
local nextFrame
ns.Path.after = function(fn)
	nextFrame = fn
end
local lift = { map = 0, x = -6923.6, y = -1203.7, z = 194.265 }
ns.Floor = {
	Sample = function() end,
	Height = function(map, x, y)
		if map == lift.map and math.abs(x - lift.x) < 0.01 and math.abs(y - lift.y) < 0.01 then
			return lift.z
		end
	end,
	Band = function() end,
	Landing = function() end,
	Split = function()
		return false
	end,
}
local rawPlan = ns.Planner.Plan
local exactCache, violations, checked
local function PointKey(point)
	return string.format("%d:%.17g:%.17g:%s", point.map, point.x, point.y, tostring(point.z or ""))
end
local function WalkKey(from, to, options)
	return string.format(
		"%s>%s:%s:%s",
		PointKey(from),
		PointKey(to),
		tostring(options.waterCost),
		tostring(options.hazards and options.hazards.key or "")
	)
end
local function Record(label, walk, exact)
	checked = checked + 1
	if type(exact) == "number" and type(walk.cost) == "number" and walk.cost > exact + 1e-6 then
		violations[#violations + 1] =
			string.format("%s: estimated walk %.3f exceeds exact %.3f", label, walk.cost, exact)
	end
end
local function CheckPlan(options, label)
	if options.estimateOnly then
		return
	end
	local pending = {}
	for _, walk in ipairs(options.walks or {}) do
		if walk.estimated then
			local key = WalkKey(walk.from, walk.to, options)
			local exact = exactCache[key]
			if exact ~= nil then
				Record(label, walk, exact)
			else
				pending[#pending + 1] = {
					walk = walk,
					key = key,
					fromKey = PointKey(walk.from),
					toKey = PointKey(walk.to),
				}
			end
		end
	end
	local byFrom, fromOrder, rest = {}, {}, {}
	for _, item in ipairs(pending) do
		local group = byFrom[item.fromKey]
		if not group then
			group = { point = item.walk.from, items = {} }
			byFrom[item.fromKey], fromOrder[#fromOrder + 1] = group, group
		end
		group.items[#group.items + 1] = item
	end
	for _, group in ipairs(fromOrder) do
		if #group.items > 1 then
			local targets = {}
			for i, item in ipairs(group.items) do
				targets[i] = item.walk.to
			end
			local costs =
				Path.FindManySync(group.point.map, group.point, targets, options.waterCost, false, options.hazards)
			for i, item in ipairs(group.items) do
				local exact = costs[i]
				exactCache[item.key] = exact or false
				Record(label, item.walk, exact)
			end
		else
			rest[#rest + 1] = group.items[1]
		end
	end
	local byTo, toOrder = {}, {}
	for _, item in ipairs(rest) do
		local group = byTo[item.toKey]
		if not group then
			group = { point = item.walk.to, items = {} }
			byTo[item.toKey], toOrder[#toOrder + 1] = group, group
		end
		group.items[#group.items + 1] = item
	end
	for _, group in ipairs(toOrder) do
		if #group.items > 1 then
			local sources = {}
			for i, item in ipairs(group.items) do
				sources[i] = item.walk.from
			end
			local costs =
				Path.FindManySync(group.point.map, group.point, sources, options.waterCost, true, options.hazards)
			for i, item in ipairs(group.items) do
				local exact = costs[i]
				exactCache[item.key] = exact or false
				Record(label, item.walk, exact)
			end
		else
			local item = group.items[1]
			local costs = Path.FindManySync(
				item.walk.from.map,
				item.walk.from,
				{ item.walk.to },
				options.waterCost,
				false,
				options.hazards
			)
			local exact = costs[1]
			exactCache[item.key] = exact or false
			Record(label, item.walk, exact)
		end
	end
end
local currentLabel
ns.Planner.Plan = function(options, ...)
	if currentLabel then
		CheckPlan(options, currentLabel)
		if #violations > 0 then
			return nil
		end
	end
	return rawPlan(options, ...)
end
local function ProveWalk(label, from, goal)
	currentLabel = label
	violations, checked, exactCache = {}, 0, {}
	driver.begin(from, goal)
	local frames = 0
	while nextFrame and frames < 300 and #violations == 0 do
		local fn = nextFrame
		nextFrame = nil
		frames = frames + 1
		fn()
		driver.update(0.026)
	end
	assert(checked > 0, label .. ": no proof plan estimated a walk")
	assert(#violations == 0, table.concat(violations, "\n"))
	ns.ClearJourney()
	nextFrame = nil
	currentLabel = nil
end
ProveWalk("lift beside dock1017 to dock25", lift, byKey.dock25)
ProveWalk("slope beside dock1024 to dock10", { map = 1, x = -4846, y = -1961 }, byKey.dock10)
print(
	string.format(
		"journey_landmark_spec: %d selected landmarks within 500 yd, %d proof estimates checked below exact walks: ok",
		selected,
		checked
	)
)
