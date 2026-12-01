-- Measured drops (#1474): a walk takes a fall the plan's health allows and says what it costs, so the journey step can
-- warn before it. A plateau and a floor joined by one baked fall, at heights either side of the format's classes
-- (docs/nav-format.md 4.3): safe below 14.57 yd, damaging up to 69.03 yd, lethal from there. The damage share is the
-- format's 0.018 * h - 0.2426; the in-game measurement of that line is still open on the issue.
-- Each landing point carries `damage`, the share of maximum health the fall costs (0 for a safe one), and Mesh.Find
-- keeps `fall` and `damage` on its points.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()
local Mesh, T = ns.Mesh, ns.MeshTile

local ROW, COL, MAP = 40, 40, 8
local function world(ix, iy, z)
	local x, y = build.world(ROW, COL, ix, iy)
	return { x = x, y = y, z = z }
end

-- The plateau at `height` (pieces 0) and the floor at 0 (piece 1), 450 yd apart in x, joined by one fall from the
-- plateau's corner nearest the floor to the floor's corner nearest the plateau.
local function install(height)
	local tile = build.tile(ROW, COL)
	build.grid(tile, {
		x0 = 16,
		y0 = 16,
		n = 10,
		m = 10,
		s = 75,
		piece = 0,
		z = function()
			return height
		end,
	})
	local first = #tile.tris
	build.grid(tile, { x0 = 1216, y0 = 16, n = 10, m = 10, s = 75, piece = 1 })
	local function at(lo, hi, x, y)
		for t = lo, hi do
			for _, v in ipairs(tile.tris[t]) do
				if tile.verts[v][1] == x and tile.verts[v][2] == y then
					return t
				end
			end
		end
	end
	-- the ledge: the high ground's outline edge at x = 766 that leaves (766, 391)
	local start, edge
	for t = 1, first do
		local tri = tile.tris[t]
		for c = 1, 3 do
			local a, b = tile.verts[tri[c]], tile.verts[tri[c % 3 + 1]]
			if a[1] == 766 and a[2] == 391 and b[1] == 766 then
				start, edge = t, c - 1
			end
		end
	end
	local landing = { 1216, 391 }
	tile.falls[1] = {
		height = height,
		cs = 150,
		start = build.tri(start),
		edge = edge,
		drow = 0,
		dcol = 0,
		finish = build.tri(at(first + 1, #tile.tris, landing[1], landing[2])),
		landing = landing,
	}
	T.Clear()
	build.install(env, MAP, { [ROW * 100 + COL] = tile })
end

local function share(height)
	return math.max(0, T.Damage(height))
end

-- height, policy, whether the walk falls
local cases = {
	{ 10, { health = 0.005 }, true },
	{ 14, { health = 0.005 }, true },
	{ 30, nil, true },
	{ 30, { health = 0.2 }, false },
	{ 30, { health = 0.4 }, true },
	{ 60, { health = 0.9 }, true },
	{ 60, { health = 0.8 }, false },
	{ 60, { slowFall = true, health = 0.1 }, true },
	{ 70, nil, false },
	{ 70, { ghost = true }, true },
}

local failures = {}
local function check(ok, what)
	if not ok then
		failures[#failures + 1] = what
	end
end

for _, case in ipairs(cases) do
	local height, policy, falls = case[1], case[2], case[3]
	local p = policy or {}
	local label = string.format(
		"%d yd, %s%s",
		height,
		p.ghost and "ghost" or p.slowFall and "slow fall" or "health",
		p.health and " " .. p.health or (p.ghost and "" or " full")
	)
	install(height)
	local top, bottom = world(300, 400, height), world(2000, 400, 0)
	local walk = Mesh.Walk(MAP, top, bottom, { policy = policy })
	check((walk ~= nil) == falls, label .. (falls and ": no walk" or ": walks off a fall the plan refuses"))
	if walk then
		local landing
		for _, point in ipairs(walk.points) do
			landing = landing or (point.fall and point)
		end
		check(landing ~= nil, label .. ": no landing point")
		if landing then
			local want = (policy and (policy.ghost or policy.slowFall)) and 0 or share(height)
			check(
				landing.damage ~= nil and math.abs(landing.damage - want) < 1e-12,
				string.format("%s: landing damage %s, want %.4f", label, tostring(landing.damage), want)
			)
		end
	end
	print(string.format("fall %-40s %s", label, walk and "walks" or "no walk"))
end

-- Mesh.Find keeps the landing and its cost on its points.
do
	install(30)
	local pending
	Mesh.after = function(fn)
		pending = fn
	end
	local got
	Mesh.Find(MAP, world(300, 400, 30), world(2000, 400, 0), function(points)
		got = points
	end)
	while pending do
		local fn = pending
		pending = nil
		fn()
	end
	check(got ~= nil, "Find: no walk down a 30 yd fall")
	local landing
	for _, p in ipairs(got or {}) do
		landing = landing or (p.fall and p)
	end
	check(landing ~= nil, "Find: no point keeps `fall`")
	check(landing and landing.damage == share(30), "Find: the landing point keeps no `damage`")
end

assert(#failures == 0, "fall damage:\n  " .. table.concat(failures, "\n  "))
