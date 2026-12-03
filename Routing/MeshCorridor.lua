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
-- How the gate plan reached a node from the one before it (`route`'s seq): an in-tile edge walked with no falls,
-- one whose walk may take the tile's falls, a gate crossing into the tile beside, or a record into another tile.
local EDGE, FALLS, CROSS, LINK = 1, 2, 3, 4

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
			local rec = into and tile.incoming[ref + 1] or T.Record(tile, ref + 1)
			local t = into and rec.finish or rec.start
			if not own or piece(tile, t) == own then
				q = { t = t, x = into and rec.lx or rec.qx, y = into and rec.ly or rec.qy }
			end
		end
		if q then
			side.node[#side.node + 1] = n
			side.at[#side.at + 1] = { tile = tile, t = q.t, x = q.x, y = q.y }
			side.of[n] = side.of[n] or p
		end
	end
end

local function ends(points, into, falls)
	local side = { p = points[1], node = {}, at = {}, of = {} }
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
	local cost, parent, at, done, goal, via = {}, {}, {}, {}, {}, {}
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
	local function push(tile, n, g, from, how)
		local id = tile.id * KEY + n
		if cost[id] and cost[id] <= g then
			return
		end
		cost[id], parent[id], at[id], via[id] = g, from, tile, how
		local kind, ref = tile.node[n + 1], tile.ref[n + 1] + 1
		local x, y
		if kind == 0 then
			x, y = T.GateMid(tile, ref)
		elseif kind == 1 then
			local rec = T.Record(tile, ref)
			x, y = rec.qx, rec.qy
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
					push(tile, eTo[i], g + eCost[i], id, eFlag[i] % 2 == 1 and FALLS or EDGE)
				end
			end
			if kind == 1 then
				local f = tile.ref[n + 1] + 1
				local rec = T.Record(tile, f)
				if rec.step or falls then
					local land = graph(rec.row, rec.col)
					if land then
						local m = assert(land.landingNode[T.RecordKey(tile.key, f)], "a record with no landing node")
						push(land, m, g + rec.cost, id, LINK)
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
						push(other, h, g + dist(x, y, px, py), id, CROSS)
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
	local seq = {}
	while id do
		local tile, n = at[id], id % KEY
		set[tile.key] = true
		local from = parent[id]
		table.insert(seq, 1, {
			row = tile.row,
			col = tile.col,
			n = n,
			kind = tile.node[n + 1],
			ref = tile.ref[n + 1] + 1,
			how = via[id],
			cost = from and cost[id] - cost[from],
		})
		id = from
	end
	seq.a, seq.b = out.of[seq[1].n], into.of[seq[#seq].n]
	return set, seq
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

-- Refinement: the walk along the gate plan's nodes, a tile at a time --------------------------------------------------

local across, class, cornerOf, vertex, OPEN = T.across, T.class, T.cornerOf, T.vertex, T.OPEN
local STEPS = T.STEPS
-- The bake keeps an edge's cost to the 0.07 yd below (tools/baker/mesh_flood.cpp, MeshGraph decodeEdges): a walk is
-- the edge's own when it costs no more than this over it.
local ROUND = 7 / 100 * STEPS
local STEEP = 1 -- the triangle class of steep ground (docs/nav-format.md)

local function cross2(ox, oy, ax, ay, bx, by)
	return (ax - ox) * (by - oy) - (ay - oy) * (bx - ox)
end

-- The portal of edge e of triangle t, walked out of t: { lx, ly, lz, rx, ry, rz } as seen from inside t.
local function portalOf(tile, t, e)
	local ax, ay, az = vertex(tile, cornerOf(tile, t, e))
	local bx, by, bz = vertex(tile, cornerOf(tile, t, (e + 1) % 3))
	local cx, cy = vertex(tile, cornerOf(tile, t, (e + 2) % 3))
	-- t lies left of a -> b when its third corner does: walking out of t, a is then on the right
	if cross2(ax, ay, bx, by, cx, cy) > 0 then
		return { lx = bx, ly = by, lz = bz, rx = ax, ry = ay, rz = az }
	end
	return { lx = ax, ly = ay, lz = az, rx = bx, ry = by, rz = bz }
end

-- What the stitch needs of triangle t of `tile` once the tile may be let go: its class, its downhill direction when
-- steep (Mesh.Downhill), and where to find it again.
local function cellOf(tile, t)
	local c = { class = class(tile, t), row = tile.row, col = tile.col, t = t }
	if c.class == STEEP then
		c.nx, c.ny = Mesh.Downhill(tile, t)
	end
	return c
end

-- Whether triangle t of `tile` meets the segment from (ax, ay) to (bx, by), its edges and corners included.
local function meets(tile, t, ax, ay, bx, by)
	local inside, sides = true, 0
	for e = 0, 2 do
		local px, py = vertex(tile, cornerOf(tile, t, e))
		local qx, qy = vertex(tile, cornerOf(tile, t, (e + 1) % 3))
		local s0, s1 = cross2(px, py, qx, qy, ax, ay), cross2(px, py, qx, qy, bx, by)
		local u0, u1 = cross2(ax, ay, bx, by, px, py), cross2(ax, ay, bx, by, qx, qy)
		if s0 * s1 <= 0 and u0 * u1 <= 0 then
			return true
		end
		-- a on the inner side of every edge (the sign shared by all three) puts a inside
		local side = s0 > 0 and 1 or s0 < 0 and -1 or 0
		if side ~= 0 then
			inside = inside and (sides == 0 or side == sides)
			sides = side
		end
	end
	return inside
end

-- The channel from (ax, ay) in triangle ta to (bx, by) in tb over the tile's walkable ground (class 0: neither steep
-- nor liquid) through shared edges only: A* over the triangles, each entered at an edge midpoint and settled once.
-- With `line`, steep ground is walkable too and only triangles meeting the segment from a to b are taken, so the
-- channel is the one the straight walk between them crosses. Returns its portals in order, each naming the triangle it
-- leads into (its `cell`), or nil when no such channel joins them.
local function channel(tile, ta, ax, ay, tb, bx, by, line)
	local top = line and STEEP or 0
	if class(tile, ta) > top or class(tile, tb) > top then
		return nil
	end
	local g, px, py, from, fromE, done = { [ta] = 0 }, { [ta] = ax }, { [ta] = ay }, {}, {}, {}
	local hk, hv, n = { dist(ax, ay, bx, by) }, { ta }, 1
	local pops = 0
	while n > 0 do
		local t = hv[1]
		-- pop
		local lk, lv = hk[n], hv[n]
		hk[n], hv[n] = nil, nil
		n = n - 1
		if n > 0 then
			local i = 1
			while true do
				local c = i * 2
				if c > n then
					break
				end
				if c < n and hk[c + 1] < hk[c] then
					c = c + 1
				end
				if lk <= hk[c] then
					break
				end
				hk[i], hv[i] = hk[c], hv[c]
				i = c
			end
			hk[i], hv[i] = lk, lv
		end
		if not done[t] then
			done[t] = true
			if t == tb then
				local list = {}
				while from[t] do
					local o = portalOf(tile, from[t], fromE[t])
					o.cell = cellOf(tile, t)
					table.insert(list, 1, o)
					t = from[t]
				end
				return list
			end
			for e = 0, 2 do
				local u = across(tile, t, e)
				if
					u ~= OPEN
					and not done[u]
					and class(tile, u) <= top
					and (not line or meets(tile, u, ax, ay, bx, by))
				then
					local x0, y0 = vertex(tile, cornerOf(tile, t, e))
					local x1, y1 = vertex(tile, cornerOf(tile, t, (e + 1) % 3))
					local mx, my = (x0 + x1) / 2, (y0 + y1) / 2
					local ng = g[t] + dist(px[t], py[t], mx, my)
					if not g[u] or ng < g[u] then
						g[u], px[u], py[u], from[u], fromE[u] = ng, mx, my, t, e
						-- push
						n = n + 1
						local key, i = ng + dist(mx, my, bx, by), n
						while i > 1 do
							local p = floor(i / 2)
							if hk[p] <= key then
								break
							end
							hk[i], hv[i] = hk[p], hv[p]
							i = p
						end
						hk[i], hv[i] = key, u
					end
				end
			end
			pops = pops + 1
			if pops % 512 == 0 then
				Check()
			end
		end
	end
	return nil
end

-- The shortest walk from point a to point b ({ x, y, z }, steps and yards) through `portals` (the simple stupid
-- funnel): its points from a to b.
local function funnel(a, b, portals)
	local m = #portals
	local function L(i)
		if i == 0 then
			return a.x, a.y, a.z
		elseif i > m then
			return b.x, b.y, b.z
		end
		local p = portals[i]
		return p.lx, p.ly, p.lz
	end
	local function R(i)
		if i == 0 then
			return a.x, a.y, a.z
		elseif i > m then
			return b.x, b.y, b.z
		end
		local p = portals[i]
		return p.rx, p.ry, p.rz
	end
	local out = { { x = a.x, y = a.y, z = a.z } }
	local ax, ay, az = a.x, a.y, a.z
	local lx, ly, lz, rx, ry, rz = ax, ay, az, ax, ay, az
	local li, ri = 0, 0
	local i = 1
	while i <= m + 1 do
		local plx, ply, plz = L(i)
		local prx, pry, prz = R(i)
		local restart = false
		if cross2(ax, ay, rx, ry, prx, pry) >= 0 then
			if (ax == rx and ay == ry) or cross2(ax, ay, lx, ly, prx, pry) < 0 then
				rx, ry, rz, ri = prx, pry, prz, i
			else
				ax, ay, az = lx, ly, lz
				out[#out + 1] = { x = ax, y = ay, z = az }
				rx, ry, rz, ri = ax, ay, az, li
				i, restart = li + 1, true
			end
		end
		if not restart and cross2(ax, ay, lx, ly, plx, ply) <= 0 then
			if (ax == lx and ay == ly) or cross2(ax, ay, rx, ry, plx, ply) > 0 then
				lx, ly, lz, li = plx, ply, plz, i
			else
				ax, ay, az = rx, ry, rz
				out[#out + 1] = { x = ax, y = ay, z = az }
				lx, ly, lz, li = ax, ay, az, ri
				i, restart = ri + 1, true
			end
		end
		if not restart then
			i = i + 1
		end
	end
	local last = out[#out]
	if last.x ~= b.x or last.y ~= b.y then
		out[#out + 1] = { x = b.x, y = b.y, z = b.z }
	end
	return out
end

local function length(points)
	local d = 0
	for i = 2, #points do
		d = d + dist(points[i - 1].x, points[i - 1].y, points[i].x, points[i].y)
	end
	return d
end

-- Whether walk `pts` (global steps) through `portals`, starting in `cell`, is one the running search allows: in each
-- triangle it passes, steep ground only strictly downhill (Mesh.Descends) and, on a rated search, only ground of
-- rate 1 (Mesh.RateOf), so it costs its length. Each portal names the cell it leads into. A stretch of the walk is
-- held to the rules of every triangle between the portals it crosses, so one touching a triangle only at a corner is
-- held to it too: the check may refuse a walk the search allows, never the reverse.
local function allowed(S, cell, pts, portals)
	local last = #pts - 1
	local function ok(c, k0, k1)
		local tile = S.rate and Mesh.Use(c.row, c.col)
		if S.rate and not (tile and Mesh.RateOf(tile, c.t) == 1) then
			return false
		end
		for k = k0, k1 do
			local p, q = pts[k], pts[k + 1]
			local dx, dy = q.x - p.x, q.y - p.y
			if (dx ~= 0 or dy ~= 0) and c.class == STEEP and not Mesh.Descends(dx * c.nx + dy * c.ny) then
				return false
			end
		end
		return true
	end
	-- the stretch k crossing each portal: both its ends on or either side of the portal's line, and the portal's ends on
	-- or either side of the stretch's
	local k0, k = 1, 1
	for _, o in ipairs(portals) do
		while k < last do
			local p, q = pts[k], pts[k + 1]
			local s0, s1 = cross2(o.lx, o.ly, o.rx, o.ry, p.x, p.y), cross2(o.lx, o.ly, o.rx, o.ry, q.x, q.y)
			local u0, u1 = cross2(p.x, p.y, q.x, q.y, o.lx, o.ly), cross2(p.x, p.y, q.x, q.y, o.rx, o.ry)
			if s0 * s1 <= 0 and u0 * u1 <= 0 then
				break
			end
			k = k + 1
		end
		if not ok(cell, k0, k) then
			return false
		end
		cell, k0 = o.cell, k
	end
	return ok(cell, k0, last)
end

-- Where node `nd` of the plan stands in its (decoded) tile: { tile, t, x, y, z }, global steps and yards.
local function place(nd)
	local tile = Mesh.Use(nd.row, nd.col)
	if not tile then
		return nil
	end
	T.Graph(tile)
	if nd.kind == 0 then
		local q = T.GatePoint(tile, nd.ref)
		return q and { tile = tile, t = q.t, x = q.x, y = q.y, z = q.z }
	elseif nd.kind == 1 then
		local rec = T.Record(tile, nd.ref)
		return { tile = tile, t = rec.start, x = rec.qx, y = rec.qy, z = T.Height(tile, rec.start, rec.qx, rec.qy) }
	end
	local inc = tile.incoming[nd.ref]
	return { tile = tile, t = inc.finish, x = inc.lx, y = inc.ly, z = T.Height(tile, inc.finish, inc.lx, inc.ly) }
end

-- The edge of triangle t on the tile border line of gate g of `tile`: the portal out of t across it, and the line
-- (`alongY`: the border runs along y at x = line).
local function borderPortal(tile, g, t)
	local row = tile.gate[g]
	local alongY = row.side < 2
	local mx, my = T.GateMid(tile, g)
	local line = alongY and mx or my
	for e = 0, 2 do
		local ax, ay = vertex(tile, cornerOf(tile, t, e))
		local bx, by = vertex(tile, cornerOf(tile, t, (e + 1) % 3))
		if (alongY and ax == line and bx == line) or (not alongY and ay == line and by == line) then
			return portalOf(tile, t, e), alongY
		end
	end
	return nil
end

-- The portal a walk crosses from place p (a gate point of gate gp in its tile) into place q (the peer gate point of
-- gq beside it): the overlap of their border edges, oriented out of p's triangle; nil when they do not overlap.
local function crossing(p, gp, q, gq)
	local a, alongY = borderPortal(p.tile, gp, p.t)
	local b = borderPortal(q.tile, gq, q.t)
	if not a or not b then
		return nil
	end
	local function along(x, y)
		return alongY and y or x
	end
	local aLo, aHi = math.min(along(a.lx, a.ly), along(a.rx, a.ry)), math.max(along(a.lx, a.ly), along(a.rx, a.ry))
	local bLo, bHi = math.min(along(b.lx, b.ly), along(b.rx, b.ry)), math.max(along(b.lx, b.ly), along(b.rx, b.ry))
	local lo, hi = math.max(aLo, bLo), math.min(aHi, bHi)
	if lo > hi then
		return nil
	end
	-- clamp a's portal ends into the overlap, keeping a's orientation and its plane's heights
	local function clamp(x, y, z, ox, oy, oz)
		local u = along(x, y)
		local v = math.max(lo, math.min(hi, u))
		if v == u then
			return x, y, z
		end
		local s = (v - u) / (along(ox, oy) - u)
		return x + s * (ox - x), y + s * (oy - y), z + s * (oz - z)
	end
	local lx, ly, lz = clamp(a.lx, a.ly, a.lz, a.rx, a.ry, a.rz)
	local rx, ry, rz = clamp(a.rx, a.ry, a.rz, a.lx, a.ly, a.lz)
	return { lx = lx, ly = ly, lz = lz, rx = rx, ry = ry, rz = rz, cell = cellOf(q.tile, q.t) }
end

-- The walk between places a and b by the exact search, confined to their tiles and place mid's (optional): its points
-- in yards, or nil.
local function exact(map, opts, a, b, stats, mid)
	local running = Mesh.Running()
	local allow = running.allow
	Mesh.Begin(map, opts, running.held)
	local S = Mesh.Running()
	S.allow = { [a.tile.key] = true, [b.tile.key] = true, [mid and mid.tile.key or a.tile.key] = true }
	local goal = { tile = b.tile, t = b.t, x = b.x, y = b.y, z = b.z }
	Mesh.Run({ { tile = a.tile, t = a.t, x = a.x, y = a.y, z = a.z } }, { goal }, true)
	S.allow = allow
	stats.expanded = stats.expanded + S.expanded
	stats.exact = (stats.exact or 0) + 1
	if not goal.g then
		return nil
	end
	return (Mesh.Trace(goal))
end

-- A place's position and cell, which outlive its tile's pin.
local function anchor(p)
	return { x = p.x, y = p.y, z = p.z, cell = cellOf(p.tile, p.t) }
end

---The walk along the gate plan `seq` (Mesh.Corridor) without one search over its tiles. Each tile's stretch between
---the plan's nodes is a channel over walkable ground and its funnel, taken when it costs no more than the bake's own
---cost of that edge (within the bake's rounding) and so is a shortest walk between those nodes; an end stretch is
---taken when its funnel runs straight. Any other stretch is the exact search confined to its tile, and the walked
---parts of its walk between falls become sleeves too: the channels its straight legs cross. Sleeves joined in place
---or across gates are pulled taut together, kept apart where the pulled walk would leave the ground the search allows.
---Only the tile in hand and the ends' stay pinned. Returns the walk's points (yards, as Mesh.Trace), its horizontal
---and 3D lengths and the start and goal ends it joins, or nil when a stretch has no walk.
function Mesh.Refine(map, opts, seq, stats)
	local a, b = seq.a, seq.b
	local S = Mesh.Running()
	local SAME, APART = { kind = "same" }, { kind = "apart" }
	-- items: sleeves { a, b, portals, own } a walk may be pulled taut through, and fixed points { fixed } (an exact
	-- walk's falls, or a walked part no sleeve holds); links[i] joins item i to item i + 1
	local items, links = {}, {}
	local joint = SAME
	local function push(item)
		if #items > 0 then
			links[#items] = joint
		end
		items[#items + 1] = item
		joint = SAME
	end
	local function at(tile, p)
		local t = T.Locate(tile, p.x, p.y, p.z)
		return t and { tile = tile, t = t, x = p.x, y = p.y, z = p.z }
	end
	-- the sleeve of an exact walk's walked part, from place `from` through `corners` to place `to`: each leg's channel
	-- over the triangles the leg meets, taken only when the leg runs straight through it, so the sleeve holds the exact
	-- walk itself
	local function resleeve(tile, from, to, corners)
		local portals, p = {}, from
		for i = 1, #corners + 1 do
			local q = i <= #corners and at(tile, corners[i]) or to
			if not q then
				return nil
			end
			local leg = channel(tile, p.t, p.x, p.y, q.t, q.x, q.y, true)
			-- straight: the funnel's walk no longer than the leg, to the float rounding of its sums (a millionth of a step)
			if not leg or length(funnel(p, q, leg)) > dist(p.x, p.y, q.x, q.y) + 1e-6 then
				return nil
			end
			for _, o in ipairs(leg) do
				portals[#portals + 1] = o
			end
			p = q
		end
		return portals
	end
	-- the held tile under point y (yards)
	local function under(y)
		return Mesh.Use(31 - floor(y.x / T.TILE), 31 - floor(y.y / T.TILE))
	end
	-- an exact stretch's walk Y (yards) from place p to place q, split at its falls and where it leaves a tile: each
	-- walked part in one tile a sleeve (or fixed when none holds it), each fall's landing a fixed point. Returns whether
	-- it is all sleeves.
	local function split(p, q, Y)
		local tile = p.tile
		local from, corners, own = p, {}, { { x = p.x, y = p.y, z = p.z } }
		local whole = true
		local function walked(to)
			local portals = from and to and from.tile == to.tile and resleeve(tile, from, to, corners)
			if portals then
				push({ a = anchor(from), b = anchor(to), portals = portals, own = own })
			else
				push({ fixed = own })
				whole = false
			end
		end
		local fell = false
		for i = 2, #Y do
			local y = Y[i]
			local v = { x = y.X, y = y.Y, z = y.z, fall = y.fall, link = y.link }
			-- a point on the border stands in both tiles: the walk leaves the tile only at one the tile does not hold
			local into = at(tile, v) and tile or under(y)
			if y.fall or into ~= tile then
				if #own > 1 then
					walked(at(tile, table.remove(corners)))
				end
				if y.fall then
					push({ fixed = { v } })
					whole = false
				else
					-- the walk crosses the border between two corners: the sleeves either side are pulled apart
					joint = APART
				end
				tile = into
				from, corners, own = at(tile, v), {}, { { x = v.x, y = v.y, z = v.z } }
				fell = y.fall and i == #Y
			else
				corners[#corners + 1] = v
				own[#own + 1] = v
			end
		end
		if not fell then
			corners[#corners] = nil
			own[#own] = { x = q.x, y = q.y, z = q.z }
			walked(q)
		end
		return whole
	end
	-- the stretch from place p to place q in one tile; `bound` is the bake's cost of its edge, nil for an end stretch.
	-- When its exact walk is not all sleeves (it takes a fall, or crosses a gap or a part no channel holds), the
	-- stitch cannot pull it across a gate point, so a gate the plan crosses next or just before would bend the walk
	-- there. `beyond` places the node past the next tile's stretch and `behind` takes back the stretch before the last
	-- crossing and places its start; the walk is searched again across those tiles. Returns whether it has a walk and,
	-- when it went beyond, the place it reached.
	local function stretch(p, q, bound, falls, beyond, behind)
		if not falls and p.tile == q.tile then
			local portals = channel(p.tile, p.t, p.x, p.y, q.t, q.x, q.y)
			if portals then
				local pts = funnel(p, q, portals)
				local proved = bound and length(pts) <= bound + ROUND or not bound and #pts == 2
				local start = anchor(p)
				if proved and allowed(S, start.cell, pts, portals) then
					stats.channels = (stats.channels or 0) + 1
					push({ a = start, b = anchor(q), portals = portals, own = pts })
					return true
				end
			end
		end
		local Y = exact(map, opts, p, q, stats)
		S = Mesh.Running()
		if not Y then
			return false
		end
		local mark, held = #items, joint
		if split(p, q, Y) then
			return true
		end
		local o = behind and behind()
		local r = beyond and beyond()
		if not o and not r then
			return true
		end
		if not o then
			for m = #items, mark + 1, -1 do
				items[m], links[m] = nil, nil
			end
			links[mark], joint = nil, held
		end
		local from, to = o or p, r or q
		Y = exact(map, opts, from, to, stats, q)
		S = Mesh.Running()
		if not Y then
			return false
		end
		split(from, to, Y)
		return true, r
	end
	-- lets go of every held tile but the ends' and those of `keep`
	local seen = {}
	local function letGo(keep)
		seen[keep.tile.id] = true
		for id, tile in pairs(S.held) do
			if id ~= a.tile.id and id ~= b.tile.id and id ~= keep.tile.id then
				T.Unpin(tile)
				S.held[id] = nil
			end
		end
	end
	-- the place of plan node k. A gate the plan crosses into its peer, and that peer, stand at the middle of the two
	-- gates' overlap: the one stretch of border both tiles hold, so the crossing joins their channels there.
	local function placeOf(k)
		local nd, nx = seq[k], seq[k + 1]
		local g, h
		if nd.how == CROSS then
			g, h = seq[k - 1], nd
		elseif nd.kind == 0 and nx and nx.how == CROSS then
			g, h = nd, nx
		else
			return place(nd)
		end
		local from, into = Mesh.Use(g.row, g.col), Mesh.Use(h.row, h.col)
		if not from or not into then
			return nil
		end
		T.Graph(from)
		T.Graph(into)
		local row = from.gate[g.ref]
		local base = row.side < 2 and into.gy or into.gx
		for j = 1, #row.peers, 3 do
			if row.peers[j] == h.ref - 1 then
				local tile = nd == g and from or into
				local q = T.GatePoint(tile, nd.ref, base + (row.peers[j + 1] + row.peers[j + 2]) / 2)
				return q and { tile = tile, t = q.t, x = q.x, y = q.y, z = q.z }
			end
		end
	end
	local p = a
	local i = 1
	-- the items and joint before each step's stretch, to take a stretch back (`behind`)
	local marks = {}
	while i <= #seq + 1 do
		marks[i] = { n = #items, joint = joint }
		local nd = seq[i]
		local q = nd and placeOf(i) or b
		if not q then
			return nil
		end
		local how = i > 1 and nd and nd.how or EDGE
		if how == EDGE or how == FALLS then
			local cross, past = seq[i + 1], seq[i + 2]
			local beyond = cross
				and cross.how == CROSS
				and (not past or past.how == EDGE or past.how == FALLS)
				and function()
					return past and placeOf(i + 2) or b
				end
			local back = i > 2 and seq[i - 1].how == CROSS and marks[i - 2]
			local behind = back
				and function()
					local o = i > 3 and placeOf(i - 3) or a
					if o then
						for n = #items, back.n + 1, -1 do
							items[n], links[n] = nil, nil
						end
						links[back.n] = nil
						joint = back.joint
					end
					return o
				end
			local ok, r = stretch(p, q, i > 1 and nd and nd.cost or nil, how == FALLS, beyond, behind)
			if not ok then
				return nil
			end
			if r then
				q, i = r, i + 2
			end
		elseif how == CROSS then
			local portal = crossing(p, seq[i - 1].ref, q, nd.ref)
			if not portal then
				return nil
			end
			joint = { kind = "cross", portal = portal }
			-- a stretch of no length in q's tile starts at q, so a crossing always joins two sleeves
			push({ a = anchor(q), b = anchor(q), portals = {}, own = { { x = q.x, y = q.y, z = q.z } } })
		else
			local rec = T.Record(p.tile, seq[i - 1].ref)
			joint = { kind = "link", fall = not rec.step or nil, link = rec.cost / STEPS }
			push({ a = anchor(q), b = anchor(q), portals = {}, own = { { x = q.x, y = q.y, z = q.z } } })
		end
		letGo(q)
		p = q
		i = i + 1
	end
	local tiles = 0
	for _ in pairs(seen) do
		tiles = tiles + 1
	end
	stats.tiles = tiles
	-- stitch: runs of sleeves joined in place or across gates pull taut together, unless the pulled walk leaves the
	-- ground the search allows
	local out = {}
	local mark
	local function add(v)
		local x, y = v.x / STEPS, v.y / STEPS
		local last = out[#out]
		if last and last.x == x and last.y == y and last.z == v.z then
			return
		end
		mark = mark or v.link and v
		out[#out + 1] =
			{ x = x, y = y, X = v.x, Y = v.y, z = v.z, fall = mark and mark.fall, link = mark and mark.link }
		mark = nil
	end
	local k = 1
	while k <= #items do
		local item = items[k]
		local j = k
		if item.fixed then
			for _, v in ipairs(item.fixed) do
				add(v)
			end
		else
			local portals = {}
			for _, o in ipairs(item.portals) do
				portals[#portals + 1] = o
			end
			while items[j + 1] and items[j + 1].portals and (links[j] == SAME or links[j].kind == "cross") do
				if links[j].kind == "cross" then
					portals[#portals + 1] = links[j].portal
				end
				j = j + 1
				for _, o in ipairs(items[j].portals) do
					portals[#portals + 1] = o
				end
			end
			local pts = funnel(item.a, items[j].b, portals)
			if not allowed(S, item.a.cell, pts, portals) then
				-- keep each item's own walk
				pts = {}
				for m = k, j do
					for _, v in ipairs(items[m].own) do
						pts[#pts + 1] = v
					end
				end
			end
			for _, v in ipairs(pts) do
				add(v)
			end
			letGo(a)
		end
		if links[j] and links[j].kind == "link" then
			mark = links[j]
		end
		k = j + 1
	end
	-- taut: from each point the farthest later one a straight line reaches over the ground the search walks
	-- (MeshSight.Walk: no wall, steep ground only downhill, onto the same floor), never across a fall or a link, whose
	-- landing starts the walk afresh. A straight line is no longer than the walk it replaces. Rated walks keep their
	-- stitch: a line holds no cost.
	if not S.rate then
		local Sight = ns.MeshSight
		local function spot(v)
			local tile = under(v)
			return tile, tile and T.Locate(tile, v.X, v.Y, v.z)
		end
		local function clear(u, v)
			local tu, iu = spot(u)
			local tv, iv = spot(v)
			if not iu or not iv then
				return false
			end
			local tile, t = Sight.Walk(tu, iu, u.X, u.Y, v.X, v.Y, Mesh.Use)
			return tile == tv and t == iv
		end
		local taut, n = { out[1] }, 1
		while n < #out do
			local next = n + 1
			local last = n + 1
			while out[last + 1] and not out[last + 1].fall and not out[last + 1].link do
				last = last + 1
			end
			for m = last, n + 2, -1 do
				if not out[n + 1].fall and not out[n + 1].link and clear(out[n], out[m]) then
					next = m
					break
				end
			end
			taut[#taut + 1] = out[next]
			n = next
			letGo(a)
		end
		out = taut
	end
	local flat, deep = 0, 0
	for n = 2, #out do
		local u, v = out[n - 1], out[n]
		if not v.fall then
			local d = dist(u.x, u.y, v.x, v.y)
			flat = flat + d
			deep = deep + math.sqrt(d * d + (v.z - u.z) ^ 2)
		end
	end
	return out, flat, deep, a, b
end
