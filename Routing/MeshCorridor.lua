---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- The gate graph's searches (corridor) and the heap they share with the walks (Routing/MeshWalk.lua) and batches
-- (Routing/MeshMany.lua).
---@class SPFMesh
local Mesh = ns.Mesh
local T = ns.MeshTile
local abs, floor, max, min, sqrt = math.abs, math.floor, math.max, math.min, math.sqrt
local STEPS, KEY, Check = T.STEPS, Mesh.KEY, T.Check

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
	-- Forward search reads each row from the packed graph into reusable arrays. Reverse search's incoming index
	-- also needs random access to the cost and flag, so it keeps a flat array only for graphs it visits in reverse.
	-- A swimmer's edges are kept apart.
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
	local function crossing(og, gate, peer, lo, hi, x, y, px, py)
		local alongY = gate.side < 2
		local base = alongY and og.gy or og.gx
		local s, e = alongY and y or x, alongY and py or px
		-- Each certified midpoint constrains the split along this straight seam leg. A level steep edge
		-- permits only a zero-length approach. Keep the height-qualified peer stretch for the detailed search.
		local first, last = base + lo, base + hi
		local lower, upper = first, last
		if gate.direction == 1 or gate.direction == 3 then
			lower = max(lower, s)
		end
		if gate.direction == 2 or gate.direction == 3 then
			upper = min(upper, s)
		end
		if peer.direction == 2 or peer.direction == 3 then
			lower = max(lower, e)
		end
		if peer.direction == 1 or peer.direction == 3 then
			upper = min(upper, e)
		end
		if lower > upper then
			return nil
		end
		local u, v = max(lower, min(upper, s)), max(lower, min(upper, e))
		if abs(s - v) + abs(v - e) < abs(s - u) + abs(u - e) then
			u = v
		end
		local cx, cy = alongY and x or u, alongY and u or y
		return cx, cy, dist(x, y, cx, cy) + dist(cx, cy, px, py)
	end
	-- On a tile whose factor varies inside it, an edge's walk is charged as the planner charges any walk baked without
	-- hazards (Journey/Hazards.lua Segment): its baked cost times the mean factor along the straight line between its
	-- nodes. Every factor is at least 1, so no edge costs less than its baked cost and the A* bound below holds.
	-- The edge's packed ordinal identifies it in both directions, whether its reverse index has been built or not.
	-- Keep charges weak by graph so dropping a graph also frees its charges.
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
		local first = (swim and g.swimFirst or g.first)[n + 1]
		local count = T.Edges(g, n, eTo, eCost, eFlag, swim)
		for i = 1, count do
			local edge, flag, m = eCost[i], eFlag[i], eTo[i]
			if falls or flag % 2 == 0 then
				visit(g, m, (f or charge(g, x, y, m, first + i)) * edge, edge, "edge", flag % 2 == 1)
			end
		end
		local kind, ref = g.node[n + 1], g.ref[n + 1] + 1
		if kind == 0 then
			-- from the gate middle to the peer middle through the height-qualified stretch
			local gate = g.gate[ref]
			local orow, ocol = T.Beside(g.row, g.col, gate.side)
			local og = orow and graph(orow, ocol)
			if og then
				local peers = gate.peers
				for i = 1, #peers, 3 do
					local m = og.gateNode[peers[i]]
					if m then
						local px, py = at(og, m)
						local cx, cy, d =
							crossing(og, gate, og.gate[peers[i] + 1], peers[i + 1], peers[i + 2], x, y, px, py)
						if cx then
							visit(og, m, crossRate(cx, cy) * d, d, "cross", nil, cx, cy)
						end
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
				local first = (swim and g.swimFirst or g.first)[u + 1]
				local edge = first + (i - g[AT][u] + 2) / 3
				visit(g, u, (f or charge(g, ux, uy, n, edge)) * flat[i + 1], flat[i + 1], "edge", flat[i + 2] % 2 == 1)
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
							local cx, cy, d = crossing(g, far, gate, back[j + 1], back[j + 2], px, py, x, y)
							if cx then
								visit(og, m, crossRate(cx, cy) * d, d, "cross", nil, cx, cy)
							end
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
	-- state's cost is final when it pops (st.done).
	-- With no point it is Dijkstra; with `back` it runs the ways backwards (expandIn), each node costing its walk on to
	-- the seeds, and how[id] names the way out of id toward them rather than the way in. inside, when given, is the set
	-- of tile keys the search keeps to; st.real[id] is the walk's length with no hazard charged.
	local function pass(seeds, ax, ay, back, inside)
		local step = back and expandIn or expand
		local function guess(x, y)
			return ax and dist(x, y, ax, ay) or 0
		end
		-- viaFall[id]: the edge reaching id is one whose walk takes its tile's falls (the bake's edge flag bit 0)
		-- crossX, crossY[id]: where the crossing reaching id steps over the seam
		local best, parent, how, h, done, viaFall = {}, {}, {}, newHeap(), {}, {}
		local crossX, crossY, real = {}, {}, {}
		local function push(g, n, c, from, kind, fall, cx, cy, r)
			local id = g.key * KEY + n
			if inside and not inside[g.key] then
				return
			end
			if not done[id] and (not best[id] or c < best[id]) then
				best[id], parent[id], how[id], viaFall[id], real[id] = c, from, kind, fall, r
				crossX[id], crossY[id] = cx, cy
				local x, y = at(g, n)
				hPush(h, c + guess(x, y), id)
			end
		end
		local curId, curC, curR
		local function visit(og, m, cost, length, kind, fall, cx, cy)
			push(og, m, curC + cost, curId, kind, fall, cx, cy, curR + length)
		end
		for _, sd in ipairs(seeds) do
			push(sd[1], sd[2], sd[3], nil, "seed", nil, nil, nil, sd[4] or sd[3])
		end
		---@class SPFGatePass
		local st = {
			done = done,
			parent = parent,
			how = how,
			viaFall = viaFall,
			crossX = crossX,
			crossY = crossY,
			real = real,
		}
		-- the least bound still open, or nil once the search has settled all it reaches
		function st.top()
			return h.n > 0 and h.f[1] or nil
		end
		-- a seed added later; a state already settled keeps its cost
		function st.seed(g, n, c)
			push(g, n, c, nil, "seed", nil, nil, nil, c)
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
			curId, curC, curR = id, c, real[id]
			step(g, n, x, y, visit)
			Check()
			return id
		end
		-- settles every state the search reaches
		function st.run()
			while h.n > 0 do
				st.pop()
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
	-- An end's search over tiles `allow`, from its ends to their nodes (in reverse, from the nodes to its ends), with
	-- Spread's answer. Spread pins one crossing per polygon edge, so on steep ground at an end, walked only one way, it
	-- can run out with no node reached where the walk bends on an edge (#1575); Run's turn points find those walks, as
	-- in drawEdge. Run writes its answers on its targets, so it gets copies.
	local function copyEnds(ends)
		local copies = {}
		for i, p in ipairs(ends) do
			copies[i] = { tile = p.tile, t = p.t, x = p.x, y = p.y, z = p.z }
		end
		return copies
	end
	local function endSpread(allow, ends, nodes, o)
		local r = spread(allow, ends, nodes, o)
		if r.pruned or next(r.cost) then
			return r
		end
		local from, to = copyEnds(ends), copyEnds(nodes)
		Mesh.Begin(map, { falls = falls, rate = opts.rate, allow = allow, reverse = o.reverse })
		local s = Mesh.Running()
		Mesh.Run(from, to)
		stats.expanded, stats.searches = stats.expanded + s.expanded, stats.searches + 1
		local paths = {}
		for i, q in ipairs(to) do
			if q.g then
				r.cost[i] = q.g
				local chain, path, root = Mesh.Trace(q), {}, 1
				for k, step in ipairs(chain) do
					path[k] = { step.X, step.Y, z = step.z, fall = step.fall, link = step.link and step.link * STEPS }
				end
				-- the ends share their point and differ by floor: the walk starts on the one at its first point's height
				for e, p in ipairs(ends) do
					if p.z == chain[1].z then
						root = e
						break
					end
				end
				paths[i] = { chain = path, root = root }
			end
		end
		Mesh.Release()
		-- nothing was set aside, so no round adds to it; the traced paths are this result's own
		return {
			cost = r.cost,
			pruned = r.pruned,
			resume = function()
				return 0
			end,
			path = function(i)
				return nil, paths[i].chain, paths[i].root
			end,
		}
	end
	return {
		graph = graph,
		graphOf = graphOf,
		at = at,
		expand = expand,
		expandIn = expandIn,
		pass = pass,
		spread = spread,
		endSpread = endSpread,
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

ns.MeshCorridor = {
	corridor = corridor,
	dist = dist,
	newHeap = newHeap,
	hPush = hPush,
	hPop = hPop,
}
