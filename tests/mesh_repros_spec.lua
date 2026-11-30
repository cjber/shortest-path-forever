-- The reported walks (tests/fixtures/mesh_repros.lua) on the real walking mesh: each pair the pack holds walks with
-- steep ground left only downhill, no wall players met in game crossed, and no more than 5% over the raw navmesh's
-- walk.
-- The two sides of each in-game wall are not joined by the straight step. A pair whose tiles the pack lacks waits on
-- the bake and is named; with no pack at all the spec says so.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local repro = require("mesh_repro")
local ns = env.load()
local Mesh, T = ns.Mesh, ns.MeshTile
local fixture = dofile("tests/fixtures/mesh_repros.lua")

local source = repro.pack()
if not source then
	print("mesh repros: no walking pack (Data/MeshIndex.lua or MESH_CROP), every pair waits on the bake")
	return
end
T.limit = 64

local function point(x, y, z)
	return { x = x, y = y, z = z }
end

local walls = {}
for name, w in pairs(fixture.walls) do
	walls[name] = { point(w[1], w[2], w[3]), point(w[4], w[5], w[6]) }
end

local failures, ran, waiting = {}, 0, {}
local function fail(name, why)
	failures[#failures + 1] = name .. ": " .. why
end

local function check(name, map, a, b, c)
	local walk, reason = Mesh.Walk(map, a, b)
	if not walk then
		if not c.none then
			fail(name, "no walk (" .. tostring(reason) .. ")")
		end
		return
	end
	local up = repro.uphill(T, map, walk)
	if up then
		fail(name, string.format("climbs steep ground at %.1f, %.1f", up.x, up.y))
	end
	if c.ref and walk.length > c.ref * 1.05 then
		fail(name, string.format("%.1f yd against the navmesh's %.1f", walk.length, c.ref))
	end
	if c.bends and #walk.points == 2 then
		fail(name, "the straight line")
	end
	if c.wall then
		local w = walls[c.wall]
		for i = 2, #walk.points do
			if repro.crosses(walk.points[i - 1], walk.points[i], w[1], w[2]) then
				fail(name, "crosses the " .. c.wall .. " wall")
				break
			end
		end
	end
	if c.via then
		local x, y, r = c.via[1], c.via[2], c.via[3]
		local near = false
		for _, p in ipairs(walk.points) do
			near = near or (p.x - x) ^ 2 + (p.y - y) ^ 2 <= r * r
		end
		if not near then
			fail(name, string.format("does not pass within %d yd of %.0f, %.0f", r, x, y))
		end
	end
	print(string.format("%-40s %8.1f yd  %4d points", name, walk.length, #walk.points))
end

for _, v in ipairs(fixture.walks) do
	local issue, name, map, c = v[1], v[2], v[3], v[10]
	local a, b = point(v[4], v[5], v[6]), point(v[7], v[8], v[9])
	local label = string.format("#%d %s", issue, name)
	if repro.covers(T, map, a) and repro.covers(T, map, b) then
		ran = ran + 1
		check(label, map, a, b, c)
		if c.back then
			check(label .. " (back)", map, b, a, c)
		end
	else
		waiting[#waiting + 1] = label
	end
end

for name, w in pairs(walls) do
	if repro.covers(T, 0, w[1]) then
		for _, ends in ipairs({ { w[1], w[2] }, { w[2], w[1] } }) do
			ran = ran + 1
			local walk = Mesh.Walk(0, ends[1], ends[2])
			if walk and #walk.points == 2 then
				fail(name .. " wall", "the straight step joins its two sides")
			end
		end
	else
		waiting[#waiting + 1] = name .. " wall"
	end
end

print(string.format("mesh repros on the %s: %d walks checked", source, ran))
for _, name in ipairs(waiting) do
	print("  waits on the bake (tiles not in the pack): " .. name)
end
assert(#failures == 0, "mesh repros:\n  " .. table.concat(failures, "\n  "))
