---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- Walks on the triangle mesh (docs/nav-format.md). The search is exact and any-angle over convex polygons merged from
-- the tiles' triangles: a search node is a root point and an interval of a polygon edge the root sees through, so a
-- walk bends only at mesh corners and is as short as the mesh allows; across steep ground it is a walk the mesh allows,
-- not proven the shortest (tests/mesh_steep_spec.lua). A long walk first picks its tiles on the gate graph each tile
-- bakes (S3) and searches only those. Steps and falls take the baked off-mesh records: every step and every fall
-- (the bake keeps only safe drops), unless the walk takes no falls (opts.falls = false).
---@class SPFMesh
local Mesh = {}
ns.Mesh = Mesh

local T = ns.MeshTile
local vertex, corners, cornerOf, class, isCorner, polyOf, polygon, slot, bitAt =
	T.vertex, T.corners, T.cornerOf, T.class, T.corner, T.polyOf, T.polygon, T.slot, T.bitAt
local floor, sqrt = math.floor, math.sqrt
local STEPS = T.STEPS
local KEY = 16777216 -- a tile id's scale in search keys, above any vertex, polygon or fall index
Mesh.KEY = KEY
local STEEP = 1
local comp = T.comp
local Check = T.Check
local E = ns.MeshEdges
local beyond, along = E.Beyond, E.Along
local SHARED, JOIN, PORTAL = E.SHARED, E.JOIN, E.PORTAL
local bTile, bPoly, bEdge, bCx, bCy, bDx, bDy, bU0, bU1, bMode =
	E.bTile, E.bPoly, E.bEdge, E.bCx, E.bCy, E.bDx, E.bDy, E.bU0, E.bU1, E.bMode
local bRow, bP, bNL, bNR, bFL, bFR = E.bRow, E.bP, E.bNL, E.bNR, E.bFL, E.bFR

local function cross(ox, oy, ax, ay, bx, by)
	return (ax - ox) * (by - oy) - (ay - oy) * (bx - ox)
end

-- cross(o, o + d, b): which side of the ray from o along d point b is (positive left).
local function side(ox, oy, dx, dy, bx, by)
	return dx * (by - oy) - dy * (bx - ox)
end

local function dist(ax, ay, bx, by)
	return sqrt((ax - bx) ^ 2 + (ay - by) ^ 2)
end
Mesh.dist = dist

-- Search state as parallel arrays, reused between searches. A node is a root, an interval (L, R) on edge k of the
-- convex polygon it enters (MeshTile.Polygons; L toward corner k, R toward corner k + 1) and a kind: CONE sees the
-- polygon through the interval, POINT has its root on the polygon and sees all of it, GOAL is a target reached in a
-- straight line. A cone's rays run from the root along exact directions (nLdx, nLdy toward L; nRdx, nRdy toward R):
-- a mesh corner less the root, or the direction of the ray an end was cut from, never a rounded crossing, so a ray
-- through a corner tests exactly on it. A weighted search marks a node nPlain when every polygon from its root to its
-- own is plain ground (`plain`), so a walk from that root into the node's polygon costs its length.
-- Coordinates are global lattice steps (docs/nav-format.md 2), costs steps of horizontal distance.
local CONE, POINT, GOAL = 0, 1, 2
local LV, RV = 1, 2 -- flags: the interval's L (R) end is the corner of the edge it lies on
-- The arrays live for one search, then go with it (`release`): kept, they would hold a long search's size and its
-- tiles (nTile) after the tile cache let them go.
local nRoot, nTile, nPoly, nEdge, nKind, nFlag, nF
local nLdx, nLdy, nRdx, nRdy, nPlain
local nLo, nHi, nSeen -- a cone's interval on its edge (`beaten`), and its edge's expanded cones when it was pushed
local rX, rY, rZ, rG, rParent, rKey, rFall, rTurn, rGap, rLink
local heap, free -- free: node ids done with, for reuse
local mostNodes, mostRoots = 0, 0 -- the largest search's node and root counts (Mesh.Size)
local function fresh()
	nRoot, nTile, nPoly, nEdge, nKind, nFlag, nF = {}, {}, {}, {}, {}, {}, {}
	nLdx, nLdy, nRdx, nRdy, nPlain = {}, {}, {}, {}, {}
	nLo, nHi, nSeen = {}, {}, {}
	rX, rY, rZ, rG, rParent, rKey, rFall, rTurn, rGap, rLink = {}, {}, {}, {}, {}, {}, {}, {}, {}, {}
	heap, free = {}, {}
end
fresh()
-- Whether the search weighs its walks (opts.cost). The turn shading in `rotate` and the corner roots `expandCone`
-- leaves out both assume a walk's cost is its length; with weights a corner the root sees past can still be cheaper
-- to bend at, so both prunes are off.
local weighted = false
local S -- the running search
-- Whether the ground the expansion running now walks from its root is plain (nPlain): its costs are lengths.
local plainChain = false

-- Whether a walk may bend at vertex v: a corner (MeshTile.Geometry), or weighted also a shore vertex, where turning
-- can trade swimming for running.
local function bends(tile, v)
	return isCorner(tile, v) or weighted and bitAt(tile.shore, v)
end

local function less(a, b)
	local fa, fb = nF[a], nF[b]
	if fa ~= fb then
		return fa < fb
	end
	return rG[nRoot[a]] > rG[nRoot[b]]
end

local function heapPush(id)
	local n = #heap + 1
	heap[n] = id
	while n > 1 do
		local p = floor(n / 2)
		if less(heap[p], id) then
			break
		end
		heap[n], heap[p] = heap[p], id
		n = p
	end
end

local function heapPop()
	local n = #heap
	local top, last = heap[1], heap[n]
	heap[n] = nil
	n = n - 1
	if n > 0 then
		local i = 1
		while true do
			local c = i * 2
			if c > n then
				break
			end
			if c < n and less(heap[c + 1], heap[c]) then
				c = c + 1
			end
			if less(last, heap[c]) then
				break
			end
			heap[i] = heap[c]
			i = c
		end
		heap[i] = last
	end
	return top
end

-- A new root, unless one with the same key already has a cost no higher (root-level pruning). Vertex roots are keyed
-- by tile and vertex, so each mesh corner is expanded from its cheapest root only. A corner turned round has `turn`,
-- the side of the line from its parent through it that the parent cannot see (-1 right, 1 left). Weighted, a corner
-- root sees all round it (`expandCone`), so a root that ties it would only repeat its expansion.
local function newRoot(x, y, z, g, parent, key, fall, turn)
	local best = S.best[key]
	if best and best <= g then
		return nil
	end
	S.best[key] = g
	local r = S.roots + 1
	S.roots = r
	rX[r], rY[r], rZ[r], rG[r], rParent[r], rKey[r], rFall[r], rTurn[r] = x, y, z, g, parent, key, fall, turn
	rGap[r] = nil
	return r
end

-- The cost lower bound from root r through interval (L, R) to the goal: the goal reflected across the interval's
-- line when it is on the root's side, then straight through the interval or round its nearer end.
local function bound(r, lx, ly, rx, ry)
	local gx, gy = S.hx, S.hy
	if not gx then
		return 0
	end
	local ox, oy = rX[r], rY[r]
	if cross(rx, ry, lx, ly, gx, gy) * cross(rx, ry, lx, ly, ox, oy) > 0 then
		local ex, ey = lx - rx, ly - ry
		local k = 2 * ((gx - rx) * ex + (gy - ry) * ey) / (ex * ex + ey * ey)
		gx, gy = rx + k * ex - (gx - rx), ry + k * ey - (gy - ry)
	end
	if cross(ox, oy, rx, ry, gx, gy) < 0 then
		return dist(ox, oy, rx, ry) + dist(rx, ry, gx, gy)
	elseif cross(ox, oy, lx, ly, gx, gy) > 0 then
		return dist(ox, oy, lx, ly) + dist(lx, ly, gx, gy)
	end
	return dist(ox, oy, gx, gy)
end

local function pushNode(kind, r, tile, P, k, flag, f)
	local id = free[#free]
	if id then
		free[#free] = nil
	else
		id = S.nodes + 1
		S.nodes = id
	end
	nRoot[id], nTile[id], nPoly[id], nEdge[id], nKind[id], nFlag[id], nF[id] = r, tile.id, P, k, kind, flag, f
	heapPush(id)
	return id
end

-- Whether polygon P is plain ground to a weighted search, asked once a search: opts.plain on a triangle of it and its
-- box in global steps.
local function plain(tile, P)
	local key = tile.id * KEY + P
	local known = S.plain[key]
	if known == nil then
		local first, m = polygon(tile, P)
		local t = slot(tile, first)
		local x0, y0 = vertex(tile, cornerOf(tile, slot(tile, first)))
		local x1, y1 = x0, y0
		for k = 1, m - 1 do
			local x, y = vertex(tile, cornerOf(tile, slot(tile, first + k)))
			x0, y0, x1, y1 = math.min(x0, x), math.min(y0, y), math.max(x1, x), math.max(y1, y)
		end
		known = S.isPlain(tile, t, x0, y0, x1, y1)
		S.plain[key] = known
	end
	return known
end

-- Dominance on an edge. A cone B enters an edge on an interval of it from a root b at cost gB; a cone A the search has
-- expanded on the same edge reaches each point x of its own interval in a straight line, at gA + |a - x|. A walk on
-- from b through x costs gB + |b - x| + |x - y|, and a walk from a to x and on the same way costs no more where
-- gA + |a - x| <= gB + |b - x|. So B is worthless once every point of its interval is won by an expanded cone, and no
-- shortest walk is lost: none runs through a point another root reaches at least as cheaply. Costs here are lengths,
-- so a weighted search keeps every cone. A position on an edge is steps from its first corner; the edge's record
-- holds that corner, the unit direction and the expanded cones' (lo, hi, root), `n` of them.
local DOM = 1e-7 -- steps of slack in a comparison: a cone better by less is not told from its rival
local won, wonN = {}, 0 -- the parts of the interval under test that expanded cones win: lo, hi pairs

local function edgeOf(tile, P, k)
	local key = tile.id * KEY + P
	local list = S.edge[key]
	if not list then
		list = {}
		S.edge[key] = list
	end
	local e = list[k]
	if not e then
		local first, m = polygon(tile, P)
		local cx, cy = vertex(tile, cornerOf(tile, slot(tile, first + k)))
		local dx, dy = vertex(tile, cornerOf(tile, slot(tile, first + (k + 1) % m)))
		local length = dist(cx, cy, dx, dy)
		e = { cx, cy, (dx - cx) / length, (dy - cy) / length, n = 0 }
		list[k] = e
	end
	return e
end

-- The positions in [u0, u1] where root a (cost gA) reaches the edge no dearer than root b (cost gB), added to `won`.
-- With sa, ha the position of a's foot on the edge and its height over it (sb, hb for b), the two reach position s
-- at gA + da(s) and gB + db(s). The winner changes only where db - da = D = gA - gB, found by squaring twice, so the
-- positions between those are each all won or all lost, told apart at their ends and middle.
local function winning(sa, ha, gA, sb, hb, gB, u0, u1)
	local D = gA - gB
	local m1 = 2 * (sa - sb)
	local m0 = sb * sb - sa * sa + hb * hb - ha * ha - D * D
	local qa, qb, qc = m1 * m1 - 4 * D * D, 2 * m1 * m0 + 8 * D * D * sa, m0 * m0 - 4 * D * D * (sa * sa + ha * ha)
	local cuts, n = { u0 }, 1
	local r1, r2
	if math.abs(qa) > 1e-12 then
		local disc = qb * qb - 4 * qa * qc
		if disc >= 0 then
			disc = sqrt(disc)
			r1, r2 = (-qb - disc) / (2 * qa), (-qb + disc) / (2 * qa)
			if r1 > r2 then
				r1, r2 = r2, r1
			end
		end
	elseif math.abs(qb) > 1e-12 then
		r1 = -qc / qb
	end
	if r1 and r1 > u0 and r1 < u1 then
		n = n + 1
		cuts[n] = r1
	end
	if r2 and r2 > u0 and r2 < u1 then
		n = n + 1
		cuts[n] = r2
	end
	cuts[n + 1] = u1
	local function margin(s)
		local x, y = s - sa, s - sb
		return sqrt(y * y + hb * hb) - sqrt(x * x + ha * ha) - D
	end
	for i = 1, n do
		local p, q = cuts[i], cuts[i + 1]
		if margin(p) >= -DOM and margin(q) >= -DOM and margin((p + q) / 2) >= -DOM then
			wonN = wonN + 2
			won[wonN - 1], won[wonN] = p, q
		end
	end
end

-- Whether every point of the interval [s0, s1] of edge record e is won by the cones expanded there, root r's rivals.
local function beaten(e, r, s0, s1)
	if e.n == 0 then
		return false
	end
	local cx, cy, ux, uy = e[1], e[2], e[3], e[4]
	local bx, by, gB = rX[r], rY[r], rG[r]
	local sb = (bx - cx) * ux + (by - cy) * uy
	local hb = math.abs((bx - cx) * uy - (by - cy) * ux)
	wonN = 0
	for i = 5, 4 + 3 * e.n, 3 do
		local lo, hi = e[i], e[i + 1]
		if hi >= s0 and lo <= s1 then
			local a = e[i + 2]
			local ax, ay, gA = rX[a], rY[a], rG[a]
			if gA - gB <= dist(ax, ay, bx, by) + DOM then
				local sa = (ax - cx) * ux + (ay - cy) * uy
				local ha = math.abs((ax - cx) * uy - (ay - cy) * ux)
				winning(sa, ha, gA, sb, hb, gB, math.max(lo, s0), math.min(hi, s1))
			end
		end
	end
	-- swept from s0, the won parts leave no gap
	local at = s0
	while at < s1 - DOM do
		local far = at
		for i = 1, wonN, 2 do
			if won[i] <= at + DOM and won[i + 1] > far then
				far = won[i + 1]
			end
		end
		if far <= at then
			return false
		end
		at = far
	end
	return true
end

-- Dominance between roots (`beaten`) holds only where every walk is a straight line from its last corner: steep ground
-- refuses a level move, so a walk bending at an interval point there is not one the mesh allows. A search that holds
-- a tile with steep triangles leaves it off.
local function anySteep(tile)
	if tile.anySteep == nil then
		tile.anySteep = false
		for t = 0, #tile.c - 1 do
			if class(tile, t) == STEEP then
				tile.anySteep = true
				break
			end
		end
	end
	return tile.anySteep
end

-- Whether polygon P is flat ground in the target's tile that no walk leaves for the target: its component is
-- outside the reverse closure of the target's (S.alive, Mesh.Reaching). The arcs only name what may be reachable, so
-- a component they miss is skipped and one they name is kept, never taken as proof of a walk. A search for one
-- target, with the walk's direction forward, only.
local function doomed(tile, P)
	local alive = S.alive
	if not alive or tile.id ~= S.aliveTile then
		return false
	end
	local c = comp(tile, (slot(tile, (polygon(tile, P)))))
	return c > 0 and not alive[c]
end

local function pushCone(r, lx, ly, rx, ry, tile, P, k, flag, ldx, ldy, rdx, rdy)
	if lx == rx and ly == ry or doomed(tile, P) then
		return
	end
	S.steep = S.steep or anySteep(tile)
	local s0, s1, e
	if not weighted and not S.steep then
		e = edgeOf(tile, P, k)
		local ox, oy, dx, dy = e[1], e[2], e[3], e[4]
		s0, s1 = (lx - ox) * dx + (ly - oy) * dy, (rx - ox) * dx + (ry - oy) * dy
		if s0 > s1 then
			s0, s1 = s1, s0
		end
		if beaten(e, r, s0, s1) then
			return
		end
	end
	local id = pushNode(CONE, r, tile, P, k, flag, rG[r] + bound(r, lx, ly, rx, ry))
	nLdx[id], nLdy[id], nRdx[id], nRdy[id] = ldx, ldy, rdx, rdy
	nLo[id], nHi[id], nSeen[id] = s0, s1, e and e.n
	nPlain[id] = plainChain and plain(tile, P)
end

-- A root on polygon P sees all of it; each (root, polygon) is pushed once, which ends a rotation round a corner.
local function pushPoint(r, tile, P)
	if doomed(tile, P) then
		return
	end
	local seen = S.seen[r]
	if not seen then
		seen = {}
		S.seen[r] = seen
	end
	local key = tile.id * KEY + P
	if seen[key] then
		return
	end
	seen[key] = true
	local h = S.hx and dist(rX[r], rY[r], S.hx, S.hy) or 0
	pushNode(POINT, r, tile, P, 0, 0, rG[r] + h)
end

-- Tile (row, col) pinned until the search ends, or nil when the map has none there.
local function hold(row, col)
	local id = S.map * 10000 + row * 100 + col
	local tile = S.held[id]
	if not tile then
		tile = T.Get(S.map, row, col)
		if not tile then
			return nil
		end
		S.held[id] = tile
		S.pinned = true
		T.Pin(tile)
	end
	return tile
end

-- A tile the search may enter: held, decoded and bound to its gates. Nil outside the allowed set or the map.
local function use(row, col)
	if S.allow and not S.allow[row * 100 + col] then
		return nil
	end
	local tile = hold(row, col)
	if tile then
		T.Bind(tile)
		if tile.falls then
			T.Graph(tile)
			T.FallFrom(tile)
		end
	end
	return tile
end

-- The tile a node stands in, decoded again when the search let it go.
local function nodeTile(id)
	local t = nTile[id]
	return use(math.floor(t / 100) % 100, t % 100)
end

-- The triangle of polygon P when it is steep ground (a steep polygon is one triangle), else nil.
local function steep(tile, P)
	local t = slot(tile, (polygon(tile, P)))
	return class(tile, t) == STEEP and t or nil
end

-- The plane of triangle t falls away along a move (dx, dy) when its normal's horizontal part points that way.
local function downhill(tile, t)
	local a, b, c = corners(tile, t)
	local ax, ay, az = vertex(tile, a)
	local bx, by, bz = vertex(tile, b)
	local cx, cy, cz = vertex(tile, c)
	return (by - ay) * (cz - az) - (bz - az) * (cy - ay), (bz - az) * (cx - ax) - (bx - ax) * (cz - az)
end
Mesh.Downhill = downhill

-- The steep rule: a move crosses steep ground only strictly downhill, `s` being the move's dot product with the plane's
-- downhill direction, so a level step on steep ground is refused. docs/nav-format.md (Known limitations). The bake
-- costs the gate graph with tools/baker/mesh_flood.cpp, a line for line port of this search with its own copy of the
-- rule; tools/mesh_flood_test.py holds the two equal.
local function descends(s)
	return s > 0
end
Mesh.Descends = descends

-- The way steep triangle t lets the running search's walks move: downhill, or uphill in a reverse search, whose walks
-- run from their ends back to the root.
local function onward(tile, t)
	local nx, ny = downhill(tile, t)
	if S.reverse then
		return -nx, -ny
	end
	return nx, ny
end

local portalRoot, crossPortal -- below `hit`

-- Successors of root r across edge e of polygon P through the interval (L, R) on that edge, L toward corner e + 1.
-- The rays' directions come with the ends cut from a ray (nil: the end itself less the root). Steep ground is only
-- walked downhill: the interval keeps the part the plane falls toward from the root (rises toward, in reverse).
local function pass(r, tile, P, e, lx, ly, rx, ry, flag, ldx, ldy, rdx, rdy)
	local ox, oy = rX[r], rY[r]
	if not ldx then
		ldx, ldy = lx - ox, ly - oy
	end
	if not rdx then
		rdx, rdy = rx - ox, ry - oy
	end
	local t = steep(tile, P)
	if t then
		local nx, ny = onward(tile, t)
		local sl, sr = nx * (lx - ox) + ny * (ly - oy), nx * (rx - ox) + ny * (ry - oy)
		local keepL, keepR = descends(sl), descends(sr)
		if not keepL and not keepR then
			return
		elseif not keepL then
			local k = sl / (sl - sr)
			lx, ly, flag = lx + k * (rx - lx), ly + k * (ry - ly), flag - flag % 2
			ldx, ldy = lx - ox, ly - oy
		elseif not keepR then
			local k = sl / (sl - sr)
			rx, ry, flag = lx + k * (rx - lx), ly + k * (ry - ly), flag % 2
			rdx, rdy = rx - ox, ry - oy
		end
	end
	for n = 1, beyond(tile, P, e, use, S.reverse) do
		if bMode[n] == SHARED then
			pushCone(r, lx, ly, rx, ry, bTile[n], bPoly[n], bEdge[n], flag, ldx, ldy, rdx, rdy)
		elseif bMode[n] == PORTAL then
			crossPortal(r, n, P, ldx, ldy, rdx, rdy)
		else
			-- the interval as a stretch of the far edge, cut to where that edge touches this one
			local u0, u1 = bU0[n], bU1[n]
			local sl, sr = along(n, lx, ly), along(n, rx, ry)
			local f, cutL, cutR = 0, sl <= u0, sr >= u1
			if cutL then
				sl, f = u0, u0 == 0 and LV or 0
			end
			if cutR then
				sr, f = u1, f + (u1 == 1 and RV or 0)
			end
			if sr > sl then
				-- a border edge across lies on this edge's line, so an uncut end keeps its ray; a join moves it
				local cx, cy, ex, ey = bCx[n], bCy[n], bDx[n] - bCx[n], bDy[n] - bCy[n]
				local ax, ay, bx, by = cx + sl * ex, cy + sl * ey, cx + sr * ex, cy + sr * ey
				local border = bMode[n] ~= JOIN
				pushCone(
					r,
					ax,
					ay,
					bx,
					by,
					bTile[n],
					bPoly[n],
					bEdge[n],
					f,
					border and not cutL and ldx or ax - ox,
					border and not cutL and ldy or ay - oy,
					border and not cutR and rdx or bx - ox,
					border and not cutR and rdy or by - oy
				)
			end
		end
	end
end

-- A root on edge e of P (a corner, or a start on the edge) sees all of each polygon beyond it that it touches. A
-- corner turned round sees only what its parent cannot: the rotation stops at polygons wholly on the parent's side
-- of the line through both, which a walk reaches straight from the parent or round some other corner. A root on a
-- gap's far edge was reached from across the gap, outside its fan: the fan begins at that edge on the parent's side
-- and reaches the turned side only past the line, so its rotation goes on through polygons on the parent's side,
-- where expandPoint passes nothing.
local function rotate(r, tile, P, e)
	local ox, oy, turn = rX[r], rY[r], rTurn[r]
	local px, py = turn and rX[rParent[r]], turn and rY[rParent[r]]
	for n = 1, beyond(tile, P, e, use, S.reverse) do
		local s = bMode[n] ~= SHARED and bMode[n] ~= PORTAL and along(n, ox, oy)
		if bMode[n] == PORTAL then
			crossPortal(r, n, P)
		elseif not s or (s >= bU0[n] and s <= bU1[n]) then
			local far, Q = bTile[n], bPoly[n]
			local shade = weighted or not turn or rGap[r]
			if not shade then
				local first, m = polygon(far, Q)
				for k = 0, m - 1 do
					local vx, vy = vertex(far, cornerOf(far, slot(far, first + k)))
					if turn * cross(px, py, ox, oy, vx, vy) > 0 then
						shade = true
						break
					end
				end
			end
			if shade then
				pushPoint(r, far, Q)
			end
		end
	end
end

-- Whether root r sees point (x, y) of polygon P in a straight line: inside the cone of rays along L and R when one is
-- given, and downhill on steep ground.
local function sees(r, tile, P, x, y, ldx, ldy, rdx, rdy)
	local ox, oy = rX[r], rY[r]
	if ldx and (side(ox, oy, rdx, rdy, x, y) < 0 or side(ox, oy, ldx, ldy, x, y) > 0) then
		return false
	end
	local t = steep(tile, P)
	if t then
		local nx, ny = onward(tile, t)
		return descends(nx * (x - ox) + ny * (y - oy))
	end
	return true
end

---Where fall f of `tile` leaves and lands, `land` being the tile it lands in: the record's ledge (rec.qx, qy) and
---landing (rec.lx, ly) in global steps (MeshTile.Graph), with the heights of their triangles' planes there in
---rec.qz and lz (yards), filled once.
function Mesh.FallEnds(tile, f, land)
	local rec = tile.fall[f]
	if not rec.qz then
		rec.qz = T.Height(tile, rec.start, rec.qx, rec.qy)
		rec.lz = T.Height(land, rec.finish, rec.lx, rec.ly)
	end
	return rec
end

-- The cost of the straight walk from root r to (x, y) in triangle t of `tile`, in steps: its length, or with opts.cost
-- the weighted length opts.cost(tile, t, x, y, ox, oy, use) measures from that end back to the root, unless the
-- ground between is plain (`plainChain`): the walk runs inside the polygons the expansion came through.
local function cost(r, tile, t, x, y)
	local ox, oy = rX[r], rY[r]
	local length = dist(ox, oy, x, y)
	if S.cost and not plainChain then
		-- no factor is under 1, so only rounding takes a weight under the length `reached` prunes by
		local g = math.max(S.cost(tile, t, x, y, ox, oy, use), length)
		Check() -- a weighed walk runs back to the root, however far: no count of them bounds a slice
		return g
	end
	return length
end

-- A root at (x, y, z) in triangle t of `tile` reached straight from root r, as newRoot. A walk costs at least its
-- length (opts.cost too), so one whose length alone is over the key's best is not weighed; one root's weight to a key
-- is kept for the next cone of that root that reaches it.
local function reached(r, tile, t, x, y, z, key, turn)
	local best = S.best[key]
	if best and best < rG[r] + dist(rX[r], rY[r], x, y) then
		return nil
	end
	local g = S.weighed[key] == r and S.weight[key]
	if not g then
		g = rG[r] + cost(r, tile, t, x, y)
		S.weighed[key], S.weight[key] = r, g
	end
	return newRoot(x, y, z, g, r, key, nil, turn)
end

-- One step or fall link from root r: a root at its near end `a` (the ledge, or in a reverse search the landing) on
-- triangle ta, then one at its far end b, whose search goes on in polygon Q of tile far. `fall` marks the far root
-- of a fall.
local function link(r, tile, f, ta, ax, ay, az, bx, by, bz, far, Q, fall)
	local key = -(tile.id * KEY + f) * 2
	local near = reached(r, tile, ta, ax, ay, az, key - 1)
	if near then
		local linkCost = tile.fall[f].cost
		local down = newRoot(bx, by, bz, rG[near] + linkCost, near, key - 2, fall)
		if down then
			rLink[down] = linkCost
			pushPoint(down, far, Q)
		end
	end
end

-- Targets, and the step and fall ledges, in polygon P that root r sees, through the cone of rays along L and R when
-- given. Steps are walking and always taken; a fall only when the search takes falls, its far root keeping its
-- fall mark. A reverse search takes the steps and falls within the tile from their landings back to their ledges
-- under the same test.
local function reach(r, tile, P, ldx, ldy, rdx, rdy)
	local list = S.targets[tile.id * KEY + P]
	if list then
		for _, i in ipairs(list) do
			local p = S.target[i]
			if not p.g and sees(r, tile, P, p.x, p.y, ldx, ldy, rdx, rdy) then
				pushNode(GOAL, r, tile, P, i, 0, rG[r] + cost(r, tile, p.t, p.x, p.y))
			end
		end
	end
	if not tile.fallFrom then
		return
	end
	if S.reverse then
		for _, f in ipairs(T.LandInto(tile)[P] or {}) do
			local rec = tile.fall[f]
			if rec.step or S.falls then
				Mesh.FallEnds(tile, f, tile)
				if sees(r, tile, P, rec.lx, rec.ly, ldx, ldy, rdx, rdy) then
					local Q = polyOf(tile, rec.start)
					link(
						r,
						tile,
						f,
						rec.finish,
						rec.lx,
						rec.ly,
						rec.lz,
						rec.qx,
						rec.qy,
						rec.qz,
						tile,
						Q,
						not rec.step or nil
					)
				end
			end
		end
		return
	end
	for _, f in ipairs(tile.fallFrom[P] or {}) do
		local rec = tile.fall[f]
		if rec.step or S.falls then
			local land = use(rec.row, rec.col)
			if land and Mesh.FallEnds(tile, f, land) and sees(r, tile, P, rec.qx, rec.qy, ldx, ldy, rdx, rdy) then
				local Q = polyOf(land, rec.finish)
				link(
					r,
					tile,
					f,
					rec.start,
					rec.qx,
					rec.qy,
					rec.qz,
					rec.lx,
					rec.ly,
					rec.lz,
					land,
					Q,
					not rec.step or nil
				)
			end
		end
	end
end

-- The corners of polygon P into the reused buffer, from corner k + 1: qv[i], qx[i], qy[i] is corner (k + i) mod m.
local qv, qx, qy = {}, {}, {}
local function load(tile, P, k)
	local first, m = polygon(tile, P)
	for i = 1, m do
		local v = cornerOf(tile, slot(tile, first + (k + i) % m))
		qv[i] = v
		qx[i], qy[i] = vertex(tile, v)
	end
	return m
end

-- Steep ground turns a walk where flat ground would not: a cone leaving a steep polygon is cut at the level line
-- through its root (`pass`), and a walk on past the cut can bend at any steep vertex inside the cone, not only at an
-- end of its interval. So each vertex of steep ground (tile.slope) that root r reaches, here corner a of the reused
-- buffer (corner k + a of P), roots with a full expansion. A corner on the edge the cone entered by (`entry`) was
-- reached across the polygon before, so P's own steep rule does not apply to it.
local function rootSlope(r, tile, P, k, a, entry)
	local v, vx, vy = qv[a], qx[a], qy[a]
	if not bitAt(tile.slope, v) or vx == rX[r] and vy == rY[r] or not entry and not sees(r, tile, P, vx, vy) then
		return
	end
	local first, m = polygon(tile, P)
	local _, _, vz = vertex(tile, v)
	local b = reached(r, tile, (slot(tile, first + (k + a) % m)), vx, vy, vz, tile.id * KEY + v)
	if b then
		pushPoint(b, tile, P)
	end
end

-- Where the ray from o along d crosses edge u -> w, u on its right or on it and w on its left or on it. The cone's
-- geometry fixes those sides; only a root off the lattice (a start, a landing) can round a side test against them,
-- and then the rounded corner is on the ray, so the crossing is that corner.
local function hit(ox, oy, dx, dy, ux, uy, wx, wy)
	local cu, cw = side(ox, oy, dx, dy, ux, uy), side(ox, oy, dx, dy, wx, wy)
	if cu >= 0 then
		return ux, uy
	elseif cw <= 0 then
		return wx, wy
	end
	local s = cu / (cu - cw)
	return ux + s * (wx - ux), uy + s * (wy - uy)
end

-- A root at end i of portal row p, a vertex, reached from root r in a straight line and turned round to side `turn`
-- of it, as a corner is: it sees what r cannot of polygon Q, the polygon whose edge that end is on, and of what lies
-- beyond. A walk across a gap is bounded by the quad between the two edges, so it bends at the quad's corners, flagged
-- or not. A root on the far edge, which the walk reached across the gap, keeps the row (`rGap`) for `crossPortal`.
function portalRoot(r, tile, p, i, Q, turn, far)
	local row = T.Portal(tile, p)
	local q = row[i]
	local t = floor((i <= 2 and row.ledge or row.land) / 3)
	local b = reached(r, tile, t, q.x, q.y, T.Height(tile, t, q.x, q.y), tile.id * KEY + q.v, turn)
	if b then
		rGap[b] = far and tile.id * KEY + p or nil
		pushPoint(b, tile, Q)
	end
end

-- Root r's successors across portal entry n of `beyond` from edge e of P, in the cone of rays along L and R (none for
-- a root on the ledge's line, which a turned root cuts to its side of the line from its parent through it, as
-- `rotate` does): the cone cut to this edge and to the far one, put on the far edge where its rays cross it. A step's
-- cost is its horizontal run, so the walk goes on straight across the gap. A side the cone is cut to by an edge's end
-- roots there (`portalRoot`), a far edge's corner too: the mesh flags a corner where its own ground bends round it,
-- not where a walk from across a gap does. A root that came across this row does not cross it back when its length is
-- its cost: the walk meets the edge it would cross back to where it first crossed it (w) and where it would land
-- (y), and along that edge from w to y is shorter, unless the edge's polygon is steep and may not be walked that way.
function crossPortal(r, n, P, ldx, ldy, rdx, rdy)
	local ox, oy = rX[r], rY[r]
	local tile, row = bTile[n], bRow[n]
	local cx, cy, dx, dy = bCx[n], bCy[n], bDx[n], bDy[n]
	-- the walk enters the far polygon through its edge only from outside that edge's line
	if cross(cx, cy, dx, dy, ox, oy) >= 0 then
		return
	end
	if rGap[r] == tile.id * KEY + bP[n] and not weighted and not steep(tile, bPoly[n]) then
		return
	end
	local fl, fr = row[bFL[n]], row[bFR[n]]
	local lb, rb -- the row end bounding each side, nil where a ray does
	local given = ldx ~= nil
	if given then
		local nl, nr = row[bNL[n]], row[bNR[n]]
		if side(ox, oy, ldx, ldy, nl.x, nl.y) <= 0 then
			lb, ldx, ldy = bNL[n], nl.x - ox, nl.y - oy
		end
		if side(ox, oy, rdx, rdy, nr.x, nr.y) >= 0 then
			rb, rdx, rdy = bNR[n], nr.x - ox, nr.y - oy
		end
	end
	if not ldx or side(ox, oy, ldx, ldy, fl.x, fl.y) <= 0 then
		lb, ldx, ldy = bFL[n], fl.x - ox, fl.y - oy
	end
	if not rdx or side(ox, oy, rdx, rdy, fr.x, fr.y) >= 0 then
		rb, rdx, rdy = bFR[n], fr.x - ox, fr.y - oy
	end
	local turn = not given and not weighted and rTurn[r]
	if turn then
		-- the turn side is left of u, from u counter-clockwise to -u; the cone, under a half turn, leaves it at no more
		-- than one end, or lies wholly outside it
		local ux, uy = turn * (ox - rX[rParent[r]]), turn * (oy - rY[rParent[r]])
		if side(ox, oy, ux, uy, ox + rdx, oy + rdy) < 0 then
			if side(ox, oy, ux, uy, ox + ldx, oy + ldy) < 0 then
				return
			end
			rb, rdx, rdy = nil, ux, uy
		elseif side(ox, oy, ux, uy, ox + ldx, oy + ldy) < 0 then
			lb, ldx, ldy = nil, -ux, -uy
		end
	end
	if side(ox, oy, rdx, rdy, ox + ldx, oy + ldy) <= 0 then
		return
	end
	local ax, ay, bx, by, f = fl.x, fl.y, fr.x, fr.y, 0
	if lb ~= bFL[n] then
		ax, ay = hit(ox, oy, ldx, ldy, dx, dy, cx, cy)
	else
		f = LV
	end
	if rb ~= bFR[n] then
		bx, by = hit(ox, oy, rdx, rdy, dx, dy, cx, cy)
	else
		f = f + RV
	end
	pushCone(r, ax, ay, bx, by, tile, bPoly[n], bEdge[n], f, ldx, ldy, rdx, rdy)
	if lb then
		portalRoot(r, tile, bP[n], lb, lb == bNL[n] and P or bPoly[n], 1, lb ~= bNL[n])
	end
	if rb then
		portalRoot(r, tile, bP[n], rb, rb == bNR[n] and P or bPoly[n], -1, rb ~= bNR[n])
	end
end

-- A point root's successors in P: every edge facing away from it, a turned root's cut to its side of the line from
-- its parent through it, and round each edge it stands on (`rotate`).
local function expandPoint(id)
	local r, P = nRoot[id], nPoly[id]
	local tile = nodeTile(id)
	local ox, oy = rX[r], rY[r]
	local turn = not weighted and rTurn[r]
	local px, py = turn and rX[rParent[r]], turn and rY[rParent[r]]
	reach(r, tile, P)
	local m = load(tile, P, -1)
	for a = 1, m do
		rootSlope(r, tile, P, -1, a, false)
	end
	for e = 0, m - 1 do
		local n = (e + 1) % m + 1
		local ax, ay, bx, by = qx[e + 1], qy[e + 1], qx[n], qy[n]
		if cross(ax, ay, bx, by, ox, oy) > 0 then
			-- the interval runs from L = b to R = a; a cut end is no corner
			local sl, sr, f = 0, 0, LV + RV
			if turn then
				sl, sr = turn * cross(px, py, ox, oy, bx, by), turn * cross(px, py, ox, oy, ax, ay)
			end
			if sl < 0 and sr >= 0 then
				local k = sl / (sl - sr)
				bx, by, f = bx + k * (ax - bx), by + k * (ay - by), RV
			elseif sr < 0 and sl >= 0 then
				local k = sl / (sl - sr)
				ax, ay, f = bx + k * (ax - bx), by + k * (ay - by), LV
			end
			if sl >= 0 or sr >= 0 then
				pass(r, tile, P, e, bx, by, ax, ay, f)
			end
		else
			rotate(r, tile, P, e)
		end
	end
end

-- A cone entering polygon P on edge k from A (corner k) to B (corner k + 1). Counter-clockwise from B the corners
-- are q1 = B, q2, ..., qm = A, and edge a runs q(a) -> q(a + 1). The ray o -> R leaves P on the edge into the first
-- corner left of it, the ray o -> L on the edge out of the last corner right of it; the root sees the edges between.
local function expandCone(id)
	local r, P, k, flag = nRoot[id], nPoly[id], nEdge[id], nFlag[id]
	local tile = nodeTile(id)
	local ldx, ldy, rdx, rdy = nLdx[id], nLdy[id], nRdx[id], nRdy[id]
	local ox, oy = rX[r], rY[r]
	reach(r, tile, P, ldx, ldy, rdx, rdy)
	local m = load(tile, P, k)
	local rv, lv = flag >= RV, flag % 2 == 1
	local i = 2
	while i < m and side(ox, oy, rdx, rdy, qx[i], qy[i]) <= 0 do
		i = i + 1
	end
	local j = m - 1
	while j > 1 and side(ox, oy, ldx, ldy, qx[j], qy[j]) >= 0 do
		j = j - 1
	end
	-- where the rays leave: the R end on edge i - 1, the L end on edge j, each a corner (flagged) or a crossing
	local px, py, pf
	if i == 2 and rv or i > 2 and side(ox, oy, rdx, rdy, qx[i - 1], qy[i - 1]) == 0 then
		px, py, pf = qx[i - 1], qy[i - 1], RV
	else
		px, py = hit(ox, oy, rdx, rdy, qx[i - 1], qy[i - 1], qx[i], qy[i])
		pf = 0
	end
	local sx, sy, sf
	if j == m - 1 and lv or j < m - 1 and side(ox, oy, ldx, ldy, qx[j + 1], qy[j + 1]) == 0 then
		sx, sy, sf = qx[j + 1], qy[j + 1], LV
	else
		sx, sy = hit(ox, oy, ldx, ldy, qx[j], qy[j], qx[j + 1], qy[j + 1])
		sf = 0
	end
	for a = (pf == RV and i - 1 or i), (sf == LV and j + 1 or j) do
		rootSlope(r, tile, P, k, a, a == 1 or a == m)
	end
	-- what the root sees through the interval: the end edges keep the cone's rays
	for a = i - 1, j do
		local ax, ay, af, adx, ady = qx[a], qy[a], RV, nil, nil
		if a == i - 1 then
			ax, ay, af, adx, ady = px, py, pf, rdx, rdy
		end
		local bx, by, bf, bdx, bdy = qx[a + 1], qy[a + 1], LV, nil, nil
		if a == j then
			bx, by, bf, bdx, bdy = sx, sy, sf, ldx, ldy
		end
		pass(r, tile, P, (k + a) % m, bx, by, ax, ay, af + bf, bdx, bdy, adx, ady)
	end
	-- what a mesh corner at an end of the interval sees round it, out of the root's sight: B sees edges q1 .. up to
	-- the R ray's crossing, A from the L ray's crossing to qm
	-- a corner root walks on from P alone
	local first, through, own = polygon(tile, P), plainChain, weighted and plain(tile, P)
	if rv and (i > 2 or weighted) and bends(tile, qv[1]) then
		local bx, by, bz = vertex(tile, qv[1])
		local tb = slot(tile, first + (k + 1) % m)
		local b = reached(r, tile, tb, bx, by, bz, tile.id * KEY + qv[1], -1)
		if b and weighted then
			pushPoint(b, tile, P)
		elseif b then
			S.seen[b], plainChain = { [tile.id * KEY + P] = true }, own
			reach(b, tile, P)
			rotate(b, tile, P, (k + 1) % m)
			for a = 2, i - 2 do
				pass(b, tile, P, (k + a) % m, qx[a + 1], qy[a + 1], qx[a], qy[a], LV + RV)
			end
			if pf == 0 then
				pass(b, tile, P, (k + i - 1) % m, px, py, qx[i - 1], qy[i - 1], RV, rdx, rdy)
			end
			plainChain = through
		end
	end
	if lv and (j < m - 1 or weighted) and bends(tile, qv[m]) then
		local ax, ay, az = vertex(tile, qv[m])
		local ta = slot(tile, first + k)
		local a = reached(r, tile, ta, ax, ay, az, tile.id * KEY + qv[m], 1)
		if a and weighted then
			pushPoint(a, tile, P)
		elseif a then
			S.seen[a], plainChain = { [tile.id * KEY + P] = true }, own
			reach(a, tile, P)
			rotate(a, tile, P, (k + m - 1) % m)
			if sf == 0 then
				pass(a, tile, P, (k + j) % m, qx[j + 1], qy[j + 1], sx, sy, LV, nil, nil, ldx, ldy)
			end
			for c = j + 1, m - 2 do
				pass(a, tile, P, (k + c) % m, qx[c + 1], qy[c + 1], qx[c], qy[c], LV + RV)
			end
		end
	end
end

-- Empties the shared open list and the free node ids.
local function clear()
	for i = #heap, 1, -1 do
		heap[i] = nil
	end
	for i = #free, 1, -1 do
		free[i] = nil
	end
end

-- A new search on `map` with walk options `opts`, keeping `held` (a search's held tiles) when given.
local function begin(map, opts, held)
	S = {
		map = map,
		falls = opts.falls ~= false,
		cost = opts.cost,
		isPlain = opts.plain,
		plain = {},
		allow = opts.allow,
		edge = {},
		reverse = opts.reverse,
		held = held or {},
		best = {},
		weighed = {},
		weight = {},
		seen = {},
		nodes = 0,
		roots = 0,
		expanded = 0,
		targets = {},
		target = {},
	}
	weighted = opts.cost ~= nil
	clear()
end

local function release()
	if S then
		for _, tile in pairs(S.held) do
			T.Unpin(tile)
		end
		S = nil
		mostNodes, mostRoots = math.max(mostNodes, #nRoot), math.max(mostRoots, #rX)
		fresh()
		for i = #bTile, 1, -1 do
			bTile[i], bRow[i] = nil, nil
		end
	end
end

-- Lets go of every tile but the start's and the targets', once a search has pinned a new one: a node names its tile
-- and `nodeTile` decodes it again when popped (the cache evicts what is unpinned past the budget), so a long route
-- never holds every tile it crossed.
local function trim(start, targets)
	local need = { [start.tile.id] = true }
	for _, p in ipairs(targets) do
		need[p.tile.id] = true
	end
	for id, tile in pairs(S.held) do
		if not need[id] then
			T.Unpin(tile)
			S.held[id] = nil
		end
	end
end

-- The search: from a placed start to placed targets, until each is reached or nothing is left. With one target the
-- search is A* toward it; with several it settles them all (h = 0), or with `first` it is A* toward the first and
-- stops there, the others reached on the way marked as reached.
local function run(start, targets, first)
	local s = S
	local found = 0
	for i, p in ipairs(targets) do
		s.target[i] = p
		local key = p.tile.id * KEY + polyOf(p.tile, p.t)
		s.targets[key] = s.targets[key] or {}
		table.insert(s.targets[key], i)
	end
	if #targets == 1 or first then
		s.hx, s.hy = targets[1].x, targets[1].y
	end
	if #targets == 1 and not s.reverse then
		s.alive, s.aliveTile = Mesh.Reaching(targets[1], s.falls), targets[1].tile.id
	end
	pushPoint(newRoot(start.x, start.y, start.z, 0, nil, -0.5), start.tile, polyOf(start.tile, start.t))
	while heap[1] do
		if s.pinned then
			s.pinned = false
			trim(start, targets)
		end
		local id = heapPop()
		local root = nRoot[id]
		if nKind[id] == GOAL then
			local p = s.target[nEdge[id]]
			if not p.g then
				p.g, p.root = nF[id], root
				found = found + 1
				if found == #targets or first and p == targets[1] then
					break
				end
			end
		elseif rG[root] <= s.best[rKey[root]] then
			local expand = true
			local e
			if nKind[id] == CONE then
				e = nSeen[id] and edgeOf(nodeTile(id), nPoly[id], nEdge[id])
				-- cones expanded on its edge since it was pushed may win all of it
				expand = not (e and e.n ~= nSeen[id] and beaten(e, root, nLo[id], nHi[id]))
			end
			if expand then
				s.expanded = s.expanded + 1
				if nKind[id] == CONE then
					plainChain = weighted and nPlain[id]
					if e then
						local n = e.n * 3 + 5
						e[n], e[n + 1], e[n + 2] = nLo[id], nHi[id], root
						e.n = e.n + 1
					end
					expandCone(id)
				else
					plainChain = weighted and plain(nodeTile(id), nPoly[id])
					expandPoint(id)
				end
				if s.expanded % 256 == 0 then
					Check()
				end
			end
		end
		nTile[id] = nil
		free[#free + 1] = id
	end
	return found
end

-- The walk to a reached target: world points from the start, horizontal and 3D lengths in yards. A fall's landing
-- point has `fall` and `link`, the link's cost in yards of
-- running (the run and the time falling) that the walk's cost counts instead of the landing's plane distance.
local function trace(p)
	local chain = { { x = p.x / STEPS, y = p.y / STEPS, z = p.z } }
	local r = p.root
	while r do
		chain[#chain + 1] = {
			x = rX[r] / STEPS,
			y = rY[r] / STEPS,
			z = rZ[r],
			fall = rFall[r],
			link = rFall[r] and rLink[r] / STEPS,
		}
		r = rParent[r]
	end
	local points, flat, deep = {}, 0, 0
	for i = #chain, 1, -1 do
		local q = chain[i]
		points[#points + 1] = q
		local prev = points[#points - 1]
		if prev and not q.fall then
			local d = dist(prev.x, prev.y, q.x, q.y)
			flat = flat + d
			deep = deep + sqrt(d * d + (q.z - prev.z) ^ 2)
		end
	end
	return points, flat, deep
end

local function guarded(fn, ...)
	assert(not S, "a mesh search is already running")
	local ok, result, reason = pcall(fn, ...)
	if not ok then
		release()
		error(result, 0)
	end
	return result, reason
end

---Costs in steps from a start to each target inside the allowed tiles (the bake's gate graph edges). Start and targets
---are { row, col, t, x, y, z }, x and y in global steps; each target gets .g, nil when not reached. falls is true to
---take falls; nil or false takes none.
function Mesh.Costs(map, start, targets, allow, falls)
	guarded(function()
		begin(map, { falls = falls or false, allow = allow })
		local function placed(p)
			return { tile = use(p.row, p.col), t = p.t, x = p.x, y = p.y, z = p.z }
		end
		local list = {}
		for i, p in ipairs(targets) do
			list[i] = placed(p)
		end
		run(placed(start), list)
		for i, p in ipairs(list) do
			targets[i].g = p.g
		end
		release()
	end)
end

---Inside a running walk, before its search: which placed targets in placed point p's tile an in-tile walk joins p to
---(from p, or with `reverse` from the target to p), taking falls when `falls` is true, as Mesh.Costs
---walks the gate graph's edges. The search heads for the first target and stops there; each target it reached gets .g.
---When the first has none, the search ran out of ground, so no target without .g is joined to p. The walk keeps its
---tiles held.
function Mesh.Ends(p, targets, reverse, falls)
	local outer, scaled = S, weighted
	begin(outer.map, { falls = falls or false, allow = { [p.tile.key] = true }, reverse = reverse }, outer.held)
	run(p, targets, true)
	clear()
	S, weighted = outer, scaled
end

---The search arrays' sizes: the most nodes open at once and the most roots one search made.
function Mesh.Size()
	return math.max(mostNodes, #nRoot), math.max(mostRoots, #rX)
end

---Drops the running search's state and unpins its tiles: Routing/MeshQueue.lua calls it when a sliced search fails or
---is cancelled mid-search.
Mesh.Release = release

-- The search for walks between world points (Routing/MeshWalk.lua).
Mesh.Begin, Mesh.Run, Mesh.Trace, Mesh.Use, Mesh.Guarded = begin, run, trace, use, guarded

---The running search's state: its options, allowed and held tiles and counts; nil between searches.
function Mesh.Running()
	return S
end
