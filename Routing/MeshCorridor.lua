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

-- The gate graph nodes that join placed point p to the graph, the ends the bake walks the graph's edges between
-- (tools/baker/mesh_flood.cpp): the gates of p's tile and the ledges of its records into other tiles, or with `into`
-- its gates and the landings of other tiles' records in it. A node no reach arc joins to p's component is left out:
-- the arcs over-approximate every walk, so no walk joins it. A point on steep ground has no component, and then only a
-- walk with no falls is limited, to p's piece, which a fall leaves. Returns { p, into, falls, node = { n, ... },
-- at = { target, ... }, joined = {} }; joined[i] is true once a walk that takes falls only if `falls` joins p and
-- node i, false once none does.
local function ends(p, into, falls)
	local tile = p.tile
	T.Graph(tile)
	local c = comp(tile, p.t)
	local seen = c > 0 and reach(tile, c, into, falls)
	local own = c == 0 and not falls and piece(tile, p.t)
	local side = { p = p, into = into, falls = falls, node = {}, at = {}, joined = {} }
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
	end
	return side
end

-- Whether an in-tile walk joins the side's point and its node i (Mesh.Ends), deciding with the same search every node
-- it settles on the way: those reached are joined, and when node i is not, the search ran out of ground, so no node
-- left undecided is.
local function joined(side, i)
	if side.joined[i] == nil then
		-- a node joins one search at most, so its .g is that search's
		local index, targets = { i }, { side.at[i] }
		for j, q in ipairs(side.at) do
			if j ~= i and side.joined[j] == nil then
				index[#index + 1], targets[#targets + 1] = j, q
			end
		end
		Mesh.Ends(side.p, targets, side.into, side.falls)
		for k, q in ipairs(targets) do
			if q.g then
				side.joined[index[k]] = true
			elseif not targets[1].g then
				side.joined[index[k]] = false
			end
		end
	end
	return side.joined[i]
end

-- A* over the gate graphs from the start side's nodes to the goal side's, each joined to its point by the straight
-- distance (a lower bound on the walk), leaving out the nodes no walk joins. An edge whose walk takes falls is taken
-- only when falls are allowed; a step or fall into another tile goes from its ledge to its landing's node at
-- its cost, a fall only when falls are allowed. Returns the set of tile keys on the way and the start and goal
-- sides' node indexes at its ends, or nil when there is none. The end tiles are the placed points' own; every other
-- tile is its far copy, which holds the same graph without the geometry.
local function route(out, into, map)
	local falls = out.falls
	local a, b = out.p, into.p
	local cost, parent, at, done, goal, first = {}, {}, {}, {}, {}, {}
	local open = {}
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
		if into.joined[i] ~= false then
			goal[b.tile.id * KEY + into.node[i]] = { i, dist(q.x, q.y, b.x, b.y) }
		end
	end
	for i, q in ipairs(out.at) do
		if out.joined[i] ~= false then
			local id = a.tile.id * KEY + out.node[i]
			first[id] = i
			push(a.tile, out.node[i], dist(a.x, a.y, q.x, q.y), nil)
		end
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
				arrive(g + goal[id][2], id)
			end
			local kind = tile.node[n + 1]
			for i = tile.first[n + 1], tile.first[n + 2] - 1 do
				if falls or tile.flag[i] % 2 == 0 then
					push(tile, tile.to[i], g + tile.cost[i], id)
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
	local set, last = { [a.tile.key] = true, [b.tile.key] = true }, goal[id][1]
	while parent[id] do
		set[at[id].key] = true
		id = parent[id]
	end
	return set, first[id], last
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

---The components of goal's tile whose walks may reach placed point `goal`, taking falls only if `falls`, or nil where
---it stands on steep ground and nothing is proved: the reverse closure of its component and every component with an
---arc to a node, since a walk out through a gate may come back into the tile where no arc says (4.5). What is left
---is ground a walk can neither leave the tile from nor reach the goal from.
function Mesh.Reaching(goal, falls)
	local tile = goal.tile
	T.Graph(tile)
	local d = comp(tile, goal.t)
	if d == 0 then
		return nil
	end
	local alive = reach(tile, d, true, falls)
	local first, arcTo, arcFalls, ncomp = tile.arcFirst, tile.arcTo, tile.arcFalls, tile.ncomp
	for c = 1, ncomp do
		if not alive[c] then
			for i = first[c], first[c + 1] - 1 do
				if arcTo[i] > ncomp and (falls or not arcFalls[i]) then
					alive[c] = true
					break
				end
			end
		end
	end
	return alive
end

---The tiles a walk between placed points a and b searches, in two tiles or in one tile Apart splits: A* over the
---baked gate graphs (S2 peers and S3 edges and cross-tile records, no geometry) from the nodes the start walks to, to
---the nodes that walk to the goal, gate midpoints, ledges and landings as positions. A route is kept once in-tile walks
---join its first node to the start and its last to the goal, so the graph never offers a route whose ends the walk
---cannot take. The tiles between are read from their far copies (MeshTile.GetFar), so a crossing loads no geometry. `s`
---is the running search's options.
---Returns the set of tile keys on the way, or nil when it has none.
function Mesh.Corridor(a, b, s)
	local out, into = ends(a, false, s.falls), ends(b, true, s.falls)
	while true do
		local set, i, j = route(out, into, s.map)
		if not set then
			return nil
		end
		if joined(out, i) and joined(into, j) then
			return set
		end
	end
end
