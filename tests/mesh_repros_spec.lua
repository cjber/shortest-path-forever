-- The reported walks (tests/fixtures/mesh_repros.lua) on the real walking mesh: each pair the pack holds walks with
-- steep ground left only downhill and clear of the wall points players reported. A pair whose tiles the pack lacks
-- waits on the bake and is named; with no pack at all the spec says so.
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

local function point(x, y, z)
	return { x = x, y = y, z = z }
end

-- The 3D distance in yards from segment pq to (x, y, z): a wall point in a stacked place is on one floor, and a walk
-- on another floor above or below it is not at it.
local function apart3(p, q, x, y, z)
	local dx, dy, dz = q.x - p.x, q.y - p.y, q.z - p.z
	local n = dx * dx + dy * dy + dz * dz
	local s = n > 0 and math.max(0, math.min(1, ((x - p.x) * dx + (y - p.y) * dy + (z - p.z) * dz) / n)) or 0
	return math.sqrt((p.x + s * dx - x) ^ 2 + (p.y + s * dy - y) ^ 2 + (p.z + s * dz - z) ^ 2)
end

local failures, ran, waiting = {}, 0, {}
local function fail(name, why)
	failures[#failures + 1] = name .. ": " .. why
end

local function check(name, map, a, b, c)
	local walk, reason = Mesh.Walk(map, a, b)
	if c.sealed then
		if walk or reason ~= "unreachable" then
			fail(name, "expected an unreachable staff area, got " .. (walk and "a walk" or tostring(reason)))
		end
		return
	end
	if not walk then
		if not c.none then
			fail(name, "no walk (" .. tostring(reason) .. ")")
		end
		return
	end
	local up = repro.uphill(ns, map, walk)
	if up then
		fail(name, string.format("climbs steep ground at %.1f, %.1f", up.x, up.y))
	end
	if c.bends and #walk.points == 2 then
		fail(name, "the straight line")
	end
	if c.avoid then
		local x, y, r, z = c.avoid[1], c.avoid[2], c.avoid[3], c.avoid[4]
		for i = 2, #walk.points do
			local p, q = walk.points[i - 1], walk.points[i]
			local d = z and apart3(p, q, x, y, z) or repro.apart(p, q, x, y)
			if d <= r then
				fail(
					name,
					string.format(
						"passes within %d yd of the wall at %.1f, %.1f%s",
						r,
						x,
						y,
						z and string.format(", %.2f", z) or ""
					)
				)
				break
			end
		end
	end
	if c.via then
		local x, y, r = c.via[1], c.via[2], c.via[3]
		local near = false
		for i = 2, #walk.points do
			near = near or repro.apart(walk.points[i - 1], walk.points[i], x, y) <= r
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

print(string.format("mesh repros on the %s: %d walks checked", source, ran))
for _, name in ipairs(waiting) do
	print("  waits on the bake (tiles not in the pack): " .. name)
end
assert(#failures == 0, "mesh repros:\n  " .. table.concat(failures, "\n  "))
