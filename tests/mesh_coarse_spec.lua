-- Routing/MeshCoarse.lua and Mesh.FindMany on the shipped pack: a batch prices a far baked place over the long-range
-- layer at no less than the exact walk (the layer's ways are real walks, up to its cost coding), in both directions,
-- and proves a target on an island (Thunder Bluff's top, map 1) unreachable without
-- searching the map.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local ns = env.load()
for _, file in ipairs({
	"Data/Routes.lua",
	"Data/Transports.lua",
	"Data/Taxi.lua",
	"Data/Portals.lua",
	"Data/Teleports.lua",
}) do
	assert(loadfile(file))("ShortestPathForever", ns)
end
env.unpack(".")
local Mesh, Coarse = ns.Mesh, ns.MeshCoarse
local layer = ShortestPathForeverMeshCoarse
assert(layer and layer[1], "the pack carries map 1's layer")

-- Two equal encoded escapes out of 1, one separate directed edge 3 -> 2, and an isolated entrance 4.
-- These small rows exercise cost and queue ordering independently of the published terrain.
do
	local bytes = string.char
	local squares = bytes(2, 0, 1, 0, 3, 0, 2, 0, 1, 0)
	local entrances = string.rep("\0", 8) .. bytes(30) .. string.rep("\0", 15)
	local function word(n)
		return bytes(n % 256, math.floor(n / 256), 0, 0)
	end
	local components = bytes(1, 0, 0, 0, 1)
	local header = env.deflate("C3" .. squares .. entrances .. components .. string.rep("\0", 5))
	-- Old layers have place prices but no trailing exact-floor identities.
	local key = "taxi1"
	local zero = bytes(192, 132, 61) -- world 0, stored as 1,000,000
	local placeRow = bytes(1, #key) .. key .. zero .. zero .. bytes(2, 0, 5, 9)
	local legacy = "C3" .. squares .. entrances .. components .. string.rep("\0", 4) .. placeRow
	layer[109] = { env.deflate(legacy), {} }
	local old = Coarse.Get(109)
	assert(old.places[key].to[4] and old.places[key].from[4], "legacy place costs are readable")
	assert(not Coarse.PlaceOf(old, { kind = "taxi", id = 1, map = 109, x = 0, y = 0 }))
	layer[109] = nil
	local quarterYards = word(300)
	local forward = env.deflate(
		word(0)
			.. word(2)
			.. word(2)
			.. word(3)
			.. bytes(1, 0, 255, 2, 0, 255, 1, 0, 1)
			.. word(0)
			.. quarterYards
			.. word(1)
			.. quarterYards
	)
	local backwards = env.deflate(
		word(0)
			.. word(0)
			.. word(2)
			.. word(3)
			.. bytes(0, 0, 255, 2, 0, 1, 0, 0, 255)
			.. word(0)
			.. quarterYards
			.. word(2)
			.. quarterYards
	)
	layer[99] = { header, { [1] = { forward, backwards } } }
	local graph = Coarse.Get(99)
	layer[99] = nil
	local seeds = { [1] = 0 }
	local search = Coarse.Search(99, graph, seeds, seeds)
	local want = { [2] = true, [3] = true }
	assert(search.run(want, true) == 2 and search.run(want, true) == 3, "equal outgoing costs retain their order")
	local escaped = 75 * ns.MeshTile.STEPS
	assert(search.real[2] == escaped and search.real[3] == escaped, "both escaped costs decode exactly")
	assert(Coarse.Connected(graph, { [2] = true }, { [1] = true }), "the connectivity check ignores direction")
	assert(not Coarse.Connected(graph, seeds, { [4] = true }), "the isolated entrance stays disconnected")
	seeds = { [2] = 0 }
	assert(not Coarse.Search(99, graph, seeds, seeds).run({ [1] = true }), "2 cannot reach 1 forwards")
	Coarse.Reverse(graph)
	local reverse = Coarse.Search(99, graph, seeds, seeds, nil, true)
	want = { [3] = true, [1] = true }
	assert(reverse.run(want, true) == 3 and reverse.run(want, true) == 1, "reverse rows keep forward direction's costs")
	assert(reverse.real[1] == escaped and reverse.real[3] == ns.MeshTile.STEPS, "reverse decoded lengths are exact")

	local raw = env.inflate(forward)
	for index, malformed in ipairs({
		{ raw:sub(1, 25), "missing coarse escape cost" },
		{ raw:sub(1, 29) .. word(0) .. raw:sub(34), "invalid coarse escape weight" },
		{ raw:sub(1, 29) .. word(4) .. raw:sub(34), "invalid coarse escape weight" },
		{ word(0) .. word(4) .. raw:sub(9), "invalid coarse row offset" },
		{ raw:sub(1, 16) .. bytes(4) .. raw:sub(18), "invalid coarse inner edge" },
		{ raw:sub(1, 24) .. bytes(0) .. raw:sub(26), "invalid coarse inner edge" },
		{ raw:sub(1, 25) .. word(2) .. raw:sub(30), "coarse escape cost on a regular edge" },
	}) do
		local map = 100 + index
		layer[map] = { header, { [1] = { env.deflate(malformed[1]), backwards } } }
		local origin = { [1] = 0, [3] = 0 }
		local broken = Coarse.Search(map, Coarse.Get(map), origin, origin)
		layer[map] = nil
		local ok, err = pcall(broken.run)
		assert(not ok and tostring(err):find(malformed[2], 1, true), tostring(err))
	end
	local crossing = bytes(1, 1, 1, 1, 2, 2, 255, 4, 0)
	layer[108] = { env.deflate("C3" .. squares .. entrances .. components .. crossing), {} }
	local ok, err = pcall(Coarse.Get, 108)
	layer[108] = nil
	assert(not ok and tostring(err):find("invalid coarse escape weight", 1, true), tostring(err))
end

-- Two walks tie before penalties. The second walk only needs rating if the direct walk gained a penalty.
do
	local steps = ns.MeshTile.STEPS
	local row = string.char(0, 0, 0, 0, 2, 0, 0, 0, 3, 0, 0, 0, 3, 0, 0, 0)
	local edges = string.char(1, 0, 1, 2, 0, 1, 2, 0, 1)
	local seeds = { [1] = 0 }
	for _, crossing in ipairs({ false, true }) do
		local graph = {
			ex = { 0, steps, 2 * steps },
			ey = { 0, 0, 0 },
			sq = { 1, 1, 1 },
			first = { 1 },
			last = { 3 },
			innerSquares = crossing and {} or { { env.deflate(row .. edges) } },
			squareCache = {},
			squareClock = 0,
			squareBytes = 0,
			crossAt = crossing and { 1, 3, 4, 4 } or { 1, 1, 1, 1 },
			crossTo = { 2, 3, 3 },
			crossCost = { steps, 2 * steps, steps },
		}
		for _, directPenalty in ipairs({ false, true }) do
			local rated = false
			local profile = {
				Uniform = function() end,
				Segment = function(_, x, _, goal)
					if x == 1 then
						rated = true
					end
					return directPenalty and x == 0 and goal == 2 and 3 or 1
				end,
			}
			local search = Coarse.Search(0, graph, seeds, seeds, profile)
			assert(search.run({ [3] = true }, true) == 3 and search.done[3] == 2 * steps)
			assert(rated == directPenalty, "rate the alternative only when it can improve the tentative cost")
		end
	end
end

local pending
Mesh.after = function(fn)
	pending = fn
end
local function pump()
	while pending do
		local fn = pending
		pending = nil
		fn()
	end
end

local function exact(from, to)
	local got
	Mesh.FindCost(1, from, to, function(cost, reason)
		got = cost or reason
	end)
	pump()
	return got
end

local function many(from, targets, reverse)
	local got = {}
	Mesh.FindMany(1, from, targets, nil, reverse, nil, function(i, cost, reason)
		assert(i, "the batch fails: " .. tostring(reason))
		got[i] = cost or reason
	end, function()
		return false
	end)
	pump()
	return got
end

-- the target: the Crossroads flight master, a baked place more than a square from Thunder Bluff's foot
local node
for id, n in pairs(ns.TaxiNodes) do
	if n.map == 1 and math.abs(n.x + 441) < 60 and math.abs(n.y + 2596) < 60 then
		node = { kind = "taxi", id = id, map = 1, x = n.x, y = n.y, z = n.z }
	end
end
assert(node, "the Crossroads flight master")
local d = Coarse.Get(1)
local place = Coarse.PlaceOf(d, node)
assert(place, "the layer baked it")
node.band = { lo = node.z - 1, hi = node.z + 1 }
assert(not Coarse.PlaceOf(d, node), "a floor band requires a fresh search even at the baked coordinates")
node.band = nil
local foot, island = { map = 1, x = -1285, y = 175 }, { map = 1, x = -1197, y = 30 }
Mesh.Begin(1, { falls = true })
local tile = ns.MeshWalk.place(1, foot)[1].tile
Mesh.Release()
assert(not Coarse.Touching(Coarse.Square(tile.row, tile.col), place.square), "it is beyond the batch's own squares")

-- a coded cost is within half a code step of the baked one
local LOW = 1 / (1 + (Coarse.RATIO - 1) / 2)
for _, reverse in ipairs({ false, true }) do
	local want = reverse and exact(node, foot) or exact(foot, node)
	assert(type(want) == "number", "the exact walk")
	local got = many(foot, { node }, reverse)[1]
	assert(type(got) == "number" and got >= want * LOW, ("layer %s vs exact %.1f"):format(tostring(got), want))
	print(("%s: layer %.1f yd, exact %.1f yd"):format(reverse and "to the foot" or "from the foot", got, want))
end

-- A walk a batch priced over the layer is drawn along the layer's route: its ends in full and the stretches between
-- its entrances rough, with no search of the tiles on the way, its cost the price's within a code step. Mesh.Refine
-- then walks the rough stretches one at a time, each inside its squares, to a walk no longer than the price allows.
local function rough(points)
	for i = 2, #points do
		if points[i].rough then
			return true
		end
	end
	return false
end
for _, reverse in ipairs({ false, true }) do
	local a, b = foot, node
	if reverse then
		a, b = node, foot
	end
	local request, searched = Mesh.Request, false
	Mesh.Request = function(...)
		searched = true
		return request(...)
	end
	local priced = many(foot, { node }, reverse)[1]
	local drawn, points
	Mesh.Find(1, a, b, function(p, cost)
		drawn, points = p and cost, p
	end)
	pump()
	Mesh.Request = request
	assert(not searched, "the drawn walk searches only its ends")
	assert(rough(points), "the stretch between the ends is drawn rough")
	local first = points
	local steps = 0
	while rough(points) do
		local refined, why
		Mesh.Refine(1, points, function(p, reason)
			refined, why = p, reason
		end)
		pump()
		assert(refined, "a rough stretch refines: " .. tostring(why))
		assert(#refined >= #points, "a refined stretch keeps the rest of the walk")
		points, steps = refined, steps + 1
	end
	assert(points[1].x == first[1].x and points[#points].x == first[#first].x, "refining keeps the ends")
	local length = 0
	for i = 2, #points do
		length = length + math.sqrt((points[i].x - points[i - 1].x) ^ 2 + (points[i].y - points[i - 1].y) ^ 2)
	end
	assert(length * LOW <= priced, ("refined %.1f yd vs layer %.1f"):format(length, priced))
	print(("refined in %d steps to %.1f yd"):format(steps, length))
	assert(type(drawn) == "number", "the drawn walk")
	assert(drawn * LOW <= priced and priced * LOW <= drawn, ("drawn %.1f vs layer %.1f"):format(drawn, priced))
	print(
		("drawn %s: %.1f yd in %d points, layer %.1f yd"):format(
			reverse and "to the foot" or "from the foot",
			drawn,
			#points,
			priced
		)
	)
end

-- The same dock ID and XY can name different floors near Ratchet. Its upper floor has no route to the Crossroads.
local dock = ns.Docks[1030].walk or ns.Docks[1030]
local lower = { kind = "dock", id = 1030, map = dock.map, x = dock.x, y = dock.y, z = dock.z }
local upper = { kind = "dock", id = 1030, map = dock.map, x = dock.x, y = dock.y, z = 140.495 }
for _, reverse in ipairs({ false, true }) do
	local got = many(ns.TaxiNodes[25], { lower, upper }, reverse)
	assert(type(got[1]) == "number", "the baked dock floor is reachable")
	assert(got[2] == "unreachable", "the batch cannot use the lower dock's costs on the upper floor")
end

-- the island: proved unreachable from far off in both directions, and reached from its foot
local far = { map = 1, x = -2300, y = -400 }
for _, reverse in ipairs({ false, true }) do
	local t = os.clock()
	local got = many(far, { island }, reverse)[1]
	assert(got == "unreachable", "the island from far off: " .. tostring(got))
	print(
		("island %s: unreachable in %.0f ms"):format(
			reverse and "to far off" or "from far off",
			(os.clock() - t) * 1000
		)
	)
end
assert(type(many(foot, { island })[1]) == "number", "the island is reached from its foot")
-- A walk ending on a layer entrance whose steep triangle at a seam leaves its tile only across that seam (#1575). From
-- the second start, the goal's own search over its tiles pins crossings no downhill walk passes and reaches none of
-- their nodes; the walk is found by turn points. The entrance's yards come from its steps (1/15 yd), so they lie a
-- float's hair off the seam, where the point still stands on its floor.
do
	local entrance = { x = -4563 / 15, y = -8000 / 15, z = 59.37, triangle = { row = 130, col = 132, t = 854 } }
	for _, case in ipairs({
		{ x = -466.93, y = -1597.33, z = 91.57, yards = 1114.4 },
		{ x = -7004 / 15, y = -23960 / 15, z = 91.56640625, yards = 1113.9 },
	}) do
		local w = Mesh.Walk(1, case, entrance)
		assert(
			w and math.abs(w.length - case.yards) < 1,
			("the entrance on a seam is reached across it: %s"):format(tostring(w and w.length))
		)
		-- priced apart, the batch's own search of the entrance's tile backs Spread with turn points the same way
		local priced = exact(case, entrance)
		assert(
			type(priced) == "number" and math.abs(priced - case.yards) < 1,
			("the entrance on a seam is priced across it: %s"):format(tostring(priced))
		)
	end
	local w = Mesh.Walk(1, { x = -466.93, y = -1597.33, z = 91.57 }, { x = entrance.x, y = entrance.y })
	assert(w, "a point a hair off the seam with no height stands on its floor")
end
print("mesh_coarse_spec: ok")
