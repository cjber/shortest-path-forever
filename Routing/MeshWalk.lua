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
	-- A point that names its triangle (a layer entrance, a gate's point) stands there: on a seam its place alone could
	-- name a triangle of the other tile that the walk through it never reaches.
	local on = p.triangle
	local own = on and Mesh.Use(on.row, on.col)
	if own then
		local x, y = p.x * STEPS, p.y * STEPS
		return { { tile = own, t = on.t, x = x, y = y, z = T.Height(own, on.t, x, y), off = false } }
	end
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
local MC = ns.MeshCorridor
local corridor, dist, newHeap, hPush, hPop = MC.corridor, MC.dist, MC.newHeap, MC.hPush, MC.hPop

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
			t = q.t,
			z = q.z,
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
			tile = q.tile or tile,
			t = q.t,
			z = q.z,
			departure = q.departure,
			departureTriangle = q.departureTriangle,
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

local function nearTiles(a, b)
	local near
	local dr, dc = b.row - a.row, b.col - a.col
	if math.abs(dr) <= 1 and math.abs(dc) <= 1 then
		near = { [a.key] = true, [b.key] = true }
		if dr ~= 0 and dc ~= 0 then
			near[(a.row + dr) * T.ROW + a.col] = true
			near[a.row * T.ROW + a.col + dc] = true
		end
	end
	return near
end

-- Run writes its answers on the targets.
local function copyEnds(ends)
	local copies = {}
	for i, p in ipairs(ends) do
		copies[i] = { tile = p.tile, t = p.t, x = p.x, y = p.y, z = p.z }
	end
	return copies
end

-- Prove which goals cannot be reached inside the same near tiles as their single searches. Search all goals so a
-- hit on one floor cannot be mistaken for a miss on another.
local function localMisses(map, starts, groups, rate)
	local to, owner, misses = {}, {}, {}
	for i, goals in pairs(groups) do
		misses[i] = true
		for _, goal in ipairs(copyEnds(goals)) do
			to[#to + 1], owner[#owner + 1] = goal, i
		end
	end
	local source, target = starts[1].tile, to[1].tile
	local near = nearTiles(source, target)
	-- A diagonal may pin two extra tiles. Only probe when the allowed set is the tiles the exact run keeps pinned.
	local probe = near and (source.row == target.row or source.col == target.col)
	Mesh.Begin(map, { falls = true, rate = rate, allow = near })
	if not probe or Mesh.MayReach(starts, to) then
		Mesh.Run(starts, to, false)
	end
	Mesh.Release()
	for j, goal in ipairs(to) do
		if goal.g then
			misses[owner[j]] = nil
		end
	end
	return misses
end

-- The diagonal proof can pin all four tiles. On budget exhaustion restart the exact search with fresh pins.
-- A child coroutine lets the probe yield through Check on Lua 5.1 while keeping unrelated errors fatal.
local function diagonalMayReach(map, opts, starts, goals)
	local probe = coroutine.create(Mesh.MayReach)
	local ok, reached = coroutine.resume(probe, starts, goals)
	while ok and coroutine.status(probe) ~= "dead" do
		coroutine.yield()
		ok, reached = coroutine.resume(probe)
	end
	if ok then
		return reached
	end
	if not T.IsBudgetError(reached) then
		error(reached, 0)
	end
	Mesh.Release()
	Mesh.Begin(map, opts)
	return true
end

-- The tiles an end's own search walks, by key: its tile, and each touching tile its triangles meet. A triangle on a
-- seam may leave its tile only across that seam, as steep ground walked only downhill does (#1575).
local function endTiles(map, ends, falls)
	local tile, span = ends[1].tile, T.TILE_STEPS
	local tiles = { [tile.key] = tile }
	Mesh.Begin(map, { falls = falls })
	for i = tile.row - 1, tile.row + 1 do
		for j = tile.col - 1, tile.col + 1 do
			local x0, y0 = (ORIGIN - i) * span, (ORIGIN - j) * span
			local key = i * T.ROW + j
			if not tiles[key] and T.Has(map, i, j) then
				for _, e in ipairs(ends) do
					if T.Touches(tile, e.t, x0, y0, x0 + span, y0 + span) then
						tiles[key] = Mesh.Use(i, j)
						break
					end
				end
			end
		end
	end
	Mesh.Release()
	return tiles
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
	local near = nearTiles(a.tile, b.tile)
	if near then
		for direction = 1, 2 do
			local reverse = direction == 2
			-- Spread settles one crossing per polygon. Its reverse search can find a cheaper directed walk
			-- through different crossings. A route at the straight-line bound needs no second candidate.
			if reverse and (not best or best <= dist(a.x, a.y, b.x, b.y)) then
				break
			end
			local from, to = starts, goals
			if reverse then
				from, to = goals, starts
			end
			local r = spread(near, from, to, { reverse = reverse })
			for i in ipairs(to) do
				local c = r.cost[i]
				if c and (not best or c < best) then
					local _, path, root = r.path(i)
					best, line = c, {}
					if reverse then
						addReversed(line, path, b.tile)
						pin(line[1], starts[i])
						pin(line[#line], goals[root])
					else
						addPath(line, path, a.tile)
						pin(line[1], starts[root])
						pin(line[#line], goals[i])
					end
					stats.mode = "direct"
				end
			end
		end
		if not best and not opts.localMiss then
			-- Spread pins one crossing per polygon edge, so through steep ground it can miss a walk; Run's turn points
			-- find it, as in drawEdge. Run marks the ends it reaches, so it gets copies.
			local from, to = copyEnds(starts), copyEnds(goals)
			local search = { falls = falls, rate = opts.rate, allow = near }
			Mesh.Begin(map, search)
			local diagonal = a.tile.row ~= b.tile.row and a.tile.col ~= b.tile.col
			if not diagonal or diagonalMayReach(map, search, from, to) then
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
				if chain then
					best, line = reached.g, {}
					for _, c in ipairs(chain) do
						line[#line + 1] = { X = c.X, Y = c.Y, z = c.z, fall = c.fall, link = c.link, tile = a.tile }
					end
					stats.mode = "direct"
				end
			end
			Mesh.Release()
		end
	end
	-- The near tiles make a rectangle, and a walk that leaves it crosses its border at some q, so it costs at least
	-- |a q| + |q b|. A near walk no dearer than the least such sum is the cheapest, and the gate graph is not read: its
	-- walks inside the rectangle are the near search's own.
	if best and best <= leaving(a, b, a.tile, b.tile) then
		return line
	end
	-- a node whose straight lines to both ends already pass the known walk's cost is on no cheaper walk
	local function inside(p)
		return not best or dist(a.x, a.y, p.x, p.y) + dist(p.x, p.y, b.x, b.y) < best
	end
	-- graphs[key]: the gate graph of each end tile with one
	local graphs = {}
	-- the nodes of an end's tiles: its search's targets, and the gate-graph id of each
	local function targets(tiles)
		local keys, list, nodeAt = {}, {}, {}
		for key in pairs(tiles) do
			keys[#keys + 1] = key
		end
		table.sort(keys)
		for _, key in ipairs(keys) do
			local tile = tiles[key]
			local g, nodes = graph(tile.row, tile.col), tileNodes(map, tile)
			if g and nodes then
				graphs[g.key] = g
				for n, p in pairs(nodes) do
					if p and inside(p) then
						list[#list + 1] = { tile = tile, t = p.t, x = p.x, y = p.y, z = p.z }
						nodeAt[#list] = g.key * KEY + n
					end
				end
			end
		end
		return list, nodeAt
	end
	local aTiles, bTiles = endTiles(map, starts, falls), endTiles(map, goals, falls)
	local toA, nodeOfA = targets(aTiles)
	local toB, nodeOfB = targets(bTiles)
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
	local function resume(r, tiles, L)
		Mesh.Begin(map, { falls = falls, rate = opts.rate, allow = tiles })
		stats.expanded = stats.expanded + r.resume(L)
		Mesh.Release()
	end
	-- An end's search over its tiles, from its ends to their nodes (in reverse, from the nodes to its ends), with Spread's
	-- answer. Spread pins one crossing per polygon edge, so on steep ground at an end, walked only one way, it can run out
	-- with no node reached where the walk bends on an edge (#1575); Run's turn points find those walks, as in drawEdge.
	local function endSearch(tiles, ends, nodes, o)
		local r = spread(tiles, ends, nodes, o)
		if r.pruned or next(r.cost) then
			return r
		end
		local from, to = copyEnds(ends), copyEnds(nodes)
		Mesh.Begin(map, { falls = falls, rate = opts.rate, allow = tiles, reverse = o.reverse })
		local s = Mesh.Running()
		Mesh.Run(from, to)
		stats.expanded, stats.searches = stats.expanded + s.expanded, stats.searches + 1
		local paths = {}
		for i, q in ipairs(to) do
			if q.g then
				r.cost[i] = q.g
				local chain, path, root = Mesh.Trace(q), {}, 1
				for k, c in ipairs(chain) do
					path[k] = { c.X, c.Y, z = c.z, fall = c.fall, link = c.link and c.link * STEPS }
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
		-- nothing was set aside, so no round adds to it
		r.resume = function()
			return 0
		end
		r.path = function(i)
			return nil, paths[i].chain, paths[i].root
		end
		return r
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
			resume(rA, aTiles, L)
			resume(rB, bTiles, L)
		else
			rA = endSearch(aTiles, starts, toA, { limit = L, x = b.x, y = b.y })
			rB = endSearch(bTiles, goals, toB, { limit = L, x = a.x, y = a.y, reverse = true })
		end
		-- 2. the gate graph from the start tile's nodes the start's search reached, at that cost, on to the goal tile's
		-- nodes the goal's search reached. U is the cheapest settled goal-tile node's cost plus its cost on to the goal. A
		-- state's bound (cost plus the straight line to the goal) never overstates a walk through it, so once U is under
		-- L and no more than the least open bound, no cheaper walk is left. The pass lives across rounds: a node a round
		-- adds as a seed costs at least L less its straight line to the goal, so no state already settled could be
		-- reached cheaper through it.
		st = st or pass({}, b.x, b.y, nil, opts.inside)
		for i, id in pairs(nodeOfA) do
			if rA.cost[i] and not atA[id] then
				atA[id] = i
				st.seed(graphs[floor(id / KEY)], id % KEY, rA.cost[i])
			end
		end
		-- a goal-tile node the pass settled before the goal's search reached it joins a walk now
		for i, id in pairs(nodeOfB) do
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
			back = back or pass({}, a.x, a.y, true, opts.inside)
			for id, i in pairs(atB) do
				back.seed(graphs[floor(id / KEY)], id % KEY, rB.cost[i])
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
		local departure = q.departure or q.tile
		if prev and not q.link and q.X == prev.X and q.Y == prev.Y then
			prev.row, prev.col = departure.row, departure.col
			prev.departureTriangle = q.departureTriangle
			-- The placed end may repeat the last XY with its authoritative floor height.
			if q.z and q.z ~= prev.z then
				local prior = points[#points - 1]
				if prior and not prev.fall then
					local d = dist(prior.x, prior.y, prev.x, prev.y)
					deep = deep - sqrt(d * d + (prev.z - prior.z) ^ 2) + sqrt(d * d + (q.z - prior.z) ^ 2)
				end
				prev.z, z = q.z, q.z
			end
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
				row = departure.row,
				col = departure.col,
				departureTriangle = q.departureTriangle,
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
	local o = {
		falls = falls,
		rate = opts.rate,
		hazards = opts.hazards,
		swim = opts.swim,
		localMiss = opts.localMiss,
		inside = opts.inside,
	}
	local line = plan(map, starts, goals, o, stats)
	-- a corridor that holds no walk (the layer's costs are coded, not exact) proves nothing: search the whole map
	if not line and o.inside then
		o.inside = nil
		line = plan(map, starts, goals, o, stats)
	end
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
---swim, to read the tiles' swum edges; inside, the tile keys its gate-graph search keeps to (all of them when none
---there holds a walk).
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
	local data = ShortestPathForeverMesh and ShortestPathForeverMesh[map]
	return data ~= nil and data.loaded == true
end

---Whether `map` has mesh tiles that load only behind the loading screen into it (Mesh.Arrive).
function Mesh.Away(map)
	local data = ShortestPathForeverMesh and ShortestPathForeverMesh[map]
	return data ~= nil and not data.loaded
end

-- Each continent's tiles are a LoadOnDemand addon (ShortestPathForeverMesh<map>), parsed in one call far longer than a
-- frame, so they load only on entering the world, behind the loading screen, for the continent entered. The far data
-- loads with the addon, for every continent. A failed load leaves the map without tiles.
function Mesh.Arrive()
	local _, _, _, map = ns.PlayerPosition()
	local data = map and ShortestPathForeverMesh and ShortestPathForeverMesh[map]
	if data and not data.loaded then
		data.loaded = C_AddOns.LoadAddOn("ShortestPathForeverMesh" .. map) == true
	end
end

-- What a batch of walks from one point (Routing/MeshMany.lua) shares with a single walk.
ns.MeshWalk = {
	place = place,
	localMisses = localMisses,
	corridor = corridor,
	tileNodes = tileNodes,
	node = nodeOf,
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
