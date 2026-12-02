-- Drive the real Nearby panel on built walking tiles around Stormwind. Copy this file and services_panel_frames.lua to
-- main and run with --bench for a comparison without assertions. Add --reload to measure only a cold reload.
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns = driver.ns
for _, f in ipairs({
	"Data/Routes.lua",
	"Data/Transports.lua",
	"Data/Taxi.lua",
	"Data/Portals.lua",
	"Data/Walks.lua",
	"Data/TownAreas.lua",
	"Data/Heights.lua",
	"Routing/MeshTile.lua",
	"Data/IdleSpawns.lua",
	"Data/Services.lua",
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
	"Routing/MeshPath.lua",
	"Routing/Path.lua",
}) do
	driver.load(f)
end
-- Level ground over the nine tiles around Stormwind; the rows are the places on them.
package.path = "tests/?.lua;" .. package.path
local meshEnv, build = require("mesh_env"), require("mesh_build")
ns.MeshTile.inflate = meshEnv.inflate
local ROWS, COLS = { 47, 49 }, { 29, 31 }
local tiles = {}
for row = ROWS[1], ROWS[2] do
	for col = COLS[1], COLS[2] do
		local tile = build.tile(row, col)
		build.grid(tile, { x0 = 16, y0 = 16, n = 40, m = 40, s = 200 })
		tiles[row * 100 + col] = tile
	end
end
build.gates(tiles)
-- Each tile's gate graph: a gate to the facing side costs the tile's width run, to a side it meets at a corner nothing.
local edges = {}
for key, tile in pairs(tiles) do
	local list = {}
	for i, g in ipairs(tile.gates) do
		for j, h in ipairs(tile.gates) do
			if i ~= j then
				local across = math.floor(g.side / 2) == math.floor(h.side / 2)
				list[#list + 1] = { i - 1, j - 1, across and math.floor(8000 * 100 / (15 * 7)) or 0, 0 }
			end
		end
	end
	edges[key] = list
end
build.install(meshEnv, 0, tiles, edges)
driver.env.ShortestPathForeverMesh = ShortestPathForeverMesh
local function onMesh(x, y)
	local row, col = 31 - math.floor(x / ns.MeshTile.TILE), 31 - math.floor(y / ns.MeshTile.TILE)
	return row >= ROWS[1] and row <= ROWS[2] and col >= COLS[1] and col <= COLS[2]
end
driver.load("Core/APIInput.lua")
driver.load("Core/APIStops.lua")
driver.load("Core/API.lua")
driver.env._G = driver.env
local project = driver.env.C_Map.GetWorldPosFromMapPos
driver.env.C_Map.GetWorldPosFromMapPos = function(map, point)
	local _, world = project(map, point)
	return 0, world
end
driver.env.C_Timer = { After = function() end }
for _, f in ipairs({
	"UI/MenuModifier.lua",
	"UI/NearbyGroups.lua",
	"UI/NearbyQuestie.lua",
	"UI/NearbyEntrances.lua",
	"UI/NearbyRoles.lua",
	"UI/NearbyProfessions.lua",
	"UI/NearbyRank.lua",
	"UI/NearbyIndex.lua",
	"UI/Nearby.lua",
}) do
	driver.load(f)
end
local due = {}
ns.Path.after = function(fn, delay)
	if not delay then
		due[#due + 1] = fn
	end
end
-- Frames in which a walk ran a slice.
local walking = 0
ns.Mesh.after = function(fn)
	due[#due + 1] = function()
		walking = walking + 1
		fn()
	end
end
ns.faction, ns.water, ns.speed, ns.known = "Alliance", false, 7, {}
for id in pairs(ns.TaxiNodes) do
	ns.known[id] = true
end
ns.teleports, ns.teleportReady = {}, {}
driver.load("Routing/MeshFloor.lua")

local function ui(x, y)
	return 0.5 - y / 50000, 0.5 - x / 50000
end
local rows = {}
local function add(key, id, x, y)
	if not onMesh(x, y) then
		return
	end
	rows[key] = rows[key] or {}
	local p = { map = 1453, id = id, name = key .. id, world = { map = 0, x = x, y = y } }
	p.x, p.y = ui(x, y)
	table.insert(rows[key], p)
end
local spawns = ns.IdleSpawns[0]
for _, tbl in ipairs({ { "class", ns.ClassTrainers }, { "prof", ns.ProfessionTrainers } }) do
	for npc, what in pairs(tbl[2]) do
		local s = spawns[npc]
		if s then
			local x, y = s:match("^(%S+) (%S+)")
			add(tbl[1] .. tostring(what), npc, tonumber(x), tonumber(y))
		end
	end
end
for id, node in pairs(ns.TaxiNodes) do
	if node.map == 0 then
		add("flight", id, node.x, node.y)
	end
end

local function shortlist(list, at)
	table.sort(list, function(a, b)
		local da = (a.world.x - at.x) ^ 2 + (a.world.y - at.y) ^ 2
		local db = (b.world.x - at.x) ^ 2 + (b.world.y - at.y) ^ 2
		return da < db or da == db and a.id < b.id
	end)
	local out = {}
	for i = 1, math.min(5, #list) do
		out[i] = list[i]
	end
	return out
end

local frame, region, frames = assert(loadfile("tests/services_panel_frames.lua"))()
local env = driver.env
env.CreateFrame = frame
env.QuestMapFrame = frame("Frame")
env.QuestMapFrame.ContentsAnchor = frame("Frame")
env.EventUtil = {
	ContinueOnAddOnLoaded = function(_, attach)
		attach()
	end,
}
env.GetZoneText = function()
	return "Stormwind City"
end
env.GetSubZoneText = function()
	return "Trade District"
end
env.NORMAL_FONT_COLOR = { r = 1, g = 1, b = 1 }
local tab, tick, tickSeconds
env.ForeverCore = setmetatable({
	QuestLogTabs = {
		Register = function(_, spec)
			tab = spec
			return { Icon = region() }
		end,
		SetTabShown = function() end,
	},
}, { __index = env.ForeverCore })
env.C_Timer.NewTicker = function(seconds, callback)
	tick, tickSeconds = callback, seconds
	return { Cancel = function() end }
end
ns.Art = {
	Icon = function() end,
	Fit = function() end,
	RowArt = function() end,
	Band = function() end,
	CoverFrame = function() end,
}
ns.Init = function() end
ns.core = { SafeCall = function() end }
ns.TownServiceFilterable = function()
	return false
end
ns.FormatCountdown = tostring

local at
local services = ns.NearbyServices
services.Request = function() end
services.OnReady = function() end
services.State = function()
	return "ready"
end
services.PlayerWorld = function()
	return at
end
services.PlayerUi = function()
	local x, y = ui(at.x, at.y)
	return 1453, x, y
end
services.Goods = function() end
services.Detail = function(_, place)
	return place.name
end
local rowsInOrder = {}
for key in pairs(rows) do
	rowsInOrder[#rowsInOrder + 1] = key
end
table.sort(rowsInOrder)
local currentFrame, decided
services.Sections = function()
	-- Queue's final Refresh is called only when all rows decide. The initial and ticker refresh are outside a pump.
	if currentFrame > 0 then
		decided = currentFrame
	end
	local entries = {}
	for _, key in ipairs(rowsInOrder) do
		local group = { key = key, label = key, icon = "Banker", section = "trainers" }
		entries[#entries + 1] = { id = key, group = group, npc = shortlist(rows[key], at)[1] }
	end
	return { { section = "trainers", label = "Trainers", count = #entries, rows = entries } }
end
services.Shortlist = function(key, world, limit)
	assert(limit == 5)
	return shortlist(rows[key], world)
end

local jobs = {}
for _, method in ipairs({ "FindMany", "FindCost" }) do
	local find = ns.Path[method]
	ns.Path[method] = function(...)
		local job = find(...)
		jobs[#jobs + 1] = job
		return job
	end
end
local function pump()
	table.remove(due, 1)()
end
driver.load("UI/ServicesPanel.lua")

local origin = { map = 0, x = -8832.076, y = 595.038 }
local steps = {
	{ "reload", origin },
	{ "move 5 yd", { map = 0, x = origin.x + 5, y = origin.y } },
	{ "move 10 yd", { map = 0, x = origin.x + 15, y = origin.y } },
}
local bench, reloadOnly = arg[1] == "--bench", arg[2] == "--reload"
local passed, movementPassed = true, true
local function times()
	local shown = {}
	for _, row in ipairs(frames) do
		if row.Time and row:IsShown() then
			shown[row.id] = row.Time:GetText()
		end
	end
	return shown
end

print("Nearby                First  All fresh  Decided  Walk frames  CPU (s)  Tick (s)")
for index, step in ipairs(steps) do
	local before = times()
	at = step[2]
	driver.move(at)
	ns.Floor.Sample(0, at.x, at.y)
	while due[1] do
		pump()
	end
	jobs, currentFrame, decided = {}, 0, nil
	local start = os.clock()
	if index == 1 then
		tab.shown(true)
	else
		-- The move happened just after the preceding tick. Advance to the next movement check.
		tick()
	end
	local first, allShown, walkFrames = nil, nil, 0
	while currentFrame < 3000 do
		local shown = 0
		for key, value in pairs(times()) do
			if value ~= "" and value ~= before[key] then
				shown = shown + 1
			end
		end
		if shown > 0 then
			first = first or currentFrame
		end
		if shown == #rowsInOrder then
			allShown = allShown or currentFrame
		end
		if not due[1] then
			break
		end
		currentFrame = currentFrame + 1
		local walked = walking
		pump()
		if walking > walked then
			walkFrames = walkFrames + 1
		end
	end
	print(
		string.format(
			"%-20s %5s %10s %8s %12d %8.2f %9s",
			step[1],
			tostring(first),
			tostring(allShown),
			tostring(decided),
			walkFrames,
			os.clock() - start,
			index == 1 and "-" or tostring(tickSeconds)
		)
	)
	-- Frames are sliced by the path jobs' real-time budget, so how many it takes to show and decide every row is
	-- bound by the speed of the machine: like the journey bench budgets, both limits are checked only under
	-- SPF_BENCH_STRICT=1. Everywhere, every row shows a time before its cheapest NPC is decided.
	local strict = os.getenv("SPF_BENCH_STRICT") == "1"
	passed = passed
		and allShown ~= nil
		and allShown <= (strict and 10 or math.huge)
		and decided ~= nil
		and allShown <= decided
		and decided <= (strict and 400 or math.huge)
		and not due[1]
	if index > 1 then
		movementPassed = movementPassed and tickSeconds <= 1 and allShown ~= nil and allShown <= 60 and #jobs > 0
	end
	if reloadOnly then
		break
	end
end
tab.shown(false)
if not bench then
	assert(movementPassed, "movement must refresh every row within a one-second check and 60 path frames")
	assert(
		passed,
		"expected every row to show a time before it is decided (within 10 and 400 frames under SPF_BENCH_STRICT)"
	)
end
