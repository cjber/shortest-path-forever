---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- Walks between world points on the triangle mesh. A walk that leaves its tile crosses one of the tile's gates or
-- ledges, so:
--   1. each end's polygon search (Mesh.Spread) costs the walk from that end to the nodes of its tile, under a limit on
--      the walk's cost that rises a round at a time;
--   2. the bake's gate graph carries those costs from the start tile's nodes on to the goal tile's, by A* toward the
--      goal, until a walk under the limit is found;
--   3. the line: each end's funnel to its chosen node, and each gate-graph edge drawn by a search inside its tile.
-- With both ends in one tile or touching ones, the search over just those tiles is a candidate too.
---@class SPFMesh
local Mesh = ns.Mesh
local T = ns.MeshTile
local abs, floor, max, min, sqrt = math.abs, math.floor, math.max, math.min, math.sqrt
local STEPS, KEY, Check = T.STEPS, Mesh.KEY, T.Check
local ORIGIN, GRID = T.ORIGIN, T.GRID

-- A world point { x, y, z, band } (yards, z and band optional) on the mesh: its tile, triangle and global position in
-- steps, on the triangle the point stands or lands on (MeshTile.Locate), moved onto the nearest triangle when it
-- stands off the mesh (`off`), or nil when the map has none. Start and goal take the same rule: a goal is a place to
-- stand. The bake keeps only the floors a walk reaches, so a point over a removed roof or island may have no floor in
-- its own tile: the nearest is searched in the tiles round it, ring by ring, until no tile left is nearer than the
-- best found. With no height, the player's height band (Band.lua) picks among the floors holding the point the
-- smallest triangle it holds; a band holding none of them is no measurement, as in MeshFloor.lua. With neither, a
-- point on the mesh names no floor: every floor holding it is an end, and the walk takes the cheapest. Returns the
-- placed ends, one or more, all at the point's plane position.
local function place(map, p)
	local row, col = T.At(p.x, p.y)
	local X, Y = p.x * STEPS, p.y * STEPS
	local tile, t, rank = Mesh.Use(row, col), nil, nil
	if tile and p.z == nil and p.band then
		T.Stack(tile, X, Y, function(u)
			if (not t or u < t) and ns.Band.Holds(p.band, T.Height(tile, u, X, Y), T.HEIGHT_ERROR) then
				t = u
			end
		end)
		rank = t and 0
	end
	local banded = t ~= nil
	if tile and not t then
		local _
		t, _, rank = T.Locate(tile, X, Y, p.z)
	end
	if not t then
		tile = nil
	end
	-- A tile's triangles lie inside its square widened by the bias (MeshTile.Parse's gx), so one whose square is no
	-- nearer in the plane than the best found holds none nearer in space either.
	local span, bias = T.TILE_STEPS, T.XY_BIAS
	local function probe(i, j)
		if i < 0 or i >= GRID or j < 0 or j >= GRID then
			return
		end
		local x0, y0 = (ORIGIN - i) * span - bias, (ORIGIN - j) * span - bias
		local gx = max(x0 - X, 0, X - x0 - span - 2 * bias)
		local gy = max(y0 - Y, 0, Y - y0 - span - 2 * bias)
		-- the index says which tiles exist, so the empty squares of a sparse map cost no load
		local u = (not tile or gx * gx + gy * gy < rank) and T.Has(map, i, j) and Mesh.Use(i, j)
		if u then
			local v, _, k = T.Locate(u, X, Y, p.z)
			if v and (not tile or k < rank) then
				tile, t, rank = u, v, k
			end
		end
	end
	for r = 1, GRID - 1 do
		if tile and rank <= max(0, (r - 1) * span - bias) ^ 2 then
			break
		end
		Check()
		for d = -r, r do
			probe(row - r, col + d)
			probe(row + r, col + d)
		end
		for d = 1 - r, r - 1 do
			probe(row + d, col - r)
			probe(row + d, col + r)
		end
	end
	if not tile then
		return nil
	end
	local x, y, d = T.Nearest(tile, t, X, Y)
	if d > 0 or p.z ~= nil or banded then
		return { { tile = tile, t = t, x = x, y = y, z = T.Height(tile, t, x, y), off = d > 0 } }
	end
	local ends = {}
	T.Stack(tile, X, Y, function(u)
		ends[#ends + 1] = { tile = tile, t = u, x = x, y = y, z = T.Height(tile, u, x, y), off = false }
	end)
	return ends
end

local NONE = {}

local function dist(ax, ay, bx, by)
	local dx, dy = ax - bx, ay - by
	return sqrt(dx * dx + dy * dy)
end

-- A binary heap of (f, id) in two parallel arrays, h.f and h.id, h.n long: a table per entry was a warm walk's largest
-- allocation.
local function newHeap()
	return { f = {}, id = {}, n = 0 }
end

local function hPush(h, f, id)
	local hf, hi = h.f, h.id
	local n = h.n + 1
	h.n = n
	while n > 1 do
		local p = floor(n / 2)
		if hf[p] <= f then
			break
		end
		hf[n], hi[n] = hf[p], hi[p]
		n = p
	end
	hf[n], hi[n] = f, id
end

-- The least entry's f and id, removed.
local function hPop(h)
	local hf, hi, n = h.f, h.id, h.n
	local topF, topId, lastF, lastId = hf[1], hi[1], hf[n], hi[n]
	hf[n], hi[n] = nil, nil
	n = n - 1
	h.n = n
	if n > 0 then
		local i = 1
		while true do
			local c = i * 2
			if c > n then
				break
			end
			if c < n and hf[c + 1] < hf[c] then
				c = c + 1
			end
			if lastF <= hf[c] then
				break
			end
			hf[i], hi[i] = hf[c], hi[c]
			i = c
		end
		hf[i], hi[i] = lastF, lastId
	end
	return topF, topId
end

-- Node n of `graph` (tile's far graph) as a point { t, x, y, z } on tile: a gate's point, a ledge record's start, or an
-- incoming record's landing.
local function nodePoint(tile, graph, n)
	local kind, ref = graph.node[n + 1], graph.ref[n + 1] + 1
	if kind == 0 then
		local gp = T.GatePoint(tile, ref)
		return gp and { t = gp.t, x = gp.x, y = gp.y, z = gp.z }
	elseif kind == 1 then
		local rec = T.Record(tile, ref)
		return { t = rec.start, x = rec.qx, y = rec.qy, z = T.Height(tile, rec.start, rec.qx, rec.qy) }
	end
	local inc = graph.incoming[ref]
	return { t = inc.finish, x = inc.lx, y = inc.ly, z = T.Height(tile, inc.finish, inc.lx, inc.ly) }
end

-- Tile's far graph, its node points kept on it (graph.nodeAt) as they are worked out; nil for a tile with none.
local function nodeGraph(map, tile)
	local graph = T.GetFar(map, tile.row, tile.col)
	if graph and not graph.nodeAt then
		T.Gates(graph)
		T.Graph(graph)
		T.Bind(tile)
		graph.nodeAt = {}
	end
	return graph or nil
end

-- Node n's point on tile (false for none), worked out once: a record node's reads its record, so the draw asks only for
-- the nodes its walk passes rather than every node of the tile.
local function nodeOf(map, tile, n)
	local graph = nodeGraph(map, tile)
	if not graph then
		return nil
	end
	local q = graph.nodeAt[n]
	if q == nil then
		q = nodePoint(tile, graph, n)
		if q then
			q.tile = tile
			q.polys = Mesh.PolysAt(q)
			q.tile = nil
		end
		q = q or false
		graph.nodeAt[n] = q
	end
	return q
end

-- Every node point of tile, by node: the end searches' targets.
local function tileNodes(map, tile)
	local graph = nodeGraph(map, tile)
	if not graph then
		return nil
	end
	for n = 0, graph.nnodes - 1 do
		nodeOf(map, tile, n)
		Check()
	end
	return graph.nodeAt
end

-- The points of a search's path (Mesh.Spread) added to `line`, each on `tile` unless it carries its own (a link's
-- landing), a link's cost turned to yards.
local function addPath(line, path, tile)
	for _, q in ipairs(path) do
		line[#line + 1] = {
			X = q[1],
			Y = q[2],
			fall = q.fall,
			link = q.link and q.link / STEPS,
			tile = q.tile or tile,
			t = q.tile and q.t,
		}
	end
end

-- The points of a search from a goal back (Mesh.Spread with reverse) added to `line` in walking order. The search ran
-- from the goal, so a link's mark (on the point ending it) sits on its ledge; in walking order it moves to the landing,
-- the point after the ledge.
local function addReversed(line, pathR, tile)
	for i = #pathR, 1, -1 do
		local q, nxt = pathR[i], pathR[i + 1] or NONE
		line[#line + 1] = {
			X = q[1],
			Y = q[2],
			fall = nxt.fall,
			link = nxt.link and nxt.link / STEPS,
			tile = nxt.tile or tile,
			t = nxt.tile and nxt.t,
		}
	end
end

-- The walk of a graph edge inside its tile, added to `line`. Spread pins one crossing per polygon edge, so through
-- steep ground, where the only walk may bend on an edge to stay downhill, it can miss a walk the baker's graph holds;
-- Run's turn points on those edges find it, so Run draws what Spread cannot. Returns whether it drew one.
local function drawEdge(line, map, tile, p, q, opts, stats)
	local o = { falls = opts.falls, rate = opts.rate, allow = { [tile.key] = true } }
	Mesh.Begin(map, o)
	local b = { tile = tile, t = q.t, x = q.x, y = q.y, z = q.z }
	local a = { tile = tile, t = p.t, x = p.x, y = p.y, z = p.z }
	local r, expanded = Mesh.Spread({ a }, { b })
	stats.expanded = stats.expanded + (expanded or 0)
	Mesh.Release()
	if r and r.cost[1] then
		local _, path = r.path(1)
		addPath(line, path, tile)
		return true
	end
	Mesh.Begin(map, o)
	local s = Mesh.Running()
	Mesh.Run({ a }, { b }, true)
	stats.expanded, stats.runDrawn = stats.expanded + s.expanded, stats.runDrawn + 1
	local chain = b.g and Mesh.Trace(b)
	Mesh.Release()
	for _, c in ipairs(chain or {}) do
		line[#line + 1] = { X = c.X, Y = c.Y, z = c.z, fall = c.fall, link = c.link, tile = tile }
	end
	return chain ~= nil
end

-- An end of the line stands on its placed end's triangle and height, not the floor nearest the walk's height so far:
-- an end on one of several stacked floors starts the walk on that floor.
local function pin(q, e)
	q.tile, q.t, q.z = e.tile, e.t, e.z
end

-- The gate graph's searches on `map` under opts (falls, rate, hazards, swim), counted in stats: the far graphs it
-- reads, and pass (A* or Dijkstra over them) and spread (a polygon search inside some tiles), which a walk
-- (plan) and a batch (Routing/MeshMany.lua) share.
local function corridor(map, opts, stats)
	-- the far graphs by tile key: a gate-graph state is tile.key * KEY + node
	-- decoded: how many far graphs this corridor has decoded
	local graphs, decoded = {}, 0
	local function graph(row, col)
		local key = row * T.ROW + col
		local g = graphs[key]
		if g == nil then
			g = T.GetFar(map, row, col) or false
			decoded = decoded + 1
			if g then
				T.Gates(g)
				T.Graph(g)
				if not g.gateNode then
					g.gateNode, g.recNode = {}, {}
					for n = 0, g.nnodes - 1 do
						if g.node[n + 1] == 0 then
							g.gateNode[g.ref[n + 1]] = n
						elseif g.node[n + 1] == 1 then
							g.recNode[g.ref[n + 1] + 1] = n
						end
					end
				end
			end
			graphs[key] = g
		end
		return g
	end
	local function graphOf(id)
		return graphs[floor(id / KEY)]
	end
	-- a node's point in the plane for the A* bound: a gate's middle, a ledge record's ledge, an incoming landing. A
	-- fall or step costs at least its run from ledge to landing, so the straight line from each stays consistent.
	local function at(g, n)
		local kind, ref = g.node[n + 1], g.ref[n + 1] + 1
		if kind == 0 then
			return T.GateMid(g, ref)
		elseif kind == 1 then
			return T.Ledge(g, ref)
		end
		return g.incoming[ref].lx, g.incoming[ref].ly
	end
	-- a node's edges out, decoded once and kept with the graph: the middle runs again under each new limit, and a warm
	-- walk reads them again. One flat array per graph, a node's run at g.outAt[n]: its edge count, then to, cost and flag
	-- per edge. A swimmer reads the tile's swum edges, kept apart.
	local eTo, eCost, eFlag = {}, {}, {}
	local swim = opts.swim
	local AT, FLAT = swim and "swimOutAt" or "outAt", swim and "swimOutFlat" or "outFlat"
	local function out(g, n)
		local outAt, flat = g[AT], g[FLAT]
		if not outAt then
			outAt, flat = {}, {}
			g[AT], g[FLAT] = outAt, flat
		end
		local o = outAt[n]
		if not o then
			o = #flat + 1
			local k = T.Edges(g, n, eTo, eCost, eFlag, swim)
			flat[o] = k
			for i = 1, k do
				local q = o + 3 * i - 2
				flat[q], flat[q + 1], flat[q + 2] = eTo[i], eCost[i], eFlag[i]
			end
			outAt[n] = o
		end
		return o, flat
	end
	local falls, hz = opts.falls, opts.hazards
	-- The hazard factor over a tile's whole ground, or false where it varies inside the tile. The searches rate a
	-- polygon by the factor at its middle (Routing/Mesh.lua rateOf), so on a tile of one factor every walk costs that
	-- factor times its baked cost. Kept by tile key, so the graphs the draw does not pass can go.
	local factors = {}
	local function factorOf(g)
		local f = factors[g.key]
		if f == nil then
			f = 1
			if hz then
				local x1, y1 = (T.ORIGIN + 1 - g.row) * T.TILE, (T.ORIGIN + 1 - g.col) * T.TILE
				f = hz.Uniform(map, x1 - T.TILE, y1 - T.TILE, x1, y1) or false
			end
			factors[g.key] = f
		end
		return f
	end
	-- A crossing between tiles is a step over their seam, rated by the factor at the point it steps over.
	local function crossRate(cx, cy)
		return hz and hz.Point(map, cx / STEPS, cy / STEPS) or 1
	end
	-- Where the walk from gate middle (x, y) to the peer gate's middle (px, py), both on the seam, steps over it: the
	-- point of the peer stretch lo..hi (steps along the border from the far tile's corner, as the baker gives them)
	-- nearest both, since only there do the two floors meet within a step. Returns the point and the walk's length.
	local function crossing(og, side, lo, hi, x, y, px, py)
		local alongY = side < 2
		local base = alongY and og.gy or og.gx
		local s, e = alongY and y or x, alongY and py or px
		local u, v = max(base + lo, min(base + hi, s)), max(base + lo, min(base + hi, e))
		if abs(s - v) + abs(v - e) < abs(s - u) + abs(u - e) then
			u = v
		end
		local cx, cy = alongY and x or u, alongY and u or y
		return cx, cy, dist(x, y, cx, cy) + dist(cx, cy, px, py)
	end
	-- On a tile whose factor varies inside it, an edge's walk is charged as the planner charges any walk baked without
	-- hazards (Journey/Hazards.lua Segment): its baked cost times the mean factor along the straight line between its
	-- nodes. Every factor is at least 1, so no edge costs less than its baked cost and the A* bound below holds.
	-- The middle runs again under each new limit, so each edge's charge is kept, by graph and its place in the graph's
	-- flat edge array; weak by graph, so the graphs keep lets go take their charges with them.
	local charged = setmetatable({}, { __mode = "k" })
	local function charge(g, x, y, m, i)
		local byEdge = charged[g]
		if not byEdge then
			byEdge = {}
			charged[g] = byEdge
		end
		local c = byEdge[i]
		if not c then
			local mx, my = at(g, m)
			c = hz.Segment(map, x / STEPS, y / STEPS, mx / STEPS, my / STEPS)
			byEdge[i] = c
		end
		return c
	end
	-- Every way on from node n of g at (x, y), the walk having its falls when `falls`: visit(og, m, cost, real, kind,
	-- fall, cx, cy) for each, cost as the search charges it and real its baked cost in steps, hazards aside.
	local function expand(g, n, x, y, visit)
		local f = factorOf(g)
		local o, flat = out(g, n)
		for i = o + 1, o + 3 * flat[o], 3 do
			if falls or flat[i + 2] % 2 == 0 then
				local m = flat[i]
				visit(g, m, (f or charge(g, x, y, m, i)) * flat[i + 1], flat[i + 1], "edge", flat[i + 2] % 2 == 1)
			end
		end
		local kind, ref = g.node[n + 1], g.ref[n + 1] + 1
		if kind == 0 then
			-- a crossing is the same both ways: from gate middle to gate middle through the peer stretch
			local gate = g.gate[ref]
			local orow, ocol = T.Beside(g.row, g.col, gate.side)
			local og = orow and graph(orow, ocol)
			if og then
				local peers = gate.peers
				for i = 1, #peers, 3 do
					local m = og.gateNode[peers[i]]
					if m then
						local px, py = at(og, m)
						local cx, cy, d = crossing(og, gate.side, peers[i + 1], peers[i + 2], x, y, px, py)
						visit(og, m, crossRate(cx, cy) * d, d, "cross", nil, cx, cy)
					end
				end
			end
		elseif kind == 1 then
			local rec = T.Record(g, ref)
			if rec.step or falls then
				local og = graph(rec.row, rec.col)
				local m = og and og.landingNode[T.RecordKey(g.key, ref)]
				if m then
					visit(og, m, rec.cost, rec.cost, rec.step and "step" or "fall")
				end
			end
		end
	end
	-- A graph's edges in: g.inAt[m] lists (from, place in the flat edge array) pairs for node m, built once from every
	-- node's edges out. A swimmer's are kept apart, as out's are.
	local IN = swim and "swimInAt" or "inAt"
	local function into(g, m)
		local inAt = g[IN]
		if not inAt then
			inAt = {}
			for u = 0, g.nnodes - 1 do
				local o, flat = out(g, u)
				for i = o + 1, o + 3 * flat[o], 3 do
					local list = inAt[flat[i]]
					if not list then
						list = {}
						inAt[flat[i]] = list
					end
					list[#list + 1], list[#list + 2] = u, i
				end
				Check()
			end
			g[IN] = inAt
		end
		return inAt[m] or NONE
	end
	-- expand's ways backwards: visit(og, m, ...) for each way from some node m on to node n of g, costed as expand costs
	-- it from m. A crossing's point comes from the far gate's own peer stretch, as the walk from there takes it.
	local function expandIn(g, n, x, y, visit)
		local f = factorOf(g)
		local list = into(g, n)
		local flat = g[FLAT]
		for k = 1, #list, 2 do
			local u, i = list[k], list[k + 1]
			if falls or flat[i + 2] % 2 == 0 then
				local ux, uy = at(g, u)
				visit(g, u, (f or charge(g, ux, uy, n, i)) * flat[i + 1], flat[i + 1], "edge", flat[i + 2] % 2 == 1)
			end
		end
		local kind, ref = g.node[n + 1], g.ref[n + 1] + 1
		if kind == 0 then
			local gate = g.gate[ref]
			local orow, ocol = T.Beside(g.row, g.col, gate.side)
			local og = orow and graph(orow, ocol)
			if og then
				local peers = gate.peers
				for i = 1, #peers, 3 do
					local m = og.gateNode[peers[i]]
					local far = m and og.gate[peers[i] + 1]
					local back = far and far.peers or NONE
					for j = 1, #back, 3 do
						if back[j] == ref - 1 then
							local px, py = at(og, m)
							local cx, cy, d = crossing(g, far.side, back[j + 1], back[j + 2], px, py, x, y)
							visit(og, m, crossRate(cx, cy) * d, d, "cross", nil, cx, cy)
						end
					end
				end
			end
		elseif kind ~= 1 then
			local inc = g.incoming[ref]
			local og = graph(inc.row, inc.col)
			local m = og and og.recNode[inc.f]
			if m then
				local rec = T.Record(og, inc.f)
				if rec.step or falls then
					visit(og, m, rec.cost, rec.cost, rec.step and "step" or "fall")
				end
			end
		end
	end
	-- A* over the gate graph from seeds { graph, node, cost } toward point (ax, ay). The bound is consistent, so a
	-- state's cost is final when it pops (st.done). st.run(limit, want, first, tiles) carries on until the cheapest open
	-- bound passes `limit`, or every state in `want` (or with `first` one of them) is done, or a state of a tile keyed in
	-- `tiles` is; it returns that state's id, and can be run again with a higher limit.
	-- With no point it is Dijkstra; with `back` it runs the ways backwards (expandIn), each node costing its walk on to
	-- the seeds, and how[id] names the way out of id toward them rather than the way in.
	local function pass(seeds, ax, ay, back)
		local step = back and expandIn or expand
		local function guess(x, y)
			return ax and dist(x, y, ax, ay) or 0
		end
		-- viaFall[id]: the edge reaching id is one whose walk takes its tile's falls (the bake's edge flag bit 0)
		-- crossX, crossY[id]: where the crossing reaching id steps over the seam
		local best, parent, how, h, done, viaFall = {}, {}, {}, newHeap(), {}, {}
		local crossX, crossY = {}, {}
		local function push(g, n, c, from, kind, fall, cx, cy)
			local id = g.key * KEY + n
			if not done[id] and (not best[id] or c < best[id]) then
				best[id], parent[id], how[id], viaFall[id] = c, from, kind, fall
				crossX[id], crossY[id] = cx, cy
				local x, y = at(g, n)
				hPush(h, c + guess(x, y), id)
			end
		end
		local curId, curC
		local function visit(og, m, cost, _, kind, fall, cx, cy)
			push(og, m, curC + cost, curId, kind, fall, cx, cy)
		end
		for _, sd in ipairs(seeds) do
			push(sd[1], sd[2], sd[3], nil, "seed")
		end
		local st = { done = done, parent = parent, how = how, viaFall = viaFall, crossX = crossX, crossY = crossY }
		-- the least bound still open, or nil once the search has settled all it reaches
		function st.top()
			return h.n > 0 and h.f[1] or nil
		end
		-- a seed added later; a state already settled keeps its cost
		function st.seed(g, n, c)
			push(g, n, c, nil, "seed")
		end
		-- settles the cheapest open state and returns its id, or false when that entry was stale
		function st.pop()
			local topF, id = hPop(h)
			local g, n, c = graphOf(id), id % KEY, best[id]
			local x, y = at(g, n)
			if done[id] or topF > c + guess(x, y) + 1e-6 then
				return false
			end
			done[id] = c
			curId, curC = id, c
			step(g, n, x, y, visit)
			Check()
			return id
		end
		function st.run(limit, want, first, tiles)
			local left = 0
			for id in pairs(want or NONE) do
				if not done[id] then
					left = left + 1
				end
			end
			while h.n > 0 do
				if limit and h.f[1] > limit then
					return
				end
				local id = st.pop()
				if id then
					-- a state wanted goes back before a halt, which would lose it: once done it never pops again
					if tiles and tiles[graphOf(id).key] then
						return id
					end
					if want and want[id] then
						left = left - 1
						if left == 0 or first then
							return id
						end
					end
					if st.halt and st.halt() then
						return "halt"
					end
				end
			end
		end
		return st
	end
	local function spread(allow, from, to, o)
		Mesh.Begin(map, { falls = falls, rate = opts.rate, allow = allow })
		local r, expanded = Mesh.Spread(from, to, o)
		Mesh.Release()
		stats.expanded, stats.searches = stats.expanded + (expanded or 0), stats.searches + 1
		return r
	end
	return {
		graph = graph,
		graphOf = graphOf,
		at = at,
		expand = expand,
		expandIn = expandIn,
		pass = pass,
		spread = spread,
		decoded = function()
			return decoded
		end,
		-- keeps only the graphs of tile keys `keys`, the rest let go
		keep = function(keys)
			local kept = {}
			for key in pairs(keys) do
				kept[key] = graphs[key]
			end
			graphs = kept
		end,
	}
end

-- The gate-graph steps of a walk added to `line`: order holds its node ids (corridor's) in walking order, and how,
-- viaFall, crossX and crossY at i say how the walk reaches order[i] from order[i - 1].
local function middleLine(line, map, C, opts, stats, order, how, viaFall, crossX, crossY)
	local graphOf, falls = C.graphOf, opts.falls
	for i = 2, #order do
		local g, n = graphOf(order[i]), order[i] % KEY
		local kind = how[i]
		Mesh.Begin(map, {})
		local tile = Mesh.Use(g.row, g.col)
		Mesh.Release()
		if kind == "edge" then
			local p0 = graphOf(order[i - 1]) == g and nodeOf(map, tile, order[i - 1] % KEY) or nil
			local p1 = nodeOf(map, tile, n)
			-- an edge whose walk takes no fall is drawn without them, so its tile's records are never read
			local o = { falls = falls and viaFall[i], rate = opts.rate }
			-- the graph holds this walk, so a tile search that finds none is a bug, never a straight line
			if not (p0 and p1 and drawEdge(line, map, tile, p0, p1, o, stats)) then
				error(string.format("gate-graph edge in tile %d/%d not drawn", g.row, g.col))
			end
		elseif kind == "fall" or kind == "step" then
			-- the landing ends a link costing what its record charged, ledge to landing
			local g0, n0 = graphOf(order[i - 1]), order[i - 1] % KEY
			local rec = T.Record(g0, g0.ref[n0 + 1] + 1)
			local p = nodeOf(map, tile, n)
			if p then
				line[#line + 1] = {
					X = p.x,
					Y = p.y,
					z = p.z,
					fall = kind == "fall" or nil,
					link = rec.cost / STEPS,
					tile = tile,
					t = p.t,
				}
			end
		elseif kind == "cross" then
			-- the seam point the crossing was costed through; what follows starts at this tile's gate middle
			line[#line + 1] = { X = crossX[i], Y = crossY[i], tile = tile }
		end
	end
end

-- The least |a q| + |q b| over the border of the rectangle of tiles from tile ta to tile tb, a and b inside it: per
-- side, the sum along the side's line is convex, least where the line meets a to b mirrored in it, so that point
-- clamped to the side is the side's least.
local function leaving(a, b, ta, tb)
	local x0, x1 = (ORIGIN - max(ta.row, tb.row)) * T.TILE, (ORIGIN - min(ta.row, tb.row) + 1) * T.TILE
	local y0, y1 = (ORIGIN - max(ta.col, tb.col)) * T.TILE, (ORIGIN - min(ta.col, tb.col) + 1) * T.TILE
	-- the sum at the point of side x = X (alongY false) or y = X (true) nearest the mirrored meeting
	local function side(X, alongY)
		local au, av, bu, bv, lo, hi = a.x, a.y, b.x, b.y, y0, y1
		if alongY then
			au, av, bu, bv, lo, hi = a.y, a.x, b.y, b.x, x0, x1
		end
		local da, db = abs(au - X), abs(bu - X)
		local v = max(lo, min(hi, da + db > 0 and av + (bv - av) * da / (da + db) or av))
		return dist(au, av, X, v) + dist(X, v, bu, bv)
	end
	return min(side(x0, false), side(x1, false), side(y0, true), side(y1, true))
end

-- The walk from ends `starts` to ends `goals` (place): its line ({ X, Y, z or tile and t, fall, link } in walking
-- order), or nil.
local function plan(map, starts, goals, opts, stats)
	local a, b = starts[1], goals[1]
	local falls = opts.falls
	local C = corridor(map, opts, stats)
	local graph, pass, spread = C.graph, C.pass, C.spread
	local best, line
	-- ends in one tile or in touching ones: the search over just those tiles is a candidate. Two touching tiles share a
	-- border or a corner; across a corner the walk crosses one of the other two tiles of the block, so all four are
	-- searched. The gate graph measures a crossing at its gate's middle, so a short walk over a border is drawn here.
	local near
	local dr, dc = b.tile.row - a.tile.row, b.tile.col - a.tile.col
	if math.abs(dr) <= 1 and math.abs(dc) <= 1 then
		near = { [a.tile.key] = true, [b.tile.key] = true }
		if dr ~= 0 and dc ~= 0 then
			near[(a.tile.row + dr) * T.ROW + a.tile.col] = true
			near[a.tile.row * T.ROW + a.tile.col + dc] = true
		end
	end
	if near then
		local r = spread(near, starts, goals)
		for i in ipairs(goals) do
			local c = r.cost[i]
			if c and (not best or c < best) then
				local _, path, root = r.path(i)
				best, line = c, {}
				addPath(line, path, a.tile)
				pin(line[1], starts[root])
				pin(line[#line], goals[i])
				stats.mode = "direct"
			end
		end
		if not best then
			-- Spread pins one crossing per polygon edge, so through steep ground it can miss a walk; Run's turn points
			-- find it, as in drawEdge. Run marks the ends it reaches, so it gets copies.
			local function copy(list)
				local copies = {}
				for i, p in ipairs(list) do
					copies[i] = { tile = p.tile, t = p.t, x = p.x, y = p.y, z = p.z }
				end
				return copies
			end
			local from, to = copy(starts), copy(goals)
			Mesh.Begin(map, { falls = falls, rate = opts.rate, allow = near })
			local s = Mesh.Running()
			Mesh.Run(from, to, true)
			stats.expanded, stats.searches, stats.runDrawn =
				stats.expanded + s.expanded, stats.searches + 1, stats.runDrawn + 1
			local reached
			for _, q in ipairs(to) do
				if q.g and (not reached or q.g < reached.g) then
					reached = q
				end
			end
			local chain = reached and Mesh.Trace(reached)
			Mesh.Release()
			if chain then
				best, line = reached.g, {}
				for _, c in ipairs(chain) do
					line[#line + 1] = { X = c.X, Y = c.Y, z = c.z, fall = c.fall, link = c.link, tile = a.tile }
				end
				stats.mode = "direct"
			end
		end
	end
	-- The near tiles make a rectangle, and a walk that leaves it crosses its border at some q, so it costs at least
	-- |a q| + |q b|. A near walk no dearer than the least such sum is the cheapest, and the gate graph is not read: its
	-- walks inside the rectangle are the near search's own.
	if best and best <= leaving(a, b, a.tile, b.tile) then
		return line
	end
	local ga, gb = graph(a.tile.row, a.tile.col), graph(b.tile.row, b.tile.col)
	if not (ga and gb) then
		return line
	end
	local na, nb = tileNodes(map, a.tile) or NONE, tileNodes(map, b.tile) or NONE
	-- a node whose straight lines to both ends already pass the known walk's cost is on no cheaper walk
	local function inside(p)
		return not best or dist(a.x, a.y, p.x, p.y) + dist(p.x, p.y, b.x, b.y) < best
	end
	local function targets(nodes, tile)
		local list, nodeAt = {}, {}
		for n, p in pairs(nodes) do
			if p and inside(p) then
				list[#list + 1] = { tile = tile, t = p.t, x = p.x, y = p.y }
				nodeAt[#list] = n
			end
		end
		return list, nodeAt
	end
	local toA, nodeOfA = targets(na, a.tile)
	local toB, nodeOfB = targets(nb, b.tile)
	if not (toA[1] and toB[1]) then
		return line
	end
	-- 1. each end's search to the nodes of its tile (the goal's in reverse: from the goal back to its nodes), under a
	-- limit L: a label whose cost plus its straight line to the other end reaches L is set aside. The straight line never
	-- overstates a walk's cost, so every node on a walk under L keeps its exact cost, and a walk the middle finds at or
	-- under L is the cheapest. Else L grows and both run again. L starts a little over the ends' straight line and its
	-- excess doubles a round, so the searches stay near the walk's own cost; the factor sets only how many rounds run,
	-- never which walk is found. A round whose L reaches a known walk's cost is the last.
	-- each round resumes both searches from the labels the last one set aside
	local function resume(r, tile, L)
		Mesh.Begin(map, { falls = falls, rate = opts.rate, allow = { [tile.key] = true } })
		stats.expanded = stats.expanded + r.resume(L)
		Mesh.Release()
	end
	local D, excess = max(dist(a.x, a.y, b.x, b.y), STEPS), 1 / 16
	local rA, rB, st, back, U, meet
	-- atA, atB[id]: the end search's target index of a start- or goal-tile node seeded
	local atA, atB = {}, {}
	-- tilesF, tilesB: the far graphs the pass's and the reverse pass's steps decoded; tilesLast, the pass's by the last
	-- round
	local tilesF, tilesB, tilesLast = 0, 0, 0
	while true do
		local L = D * (1 + excess)
		if best and L >= best then
			L = best
		end
		if rA then
			resume(rA, a.tile, L)
			resume(rB, b.tile, L)
		else
			rA = spread({ [a.tile.key] = true }, starts, toA, { limit = L, x = b.x, y = b.y })
			rB = spread({ [b.tile.key] = true }, goals, toB, { limit = L, x = a.x, y = a.y, reverse = true })
		end
		-- 2. the gate graph from the start tile's nodes the start's search reached, at that cost, on to the goal tile's
		-- nodes the goal's search reached. U is the cheapest settled goal-tile node's cost plus its cost on to the goal. A
		-- state's bound (cost plus the straight line to the goal) never overstates a walk through it, so once U is under
		-- L and no more than the least open bound, no cheaper walk is left. The pass lives across rounds: a node a round
		-- adds as a seed costs at least L less its straight line to the goal, so no state already settled could be
		-- reached cheaper through it.
		st = st or pass({}, b.x, b.y)
		for i, n in pairs(nodeOfA) do
			if rA.cost[i] and not atA[ga.key * KEY + n] then
				atA[ga.key * KEY + n] = i
				st.seed(ga, n, rA.cost[i])
			end
		end
		-- a goal-tile node the pass settled before the goal's search reached it joins a walk now
		for i, n in pairs(nodeOfB) do
			local id = gb.key * KEY + n
			if rB.cost[i] and not atB[id] then
				atB[id] = i
				local c = st.done[id]
				if c and (not U or c + rB.cost[i] < U) then
					U, meet = c + rB.cost[i], id
				end
			end
		end
		local was = C.decoded()
		while true do
			local top = st.top()
			if U and U <= L and (not top or U <= top) then
				break
			end
			if not top or top > (U and min(U, L) or L) then
				break
			end
			local id = st.pop()
			local i = id and atB[id]
			if i and (not U or st.done[id] + rB.cost[i] < U) then
				U, meet = st.done[id] + rB.cost[i], id
			end
		end
		tilesF = tilesF + C.decoded() - was
		if U and U <= L then
			break
		end
		-- with nothing open and nothing either end's search set aside, the pass has settled every node the start reaches
		if not U and not st.top() and not (rA.pruned or rB.pruned) then
			return line
		end
		-- From open ground that proof is the continent, so a round that finds no walk also carries on a reverse pass from
		-- the goal-tile nodes, under L, until its steps have decoded as many far graphs as the pass had by the last round
		-- (those are what a search holds in memory). Run out with no start-tile node settled, it proves there is no
		-- walk. An enclosed goal (a mesa top, a cave) runs out within about the pass's own size, and a walk found in the
		-- next round never pays more than the round before it.
		-- once it settles a start-tile node there is a walk, and the reverse pass stops (back is false)
		if not U and back ~= false and not (rA.pruned or rB.pruned) then
			back = back or pass({}, a.x, a.y, true)
			for id, i in pairs(atB) do
				back.seed(gb, id % KEY, rB.cost[i])
			end
			while tilesB < tilesLast and back.top() and back.top() <= L do
				was = C.decoded()
				back.pop()
				tilesB = tilesB + C.decoded() - was
			end
			if not back.top() then
				for id in pairs(atA) do
					if back.done[id] then
						back = false
						break
					end
				end
				if back then
					return line
				end
			end
		end
		tilesLast = tilesF
		if L == best then
			break
		end
		excess = excess * 2
	end
	if not U or best and U >= best then
		return line
	end
	-- 4. the line: the start's funnel to the walk's start-tile node, each gate-graph step, the goal's funnel
	local order, how, viaFall, crossX, crossY = {}, {}, {}, {}, {}
	local id = meet
	while id do
		table.insert(order, 1, id)
		id = st.parent[id]
	end
	for i = 2, #order do
		local o = order[i]
		how[i], viaFall[i], crossX[i], crossY[i] = st.how[o], st.viaFall[o], st.crossX[o], st.crossY[o]
	end
	local _, pathA, rootA = rA.path(atA[order[1]])
	local _, pathR, rootB = rB.path(atB[order[#order]])
	-- the searches end here: the draw needs only the walk's order, each step's kind and the two end paths, so their
	-- state is let go before the draw decodes the walk's tiles
	rA, rB, st, back = nil, nil, nil, nil -- luacheck: ignore 311
	-- likewise the far graphs the middle searched: the draw reads only those its walk passes
	local onWalk = {}
	for i = 1, #order do
		onWalk[floor(order[i] / KEY)] = true
	end
	C.keep(onWalk)
	line = {}
	addPath(line, pathA, a.tile)
	pin(line[1], starts[rootA])
	middleLine(line, map, C, opts, stats, order, how, viaFall, crossX, crossY)
	addReversed(line, pathR, b.tile)
	pin(line[#line], goals[rootB])
	stats.middle, stats.mode = #order, "gates"
	return line
end

-- The line as the walk's points ({ x, y, X, Y, z, fall, link, row, col }, as Mesh.Trace gives them) and its horizontal
-- and 3D lengths in yards, falls excluded. A point with no height takes its tile's floor under it nearest the walk's
-- height so far. row and col name the tile the walk leaves the point through: a point on a seam lies in both tiles,
-- and its place alone cannot say which the next stretch crosses.
local function finish(line)
	local points, flat, deep, z = {}, 0, 0, nil
	for _, q in ipairs(line) do
		local prev = points[#points]
		if prev and not q.link and q.X == prev.X and q.Y == prev.Y then
			prev.row, prev.col = q.tile.row, q.tile.col
		else
			local qz = q.z
			if not qz then
				local t = q.t or T.Locate(q.tile, q.X, q.Y, z)
				qz = t and T.Height(q.tile, t, q.X, q.Y) or z
			end
			z = qz
			local p = {
				x = q.X / STEPS,
				y = q.Y / STEPS,
				X = q.X,
				Y = q.Y,
				z = qz,
				fall = q.fall,
				link = q.link,
				row = q.tile.row,
				col = q.tile.col,
			}
			points[#points + 1] = p
			if prev and not p.fall then
				local d = dist(prev.x, prev.y, p.x, p.y)
				flat = flat + d
				deep = deep + sqrt(d * d + (p.z - prev.z) ^ 2)
			end
		end
	end
	return points, flat, deep
end

local function walk(map, a, b, opts)
	local falls = opts.falls ~= false
	Mesh.Begin(map, { falls = falls })
	local starts, goals = place(map, a), place(map, b)
	Mesh.Release()
	if not starts or not goals then
		-- the map holds no triangle in reach of either: both ends are off it
		return nil, "offmesh"
	end
	local stats = { searches = 0, expanded = 0, middle = 0, runDrawn = 0 }
	local line =
		plan(map, starts, goals, { falls = falls, rate = opts.rate, hazards = opts.hazards, swim = opts.swim }, stats)
	if not line then
		return nil, "unreachable"
	end
	local points, flat, deep = finish(line)
	return {
		length = flat,
		length3d = deep,
		points = points,
		stats = stats,
		startOff = starts[1].off,
		goalOff = goals[1].off,
	}
end

---The walk on `map` from a to b, each { x, y, z } in world yards: { length (horizontal yards, falls excluded),
---length3d, points, stats, startOff, goalOff }, or nil and "offmesh" when the map holds no triangle to place its ends
---on, or nil and "unreachable". Runs to completion; the game uses Request. opts: falls = false to take none; rate, the
---search's cost rate (Routing/MeshPath.lua); hazards, the profile it charges, which rates the gate graph's middle;
---swim, to read the tiles' swum edges.
function Mesh.Walk(map, a, b, opts)
	return Mesh.Guarded(walk, map, a, b, opts or {})
end

---Queues a walk (arguments as Walk) in the walks' frame budget (Routing/MeshQueue.lua); callback(walk, reason)
---gets Walk's answer, or nil and "error" when the search failed (reported to the error handler). With opts.measure
---the answer also holds cost and wet, what measure(points) returns.
function Mesh.Request(map, a, b, opts, callback)
	-- The answer leaves the coroutine and the callback runs outside it, so an error in the callback is not taken for a
	-- failed walk (which would answer it a second time).
	-- measure runs inside the job, where its tile decodes stay within the frame budget.
	return Mesh.Queue(callback, function()
		local w, reason = walk(map, a, b, opts or {})
		if w and opts and opts.measure then
			w.cost, w.wet = opts.measure(w.points)
		end
		return { w, reason }
	end, function(answer)
		callback(answer[1], answer[2])
	end)
end

---Whether `map` has mesh tiles loaded.
function Mesh.Has(map)
	return ShortestPathForeverMesh ~= nil and ShortestPathForeverMesh[map] ~= nil
end

-- What a batch of walks from one point (Routing/MeshMany.lua) shares with a single walk.
ns.MeshWalk = {
	place = place,
	corridor = corridor,
	tileNodes = tileNodes,
	walk = walk,
	middleLine = middleLine,
	finish = finish,
	addPath = addPath,
	addReversed = addReversed,
	pin = pin,
	dist = dist,
	newHeap = newHeap,
	hPush = hPush,
	hPop = hPop,
}
