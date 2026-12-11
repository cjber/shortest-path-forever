-- The planner's lazy walk costs assume a target costs the same whichever FindMany batch measured it. S1 asks for one
-- edge at a time, so the batch a target joins depends on the search order instead of the old fixed list. This prices
-- every target of every endpoint batch the default and ingame bench cases measure, once inside the batch holding all
-- of them and once in a batch holding only that target, with a fresh end store each time. The two must agree bit for
-- bit: the end store and its seeding, the far and long-range classifications and the drawn walk all have to be the
-- same work for one target as for many.
package.path = "tests/?.lua;" .. package.path
local meshEnv = require("mesh_env")
local root = "."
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
-- The mesh queue driven by hand: one unlimited frame runs every job to its end.
local queued = {}
ns.Mesh.after = function(fn)
	queued[#queued + 1] = fn
end
ns.Mesh.limit = math.huge
local function drain()
	while #queued > 0 do
		local due = queued
		queued = {}
		for _, fn in ipairs(due) do
			fn()
		end
	end
end

local trade = { map = 0, x = -8849, y = 647.9, z = 98 }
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
		name = "ingame",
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
}

local loadedMap
local function hasData(point)
	return ns.Mesh.Has(point.map)
end

-- One batch's settled costs, with a batch that holds exactly `targets`.
local function measure(map, from, targets, reverse, store, role, targetRole, water, hazards)
	local costs = {}
	ns.Mesh.FindMany(map, from, targets, water, reverse, hazards, function(i, cost)
		costs[i] = cost
	end, function()
		return false
	end, store, role, targetRole)
	drain()
	return costs
end

local checked = 0
for _, set in ipairs(sets) do
	for _, case in ipairs(set.cases) do
		local fromName, toName = case[1]:match("^(.-) %-> (.+)$")
		local from, to = case[2], case[3]
		if type(from) == "number" then
			from, to = ns.TaxiNodes[from], ns.TaxiNodes[to]
			assert(from.name:find(fromName, 1, true), case[1] .. ": wrong origin")
			assert(to.name:find(toName, 1, true), case[1] .. ": wrong destination")
		end
		if from.map ~= loadedMap then
			meshEnv.unpack(root, from.map)
			loadedMap = from.map
		end
		driver.env.ShortestPathForeverMesh = ShortestPathForeverMesh
		ns.MeshTile.inflate = meshEnv.inflate
		ns.faction, ns.db.debug = case[4], true
		ns.db.avoidHighZones, ns.level = true, 15
		driver.move(from)
		-- What the search plans from: where you stand without a known floor, and the clicked destination.
		local here = { map = from.map, x = from.x, y = from.y }
		local goal = { map = to.map, x = to.x, y = to.y, z = to.z }
		local options = ns.PlanContext.Options(here, goal, "normal")
		local places = ns.PlanContext.Places(options.teleports, options.partyPortals, "normal")
		local scope = {
			goal = goal,
			places = places,
			faction = options.faction,
			teleports = options.teleports,
			partyPortals = options.partyPortals,
			portals = options.portals,
			policy = "normal",
			water = false,
			hazardKey = nil,
		}
		local water = ns.JourneyWaterWalking()
		local hazards = ns.Hazards.Profile(here, goal, here, nil)
		local batches = {
			{ batch = ns.JourneyBatches.Create(scope, nil, here, false), role = "start", targetRole = "goal" },
			{ batch = ns.JourneyBatches.Create(scope, nil, goal, true), role = "goal", targetRole = nil },
		}
		for _, entry in ipairs(batches) do
			local batch = entry.batch
			if hasData(batch.point) then
				local shared = measure(
					batch.point.map,
					batch.point,
					batch.targets,
					batch.reverse,
					ns.MeshEnds.Store(),
					entry.role,
					entry.targetRole,
					water,
					hazards
				)
				for i, target in ipairs(batch.targets) do
					checked = checked + 1
					local alone = measure(
						batch.point.map,
						batch.point,
						{ target },
						batch.reverse,
						ns.MeshEnds.Store(),
						entry.role,
						entry.targetRole,
						water,
						hazards
					)
					assert(
						alone[1] == shared[i],
						string.format(
							"%s / %s / %s target %d (%.1f, %.1f): full batch %s, alone %s",
							set.name,
							case[1],
							entry.role,
							i,
							target.x,
							target.y,
							tostring(shared[i]),
							tostring(alone[1])
						)
					)
				end
			end
		end
	end
end
assert(checked > 0, "no target was measured")
print(string.format("walk edge cost ok: %d targets price the same alone as in their batch", checked))
