---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- The corridor of a long walk (Routing/Mesh.lua): the tiles the baked gate graph says a walk between two tiles crosses.
local Mesh = ns.Mesh
local T = ns.MeshTile
local floor = math.floor
local piece, Check, dist, KEY = T.piece, T.Check, Mesh.dist, Mesh.KEY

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

-- The gate graph nodes a walk joins placed point p by, with the in-tile walking cost between them, as the bake
-- measures the graph's edges (tools/baker/mesh_costs.lua): from p to the gates and same-tile ledges of its piece, or
-- with `into` from those gates and the landings to p. fn(node, cost) for each one a walk joins; steep ground walked
-- one way leaves some out.
local function endpoints(p, into, fn)
	local tile = p.tile
	local own = piece(tile, p.t)
	T.Graph(tile)
	local nodes, targets = {}, {}
	for n = 0, tile.nnodes - 1 do
		local kind, ref = tile.node[n + 1], tile.ref[n + 1]
		local q
		if kind == 0 then
			q = tile.gatePiece[ref + 1] == own and T.GatePoint(tile, ref + 1)
		elseif kind == (into and 2 or 1) then
			local rec = tile.fall[ref + 1]
			if rec.here then
				local t = into and rec.finish or rec.start
				q = piece(tile, t) == own and { t = t, x = into and rec.lx or rec.qx, y = into and rec.ly or rec.qy }
			end
		end
		if q then
			nodes[#nodes + 1] = n
			targets[#targets + 1] = { tile = tile, t = q.t, x = q.x, y = q.y }
		end
	end
	Mesh.Ends(p, targets, into)
	for i, q in ipairs(targets) do
		if q.g then
			fn(nodes[i], q.g)
		end
	end
end

---The tiles a walk between two tiles searches: A* over the baked gate graphs (S2 peers and S3 edges, no geometry)
---from the nodes the start walks to, to the nodes that walk to the goal, gate midpoints as positions. `hold(row, col)`
---gives a tile the search keeps, `s` the running search's options. Returns the set of tile keys on the way, or nil
---when it has none.
function Mesh.Corridor(a, b, hold, s)
	local cost, parent, at, done, goal = {}, {}, {}, {}, {}
	local open = {}
	local GOAL_ID = -1
	local function graph(row, col)
		local tile = hold(row, col)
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
		local h = 0
		if tile.node[n + 1] == 0 then
			local x, y = T.GateMid(tile, tile.ref[n + 1] + 1)
			h = dist(x, y, b.x, b.y)
		end
		gPush(open, g + h, id)
	end
	local function arrive(g, from)
		if not cost[GOAL_ID] or g < cost[GOAL_ID] then
			cost[GOAL_ID], parent[GOAL_ID] = g, from
			gPush(open, g, GOAL_ID)
		end
	end
	endpoints(b, true, function(n, g)
		goal[b.tile.id * KEY + n] = g
	end)
	if not next(goal) then
		return nil
	end
	endpoints(a, false, function(n, g)
		push(a.tile, n, g, nil)
	end)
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
			for i = tile.first[n + 1], tile.first[n + 2] - 1 do
				local to = tile.to[i]
				if
					kind ~= 1
					or tile.node[to + 1] ~= 2
					or (s.falls and T.Allowed(s.policy, tile.fall[tile.ref[n + 1] + 1].height))
				then
					push(tile, to, g + tile.cost[i], id)
				end
			end
			if kind == 0 then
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
	if not cost[GOAL_ID] then
		return nil
	end
	local set = { [a.tile.key] = true, [b.tile.key] = true }
	local id = parent[GOAL_ID]
	while id do
		set[at[id].key] = true
		id = parent[id]
	end
	return set
end
