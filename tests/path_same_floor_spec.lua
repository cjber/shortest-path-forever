-- Walk batches must resolve floors and off-mesh endpoints just as an individual walk does.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()
ns.Init = function() end
assert(loadfile("Routing/Band.lua"))("SPF", ns)
assert(loadfile("Routing/Path.lua"))("SPF", ns)

local map, row, col = 1, 40, 40
local tile = build.tile(row, col)
for _, z in ipairs({ 0, 6 }) do
	build.grid(tile, {
		x0 = 16,
		y0 = 16,
		n = 2,
		m = 2,
		s = 120,
		piece = z / 6,
		z = function()
			return z
		end,
	})
end
build.install(env, map, { [row * build.ROW + col] = tile })

local queue = {}
ns.Mesh.after = function(fn)
	queue[#queue + 1] = fn
end
ns.Path.after = ns.Mesh.after
local x, y = build.world(row, col, 70, 76)
local function point(z, band, offset)
	return { map = map, x = x + (offset or 0), y = y, z = z, band = band }
end

local function compare(from, to, expected)
	for _, reverse in ipairs({ false, true }) do
		local a, b = from, to
		if reverse then
			a, b = to, from
		end
		local single, batched
		ns.Path.FindCost(map, a, b, function(cost, reason)
			single = cost
			if single == nil then
				assert(reason == "unreachable")
				single = false
			end
		end)
		local job = ns.Path.FindMany(map, from, { to }, function(costs)
			batched = costs[1]
		end, nil, reverse)
		while #queue > 0 do
			table.remove(queue, 1)()
		end
		assert(batched == single, "batch and single walk disagree at the same XY")
		assert(batched == expected, "unexpected cost at the same XY")
		local band = from.band and { lo = from.band.lo, hi = from.band.hi }
		assert(ns.Path.ReuseMany(job, point(from.z, band)), "identical endpoint reuses the batch")
		if band then
			assert(not ns.Path.ReuseMany(job, point(from.z, { lo = band.lo, hi = band.hi + 1 })), "changed band")
		end
		assert(not ns.Path.ReuseMany(job, point(9)), "another height does not reuse the batch")
	end
end

local upperBand = { lo = 5.75, hi = 6.25 }
compare(point(0), point(6), false)
compare(point(nil, upperBand), point(0, upperBand), false)
compare(point(), point(6), 0)
compare(point(0), point(1), 0)

local remote = point(nil, nil, 100)
local snapped
ns.Path.FindMany(map, remote, { remote }, function(costs)
	snapped = costs[1]
end)
local single
ns.Path.FindCost(map, remote, remote, function(cost)
	single = cost
end)
while #queue > 0 do
	table.remove(queue, 1)()
end
assert(snapped == single and single > 0, "an identical off-mesh endpoint still snaps")
print("path same floor: stacked, ambiguous, banded and off-mesh endpoints match individual walks")
