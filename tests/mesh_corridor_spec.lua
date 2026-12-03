-- Routing/MeshCorridor.lua on built tiles (tests/mesh_build.lua): a corridor's ends are the nodes the baked reach arcs
-- join to each point. Steep ground walked down only cuts a shelf and a pit off from their tiles' gates; the corridor
-- answers those walks unreachable from the arcs, as every tile does, and never searches the tiles beyond.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local build = require("mesh_build")
local ns = env.load()
local Mesh, T = ns.Mesh, ns.MeshTile

local ROW, COL = 40, 40

-- A (ROW, COL) is flat at 50 yd across the whole tile. B beside it (COL + 1) is floor at 50 yd by the shared border,
-- then steep ground up to a shelf at 100 yd. C on A's other side (COL - 1) is floor at 50 yd by its border, then steep
-- ground down into a pit at 0 yd.
local a, b, c = build.tile(ROW, COL), build.tile(ROW, COL + 1), build.tile(ROW, COL - 1)
local function steep(_, j)
	return j >= 5 and j < 10
end
build.grid(a, {
	x0 = 16,
	y0 = 16,
	n = 10,
	m = 40,
	s = 200,
	z = function()
		return 50
	end,
})
build.grid(b, {
	x0 = 16,
	y0 = 5016,
	n = 10,
	m = 15,
	s = 200,
	z = function(_, j)
		return 50 + math.max(0, math.min(50, (10 - j) * 10))
	end,
	steep = steep,
})
build.grid(c, {
	x0 = 16,
	y0 = 16,
	n = 10,
	m = 15,
	s = 200,
	z = function(_, j)
		return 50 - math.max(0, math.min(50, (j - 5) * 10))
	end,
	steep = steep,
})
local tiles = { [ROW * 100 + COL] = a, [ROW * 100 + COL + 1] = b, [ROW * 100 + COL - 1] = c }
build.gates(tiles)
-- The reach the bake draws for B and C (docs/nav-format.md 4.5): the floor by A's border is component 1, joined both
-- ways to the gates; the shelf (or pit), at height `z` half-yards, is component 2, and the one arc between them runs
-- down the steep ground.
local function split(tile, z, down)
	tile.comp, tile.ncomp, tile.arcs = {}, 2, { down and { 1, 2 } or { 2, 1 } }
	for t, tri in ipairs(tile.tris) do
		tile.comp[t] = tile.cls[t] == 1 and 0 or tile.verts[tri[1]][3] == z and 2 or 1
	end
	for n = 0, #tile.gates - 1 do
		tile.arcs[#tile.arcs + 1] = { 1, 3 + n }
		tile.arcs[#tile.arcs + 1] = { 3 + n, 1 }
	end
end
split(b, 200, false)
split(c, 0, true)
build.install(env, 1, tiles)

local function at(col, ix, iy, z)
	local x, y = build.world(ROW, col, ix, iy)
	return { x = x, y = y, z = z }
end
local ground, shelf, pit = at(COL, 1000, 4000, 50), at(COL + 1, 1000, 5300, 100), at(COL - 1, 1000, 2800, 0)

-- the tiles whose ground a walk on `map` (1 unless given) searches
local bound
local bind = T.Bind
T.Bind = function(tile)
	if bound then
		bound[tile.col - COL] = true
	end
	return bind(tile)
end
local function walk(p, q, opts, map)
	bound = {}
	local w, why = Mesh.Walk(map or 1, p, q, opts)
	local seen = bound
	bound = nil
	return w, why, seen
end

for _, case in ipairs({
	{ "floor to shelf", ground, shelf, -1 },
	{ "pit to floor", pit, ground, 1 },
}) do
	local name, p, q, beyond = case[1], case[2], case[3], case[4]
	local w, why, seen = walk(p, q)
	assert(not w and why == "unreachable", name .. ": no walk up steep ground")
	assert(not seen[beyond], name .. ": the tile beyond the corridor is never searched")
	assert(not walk(p, q, { corridor = false }), name .. ": every tile agrees")
	local back = assert(walk(q, p), name .. ": walked back down")
	local all = assert(walk(q, p, { corridor = false }), name .. ": walked back down, every tile")
	-- every tile turns on steep ground only at its edges' 2 yd grid points (Mesh.lua shore): within one gap per turn
	local slack = 2 * (#all.points - 2)
	assert(back.length <= all.length + 1e-9 and all.length - back.length <= slack, name .. ": corridor and every tile")
	assert(not back.stats.fallback, name .. ": the corridor holds the walk back")
end
print("corridor: steep ground cuts the shelf and the pit off at once, walks back down agree")

-- Falls and steps on the corridor: a record off the edge that leaves grid vertex (i, j) of `from` (vertex ids `fv`),
-- its ledge at that edge's ledge point, to grid vertex (k, l) of `into` (`iv`), the landing that vertex's lattice point
-- on a triangle holding it.
local function record(from, fv, i, j, into, iv, k, l, o)
	local function holding(tile, v)
		for t, tri in ipairs(tile.tris) do
			for n, u in ipairs(tri) do
				if u == v then
					return build.tri(t), n - 1
				end
			end
		end
	end
	local s, e = fv[i * 10000 + j], iv[k * 10000 + l]
	local start, edge = holding(from, s)
	from.falls[#from.falls + 1] = {
		step = o.step,
		height = o.height,
		cs = 150,
		start = start,
		edge = edge,
		drow = into.row - from.row,
		dcol = into.col - from.col,
		finish = (holding(into, e)),
		landing = { into.verts[e][1], into.verts[e][2] },
	}
end

-- Walks p to q on `map` with falls `falls`: reachable or not as `want`, and when reachable held by the corridor and as
-- long as the walk over every tile.
local function check(map, p, q, falls, want, what)
	local w = Mesh.Walk(map, p, q, { falls = falls })
	what = string.format("%s, falls %s", what, tostring(falls))
	assert((w ~= nil) == want, what .. (want and ": a walk" or ": no walk"))
	if w then
		assert(w.stats.corridor == 2 and not w.stats.fallback, what .. ": the corridor holds it")
		local all = assert(Mesh.Walk(map, p, q, { falls = falls, corridor = false }), what .. ": every tile")
		assert(math.abs(all.length - w.length) < 1e-9, what .. ": corridor and every tile")
	else
		assert(not Mesh.Walk(map, p, q, { falls = falls, corridor = false }), what .. ": every tile agrees")
	end
end

local function flat(z)
	return function()
		return z
	end
end

-- A ledge in A (10 yd up, off every border) and ground in B, joined only by a record from the ledge into B: a fall
-- crosses only with falls allowed, a step always.
for map, step in pairs({ [2] = false, [3] = true }) do
	local p, q = build.tile(ROW, COL), build.tile(ROW, COL + 1)
	local pv = build.grid(p, { x0 = 416, y0 = 216, n = 4, m = 4, s = 200, z = flat(60) })
	local qv = build.grid(q, { x0 = 216, y0 = 7016, n = 19, m = 5, s = 200, z = flat(50) })
	record(p, pv, 2, 0, q, qv, 3, 4, { step = step, height = step and 0 or 10 })
	local set = { [ROW * 100 + COL] = p, [ROW * 100 + COL + 1] = q }
	build.gates(set)
	build.install(env, map, set)
	local ledge, low = at(COL, 816, 616, 60), at(COL + 1, 2016, 7516, 50)
	local what = step and "a step across the border" or "a fall across the border"
	for _, falls in ipairs({ true, false }) do
		check(map, ledge, low, falls, step or falls, what)
		check(map, low, ledge, falls, false, what .. ", back")
	end
end
print("corridor: a fall into the next tile crosses only with falls allowed, a step always")

-- In A a ledge (piece 1) falls 10 yd onto the ground (piece 0, at B's border) and the ground falls 10 yd into a pit
-- (piece 2): a walk from the ledge leaves its piece only by the fall, and one to the pit the reverse search joins to
-- A's gates only back up the fall. A's reach is the bake's: components ledge 1, ground 2 and pit 3, its one gate
-- vertex 4, falls arcs 1 -> 2 -> 3, and the gate and the ground joined both ways. Nothing leaves the pit, so a walk out
-- of it is unreachable before any in-tile search.
do
	local p, q = build.tile(ROW, COL), build.tile(ROW, COL + 1)
	local lv = build.grid(p, { x0 = 416, y0 = 2016, n = 4, m = 5, s = 200, z = flat(60), piece = 1 })
	local ledgeTris = #p.tris
	local gv = build.grid(p, { x0 = 216, y0 = 16, n = 19, m = 9, s = 200, z = flat(50) })
	local groundTris = #p.tris
	local pv = build.grid(p, { x0 = 2416, y0 = 2016, n = 5, m = 5, s = 200, z = flat(40), piece = 2 })
	p.comp, p.ncomp = {}, 3
	for t = 1, #p.tris do
		p.comp[t] = t <= ledgeTris and 1 or t <= groundTris and 2 or 3
	end
	p.arcs = { { 1, 2, true }, { 2, 3, true }, { 2, 4 }, { 4, 2 } }
	build.grid(q, { x0 = 216, y0 = 7016, n = 19, m = 5, s = 200, z = flat(50) })
	record(p, lv, 3, 0, p, gv, 4, 9, { height = 10 })
	record(p, gv, 14, 9, p, pv, 3, 0, { height = 10 })
	local set = { [ROW * 100 + COL] = p, [ROW * 100 + COL + 1] = q }
	build.gates(set)
	assert(#p.gates == 1, "A's one gate, at B's border")
	build.install(env, 4, set)
	local ledge, hole, low = at(COL, 816, 2516, 60), at(COL, 2916, 2516, 40), at(COL + 1, 2016, 7516, 50)
	for _, falls in ipairs({ true, false }) do
		check(4, ledge, low, falls, falls, "off the ledge by an in-tile fall")
		check(4, low, hole, falls, falls, "into the pit by an in-tile fall")
	end
	local run, searched = Mesh.Run, 0
	Mesh.Run = function(...)
		searched = searched + 1
		return run(...)
	end
	local w, why = Mesh.Walk(4, hole, low, { falls = true })
	Mesh.Run = run
	assert(not w and why == "unreachable" and searched == 0, "out of the pit: no arc, so no in-tile search")
end
print("corridor: in-tile falls join a start and a goal to their gates with falls allowed, and only then")
print("corridor: the reach arcs rule a start's gates out before any in-tile search")

-- Three tiles in a row: the middle one's high ground (piece 1, at the first tile's border) falls 10 yd onto its low
-- ground (piece 0, at the last tile's border), and its graph's one edge, gate to gate, is a falls edge. Without falls
-- the graph has no route, so the walk is unreachable at once and the middle tile is never searched.
do
	local l, m, r = build.tile(ROW, COL - 1), build.tile(ROW, COL), build.tile(ROW, COL + 1)
	build.grid(l, { x0 = 216, y0 = 16, n = 19, m = 5, s = 200, z = flat(60) })
	local hv = build.grid(m, { x0 = 216, y0 = 7016, n = 19, m = 5, s = 200, z = flat(60), piece = 1 })
	local lv = build.grid(m, { x0 = 216, y0 = 16, n = 19, m = 5, s = 200, z = flat(50) })
	build.grid(r, { x0 = 216, y0 = 7016, n = 19, m = 5, s = 200, z = flat(50) })
	record(m, hv, 4, 0, m, lv, 4, 5, { height = 10 })
	local set = { [ROW * 100 + COL - 1] = l, [ROW * 100 + COL] = m, [ROW * 100 + COL + 1] = r }
	build.gates(set)
	assert(#m.gates == 2 and m.gates[1].side == 2 and m.gates[2].side == 3, "the low gate, then the high")
	build.install(env, 5, set, { [ROW * 100 + COL] = { { 1, 0, 6000, 1 } } })
	local p, q = at(COL - 1, 2016, 516, 60), at(COL + 1, 2016, 7516, 50)
	local w = assert(walk(p, q, { falls = true }, 5), "down the middle tile's fall")
	assert(w.stats.corridor == 3 and not w.stats.fallback, "the falls edge carries the corridor")
	local w2, why, seen = walk(p, q, { falls = false }, 5)
	assert(not w2 and why == "unreachable" and not seen[0], "no route without falls, the middle tile never searched")
end
print("corridor: a falls edge is taken only with falls allowed")

-- Two strips of A (components 1 and 2, no ground between them) each reach B's border, and B joins them: the reach arcs
-- prove no walk inside A joins the strips, so a walk between them takes the corridor out through B and back. With A
-- alone, no gate leaves either strip, so the walk is unreachable before any search.
for map, beside in pairs({ [6] = true, [7] = false }) do
	local p = build.tile(ROW, COL)
	build.grid(p, { x0 = 216, y0 = 16, n = 4, m = 10, s = 200, z = flat(50) })
	local first = #p.tris
	build.grid(p, { x0 = 2216, y0 = 16, n = 4, m = 10, s = 200, z = flat(50) })
	p.comp, p.ncomp = {}, 2
	for t = 1, #p.tris do
		p.comp[t] = t <= first and 1 or 2
	end
	local set = { [ROW * 100 + COL] = p }
	if beside then
		local q = build.tile(ROW, COL + 1)
		build.grid(q, { x0 = 216, y0 = 7016, n = 15, m = 5, s = 200, z = flat(50) })
		set[ROW * 100 + COL + 1] = q
	end
	build.gates(set)
	p.arcs = beside and { { 1, 3 }, { 3, 1 }, { 2, 4 }, { 4, 2 } } or {}
	build.install(env, map, set)
	local one, two = at(COL, 616, 1016, 50), at(COL, 2616, 1016, 50)
	local run, runs = Mesh.Run, 0
	Mesh.Run = function(...)
		runs = runs + 1
		return run(...)
	end
	local w, why = Mesh.Walk(map, one, two)
	Mesh.Run = run
	if beside then
		assert(w and w.stats.corridor == 2 and not w.stats.fallback, "between the strips: the corridor through B")
		local all = assert(Mesh.Walk(map, one, two, { corridor = false }), "between the strips: every tile")
		assert(math.abs(all.length - w.length) < 1e-9, "between the strips: corridor and every tile")
	else
		assert(not w and why == "unreachable" and runs == 0, "between the strips, A alone: unreachable, no search")
		assert(not Mesh.Walk(map, one, two, { corridor = false }), "between the strips, A alone: every tile agrees")
	end
end
print("corridor: a walk inside one tile the reach arcs split takes the corridor, or is unreachable at once")

-- Every built tile's far copy (docs/nav-format.md 4.6) decodes the full tile's graph: the same gates, incoming list,
-- nodes and edges, and for each ledge node the record the corridor reads, with its ledge point, landing tile, height
-- and cost. So a route over far copies is the route over full tiles: the gate to gate costs are the same.
local function costs(tile)
	local out = {}
	for g = 0, tile.ngates - 1 do
		local cost, open = { [g] = 0 }, { g }
		while #open > 0 do
			table.sort(open, function(p, q)
				return cost[p] > cost[q]
			end)
			local n = table.remove(open)
			local to, ec, ef = {}, {}, {}
			for i = 1, T.Edges(tile, n, to, ec, ef) do
				local g2 = cost[n] + ec[i]
				if not cost[to[i]] or g2 < cost[to[i]] then
					cost[to[i]], open[#open + 1] = g2, to[i]
				end
			end
		end
		for h = 0, tile.ngates - 1 do
			out[g * tile.ngates + h] = cost[h] or false
		end
	end
	return out
end
local function same(x, y, what)
	assert(type(x) == type(y), what)
	if type(x) ~= "table" then
		assert(x == y, what .. ": " .. tostring(x) .. " against " .. tostring(y))
		return
	end
	for k, v in pairs(x) do
		same(v, y[k], what .. "." .. tostring(k))
	end
	for k in pairs(y) do
		assert(x[k] ~= nil, what .. "." .. tostring(k) .. " only in the far copy")
	end
end
local checked, ledges, routes = 0, 0, 0
for map = 1, 5 do
	for key in pairs(ShortestPathForeverMesh[map].index) do
		local row, col = math.floor(key / 100), key % 100
		T.Clear()
		local full = T.Graph(T.Gates(T.Geometry(T.Get(map, row, col))))
		local far = T.Graph(T.Gates(T.GetFar(map, row, col)))
		local what = string.format("map %d tile %d", map, key)
		assert(far.far and not far.s1:find(".") and far.nportals == 0, what .. ": a far copy holds no geometry")
		for _, k in ipairs({ "ngates", "nincoming", "nnodes", "nedges", "incoming", "landingNode" }) do
			same(full[k], far[k], what .. " " .. k)
		end
		for _, k in ipairs({ "node", "ref", "first", "to", "cost", "flag" }) do
			same(full[k], far[k], what .. " " .. k)
		end
		for g = 1, full.ngates do
			same(full.gate[g], far.gate[g], what .. " gate " .. g)
			same({ T.GateMid(full, g) }, { T.GateMid(far, g) }, what .. " gate midpoint " .. g)
		end
		for n = 1, full.nnodes do
			if full.node[n] == 1 then
				local f = full.ref[n] + 1
				local fr, cr = T.Record(full, f), T.Record(far, f)
				for _, k in ipairs({ "step", "row", "col", "here", "qx", "qy", "height", "cost" }) do
					assert(fr[k] == cr[k], string.format("%s record %d %s: %s against %s", what, f, k, fr[k], cr[k]))
				end
				ledges = ledges + 1
			end
		end
		local fc = costs(far)
		same(costs(full), fc, what .. " gate to gate costs")
		for _, g in pairs(fc) do
			routes = routes + (g and 1 or 0)
		end
		checked = checked + 1
	end
end
assert(ledges > 0 and routes > 0, "the far copies hold cross-tile records and gate to gate routes")
print(
	string.format(
		"corridor: %d far copies decode their tiles' graphs (%d ledges, %d gate routes)",
		checked,
		ledges,
		routes
	)
)
