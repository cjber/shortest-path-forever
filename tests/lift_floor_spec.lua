-- A journey from a lift's landing starts on the floor you walked in on (#1472): the client gives no height there, so
-- without it the walking search starts on whichever floor is cheapest and no lift leg is planned. The landings and
-- planner are the shipped ones; the walks run on built mesh tiles, the top and the bottom of each lift a floor of its
-- own over the landing with no way between them on foot.
package.path = "tests/?.lua;" .. package.path
local mesh, build = require("mesh_env"), require("mesh_build")
local walking = mesh.load()
local shipped = { Docks = {}, Routes = {} }
assert(loadfile("Data/Transports.lua"))("ShortestPathForever", shipped)

-- Two floors over each lift's landing, 40 yd a side, at its top and bottom landings' heights.
local Q, SIDE = 75, 8 -- the quad side in steps (5 yd), quads a side
for map, lifts in pairs({ [0] = { { 1009, 1010 } }, [1] = { { 1005, 1006 } } }) do
	local tiles = {}
	for _, ends in ipairs(lifts) do
		local top, bottom = shipped.Docks[ends[1]], shipped.Docks[ends[2]]
		local row, col = walking.MeshTile.At(top.x, top.y)
		local key = row * build.ROW + col
		assert(not tiles[key], "one lift a tile")
		local tile = build.tile(row, col)
		tiles[key] = tile
		-- Heights are stored over the tile's base (in 1/256 yd), which sits under its lowest floor.
		local base = math.floor(math.min(top.z, bottom.z)) - 1
		tile.zbase = base * 256
		local x0, y0 = build.world(row, col, 0, 0)
		local function origin(local0)
			return math.max(16, math.min(16 + 2000 - SIDE * Q, math.floor(local0 - SIDE * Q / 2)))
		end
		local ox, oy = origin((top.x - x0) * 15), origin((top.y - y0) * 15)
		for _, z in ipairs({ top.z, bottom.z }) do
			build.grid(tile, {
				x0 = ox,
				y0 = oy,
				n = SIDE,
				m = SIDE,
				s = Q,
				z = function()
					return z - base
				end,
			})
		end
	end
	build.gates(tiles)
	build.install(mesh, map, tiles)
end

local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns = driver.ns
ns.faction = "Horde"
ns.DockTitle = function(id)
	return ns.Docks[id].site .. ", " .. ns.Docks[id].name
end
local walkedIn
ns.Floor = {
	Band = function() end,
	Sample = function() end,
	Height = function() end,
	Split = function()
		return false
	end,
	Landing = function()
		return true, walkedIn
	end,
}

local function walkCost(from, to)
	local w = walking.Mesh.Walk(from.map, from, to)
	return w and w.length or false
end

local function check(here, there)
	local docks = { [here] = shipped.Docks[here], [there] = shipped.Docks[there] }
	ns.Docks, ns.Routes, ns.Portals, ns.TaxiPaths = docks, {}, {}, {}
	for id, route in pairs(shipped.Routes) do
		if docks[route.stops[1].dock] then
			ns.Routes[id] = route
		end
	end
	local at, goal = docks[here], docks[there]
	walkedIn = at.z
	driver.move({ map = at.map, x = at.x, y = at.y })
	local from = assert(ns.JourneySearch.Here())
	local to = { map = goal.map, x = goal.x, y = goal.y, z = goal.z }
	local options = ns.PlanContext.Options(from, to)
	options.walks = {}
	for _, walk in ipairs({
		{ from, to },
		{ from, at },
		{ from, goal },
		{ at, to },
		{ goal, to },
		{ at, goal },
		{ goal, at },
	}) do
		options.walks[#options.walks + 1] = { from = walk[1], to = walk[2], cost = walkCost(walk[1], walk[2]) }
	end
	local lifts = {}
	for _, leg in ipairs(assert(ns.Planner.Plan(options)).legs) do
		if leg.mode == "lift" then
			lifts[#lifts + 1] = leg
		end
	end
	local name = at.site .. " from " .. at.name
	assert(#lifts == 1, name .. ": one lift leg, got " .. #lifts)
	assert(lifts[1].to.id == there, name .. ": the lift goes to the other floor")
	local step = ns.LegStep(lifts[1])
	assert(step:find(goal.site .. ", " .. goal.name, 1, true), name .. ": the step names the floor: " .. step)
end

-- Data/Transports.lua: Thunder Bluff's west lift, then the Undercity's, each from the top and the bottom.
for _, ends in ipairs({ { 1005, 1006 }, { 1009, 1010 } }) do
	check(ends[1], ends[2])
	check(ends[2], ends[1])
end
print("lift floor: a start at either landing of both lifts plans one lift leg to the other floor")
