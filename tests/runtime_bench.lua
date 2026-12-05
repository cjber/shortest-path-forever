-- Run from the source tree being measured; the harness only supplies offline UI stubs.
-- luajit -joff /path/to/tests/runtime_bench.lua <scenario> [gc]
local dir = arg[0]:match("^(.*)/") or "tests"
local source = ""
for _, part in ipairs({ "ui_client.lua", "ui_client_apis.lua", "ui_map.lua" }) do
	local file = assert(io.open(dir .. "/" .. part))
	source = source .. file:read("*a")
	file:close()
end
local driver = assert(loadstring(source .. [[
ns.Path = actualPath
ns.db.debug = false
WorldMapFrame.shown = false
local queued, displayed, ticks, usable = {}, nil, 0, nil
local plannerStats = { calls = 0, cpu = 0, worst = 0, kb = 0 }
local plan = ns.Planner.Plan
ns.Planner.Plan = function(options)
 local before, started = collectgarbage("count"), os.clock()
 local result = plan(options)
 local elapsed = (os.clock() - started) * 1000
 plannerStats.calls = plannerStats.calls + 1
 plannerStats.cpu, plannerStats.worst = plannerStats.cpu + elapsed, math.max(plannerStats.worst, elapsed)
 plannerStats.kb = plannerStats.kb + collectgarbage("count") - before
 return result
end
local miniEnabled = true
-- Both queues run on the next frame: plain jobs and walks.
actualPath.after = function(fn) queued[#queued + 1] = fn end
ns.Mesh.after = actualPath.after
local draw = ns.SetJourneyRoute
ns.SetJourneyRoute = function(g, r)
 displayed = r
 local first = r and r.legs[1]
 if usable == nil and first and (first.mode ~= "walk" or first.measured) then usable = ticks end
 draw(g, r)
end
return {
 ns = ns,
 stats = plannerStats,
 usable = function() return usable end,
 move = function(point) posX, posY, posMap = point.x, point.y, point.map end,
 wake = function() fireEvent("PLAYER_ENTERING_WORLD") end,
 moving = function() moving = true fireEvent("PLAYER_STARTED_MOVING") end,
 begin = function(point)
  mapID = point.map == 0 and 1415 or 1414
  cursorX, cursorY = 0.5 - point.y / 25000, 0.5 - point.x / 25000
  shiftDown = true
  for _, fn in ipairs(clickHandlers) do fn(map, "LeftButton") end
  shiftDown = false
 end,
 frame = function()
  ticks = ticks + 1
  T = T + 1/60
  local due = queued queued = {} for _, fn in ipairs(due) do fn() end
  for _, f in ipairs(frames) do
   if f:IsVisible() and f.scripts.OnUpdate
    and (miniEnabled or f ~= ShortestPathForeverMinimapRoute) then f.scripts.OnUpdate(f, 1/60) end
  end
  for _, t in ipairs(tickers) do if not t.cancelled and T >= t.next then t.next = T + t.every t.fn() end end
 end,
 pending = function() return queued[1] end,
 shown = function() return displayed end,
 refresh = function() refreshMap() end,
 open = function(value) setMapShown(value) end,
 minimap = function(value) miniEnabled = value end,
 sail = function(id, phase)
  ns.CurrentRide = function() return id end
  ns.db.anchors[id] = { epoch = ns.NowMs() - phase, seen = GetServerTime() }
 end,
 check = function() assert(#errors == 0, table.concat(errors, "\n")) end,
}
]]))()
-- Level walking tiles, packed as the client loads them: a tile is inflated and decoded when a search first reads it.
-- One tile round every flight master and dock, and a strip three tiles wide along each land walk the scenarios take:
-- Theramore's dock to Tanaris, the Hillsbrad dock to Eastern Plaguelands, and the Darkshore walk. A hole on the
-- Darkshore walk and on Auberdine's walk to its dock makes each bend; a tile with a hole is finely cut. Each tile's
-- gate graph prices a crossing to the facing side at the tile's width and to a side it meets at a corner at nothing.
package.path = dir .. "/?.lua;" .. package.path
local meshEnv, build = require("mesh_env"), require("mesh_build")
local TILE = 1600 / 3
local STRIPS = {
	{ { map = 1, x = -4008, y = -4732 }, { map = 1, x = -7224, y = -3735 } },
	{ { map = 0, x = -1087, y = -553 }, { map = 0, x = 2271, y = -5341 } },
	{ { map = 1, x = 6341.38, y = 557.68 }, { map = 1, x = 5068.4, y = -337.22 } },
}
local HOLES = {
	{ map = 1, x = (6341.38 + 5068.4) / 2, y = (557.68 - 337.22) / 2, radius = 150 },
	{ map = 1, x = (6341.38 + 6420) / 2, y = (557.68 + 824) / 2, radius = 40 },
}
local function ground(ns)
	ns.MeshTile.inflate = meshEnv.inflate
	local spots = {}
	for _, node in pairs(ns.TaxiNodes) do
		spots[#spots + 1] = node
	end
	for _, dock in ipairs(ns.Docks) do
		spots[#spots + 1] = dock.walk or dock
	end
	for _, strip in ipairs(STRIPS) do
		local a, b = strip[1], strip[2]
		local steps = math.ceil(math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2) / (TILE / 2))
		for i = 0, steps do
			spots[#spots + 1] = { map = a.map, x = a.x + (b.x - a.x) * i / steps, y = a.y + (b.y - a.y) * i / steps }
		end
	end
	local byMap = {}
	for _, point in ipairs(spots) do
		local tiles = byMap[point.map] or {}
		byMap[point.map] = tiles
		-- every sub-tile of the nine ADT tiles around the point
		local row, col = 31 - math.floor(point.x / TILE), 31 - math.floor(point.y / TILE)
		for r = 4 * (row - 1), 4 * (row + 1) + 3 do
			for c = 4 * (col - 1), 4 * (col + 1) + 3 do
				if not tiles[r * build.ROW + c] then
					local tile = build.tile(r, c)
					local holes = {}
					for _, hole in ipairs(HOLES) do
						local hr, hc = ns.MeshTile.At(hole.x, hole.y)
						if hole.map == point.map and hr == r and hc == c then
							holes[#holes + 1] = hole
						end
					end
					local n = #holes > 0 and 10 or 1
					build.grid(tile, {
						x0 = 16,
						y0 = 16,
						n = n,
						m = n,
						s = build.TILE_STEPS / n,
						skip = function(i, j)
							local x, y = build.world(
								r,
								c,
								16 + (i + 0.5) * build.TILE_STEPS / n,
								16 + (j + 0.5) * build.TILE_STEPS / n
							)
							for _, hole in ipairs(holes) do
								if (x - hole.x) ^ 2 + (y - hole.y) ^ 2 < hole.radius ^ 2 then
									return true
								end
							end
						end,
					})
					tiles[r * build.ROW + c] = tile
				end
			end
		end
	end
	for map, tiles in pairs(byMap) do
		build.gates(tiles)
		local edges = {}
		for key, tile in pairs(tiles) do
			local list = {}
			for i, g in ipairs(tile.gates) do
				for j, h in ipairs(tile.gates) do
					if i ~= j then
						local across = math.floor(g.side / 2) == math.floor(h.side / 2)
						list[#list + 1] =
							{ i - 1, j - 1, across and math.floor(build.TILE_STEPS * 100 / (15 * 7)) or 0, 0 }
					end
				end
			end
			edges[key] = list
		end
		build.install(meshEnv, map, tiles, edges)
	end
end
local scenario = arg[1] or "idle"
local ns = driver.ns
collectgarbage("collect")
local base = collectgarbage("count")
if scenario ~= "idle" and scenario ~= "observer" and scenario ~= "refresh" and scenario ~= "boat" then
	ground(ns)
end
collectgarbage("collect")
local packed = math.max(0, collectgarbage("count") - base)
local cpu, worst, frames, allocated = 0, 0, 0, 0
local function measure(fn)
	local memory, started = collectgarbage("count"), os.clock()
	fn()
	local elapsed = (os.clock() - started) * 1000
	cpu, worst, frames = cpu + elapsed, math.max(worst, elapsed), frames + 1
	allocated = allocated + collectgarbage("count") - memory
end
local function drain()
	local count = 0
	while driver.pending() do
		driver.frame()
		count = count + 1
		assert(count < 20000)
	end
end
local from, to = ns.TaxiNodes[26], ns.TaxiNodes[scenario == "cross" and 67 or 39]
driver.move(from)
driver.wake()
if scenario == "aboard" then
	driver.move(ns.Docks[1])
	driver.begin(ns.Docks[2])
	drain()
	driver.sail(241, 155000)
	for key in pairs(driver.stats) do
		driver.stats[key] = 0
	end
end
if scenario == "tanaris" or scenario == "cross" or scenario == "cold" then
	if arg[2] ~= "gc" then
		collectgarbage("stop")
	end
	local started = os.clock()
	driver.begin(to)
	local click = (os.clock() - started) * 1000
	while driver.pending() do
		measure(driver.frame)
		assert(frames < 20000)
	end
	print(
		string.format("click %.3f ms, first usable frame %s, proof frame %d", click, tostring(driver.usable()), frames)
	)
elseif scenario == "closed" or scenario == "open" or scenario == "minimap" or scenario == "stationary" then
	if scenario ~= "stationary" then
		driver.move({ map = 1, x = 6341.38, y = 557.68 })
		to = { map = 1, x = 5068.4, y = -337.22 }
	end
	driver.begin(to)
	drain()
	driver.minimap(scenario ~= "closed")
	for key in pairs(driver.stats) do
		driver.stats[key] = 0
	end
	if scenario == "open" then
		driver.open(true)
		driver.refresh()
	end
	local walk
	for _, leg in ipairs(assert(driver.shown()).legs) do
		if leg.mode == "walk" and leg.walkPoints and #leg.walkPoints > 2 then
			walk = leg.walkPoints
			break
		end
	end
	assert(walk)
	local segment, offset = 2, 0
	local a, b = walk[1], walk[2]
	local length = math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2)
	local point = { map = a.map, x = a.x, y = a.y }
	if scenario ~= "stationary" then
		driver.moving()
	end
	if arg[2] ~= "gc" then
		collectgarbage("stop")
	end
	for _ = 1, 1800 do
		if scenario ~= "stationary" then
			offset = offset + 7 / 60
			while offset > length and segment < #walk do
				offset, segment = offset - length, segment + 1
				a, b = walk[segment - 1], walk[segment]
				length = math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2)
			end
			assert(offset < length, "walking benchmark reached the destination")
			point.x, point.y = a.x + (b.x - a.x) * offset / length, a.y + (b.y - a.y) * offset / length
			driver.move(point)
		end
		measure(driver.frame)
	end
elseif scenario == "refresh" then
	driver.open(true)
	driver.refresh()
	collectgarbage("stop")
	for _ = 1, 100 do
		measure(driver.refresh)
	end
else
	if arg[2] ~= "gc" then
		collectgarbage("stop")
	end
	local point = { map = 1, x = from.x, y = from.y }
	local route = ns.Routes[241]
	if scenario == "observer" then
		driver.moving()
	end
	for i = 1, 1800 do
		if scenario == "observer" then
			point.x = point.x + 7 / 60
			driver.move(point)
		elseif scenario == "boat" or scenario == "aboard" then
			local phase = (i / 60 * 1000 + (scenario == "aboard" and 155000 or route.frames[1][2])) % route.period
			for j = 1, #route.frames - 1 do
				local a, b = route.frames[j], route.frames[j + 1]
				if phase >= a[2] and phase <= b[1] and a[3] == b[3] then
					local t = (phase - a[2]) / (b[1] - a[2])
					point.map, point.x, point.y = a[3], a[4] + t * (b[4] - a[4]), a[5] + t * (b[5] - a[5])
					driver.move(point)
					break
				end
			end
		end
		measure(driver.frame)
	end
end
if scenario == "aboard" then
	local leg = assert(driver.shown()).legs[1]
	assert(leg.route == 241 and leg.aboard, "aboard benchmark must retain its boat journey")
end
if scenario == "stationary" or scenario == "aboard" then
	local stats = driver.stats
	-- A journey whose ticks plan nothing has no mean to report.
	local calls = stats.calls
	print(
		string.format(
			"settled Planner.Plan: %d calls, %.3f mean / %.3f worst ms, %.1f KB/call",
			calls,
			calls > 0 and stats.cpu / calls or 0,
			stats.worst,
			calls > 0 and stats.kb / calls or 0
		)
	)
end
driver.check()
collectgarbage("restart")
collectgarbage("collect")
local resident = math.max(0, collectgarbage("count") - base)
print(
	string.format(
		"%s: %d frames, %.4f mean / %.4f worst ms, %.3f KB/frame, %.1f resident KB (%.1f packed; %.1f harness/addon base)",
		scenario,
		frames,
		cpu / frames,
		worst,
		allocated / frames,
		resident,
		packed,
		base
	)
)
