local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns, env = driver.ns, driver.env
for _, file in ipairs({
	"Data/Routes.lua",
	"Data/Transports.lua",
	"Data/Taxi.lua",
	"Data/Portals.lua",
	"Data/Walks.lua",
	"Data/Zones.lua",
	"Data/ZoneCells.lua",
	"Data/TownAreas.lua",
	"Data/RoadCells.lua",
	"Data/RoadEdges.lua",
	"Routing/PathCeiling.lua",
	"Routing/PathGrid.lua",
	"Routing/Path.lua",
	"Routing/PathJobs.lua",
	"UI/Looks.lua",
	"Core/APIInput.lua",
	"Core/APIWalks.lua",
	"Core/APIStops.lua",
	"Core/API.lua",
	"Journey/Itinerary.lua",
}) do
	driver.load(file)
end
assert(loadfile("tools/load_nav.lua"))(1, ".", env, true)

-- The Barrens UiMapAssignment on Kalimdor. Use the ground height at the reported start on the walking map.
local function barrens(x, y)
	return 1612.4998779297 - y * 6756.2498779297, 2622.9165039062 - x * 10133.3330078124
end
local project = env.C_Map.GetWorldPosFromMapPos
env.C_Map.GetWorldPosFromMapPos = function(map, point)
	if map == 1413 then
		return 1, env.CreateVector2D(barrens(point.x, point.y))
	end
	return project(map, point)
end
ns.Floor = {
	Sample = function() end,
	Height = function()
		return 98
	end,
}
ns.faction, ns.level, ns.class, ns.className = "Horde", 26, "DRUID", "Druid"
ns.db.avoidHighZones, ns.db.useWaterWalking = false, true
ns.db.followRoads, ns.db.roadDetour = true, 25

local path, grid = ns.Path, ns.PathGrid
local clock, frame = 0, nil
path.clock = function()
	clock = clock + path.budget / 10
	return clock
end
path.after = function(fn, delay)
	if not delay then
		assert(not frame, "only one pump is due per frame")
		frame = fn
	end
end
local jobs = {}
for _, name in ipairs({ "Find", "FindMany", "FindCoarse" }) do
	local find = path[name]
	path[name] = function(...)
		local job = find(...)
		jobs[#jobs + 1] = job
		return job
	end
end

local x, y = barrens(0.455, 0.589)
local tx, ty = barrens(0.49, 0.771)
local straight = math.sqrt((tx - x) ^ 2 + (ty - y) ^ 2)
local st = grid.State(1)
-- Allow a three-tile-wide corridor with one extra tile at either end, for both search directions.
local workLimit = 2 * 3 * (math.ceil(straight / grid.TILE) + 2) * st.C ^ 2
driver.move({ map = 1, x = x, y = y, z = 98 })
local api = env.ShortestPathForever.API
assert(api.NavigateRoute("Polestar", { { map = 1413, x = 0.49, y = 0.771, kind = "objective" } }))
local frames = 0
while frame do
	local nextFrame = frame
	frame = nil
	nextFrame()
	driver.update(1 / 60)
	frames = frames + 1
	assert(frames < 20000, "Barrens journey did not settle")
end

local pending, rounds, reason = ns.JourneySearch.Status()
assert(pending == 0 and rounds == 1 and not reason, "Barrens journey should settle a single search")
local plan = assert(driver.shown(), "expected a Barrens journey")
assert(#plan.legs == 1 and not plan.provisional)
local leg = plan.legs[1]
assert(leg.mode == "walk" and leg.measured and #leg.walkPoints >= 2)
local work = 0
for _, job in ipairs(jobs) do
	work = work + (job.expansions or 0)
end
assert(work <= workLimit, ("Barrens journey expanded %d nodes, corridor budget %d"):format(work, workLimit))

-- The unweighted walk supplies the detour limit. Compare the drawn lines using the shipped road cells.
local plain, plainCost = path.FindSync(1, leg.from, leg.to, ns.PlanContext.SwimCost())
assert(leg.walkCost >= straight and leg.walkCost <= plainCost * 1.25, "the road walk fits the detour allowance")
local function roadShare(points)
	local length, field = 0, 0
	for i = 2, #points do
		local a, b = points[i - 1], points[i]
		local distance, off = grid.roadDistance(
			st,
			(a.x - st.x0) / st.cs,
			(a.y - st.y0) / st.cs,
			(b.x - st.x0) / st.cs,
			(b.y - st.y0) / st.cs
		)
		length, field = length + distance, field + off
	end
	return 1 - field / length
end
assert(roadShare(leg.walkPoints) > roadShare(plain), "the road walk spends more of its length on roads")
