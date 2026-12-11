-- A saved route of 64 stops is validated a few stops to a frame, each frame inside the planner's budget, and the
-- journey starts once the last is valid.
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns, env = driver.ns, driver.env
for _, file in ipairs({
	"Data/Routes.lua",
	"Data/Transports.lua",
	"Data/Taxi.lua",
	"Data/Portals.lua",
	"Data/Walks.lua",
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
	"UI/Looks.lua",
	"Core/APIInput.lua",
	"Core/APIStops.lua",
	"Core/API.lua",
	"Journey/Itinerary.lua",
	"Journey/Resume.lua",
	"Journey/StopOrder.lua",
	"UI/JourneyStops.lua",
}) do
	driver.load(file)
end

local stops = {}
for i = 1, 64 do
	stops[i] = { map = 1, x = 0.4 + i / 1000, y = 0.5, title = "Stop " .. i }
end
ns.charDB = { journey = { stops = stops } }

-- Every projection of a stop onto the world costs a tenth of a frame's allowance, as validating one costs on a slow
-- client.
local now, spent = 0, 0
local FRAME = ns.Mesh.shown
local COST = FRAME / 10
ns.Path.clock = function()
	return now
end
local project = env.C_Map.GetWorldPosFromMapPos
env.C_Map.GetWorldPosFromMapPos = function(...)
	now, spent = now + COST, spent + COST
	return project(...)
end
local nextFrame
ns.Path.after = function(fn)
	nextFrame = fn
end

driver.fire("PLAYER_ENTERING_WORLD")
driver.update(2)
local worst, frames = 0, 0
while nextFrame and not ns.JourneyGoal() do
	local fn = nextFrame
	nextFrame, spent = nil, 0
	fn()
	worst, frames = math.max(worst, spent), frames + 1
	assert(frames < 1000, "the restore never finished")
end
assert(ns.JourneyGoal() and ns.JourneyGoal().label == "Stop 1", "the saved route starts")
assert(#ns.JourneyStopsEditor.Current().activeStops == 64, "all 64 stops are kept")
assert(frames > 1, "the stops are not all validated in one frame")
assert(worst <= FRAME + COST, "a frame validated " .. worst .. " ms of stops, over the " .. FRAME .. " ms allowance")
print("journey_stops_restore_budget_spec: ok", frames, "frames, worst", worst)
