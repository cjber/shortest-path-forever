---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- The corridor of a long walk (Routing/Mesh.lua): the tiles the baked gate graph says a walk between two tiles crosses.
local Mesh = ns.Mesh
local T = ns.MeshTile
local floor = math.floor
local piece, comp, Check, dist, KEY = T.piece, T.comp, T.Check, Mesh.dist, Mesh.KEY

-- A small binary heap of { key, id } pairs for the gate graph.
local function gPush(h, key, id)
	local n = #h + 1
	h[n] = { key, id }
	while n > 1 do
		local p = floor(n / 2)
		if h[p][1] <= key then
			break
		end
		h[p], h[n] = h[n], h[p]
		n = p
	end
end

local function gPop(h)
	local top, last = h[1], h[#h]
	h[#h] = nil
	local n = #h
	if n > 0 then
		local i = 1
		while true do
			local c = i * 2
			if c > n then
				break
			end
			if c < n and h[c + 1][1] < h[c][1] then
				c = c + 1
			end
			if last[1] <= h[c][1] then
				break
			end
			h[i] = h[c]
			i = c
		end
		h[i] = last
	end
	return top
end

-- The reach vertices (docs/nav-format.md 4.5) a walk from component c reaches, or with `into` those that reach it, c
-- included: the arcs' closure, taking falls arcs only when falls are allowed. The closure passes through components
-- only: a node is where an in-tile walk ends, and a walk that crosses a node's place keeps going in the flood that
-- reached it, so that flood's own arcs already name everything past it.
local function reach(tile, c, into, falls)
	local seen, stack, n, ncomp = { [c] = true }, { c }, 1, tile.ncomp
	local first = into and tile.backFirst or tile.arcFirst
	local arcTo, arcFrom, arcFalls, backArc = tile.arcTo, tile.arcFrom, tile.arcFalls, tile.backArc
	while n > 0 do
		local v = stack[n]
		n = n - 1
		for i = first[v], first[v + 1] - 1 do
			local k = into and backArc[i] or i
			local u = into and arcFrom[k] or arcTo[k]
			if not seen[u] and (falls or not arcFalls[k]) then
				seen[u] = true
				if u <= ncomp then
					n = n + 1
					stack[n] = u
				end
			end
		end
	end
	return seen
end

-- Adds to `side` the gate graph nodes that join placed point p to the graph, the ends the bake walks the graph's
-- edges between (tools/baker/mesh_flood.cpp): the gates of p's tile and the ledges of its records into other tiles,
-- or with `into` its gates and the landings of other tiles' records in it. A node no reach arc joins to p's
-- component is left out: the arcs over-approximate every walk, so no walk joins it. A point on steep ground has no
-- component, and then only a walk with no falls is limited, to p's piece, which a fall leaves. A side is { p,
-- node = { n, ... }, at = { target, ... } }, the nodes of each of a point's ends, which share a tile and plane
-- position (MeshWalk.lua `place`).
local function join(side, p, into, falls)
	local tile = p.tile
	T.Graph(tile)
	local c = comp(tile, p.t)
	local seen = c > 0 and reach(tile, c, into, falls)
	local own = c == 0 and not falls and piece(tile, p.t)
	for n = 0, tile.nnodes - 1 do
		local kind, ref = tile.node[n + 1], tile.ref[n + 1]
		local q
		local joins = not seen or seen[tile.ncomp + 1 + n]
		if joins and kind == 0 then
			q = T.GatePoint(tile, ref + 1)
			q = q and (not own or tile.gatePiece[ref + 1] == own) and q
		elseif joins and kind == (into and 3 or 1) then
			local rec = into and tile.incoming[ref + 1] or tile.fall[ref + 1]
			local t = into and rec.finish or rec.start
			if not own or piece(tile, t) == own then
				q = { t = t, x = into and rec.lx or rec.qx, y = into and rec.ly or rec.qy }
			end
		end
		if q then
			side.node[#side.node + 1] = n
			side.at[#side.at + 1] = { tile = tile, t = q.t, x = q.x, y = q.y }
		end
		Check() -- a record's ledge or landing may be derived on read
	end
end

local function ends(points, into, falls)
	local side = { p = points[1], node = {}, at = {} }
	for _, p in ipairs(points) do
		join(side, p, into, falls)
	end
	return side
end

-- A* over the gate graphs from the start side's nodes to the goal side's, each joined to its point by the straight
-- distance (a lower bound on the walk). An edge whose walk takes falls is taken only when falls are allowed; a step
-- or fall into another tile goes from its ledge to its landing's node at its cost, a fall only when falls are
-- allowed. Returns the set of tile keys on the way, or nil when there is none. The end tiles are the placed points'
-- own; every other tile is its far copy, which holds the same graph without the geometry.
local function route(out, into, map, falls)
	local a, b = out.p, into.p
	local cost, parent, at, done, goal = {}, {}, {}, {}, {}
	local open = {}
	local eTo, eCost, eFlag = {}, {}, {} -- a node's edges (MeshTile.Edges)
	local GOAL_ID = -1
	local function graph(row, col)
		local key = row * 100 + col
		local tile = a.tile.key == key and a.tile or b.tile.key == key and b.tile or T.GetFar(map, row, col)
		if tile then
			T.Gates(tile)
			T.Graph(tile)
		end
		return tile
	end
	local function push(tile, n, g, from)
		local id = tile.id * KEY + n
		if cost[id] and cost[id] <= g then
			return
		end
		cost[id], parent[id], at[id] = g, from, tile
		local kind, ref = tile.node[n + 1], tile.ref[n + 1] + 1
		local x, y
		if kind == 0 then
			x, y = T.GateMid(tile, ref)
		elseif kind == 1 then
			x, y = tile.fall[ref].qx, tile.fall[ref].qy
		else
			x, y = tile.incoming[ref].lx, tile.incoming[ref].ly
		end
		gPush(open, g + dist(x, y, b.x, b.y), id)
	end
	local function arrive(g, from)
		if not cost[GOAL_ID] or g < cost[GOAL_ID] then
			cost[GOAL_ID], parent[GOAL_ID] = g, from
			gPush(open, g, GOAL_ID)
		end
	end
	for i, q in ipairs(into.at) do
		goal[b.tile.id * KEY + into.node[i]] = dist(q.x, q.y, b.x, b.y)
	end
	for i, q in ipairs(out.at) do
		push(a.tile, out.node[i], dist(a.x, a.y, q.x, q.y), nil)
	end
	while open[1] do
		local id = gPop(open)[2]
		if id == GOAL_ID then
			break
		end
		if not done[id] then
			done[id] = true
			local tile, n, g = at[id], id % KEY, cost[id]
			if goal[id] then
				arrive(g + goal[id], id)
			end
			local kind = tile.node[n + 1]
			for i = 1, T.Edges(tile, n, eTo, eCost, eFlag) do
				if falls or eFlag[i] % 2 == 0 then
					push(tile, eTo[i], g + eCost[i], id)
				end
			end
			if kind == 1 then
				local f = tile.ref[n + 1] + 1
				local rec = tile.fall[f]
				if rec.step or falls then
					local land = graph(rec.row, rec.col)
					if land then
						local m = assert(land.landingNode[T.RecordKey(tile.key, f)], "a record with no landing node")
						push(land, m, g + rec.cost, id)
					end
				end
			elseif kind == 0 then
				local gate = tile.gate[tile.ref[n + 1] + 1]
				local other = graph(T.Beside(tile.row, tile.col, gate.side))
				if other then
					local x, y = T.GateMid(tile, tile.ref[n + 1] + 1)
					for i = 1, #gate.peers, 3 do
						local h = gate.peers[i]
						local px, py = T.GateMid(other, h + 1)
						push(other, h, g + dist(x, y, px, py), id)
					end
				end
			end
			Check()
		end
	end
	local id = parent[GOAL_ID]
	if not id then
		return nil
	end
	local set = { [a.tile.key] = true, [b.tile.key] = true }
	while id do
		set[at[id].key] = true
		id = parent[id]
	end
	return set
end

---Whether the reach arcs prove no walk inside their tile joins placed points a and b of one tile, taking falls only
---if `falls`: both stand off steep ground and b's component is outside a's closure. A point on steep ground has no
---component, so nothing is proved.
function Mesh.Apart(a, b, falls)
	local tile = a.tile
	T.Graph(tile)
	local c, d = comp(tile, a.t), comp(tile, b.t)
	return c > 0 and d > 0 and not reach(tile, c, false, falls)[d]
end

---The tiles a walk between placed ends a and b (each a list of one point's ends) searches, in two tiles or in one
---tile Apart splits: A* over the baked gate graphs (S2 peers and S3 edges and cross-tile records, no geometry) from
---the nodes the start walks to, to the nodes that walk to the goal, gate midpoints, ledges and landings as positions.
---The ends' nodes are those the bake's reach arcs join to each point's component (4.5), so no in-tile search runs at
---plan time; a walk the arcs draw and the runtime's search misses (docs/nav-format.md 8.1) leaves the walk to
---Mesh.Walk's fallback. The tiles between are read from their far copies (MeshTile.GetFar), so a crossing loads no
---geometry. `s` is the running
---search's options.
---Returns the set of tile keys on the way, or nil when it has none.
function Mesh.Corridor(a, b, s)
	return route(ends(a, false, s.falls), ends(b, true, s.falls), s.map, s.falls)
end
