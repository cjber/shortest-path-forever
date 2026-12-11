-- The journey's end-spread store: one spread per endpoint, direction, swimming mode and hazard profile. The same
-- endpoint reused across two searches is spread once; a changed floor, direction, swim mode or hazard profile is a
-- different key. The store keeps spreads for reuse until the journey drops it; a released store recomputes.
local ns = {
	Mesh = {
		KEY = 100,
		Has = function()
			return true
		end,
		Release = function() end,
	},
	MeshTile = { STEPS = 1, SWIM = 3, ROW = 10, Check = function() end, clock = os.clock },
	MeshWalk = {},
	MeshSight = {},
	MeshCoarse = {},
}
local Mesh, Tile, Walk, Coarse = ns.Mesh, ns.MeshTile, ns.MeshWalk, ns.MeshCoarse
local spreads, gatePasses, exactWalks = 0, 0, 0
local weak = setmetatable({}, { __mode = "k" })
function Mesh.Begin() end
function Mesh.Queue(callback, run)
	return { run = run, callback = callback }
end
function Tile.At(x)
	return x, 0
end
function Tile.class(_, t)
	return t == 2 and 2 or 0
end
function Walk.place(_, p)
	local tile = { key = p.x * Tile.ROW, row = p.x, col = 0 }
	weak[tile] = true
	local function placed(t)
		return { tile = tile, x = p.x, y = p.y, z = t, t = t }
	end
	return p.z and { placed(p.z) } or { placed(1), placed(2) }
end
function Walk.tileNodes(_, tile)
	return { [1] = { t = 1, x = tile.row, y = 0 } }
end
local function line(to, cost)
	return { { x = to.x, y = to.y }, { x = to.x, y = to.y, z = to.z, link = cost } }
end
function Walk.walk(_, _, to)
	exactWalks = exactWalks + 1
	return { points = line(to, 97) }
end
function Walk.addPath(out, path)
	out[1], out[2] = path[1], path[2]
end
Walk.addReversed = Walk.addPath
function Walk.pin() end
function Walk.finish(path)
	return path
end
function Walk.corridor(_, opts)
	return {
		graph = function(row)
			return { key = row * Tile.ROW }
		end,
		endSpread = function(_, points, _, options)
			spreads = spreads + 1
			local t = points[1]
			local rate = (opts.rate and opts.rate(t.tile, t.t, t.x, t.y) or 1)
			local price = (t.t + #points * 4 + (options.reverse and 10 or 0)) * rate
			local marker = {}
			weak[marker] = true
			return {
				cost = { price },
				path = function()
					assert(marker)
					return price, line(t, price), 1
				end,
			}
		end,
		pass = function(seeds)
			gatePasses = gatePasses + 1
			local seed = assert(seeds[1])
			local id = seed[1].key * Mesh.KEY + seed[2]
			return { run = function() end, done = { [id] = seed[3] }, parent = {}, real = { [id] = 0 } }
		end,
	}
end

function Coarse.Get()
	return {
		first = { [0] = 1, [2] = 2, [3] = 3 },
		last = { [0] = 1, [2] = 2, [3] = 3 },
		node = { 1, 2001, 3001 },
		sq = { 0, 2, 3 },
	}
end
function Coarse.Square(row)
	return row
end
function Coarse.Tiles(square)
	local available = true
	return function()
		if available then
			available = false
			return square, 0
		end
	end
end
function Coarse.Touching(a, b)
	return math.abs(a - b) <= 1
end
function Coarse.PlaceOf() end
function Coarse.Reverse() end
function Coarse.Has()
	return true
end
function Coarse.Connected(_, _, want)
	return want[3] == nil
end
function Coarse.Search(_, _, seeds, lengths)
	local src = next(seeds)
	local st = { done = {}, real = {}, parent = {} }
	if src then
		st.done[src], st.real[src] = seeds[src], lengths[src]
	end
	function st.run(want)
		local dest = next(want)
		if not src then
			return
		end
		st.done[dest], st.real[dest], st.parent[dest] = seeds[src], lengths[src], src
		return dest
	end
	function st.top() end
	return st
end

assert(loadfile("Routing/MeshPhase.lua"))("SPF", ns)
assert(loadfile("Routing/MeshEnds.lua"))("SPF", ns)
assert(loadfile("Routing/MeshPath.lua"))("SPF", ns)
assert(loadfile("Routing/MeshBatch.lua"))("SPF", ns)
local origin, destination = { x = 0, y = 0, z = 1 }, { x = 2, y = 0, z = 1 }
local store = ns.MeshEnds.Store()
local function batch(from, to, reverse, water, hazard, entries)
	local result
	local queued = Mesh.FindMany(0, from, { to }, water, reverse, hazard, function(_, cost)
		result = cost
	end, function()
		return false
	end, entries, reverse and "goal" or "start", reverse and nil or "goal")
	queued.job.run()
	return assert(result)
end
local function probe(from, to, entries, role)
	local result
	local job = Mesh.FindCost(0, from, to, function(cost)
		result = cost
	end, true, nil, entries, role)
	job.run()
	return assert(result)
end
local plain = batch(origin, destination, false, true, nil, store)
assert(spreads == 2 and gatePasses == 2)
assert(probe(origin, destination, store, "start") == plain, "cost probe and batch price the same walk")
assert(batch(destination, origin, true, true, nil, store) == plain, "opposite visitor reuses its matching directions")
assert(spreads == 2 and gatePasses == 2, "both exact visitors reuse the store's spreads and entrance rows")
assert(batch(origin, destination, true, true, nil, store) == plain and spreads == 4, "direction is part of the key")
local upper = { x = 0, y = 0, z = 2 }
local dual = { x = 0, y = 0 }
local upperCost = batch(upper, destination, false, true, nil, store)
local dualCost = batch(dual, destination, false, true, nil, store)
assert(upperCost ~= dualCost and dualCost ~= plain, "the ordered floor alternatives are part of the key")
assert(batch(upper, destination, false, false, nil, store) > upperCost, "the swim rate is part of the key")
local function profile(multiplier)
	return {
		ConnectorWalk = function()
			return false
		end,
		Point = function()
			return multiplier
		end,
	}
end
local one, two = profile(2), profile(3)
assert(batch(upper, destination, false, true, one, store) > upperCost)
assert(batch(upper, destination, false, true, two, store) > batch(upper, destination, false, true, one, store))
assert(
	probe(origin, { x = 3, y = 0, z = 1 }, store, "start") == 97 and exactWalks == 1,
	"disconnected coarse probe still walks"
)
-- A new start drops the old start's spreads; the journey's goal entries stay.
local first = { { tile = { key = 1 }, t = 1, x = 0, y = 0, z = 1 } }
local nextStart = { { tile = { key = 2 }, t = 1, x = 1, y = 0, z = 1 } }
ns.MeshEnds.KeepStart(store, 0, first, true, nil)
store.spreads[false].startOnly = {}
store.start.startOnly = true
ns.MeshEnds.KeepStart(store, 0, nextStart, true, nil)
assert(store.spreads[false].startOnly == nil, "a new start drops the old start's spreads")
local released = setmetatable({ store }, { __mode = "v" })
store = nil
assert(store == nil, "the journey's store is dropped")
collectgarbage("collect")
assert(released[1] == nil and next(weak) == nil, "dropping the store releases its spreads and placed tiles")
local before = spreads
assert(probe(origin, destination, nil, "start") == plain and spreads == before + 2, "a released store recomputes")
print("journey end store ok")
