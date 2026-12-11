-- A ride that gives no shorter walk into a high-level zone must not win by dodging the zone's charge (#1300, #1414),
-- and a walk out of another high-level zone is charged like the one from a neighbour that is not (#1432). Real
-- Journey and the world mesh pack.
local FILES = {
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
}
package.path = "tests/?.lua;" .. package.path
local meshEnv = require("mesh_env")

-- The journey a character plans from `from` to `to`: its legs, once the search settles.
---@param case {faction: string, level: number, from: table, to: table, hearth: table?}
local function journey(case)
	local driver = assert(loadfile("tests/journey_driver.lua"))()
	local ns = driver.ns
	for _, file in ipairs(FILES) do
		driver.load(file)
	end
	-- the world pack (Data/MeshIndex.lua and its Mesh/ blocks), with tiles decoded on demand
	meshEnv.unpack(".")
	ns.MeshTile.inflate = meshEnv.inflate
	ns.faction, ns.level, ns.db.avoidHighZones = case.faction, case.level, true
	ns.known = {}
	for id in pairs(ns.TaxiNodes) do
		ns.known[id] = true
	end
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
	if case.hearth then
		ns.teleports = {
			{
				map = case.hearth.map,
				x = case.hearth.x,
				y = case.hearth.y,
				z = case.hearth.z,
				spell = 8690,
				item = 6948,
				bind = true,
				cast = 10000,
			},
		}
		ns.teleportReady = { ns.NowMs() }
	end
	local nextFrame
	ns.Path.after = function(fn)
		nextFrame = fn
	end
	driver.begin(case.from, case.to)
	local frames = 0
	while nextFrame do
		local fn = nextFrame
		nextFrame = nil
		frames = frames + 1
		fn()
		driver.update(1 / 60)
		assert(frames < 20000, "journey did not settle")
	end
	local plan = driver.shown()
	assert(plan, "a reachable journey")
	local modes = {}
	for _, leg in ipairs(plan.legs) do
		modes[#modes + 1] = leg.mode
	end
	local result = { plan = plan, modes = table.concat(modes, ">"), ns = ns }
	ns.ClearJourney()
	return result
end

-- World yards of a zone map's percentage point: x runs north, y west.
local function at(zone, px, py)
	local ns = assert(loadfile("tests/journey_driver.lua"))().ns
	assert(loadfile("Data/Zones.lua"))(nil, ns)
	local box = ns.Zones[zone]
	return {
		map = box.map,
		x = box.maxX - py / 100 * (box.maxX - box.minX),
		y = box.maxY - px / 100 * (box.maxY - box.minY),
	}
end

local ASHENVALE, FELWOOD = 1440, 1448
local orgrimmar = { map = 1, x = 1630, y = -4420, z = 15 }
local post = { map = 1, x = 2302.39, y = -2524.55, z = 104.4 }
local sanctuary = at(FELWOOD, 51.2, 82.0)

-- #1300: the post stands on the walk's own side of the zone; leaving by air and back arrives where it began.
for _, hearth in ipairs({ orgrimmar, false }) do
	local walked = journey({ faction = "Horde", level = 36, from = post, to = sanctuary, hearth = hearth or nil })
	assert(
		walked.modes == "walk",
		"walk north from the post, not " .. walked.modes .. (hearth and " (Hearthstone ready)" or "")
	)
end
local road = at(ASHENVALE, 76.0, 62.0)
for _, hearth in ipairs({ orgrimmar, false }) do
	local walked = journey({ faction = "Horde", level = 36, from = road, to = sanctuary, hearth = hearth or nil })
	assert(
		walked.modes == "walk",
		"walk from the road, not " .. walked.modes .. (hearth and " (Hearthstone ready)" or "")
	)
end
print("journey_goal_zone_ride_spec: no ride out and back into a high-level zone: ok")
