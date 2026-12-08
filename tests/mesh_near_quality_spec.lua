-- Short walks on the baked mesh where one polygon label can send a walk around a different bank.
package.path = "tests/?.lua;" .. package.path
local env, repro = require("mesh_env"), require("mesh_repro")
local ns = env.load()
local Mesh, T = ns.Mesh, ns.MeshTile
if not repro.pack() then
	print("near walk quality: no walking pack")
	return
end

local MAP = 0
local pending
Mesh.after = function(fn)
	pending = fn
end

local function check(name, a, b, limit)
	if not (repro.covers(T, MAP, a) and repro.covers(T, MAP, b)) then
		print(name .. ": pack does not cover the endpoints")
		return
	end
	local walk = assert(Mesh.Walk(MAP, a, b, { falls = false }))
	assert(walk.length <= limit, string.format("%s: %.3f yd exceeds %.3f yd", name, walk.length, limit))
	assert(not repro.uphill(ns, MAP, walk), name .. ": the walk climbs steep ground")
	return walk
end

local a, b = { x = -12011.9, y = -343.1, z = 15.3 }, { x = -12122.6, y = -412.2, z = 30.4 }
-- The recovered reference crosses water in 134.482 yd. This is the unweighted length check.
local steep = check("steep-12", a, b, 134.482 * 1.05)
if steep then
	-- Normal travel can swim but the public route charges the swimming rate independently of its distance.
	local points, cost
	Mesh.Find(MAP, a, b, function(result, price)
		points, cost = result, price
	end)
	while pending do
		local nextFrame = pending
		pending = nil
		nextFrame()
	end
	assert(points and points.wet > 0, "steep-12: the swim route crosses water")
	local length = 0
	for i = 2, #points do
		local p, q = points[i - 1], points[i]
		assert(not q.fall, "steep-12: no fall")
		length = length + math.sqrt((q.x - p.x) ^ 2 + (q.y - p.y) ^ 2)
	end
	assert(math.abs(cost - length - (T.SWIM - 1) * points.wet) < 1e-6, "steep-12: the public cost charges for swimming")
end

-- The hills immediately north of the reported wall are connected without a detour to the east.
check("1415-stv-to-wall", { x = -11630.4, y = -975.6, z = 90 }, { x = -11737.3, y = -975.1, z = 80 }, 110.31 * 1.05)
print("mesh_near_quality_spec: ok")
