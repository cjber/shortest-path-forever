-- The route bench: every reported walk (tests/fixtures/mesh_repros.lua) and the fixed routes below, planned through
-- Mesh.Find as the game plans them (sliced in the walks' frame budget, from a cold tile cache), on the real walking
-- pack. Per route it records plan time, frames, the worst frame, tiles decoded, the peak Lua heap, cost, length,
-- yards over water, points, and an audit of the walk: segments the mesh does not join in a straight line (a wall
-- crossed), steep ground climbed, and a fixture wall crossed. Compared with tests/fixtures/mesh_route_bench_base.lua
-- when that baseline was taken on the same pack, it fails on any audit finding and on a regression past the limits
-- below. A routes file outside the repository (MESH_BENCH_ROUTES) adds pairs with a reference length to hold to 5%.
--
-- luajit -joff tests/mesh_route_bench.lua
-- env: MESH_BENCH_ONLY=<substring> runs the matching routes; MESH_BENCH_LIMIT=<s> stops a route after that many
-- seconds of planning (default 120); MESH_BENCH_WATERWALK=1 plans unrated (water walking); MESH_BENCH_SAVE=1
-- writes the baseline; MESH_BENCH_ROUTES=<file> returns
-- { { name, map, x1, y1, z1, x2, y2, z2, ref = yards } }.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local repro = require("mesh_repro")
local ns = env.load()
local Mesh, T, Sight = ns.Mesh, ns.MeshTile, ns.MeshSight
local BASE = "tests/fixtures/mesh_route_bench_base.lua"
-- Regression limits against the baseline: cost and heap are deterministic; time is noisy on a shared machine.
local COST, HEAP, TIME, TIME_FLOOR = 1.005, 1.2, 1.5, 0.5
-- A reference walk's length may be this much shorter than ours.
local REF = 1.05

local source = repro.pack()
if not source then
	print("route bench: no walking pack (Data/MeshIndex.lua or MESH_CROP)")
	return
end
-- The pack the numbers belong to: its index's size and a checksum of its bytes.
local function packId()
	local f = io.open("Data/MeshIndex.lua", "rb") or io.open(os.getenv("MESH_CROP") or "", "rb")
	if not f then
		return source
	end
	local s = f:read("*a")
	f:close()
	local h = 0
	for i = 1, #s, 97 do
		h = (h * 31 + s:byte(i)) % 4294967296
	end
	return string.format("%d:%08x", #s, h)
end
local pack = packId()

local routes = {
	{ "Undercity lift dock to taxi 10", 0, 1596.15, 291.8, 55.718, 478.86, 1536.59, 131.32 },
	{ "Goldshire to Darkshire", 0, -9459, 43, nil, -10515.46, -1261.65, 41.34 },
	{ "Stormwind to Sentinel Hill", 0, -8849, 647.9, 98, -10628.89, 1036.68, 34.06 },
}
local fixture = dofile("tests/fixtures/mesh_repros.lua")
for _, v in ipairs(fixture.walks) do
	routes[#routes + 1] =
		{ string.format("#%d %s", v[1], v[2]), v[3], v[4], v[5], v[6], v[7], v[8], v[9], checks = v[10] }
end
local extra = os.getenv("MESH_BENCH_ROUTES")
if extra then
	for _, v in ipairs(dofile(extra)) do
		routes[#routes + 1] = v
	end
end
local walls = {}
for name, w in pairs(fixture.walls) do
	walls[name] = { { x = w[1], y = w[2] }, { x = w[4], y = w[5] } }
end

local decodes = 0
local parse = T.Parse
T.Parse = function(...)
	decodes = decodes + 1
	return parse(...)
end
local pending
Mesh.after = function(fn)
	pending = fn
end
-- The walk the search answered, before Mesh.Find copies it: its points keep the lattice steps and link marks.
local answered
local request = Mesh.Request
Mesh.Request = function(map, a, b, opts, callback)
	return request(map, a, b, opts, function(answer, why)
		answered = answer
		return callback(answer, why)
	end)
end

local TILE = T.TILE
-- Segments of the walk the mesh does not join in a straight line. A segment is clear when a line from a triangle
-- under one end, near its height, reaches the other end, either way round; falls and links are not lines.
local function blocked(map, points)
	local function get(row, col)
		local tile = T.Get(map, row, col)
		return tile and T.Prepare(tile) or nil
	end
	local function clear(a, b)
		local tile = get(31 - math.floor(a.x / TILE), 31 - math.floor(a.y / TILE))
		if not tile then
			return false
		end
		local under = {}
		T.Stack(tile, a.X, a.Y, function(t)
			if math.abs(T.Height(tile, t, a.X, a.Y) - a.z) < 3 then
				under[#under + 1] = t
			end
		end)
		if #under == 0 then
			under[1] = T.Locate(tile, a.X, a.Y, a.z)
		end
		for _, t in ipairs(under) do
			local reach = 0
			local ok = Sight.Walk(tile, t, a.X, a.Y, b.X, b.Y, get, function(_, _, _, s1)
				reach = s1
			end, true)
			if ok and reach >= 1 - 1e-6 then
				return true
			end
		end
		return false
	end
	local n = 0
	for i = 2, #points do
		local p, q = points[i - 1], points[i]
		if not q.fall and not q.link and not clear(p, q) and not clear(q, p) then
			n = n + 1
		end
	end
	return n
end

local limit = tonumber(os.getenv("MESH_BENCH_LIMIT") or "") or 120
local function plan(r)
	T.Clear()
	collectgarbage("collect")
	local heap0 = collectgarbage("count")
	local before = decodes
	local from, to = { x = r[3], y = r[4], z = r[5] }, { x = r[6], y = r[7], z = r[8] }
	local got, cost
	answered = nil
	local job = Mesh.Find(r[2], from, to, function(points, c)
		got, cost = points, c
	end, os.getenv("MESH_BENCH_WATERWALK") ~= nil)
	local spent, frames, worst, worstAt, peak = 0, 0, 0, 0, 0
	while pending do
		local fn = pending
		pending = nil
		local t0 = T.clock()
		fn()
		local ms = T.clock() - t0
		frames, spent = frames + 1, spent + ms
		if ms > worst then
			worst, worstAt = ms, frames
		end
		peak = math.max(peak, collectgarbage("count") - heap0)
		if spent > limit * 1000 and pending then
			Mesh.Cancel(job)
			while pending do
				fn, pending = pending, nil
				fn()
			end
			Mesh.Release()
			got, cost = nil, "timeout"
		end
	end
	local row = {
		plan = spent / 1000,
		frames = frames,
		worst = worst,
		worstAt = worstAt,
		decodes = decodes - before,
		heap = peak / 1024,
	}
	if not got then
		row.status = tostring(cost)
		return row
	end
	row.status, row.cost, row.points, row.wet = "ok", cost, #got, got.wet or 0
	local length = 0
	for i = 2, #got do
		if not got[i].fall then
			length = length + math.sqrt((got[i].x - got[i - 1].x) ^ 2 + (got[i].y - got[i - 1].y) ^ 2)
		end
	end
	row.length = length
	row.blocked = answered and blocked(r[2], answered.points) or -1
	row.uphill = answered and repro.uphill(ns, r[2], answered) and 1 or 0
	row.walls = 0
	local wall = r.checks and r.checks.wall and walls[r.checks.wall]
	for i = 2, wall and #got or 0 do
		if repro.crosses(got[i - 1], got[i], wall[1], wall[2]) then
			row.walls = row.walls + 1
		end
	end
	return row
end

local base = {}
local saved = loadfile(BASE)
saved = saved and saved()
if saved and saved.pack == pack then
	base = saved.routes
elseif saved then
	print(string.format("baseline is for pack %s, this is %s: no comparison", saved.pack, pack))
end

local only = os.getenv("MESH_BENCH_ONLY")
local results, failures = {}, {}
local function fail(name, why)
	failures[#failures + 1] = name .. ": " .. why
end
print(
	string.format(
		"%-44s %-8s %8s %6s %13s %5s %7s %9s %8s %6s %4s",
		"route",
		"status",
		"plan s",
		"frames",
		"worst",
		"tiles",
		"heap MB",
		"cost",
		"length",
		"wet",
		"bad"
	)
)
for _, r in ipairs(routes) do
	local name = r[1]
	if not only or name:find(only, 1, true) then
		if not (repro.covers(T, r[2], { x = r[3], y = r[4] }) and repro.covers(T, r[2], { x = r[6], y = r[7] })) then
			print(string.format("%-44s not in the pack", name))
		else
			local row = plan(r)
			results[name] = row
			local bad = (row.blocked or 0) + (row.uphill or 0) + (row.walls or 0)
			print(
				string.format(
					"%-44s %-8s %8.2f %6d %5.1fms@%-5d %5d %7.1f %9.1f %8.1f %6.1f %4d",
					name,
					row.status,
					row.plan,
					row.frames,
					row.worst,
					row.worstAt,
					row.decodes,
					row.heap,
					row.cost or 0,
					row.length or 0,
					row.wet or 0,
					bad
				)
			)
			if row.blocked and row.blocked ~= 0 then
				fail(name, string.format("%d segments the mesh does not join", row.blocked))
			end
			if row.uphill == 1 then
				fail(name, "climbs steep ground")
			end
			if row.walls and row.walls > 0 then
				fail(name, "crosses wall " .. r.checks.wall)
			end
			if r.ref and row.length and row.length > r.ref * REF then
				fail(name, string.format("%.1f yd against the reference %.1f", row.length, r.ref))
			end
			local b = base[name]
			if b then
				if b.status == "ok" and row.status ~= "ok" then
					fail(name, "no walk now (" .. row.status .. ")")
				end
				if b.cost and row.cost and row.cost > b.cost * COST then
					fail(name, string.format("cost %.1f, baseline %.1f", row.cost, b.cost))
				end
				if row.heap > b.heap * HEAP and row.heap - b.heap > 1 then
					fail(name, string.format("heap %.1f MB, baseline %.1f", row.heap, b.heap))
				end
				if row.plan > b.plan * TIME and row.plan - b.plan > TIME_FLOOR then
					fail(name, string.format("plan %.2f s, baseline %.2f", row.plan, b.plan))
				end
			end
		end
	end
end

if os.getenv("MESH_BENCH_SAVE") then
	local keys = {}
	for name in pairs(results) do
		keys[#keys + 1] = name
	end
	table.sort(keys)
	local out =
		{ "-- Written by MESH_BENCH_SAVE=1 luajit -joff tests/mesh_route_bench.lua; read by that bench.", "return {" }
	out[#out + 1] = string.format("\tpack = %q,", pack)
	out[#out + 1] = "\troutes = {"
	for _, name in ipairs(keys) do
		local row = results[name]
		out[#out + 1] = string.format(
			"\t\t[%q] = { status = %q, plan = %.3f, heap = %.2f, cost = %s },",
			name,
			row.status,
			row.plan,
			row.heap,
			row.cost and string.format("%.2f", row.cost) or "nil"
		)
	end
	out[#out + 1] = "\t},"
	out[#out + 1] = "}"
	local f = assert(io.open(BASE, "w"))
	f:write(table.concat(out, "\n"), "\n")
	f:close()
	print("baseline written: " .. BASE)
end

for _, f in ipairs(failures) do
	print("FAIL " .. f)
end
os.exit(#failures == 0 and 0 or 1)
