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

-- The gate graph nodes of `own` piece in p's tile, with the straight distance from p: fn(node, steps).
local function endpoints(p, fn)
	local tile = p.tile
	local own = piece(tile, p.t)
	T.Graph(tile)
	for n = 0, tile.nnodes - 1 do
		local kind, ref = tile.node[n + 1], tile.ref[n + 1]
		if kind == 0 then
			if tile.gatePiece[ref + 1] == own then
				local x, y = T.GateMid(tile, ref + 1)
				fn(n, dist(p.x, p.y, x, y))
			end
		else
			local rec = tile.fall[ref + 1]
			local t = kind == 1 and rec.start or rec.finish
			if piece(tile, t) == own then
				local x, y = T.Nearest(tile, t, p.x, p.y)
				fn(n, dist(p.x, p.y, x, y))
			end
		end
	end
end

---The tiles a long walk searches: A* over the baked gate graphs (S2 peers and S3 edges, no geometry) from the start's
---piece to the goal's, gate midpoints as positions. `hold(row, col)` gives a tile the search keeps, `s` the running
---search's options. Returns the set of tile keys on the way, or nil when it has none.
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
	endpoints(b, function(n, d)
		goal[b.tile.id * KEY + n] = d
	end)
	endpoints(a, function(n, d)
		push(a.tile, n, d, nil)
	end)
	if a.tile == b.tile and piece(a.tile, a.t) == piece(b.tile, b.t) then
		arrive(dist(a.x, a.y, b.x, b.y), nil)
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
