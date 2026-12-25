-- A landmark's baked walk bounds the endpoint's own walk only when the measured walk between endpoint and landmark
-- is kept in the direction the bound uses, and a heightless endpoint on more than one surface takes no landmark.
-- Check every seeded pair on maps 0 and 1, both walking directions, swim and water walking, with and without a
-- hazard profile against the exact endpoint batch search.
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns = driver.ns
for _, file in ipairs({
	"Data/Routes.lua",
	"Data/Transports.lua",
	"Data/Taxi.lua",
	"Data/Portals.lua",
	"Data/Walks.lua",
	"Data/Zones.lua",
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
local Path, Landmark = ns.Path, ns.JourneySearch.Landmark
ns.faction = "Alliance"
local places = ns.Planner.Places({
	docks = ns.Docks,
	taxiNodes = ns.TaxiNodes,
	portals = ns.Portals,
	faction = "Alliance",
	class = "HUNTER",
	raceID = 1,
})
local byMap = {}
for _, place in ipairs(places) do
	place.key = place.kind .. place.id
	byMap[place.map] = byMap[place.map] or {}
	byMap[place.map][#byMap[place.map] + 1] = place
end
local seed = 1816
local function random(n)
	seed = seed * 16807 % 2147483647
	return seed % n + 1
end
local hot = {
	key = "hot",
	roads = false,
	Point = function(_, x)
		return x > 0 and 2 or 1
	end,
	Charged = function(_, _, _, maxX)
		return maxX > 0
	end,
	Near = function()
		return false
	end,
	Chord = function()
		return 1
	end,
	ConnectorWalk = function()
		return false
	end,
}
local waters = { ns.Planner.FOOT_SWIM, 1 }
local hazards = { false, hot }
local pairsChecked, comparisons, skipped, largest, largestAt = 0, 0, 0, -math.huge, nil
local function check(label, bound, exact)
	if type(exact) ~= "number" then
		return
	end
	comparisons = comparisons + 1
	local violation = bound - exact
	if violation > largest then
		largest, largestAt = violation, label
	end
	assert(
		violation <= 1e-6,
		string.format("%s: landmark bound %.9f exceeds exact %.9f by %.9f", label, bound, exact, violation)
	)
end
for sample = 1, 40 do
	local map = sample % 2
	local list = byMap[map]
	local source, target
	for _ = 1, 200 do
		source = list[random(#list)]
		target = list[random(#list)]
		local dx, dy = target.x - source.x, target.y - source.y
		if
			source.key ~= target.key
			and ns.Planner.Landmass(source, ns.Landmasses or {}) == ns.Planner.Landmass(target, ns.Landmasses or {})
			and dx * dx + dy * dy >= 10000
			and dx * dx + dy * dy <= 9000000
			and type(Landmark.Baked(map, source.key, target.key, ns.Planner.FOOT_SWIM)) == "number"
		then
			break
		end
		target = nil
	end
	if source and target then
		local point = { map = map, x = source.x + random(21) - 11, y = source.y + random(21) - 11 }
		-- Decode the endpoint's cluster so its surface count is known, exactly as the search's batches do before marking.
		Path.FindManySync(map, point, { source }, waters[1], false, nil)
		local surfaces = point.z and 1 or Path.SurfaceCount(map, point)
		local landmark = surfaces == 1 and Landmark.Select(point, places) or nil
		if not landmark then
			skipped = skipped + 1
		else
			pairsChecked = pairsChecked + 1
			for _, water in ipairs(waters) do
				for _, active in ipairs(hazards) do
					local hz = active or nil
					for _, reverse in ipairs({ false, true }) do
						local exact, measured, baked, bound
						if reverse then
							-- Goal batch: cost(target -> point), the walk point -> landmark, baked target -> landmark.
							exact = Path.FindManySync(map, point, { target }, water, true, hz)[1]
							measured = Path.FindManySync(map, point, { landmark.point }, water, false, hz)[1]
							baked = Landmark.Baked(map, target.key, landmark.key, water)
						else
							-- Start batch: cost(point -> target), the walk landmark -> point, baked landmark -> target.
							exact = Path.FindManySync(map, point, { target }, water, false, hz)[1]
							measured = Path.FindManySync(map, landmark.point, { point }, water, false, hz)[1]
							baked = Landmark.Baked(map, landmark.key, target.key, water)
						end
						bound = Landmark.Bound(baked, measured)
						local label = string.format(
							"map %d %s->%s %s water %s hazards %s",
							map,
							source.key,
							target.key,
							reverse and "goal" or "start",
							tostring(water),
							active and "on" or "off"
						)
						check(label, bound, exact)
					end
				end
			end
		end
	end
end
-- A baked pair with no way one way and a number the other stays false in both batch directions.
local previous = ns.Walks[999]
ns.Walks[999] = { ["dockA dockB"] = { false, false, false, 100, 100, 100 } }
local oneWay = {
	{ point = { map = 999, x = 0, y = 0 }, reverse = true, landmark = { key = "dockB" } },
}
assert(
	Landmark.BakedFor(oneWay[1], { kind = "dock", id = "A" }, nil, nil, 1) == false,
	"a reverse goal walk with no baked way stays false"
)
local directGoal = { map = 999, x = 0, y = 0 }
local directStart = {
	point = { map = 999, x = 0, y = 0 },
	reverse = false,
	landmark = { key = "dockA" },
}
assert(
	Landmark.BakedFor(directStart, directGoal, directGoal, { landmark = { key = "dockB" } }, 1) == false,
	"a direct start to goal walk with no baked way stays false"
)
ns.Walks[999] = previous
assert(
	pairsChecked >= 8 and comparisons >= 32 and skipped > 0,
	"the sample needs measured landmarks, skipped multi-surface points and exact bounds"
)
print(
	string.format(
		"journey_landmark_spec: %d pairs, %d bounds against exact FindManySync, %d multi-surface points skipped, "
			.. "largest bound minus exact %.9f (%s): ok",
		pairsChecked,
		comparisons,
		skipped,
		largest,
		tostring(largestAt)
	)
)
