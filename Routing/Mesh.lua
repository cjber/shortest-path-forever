-- rule-ignore: file-size-no-growth - one polygon search sharing hot upvalue state
---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- Walks on the triangle mesh (docs/nav-format.md). The search is exact and any-angle over convex polygons merged from
-- the tiles' triangles: a search node is a root point and an interval of a polygon edge the root sees through, so a
-- walk bends only at mesh corners and is as short as the mesh allows. A walk enters and leaves steep ground only at
-- turn points on its edges (`shore`), so across it the walk is the shortest of those turns, within a turn gap of the
-- shortest at each turn (tests/mesh_steep_spec.lua). A long walk first picks its tiles on the gate graph each tile
-- bakes (S3) and searches only those. Steps and falls take the baked off-mesh records: every step and every fall
-- (the bake keeps only safe drops), unless the walk takes no falls (opts.falls = false).
---@class SPFMesh
local Mesh = {}
ns.Mesh = Mesh

local T = ns.MeshTile
local vertex, corners, cornerOf, class, isCorner, polyOf, polygon, slot, bitAt =
	T.vertex, T.corners, T.cornerOf, T.class, T.corner, T.polyOf, T.polygon, T.slot, T.bitAt
local floor, sqrt, huge, abs = math.floor, math.sqrt, math.huge, math.abs
local STEPS = T.STEPS
-- a tile key's scale in search keys, above any vertex, polygon or fall index; a search spans one map, so keys
-- stay below 2^53 (a map id in the key would not: map 2991 times 2^24 already loses the low bits)
local KEY = 16777216
Mesh.KEY = KEY
local STEEP = 1
local EMPTY = {}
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
	local dx, dy = ax - bx, ay - by
	return sqrt(dx * dx + dy * dy)
end
Mesh.dist = dist

-- Search state as parallel arrays, reused between searches. A node is a root, an interval (L, R) on edge k of the
-- convex polygon it enters (MeshTile.Polygons; L toward corner k, R toward corner k + 1) and a kind: CONE sees the
-- polygon through the interval, POINT has its root on the polygon and sees all of it, GOAL is a target reached in a
-- straight line. A cone's rays run from the root along exact directions (nLdx, nLdy toward L; nRdx, nRdy toward R):
-- a mesh corner less the root, or the direction of the ray an end was cut from, never a rounded crossing, so a ray
-- through a corner tests exactly on it.
-- Coordinates are global lattice steps (docs/nav-format.md 2), costs steps of horizontal distance.
local CONE, POINT, GOAL = 0, 1, 2
local LV, RV = 1, 2 -- flags: the interval's L (R) end is the corner of the edge it lies on
-- The arrays live for one search, then go with it (`release`): kept, they would hold a long search's size and its
-- tiles (nTile) after the tile cache let them go.
local nRoot, nTile, nPoly, nEdge, nKind, nFlag, nF
local goalG -- a GOAL node's cost to its target (its f adds the bound on from there)
local nLdx, nLdy, nRdx, nRdy
local nLo, nHi, nSeen -- a cone's interval on its edge (`beaten`), and its edge's expanded cones when it was pushed
local rX, rY, rZ, rG, rParent, rFall, rTurn, rGap, rLink, rDead
local heap, free -- free: node ids done with, for reuse
local function fresh()
	nRoot, nTile, nPoly, nEdge, nKind, nFlag, nF = {}, {}, {}, {}, {}, {}, {}
	nLdx, nLdy, nRdx, nRdy = {}, {}, {}, {}
	nLo, nHi, nSeen = {}, {}, {}
	rX, rY, rZ, rG, rParent, rFall, rTurn, rGap, rLink, rDead = {}, {}, {}, {}, {}, {}, {}, {}, {}, {}
	heap, free, goalG = {}, {}, {}
end
fresh()
-- Rated ground (opts.rate): each polygon costs its rate a step, at least 1, so a walk is dearer than its length where
-- it swims or crosses a hazard. No node's walk from its root changes rate: a cone that would enter a polygon of
-- another rate stops on that edge and roots at turn points along it (`shore`). So every walk the search extends costs
-- its rate times its length, and dominance, turn shading and corner pruning hold on rated ground as on plain.
local rated = false
local S -- the running search
-- The rate of the polygon the node expanding now walks in (`rateOf`).
local here = 1

-- Whether a walk may bend at vertex v: a corner (MeshTile.Geometry), or rated also a shore vertex, where turning
-- can trade swimming for running.
local function bends(tile, v)
	return isCorner(tile, v) or rated and bitAt(tile.shore, v)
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

-- Whether root a can walk to (x, y) at no more than cost g. The bound allows for rounding: two turn points a few
-- ulps apart can each recompute the other from itself, so each new root's cost and place drift by rounding and the
-- exact test, which the triangle inequality settles, never fires. ROUND is about 4096 ulps of the larger of the cost
-- and the walk across the coordinates, far above that drift and far below any real difference in a walk.
local ROUND = 2 ^ -40
local function dominates(a, x, y, g)
	return rG[a] + here * dist(rX[a], rY[a], x, y) <= g + ROUND * (g + here * (abs(x) + abs(y)))
end

-- A root at one key dominates another only when it can walk to the other's exact place at no greater cost. Fine shore
-- keys are candidates for this test, not a license to replace one place with another. A corner turned round has
-- `turn`, the side of the line from its parent through it that the parent cannot see (-1 right, 1 left).
local function newRoot(x, y, z, g, parent, key, fall, turn)
	local same = S.rootsAt[key]
	if not same then
		same = {}
		S.rootsAt[key] = same
	end
	for _, a in ipairs(same) do
		if not rDead[a] and dominates(a, x, y, g) then
			return nil
		end
	end
	local r = S.roots + 1
	S.roots = r
	rX[r], rY[r], rZ[r], rG[r], rParent[r], rFall[r], rTurn[r] = x, y, z, g, parent, fall, turn
	rGap[r], rLink[r] = nil, nil
	rDead[r] = false
	same[#same + 1] = r
	for _, a in ipairs(same) do
		if a ~= r and not rDead[a] and dominates(r, rX[a], rY[a], rG[a]) then
			rDead[a] = true
		end
	end
	if S.rootOf then
		S.rootOf[key] = r
	end
	return r
end

-- The cost lower bound from root r through interval (L, R) to the goal: the goal reflected across the interval's
-- line when it is on the root's side, then straight through the interval or round its nearer end.
local function boundTo(ox, oy, lx, ly, rx, ry, gx, gy)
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

-- The search's lower bound from point (x, y) on: the straight line to its goal, or with aims (opts.aims: points each
-- with the least cost known on from it) the least of the line to an aim plus its cost on. Each term is a distance
-- plus a constant, so the least changes no faster than a walk moves: the bound is consistent.
local function hAt(x, y)
	local aims = S.aims
	if aims then
		local h = huge
		for i = 1, #aims, 3 do
			local d = dist(x, y, aims[i], aims[i + 1]) + aims[i + 2]
			if d < h then
				h = d
			end
		end
		return h
	end
	return S.hx and dist(x, y, S.hx, S.hy) or 0
end

local function bound(r, lx, ly, rx, ry)
	local gx, gy = S.hx, S.hy
	local ox, oy = rX[r], rY[r]
	local aims = S.aims
	if aims then
		local h = huge
		for i = 1, #aims, 3 do
			local d = boundTo(ox, oy, lx, ly, rx, ry, aims[i], aims[i + 1]) + aims[i + 2]
			if d < h then
				h = d
			end
		end
		return h
	end
	if not gx then
		-- no single goal: the distance to the interval itself, so a settle-all search orders cones by real cost
		local ex, ey = rx - lx, ry - ly
		local k = ((ox - lx) * ex + (oy - ly) * ey) / (ex * ex + ey * ey)
		k = k < 0 and 0 or k > 1 and 1 or k
		return dist(ox, oy, lx + k * ex, ly + k * ey)
	end
	return boundTo(ox, oy, lx, ly, rx, ry, gx, gy)
end

-- A new node on the open list.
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

-- The cost a step of polygon P, asked once a search: opts.rate on a triangle of it and its centre in global steps; 1
-- unrated.
local function rateOf(tile, P)
	if not rated then
		return 1
	end
	local key = tile.key * KEY + P
	local known = S.rates[key]
	if not known then
		local first, m = polygon(tile, P)
		local cx, cy = 0, 0
		for k = 0, m - 1 do
			local x, y = vertex(tile, cornerOf(tile, slot(tile, first + k)))
			cx, cy = cx + x, cy + y
		end
		known = S.rate(tile, slot(tile, first), cx / m, cy / m)
		S.rates[key] = known
	end
	return known
end

-- Dominance on an edge. A cone B enters an edge on an interval of it from a root b at cost gB; a cone A the search has
-- expanded on the same edge reaches each point x of its own interval in a straight line, at gA + |a - x|. A walk on
-- from b through x costs gB + |b - x| + |x - y|, and a walk from a to x and on the same way costs no more where
-- gA + |a - x| <= gB + |b - x|. So B is worthless once every point of its interval is won by an expanded cone, and no
-- shortest walk is lost: none runs through a point another root reaches at least as cheaply. On rated ground every
-- cone into a polygon walks at its rate (`shore`), so costs compare in lengths after dividing by it. A position on an
-- edge is steps from its first corner; the edge's record holds that corner, the unit direction and the expanded
-- cones' (lo, hi, root), `n` of them, and its `length`.
local DOM = 1e-7 -- steps of slack in a comparison: a cone better by less is not told from its rival
local won, wonN = {}, 0 -- the parts of the interval under test that expanded cones win: lo, hi pairs
local cuts = {} -- `winning`'s positions where the winner may change, reused so a dominance test makes no garbage

-- How much dearer root b (foot sb, height hb) reaches edge position s than root a (sa, ha), its cost D less than a's.
local function margin(s, sa, ha, sb, hb, D)
	local x, y = s - sa, s - sb
	return sqrt(y * y + hb * hb) - sqrt(x * x + ha * ha) - D
end

local function edgeOf(tile, P, k)
	local key = tile.key * KEY + P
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
		e = { cx, cy, (dx - cx) / length, (dy - cy) / length, n = 0, length = length }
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
	local n = 1
	cuts[1] = u0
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
	for i = 1, n do
		local p, q = cuts[i], cuts[i + 1]
		if
			margin(p, sa, ha, sb, hb, D) >= -DOM
			and margin(q, sa, ha, sb, hb, D) >= -DOM
			and margin((p + q) / 2, sa, ha, sb, hb, D) >= -DOM
		then
			wonN = wonN + 2
			won[wonN - 1], won[wonN] = p, q
		end
	end
end

-- Whether every point of the interval [s0, s1] of edge record e is won by the cones expanded there, root r's rivals,
-- all walking at `rate` to it.
local function beaten(e, r, s0, s1, rate)
	if e.n == 0 then
		return false
	end
	local cx, cy, ux, uy = e[1], e[2], e[3], e[4]
	local bx, by, gB = rX[r], rY[r], rG[r] / rate
	local sb = (bx - cx) * ux + (by - cy) * uy
	local hb = math.abs((bx - cx) * uy - (by - cy) * ux)
	wonN = 0
	for i = 5, 4 + 3 * e.n, 3 do
		local lo, hi = e[i], e[i + 1]
		if hi >= s0 and lo <= s1 then
			local a = e[i + 2]
			local ax, ay, gA = rX[a], rY[a], rG[a] / rate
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

-- The triangle of polygon P when it is steep ground (a steep polygon is one triangle), else nil.
local function steep(tile, P)
	local t = slot(tile, (polygon(tile, P)))
	return class(tile, t) == STEEP and t or nil
end

local shore -- below `reached`

-- A cone of root r into polygon P through the interval (L, R) on its edge k, unless rivals expanded there win all of
-- it (`beaten`). The walk turns on the edge instead (`shore`) into steep ground, out of it (fx, fy: the downhill way of
-- the steep ground r walks, `onward`), or into a polygon of another rate than the one the root walks. Steep ground is
-- walked only downhill, so a walk across it may need to bend on its edges, and dominance proves a cone worthless only
-- where its rival's root bends freely: so every cone is on ground of one rate and its root walks no steep ground.
local function pushCone(r, lx, ly, rx, ry, tile, P, k, flag, ldx, ldy, rdx, rdy, fx, fy)
	if lx == rx and ly == ry or S.polys and not S.polys[tile.key * KEY + P] then
		return
	end
	if fx or steep(tile, P) or rated and rateOf(tile, P) ~= here then
		return shore(r, lx, ly, rx, ry, tile, P, k, fx, fy)
	end
	local e = edgeOf(tile, P, k)
	local ox, oy, dx, dy = e[1], e[2], e[3], e[4]
	local s0, s1 = (lx - ox) * dx + (ly - oy) * dy, (rx - ox) * dx + (ry - oy) * dy
	if s0 > s1 then
		s0, s1 = s1, s0
	end
	if beaten(e, r, s0, s1, here) then
		return
	end
	local id = pushNode(CONE, r, tile, P, k, flag, rG[r] + bound(r, lx, ly, rx, ry))
	nLdx[id], nLdy[id], nRdx[id], nRdy[id] = ldx, ldy, rdx, rdy
	nLo[id], nHi[id], nSeen[id] = s0, s1, e.n
end

-- A root on polygon P sees all of it; each (root, polygon) is pushed once, which ends a rotation round a corner.
local function pushPoint(r, tile, P)
	local seen = S.seen[r]
	if not seen then
		seen = {}
		S.seen[r] = seen
	end
	local key = tile.key * KEY + P
	if seen[key] then
		return
	end
	seen[key] = true
	pushNode(POINT, r, tile, P, 0, 0, rG[r] + hAt(rX[r], rY[r]))
end

-- Tile (row, col) pinned until the search ends, or nil when the map has none there.
local function hold(row, col)
	local id = S.map * T.MAP + row * T.ROW + col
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
	if S.allow and not S.allow[row * T.ROW + col] then
		return nil
	end
	local tile = hold(row, col)
	if tile then
		T.Bind(tile)
		if tile.falls then
			T.Records(tile)
			T.FallFrom(tile)
		end
	end
	return tile
end

-- The tile a node stands in, decoded again when the search let it go.
---@return table
local function nodeTile(id)
	local t = nTile[id]
	return use(math.floor(t / T.ROW) % T.ROW, t % T.ROW) --[[@as table]]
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
-- walked downhill: the interval keeps the part the plane falls toward from the root (rises toward, in reverse), and
-- the walk turns on the edge out (`pushCone`).
local function pass(r, tile, P, e, lx, ly, rx, ry, flag, ldx, ldy, rdx, rdy)
	local ox, oy = rX[r], rY[r]
	if not ldx then
		ldx, ldy = lx - ox, ly - oy
	end
	if not rdx then
		rdx, rdy = rx - ox, ry - oy
	end
	local t, nx, ny = steep(tile, P), nil, nil
	if t then
		nx, ny = onward(tile, t)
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
			pushCone(r, lx, ly, rx, ry, bTile[n], bPoly[n], bEdge[n], flag, ldx, ldy, rdx, rdy, nx, ny)
		elseif bMode[n] == PORTAL then
			crossPortal(r, n, P, ldx, ldy, rdx, rdy, nx, ny)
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
					border and not cutR and rdy or by - oy,
					nx,
					ny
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
			local shade = not turn or rGap[r]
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
	local rec = T.Record(tile, f)
	if not rec.qz then
		rec.qz = T.Height(tile, rec.start, rec.qx, rec.qy)
		rec.lz = T.Height(land, rec.finish, rec.lx, rec.ly)
	end
	return rec
end

-- The cost of the straight walk from root r to (x, y), in steps: its length at the rate of the ground it walks.
local function cost(r, x, y)
	return here * dist(rX[r], rY[r], x, y)
end

-- A root at (x, y, z) reached straight from root r, as newRoot.
local function reached(r, x, y, z, key, turn)
	return newRoot(x, y, z, rG[r] + cost(r, x, y), r, key, nil, turn)
end

-- How far apart turn points stand on an edge into steep ground or ground of another rate, in steps: SHORE_GAP, doubled
-- until the whole edge holds at most SHORE_MOST gaps. The spacing is the edge's own, so every walk onto the edge meets
-- the same points. SHORE_MOST bounds the roots one edge can add (a cost bound, not a fit to any route): the error it
-- allows is stated below, one grid gap per turn, and mesh_flood.cpp shares both numbers so the baked costs agree.
local SHORE_GAP, SHORE_MOST = 2 * STEPS, 32

-- Root r's walk meets edge k of polygon P on the interval (L, R), into or out of steep ground or onto ground of another
-- rate (`pushCone`): it goes on from turn points there, each a root seeing all of P, so the walk past the edge bends on
-- it where the steep rule or the rates make it bend. The turn points are the grid points of the edge (SHORE_GAP, from
-- P's corner k) in the interval, the edge's corners when the interval reaches them, and the interval's other ends. A
-- grid point is keyed by its edge and index, a corner by its mesh vertex (the key every root there shares), an end by
-- its edge and the nearest point of a grid 16 times finer; one root holds each place. A turn is a point the walk
-- reaches straight, strictly downhill out of steep ground (fx, fy), and past it the steep rule holds (`pass`), so no
-- walk is invented; the walk is within one grid gap per turn of the cheapest whose turns leave the steep rule that
-- slack.
function shore(r, lx, ly, rx, ry, tile, P, k, fx, fy)
	local e = edgeOf(tile, P, k)
	local cx, cy, ux, uy, length = e[1], e[2], e[3], e[4], e.length
	local s0, s1 = (lx - cx) * ux + (ly - cy) * uy, (rx - cx) * ux + (ry - cy) * uy
	if s0 > s1 then
		s0, s1 = s1, s0
	end
	local gap = SHORE_GAP
	while length / gap > SHORE_MOST do
		gap = gap * 2
	end
	local first, m = polygon(tile, P)
	local t = slot(tile, first + k)
	local base = tile.id .. ":" .. P .. ":" .. k .. ":"
	local ox, oy = rX[r], rY[r]
	local function at(x, y, key)
		-- out of steep ground the interval's end on the level line through r is a level step: no turn there
		if fx and not descends(fx * (x - ox) + fy * (y - oy)) then
			return
		end
		local b = reached(r, x, y, T.Height(tile, t, x, y), key)
		if b then
			pushPoint(b, tile, P)
		end
	end
	local function corner(i)
		local v = cornerOf(tile, slot(tile, first + i % m))
		local x, y = vertex(tile, v)
		at(x, y, tile.key * KEY + v)
	end
	local fine = SHORE_GAP / 16
	local function near(s)
		at(cx + s * ux, cy + s * uy, base .. "f" .. floor(s / fine + 0.5))
	end
	if s0 <= DOM then
		corner(k)
	else
		near(s0)
	end
	if s1 >= length - DOM then
		corner(k + 1)
	else
		near(s1)
	end
	for i = math.max(1, math.ceil(s0 / gap)), floor(s1 / gap) do
		if i * gap < length - DOM then
			at(cx + i * gap * ux, cy + i * gap * uy, base .. "g" .. i)
		end
	end
end

-- The steep rule is strict, so a crossing out of steep ground clamped onto the level line through its entry, at
-- range end u of (k0, k1) along edge (ex, ey), is refused: the walk turns instead at the nearest of `shore`'s turn
-- points strictly inside the range, a grid point or the edge's corner. Returns its place along the edge.
function Mesh.Inside(ex, ey, k0, k1, u)
	local length, gap = sqrt(ex * ex + ey * ey), SHORE_GAP
	while length / gap > SHORE_MOST do
		gap = gap * 2
	end
	local du = gap / length
	if u <= k0 then
		return math.min(k1, (floor(k0 / du) + 1) * du)
	end
	return math.max(k0, (math.ceil(k1 / du) - 1) * du)
end

-- One step or fall link from root r: a root at its near end `a` (the ledge, or in a reverse search the landing), then
-- one at its far end b, whose search goes on in polygon Q of tile far. `fall` marks the far root
-- of a fall.
local function link(r, tile, f, ax, ay, az, bx, by, bz, far, Q, fall)
	if S.polys and not S.polys[far.key * KEY + Q] then
		return
	end
	local key = -(tile.key * KEY + f) * 2
	local near = reached(r, ax, ay, az, key - 1)
	if near then
		local linkCost = T.Record(tile, f).cost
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
	local list = S.targets[tile.key * KEY + P]
	if list then
		for _, i in ipairs(list) do
			local p = S.target[i]
			if not p.g and sees(r, tile, P, p.x, p.y, ldx, ldy, rdx, rdy) then
				-- ordered by its bound like any node, so a target pops only once no cheaper walk to it is left open
				local g = rG[r] + cost(r, p.x, p.y)
				-- a target with a known exact cost on (`off`) pops at its full route cost, so with `stop` the first
				-- one popped ends the best route through any of them
				goalG[pushNode(GOAL, r, tile, P, i, 0, g + (p.off or hAt(p.x, p.y)))] = g
			end
		end
	end
	if not tile.fallFrom then
		return
	end
	if S.reverse then
		for _, f in ipairs(T.LandInto(tile, P) or EMPTY) do
			local rec = T.Row(tile, f)
			if rec.step or S.falls then
				Mesh.FallEnds(tile, f, tile)
				if sees(r, tile, P, rec.lx, rec.ly, ldx, ldy, rdx, rdy) then
					local Q = polyOf(tile, rec.start)
					link(r, tile, f, rec.lx, rec.ly, rec.lz, rec.qx, rec.qy, rec.qz, tile, Q, not rec.step or nil)
				end
			end
		end
		return
	end
	for _, f in ipairs(tile.fallFrom[P] or EMPTY) do
		local rec = T.Row(tile, f)
		if rec.step or S.falls then
			local land = use(rec.row, rec.col)
			if land and Mesh.FallEnds(tile, f, land) and sees(r, tile, P, rec.qx, rec.qy, ldx, ldy, rdx, rdy) then
				local Q = polyOf(land, rec.finish)
				link(r, tile, f, rec.qx, rec.qy, rec.qz, rec.lx, rec.ly, rec.lz, land, Q, not rec.step or nil)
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

-- P and every other polygon of `tile` round its vertex v at (x, y). A cone meets a polygon at a corner only in a
-- point, so a root on a corner (an end, a steep vertex) is reached, or leaves, through any of them; a walk down steep
-- ground to its top corner comes only out of the ground above it.
local function polysRound(tile, P, v, x, y)
	local list, seen = { P }, { [P] = true }
	T.Stack(tile, x, y, function(u)
		local a, b, c = corners(tile, u)
		local Q = polyOf(tile, u)
		if (a == v or b == v or c == v) and not seen[Q] then
			seen[Q] = true
			list[#list + 1] = Q
		end
	end)
	return list
end

-- The polygons of `tile` holding place p: its triangle's, and where p stands on one of that triangle's corners, every
-- polygon round that corner (`polysRound`).
local function polysAt(p)
	local tile, t = p.tile, p.t
	local P = polyOf(tile, t)
	for _, v in ipairs({ corners(tile, t) }) do
		local x, y = vertex(tile, v)
		if x == p.x and y == p.y then
			return polysRound(tile, P, v, x, y)
		end
	end
	return { P }
end

-- A walk may turn into steep ground at any vertex of it, not only where flat ground bends round a corner. So each
-- vertex of steep ground (tile.slope) of polygon P that root r sees, here corner a of the reused buffer, roots with a
-- full expansion into every polygon round it: the steep ground it turns into may not touch P along an edge.
local function rootSlope(r, tile, P, a)
	local v, vx, vy = qv[a], qx[a], qy[a]
	if not bitAt(tile.slope, v) or vx == rX[r] and vy == rY[r] or not sees(r, tile, P, vx, vy) then
		return
	end
	local _, _, vz = vertex(tile, v)
	local b = reached(r, vx, vy, vz, tile.key * KEY + v)
	if b then
		for _, Q in ipairs(polysRound(tile, P, v, vx, vy)) do
			pushPoint(b, tile, Q)
		end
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
	local b = reached(r, q.x, q.y, T.Height(tile, t, q.x, q.y), tile.key * KEY + q.v, turn)
	if b then
		rGap[b] = far and tile.key * KEY + p or nil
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
-- From steep ground (fx, fy, as `pushCone`), the walk turns on the far edge and roots only strictly downhill.
function crossPortal(r, n, P, ldx, ldy, rdx, rdy, fx, fy)
	local ox, oy = rX[r], rY[r]
	local tile, row = bTile[n], bRow[n]
	if S.polys and not S.polys[tile.key * KEY + bPoly[n]] then
		return
	end
	local cx, cy, dx, dy = bCx[n], bCy[n], bDx[n], bDy[n]
	-- the walk enters the far polygon through its edge only from outside that edge's line
	if cross(cx, cy, dx, dy, ox, oy) >= 0 then
		return
	end
	if rGap[r] == tile.key * KEY + bP[n] and not steep(tile, bPoly[n]) then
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
	local turn = not given and rTurn[r]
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
	pushCone(r, ax, ay, bx, by, tile, bPoly[n], bEdge[n], f, ldx, ldy, rdx, rdy, fx, fy)
	if lb and (not fx or descends(fx * (row[lb].x - ox) + fy * (row[lb].y - oy))) then
		portalRoot(r, tile, bP[n], lb, lb == bNL[n] and P or bPoly[n], 1, lb ~= bNL[n])
	end
	if rb and (not fx or descends(fx * (row[rb].x - ox) + fy * (row[rb].y - oy))) then
		portalRoot(r, tile, bP[n], rb, rb == bNR[n] and P or bPoly[n], -1, rb ~= bNR[n])
	end
end

-- A point root's successors in P: every edge facing away from it, a turned root's cut to its side of the line from
-- its parent through it, and round each edge it stands on (`rotate`).
local function expandPoint(id)
	local r, P = nRoot[id], nPoly[id]
	local tile = nodeTile(id)
	local ox, oy = rX[r], rY[r]
	local turn = rTurn[r]
	local px, py = turn and rX[rParent[r]], turn and rY[rParent[r]]
	reach(r, tile, P)
	local m = load(tile, P, -1)
	for a = 1, m do
		rootSlope(r, tile, P, a)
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
		rootSlope(r, tile, P, a)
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
	-- the R ray's crossing, A from the L ray's crossing to qm, and the steep vertices on them (`rootSlope`)
	-- a corner root walks on from P alone
	if rv and i > 2 and bends(tile, qv[1]) then
		local bx, by, bz = vertex(tile, qv[1])
		local b = reached(r, bx, by, bz, tile.key * KEY + qv[1], -1)
		if b then
			S.seen[b] = { [tile.key * KEY + P] = true }
			for a = 2, i - 1 do
				rootSlope(b, tile, P, a)
			end
			reach(b, tile, P)
			rotate(b, tile, P, (k + 1) % m)
			for a = 2, i - 2 do
				pass(b, tile, P, (k + a) % m, qx[a + 1], qy[a + 1], qx[a], qy[a], LV + RV)
			end
			if pf == 0 then
				pass(b, tile, P, (k + i - 1) % m, px, py, qx[i - 1], qy[i - 1], RV, rdx, rdy)
			end
		end
	end
	if lv and j < m - 1 and bends(tile, qv[m]) then
		local ax, ay, az = vertex(tile, qv[m])
		local a = reached(r, ax, ay, az, tile.key * KEY + qv[m], 1)
		if a then
			S.seen[a] = { [tile.key * KEY + P] = true }
			for c = j + 1, m - 1 do
				rootSlope(a, tile, P, c)
			end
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
		rate = opts.rate,
		rates = {},
		allow = opts.allow,
		polys = opts.polys,
		limit = opts.limit,
		aims = opts.aims,
		visible = opts.visible, -- expand only cones seen straight from a start: every root they make is a visible corner
		rootOf = (opts.limit or opts.watch) and {},
		watch = opts.watch,
		edge = {},
		reverse = opts.reverse,
		held = held or {},
		rootsAt = {},
		seen = {},
		nodes = 0,
		roots = 0,
		expanded = 0,
		targets = {},
		target = {},
	}
	rated, here = opts.rate ~= nil, 1
	clear()
end

local function release()
	if S then
		for _, tile in pairs(S.held) do
			T.Unpin(tile)
		end
		S = nil
		fresh()
		for i = #bTile, 1, -1 do
			bTile[i], bRow[i] = nil, nil
		end
	end
end

-- Lets go of every tile but the starts' and the targets', once a search has pinned a new one: a node names its tile
-- and `nodeTile` decodes it again when popped (the cache evicts what is unpinned past the budget), so a long route
-- never holds every tile it crossed.
local function trim(starts, targets)
	local need = {}
	for _, p in ipairs(starts) do
		need[p.tile.id] = true
	end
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

-- Real routes, not the shortest: a search over polygons (cost through the edge points it enters by), steps, falls and
-- downhill-only steep ground included, from starts (each at its cost p.g, else 0) to targets, then a funnel through
-- the chosen edges. One target: A* toward it, stopping there; more: Dijkstra until every target's polygon is settled.
-- Returns { cost = { [i] = search cost to target i }, path = function(i) -> length, points, start index }, expanded.
-- A funnel { apex x, y, cost, left x, y, right x, y } carried on through edge p - q: the apex moves to the bounding
-- point the edge lies wholly beyond, and the bounds narrow to what the apex still sees of the edge.
-- Numbers in and out, no table: the search tries many edges for each label it keeps. The funnel walks ground of one
-- rate (opts.rate), `rate` a step.
local function fstep(AX, AY, AG, LX, LY, RX, RY, px, py, ux, uy, rate)
	local c = cross(AX, AY, px, py, ux, uy)
	if c == 0 then
		-- the apex on the edge's line sees all of it
		return AX, AY, AG
	end
	local rx, ry, lx, ly = px, py, ux, uy
	if c < 0 then
		rx, ry, lx, ly = ux, uy, px, py
	end
	if not LX then
		return AX, AY, AG, lx, ly, rx, ry
	end
	if cross(AX, AY, LX, LY, rx, ry) > 0 then
		return fstep(LX, LY, AG + rate * dist(AX, AY, LX, LY), nil, nil, nil, nil, px, py, ux, uy, rate)
	end
	if cross(AX, AY, RX, RY, lx, ly) < 0 then
		return fstep(RX, RY, AG + rate * dist(AX, AY, RX, RY), nil, nil, nil, nil, px, py, ux, uy, rate)
	end
	if cross(AX, AY, LX, LY, lx, ly) > 0 then
		lx, ly = LX, LY
	end
	if cross(AX, AY, RX, RY, rx, ry) < 0 then
		rx, ry = RX, RY
	end
	return AX, AY, AG, lx, ly, rx, ry
end

function Mesh.Spread(starts, targets, opts)
	local one = #targets == 1
	local gx, gy = targets[1].x, targets[1].y
	local goalOf, left = {}, 0
	for i, q in ipairs(targets) do
		local k = q.tile.key * KEY + polyOf(q.tile, q.t)
		if not goalOf[k] then
			goalOf[k] = {}
			left = left + 1
		end
		goalOf[k][#goalOf[k] + 1] = i
	end
	-- opts.limit with a point (opts.x, opts.y) every route must reach: a label whose cost plus the straight line on is
	-- over the limit is on no route under it
	opts = opts or {}
	local limit, limX, limY = opts.limit, opts.x, opts.y
	-- reverse: the walks run from the targets back to the starts, so steep ground is crossed uphill in the search's
	-- order and steps and falls are taken from their landings back to their ledges
	local reverse = opts.reverse
	local function h(x, y)
		return one and dist(x, y, gx, gy) or 0
	end
	-- Labels live in arrays indexed by a label id, one per polygon reached, so a label costs array slots and no tables:
	-- its cost, parent label, tile and polygon; its funnel (apex x, y and cost, then the left and right points bounding
	-- what the apex sees, false when it sees all of the next edge); the edge it came in by (a -> b) and the point it
	-- chose there (c); whether that edge is shared with the parent. The rare parts (a gap's near span, steep ground's
	-- downhill, a step or fall) go in `extra`.
	local idOf, nid = {}, 0
	local G, par, Tl, Pl, done, root, extra = {}, {}, {}, {}, {}, {}, {}
	-- funnels in FN from 7 * id (seven slots), edges in EB from 6 * id (a x, y, b x, y, c x, y)
	local FN, EB, sh = {}, {}, {}
	-- a label for `key` at cost g, if none is settled or cheaper; returns its id
	local function label(key, g)
		local id = idOf[key]
		if id then
			if done[id] or G[id] <= g then
				return nil
			end
		else
			nid = nid + 1
			id = nid
			idOf[key] = id
			done[id] = false
		end
		return id
	end
	local function set(id, g, parent, tile, P, F1, F2, F3, F4, F5, F6, F7, ax, ay, bx, by, cx, cy, shared, x)
		G[id], par[id], Tl[id], Pl[id] = g, parent, tile, P
		local f, e = 7 * id, 6 * id
		FN[f], FN[f + 1], FN[f + 2], FN[f + 3] = F1, F2, F3, F4 or false
		FN[f + 4], FN[f + 5], FN[f + 6] = F5 or false, F6 or false, F7 or false
		EB[e], EB[e + 1], EB[e + 2], EB[e + 3], EB[e + 4], EB[e + 5] = ax, ay, bx, by, cx, cy
		sh[id] = shared or false
		extra[id] = x
	end
	-- the walk's cost from label id's funnel apex on to point (x, y): straight when the apex sees it, else round the
	-- bound it lies beyond, at the rate of the label's polygon (a funnel runs on ground of one rate)
	local function toPoint(id, x, y)
		local f = 7 * id
		local AX, AY, AG, LX, LY = FN[f], FN[f + 1], FN[f + 2], FN[f + 3], FN[f + 4]
		local rate = rateOf(Tl[id], Pl[id])
		if LX then
			if cross(AX, AY, LX, LY, x, y) > 0 then
				return AG + rate * (dist(AX, AY, LX, LY) + dist(LX, LY, x, y))
			end
			local RX, RY = FN[f + 5], FN[f + 6]
			if cross(AX, AY, RX, RY, x, y) < 0 then
				return AG + rate * (dist(AX, AY, RX, RY) + dist(RX, RY, x, y))
			end
		end
		return AG + rate * dist(AX, AY, x, y)
	end
	-- the walk's cost from label id on to point (x, y) in its polygon, or nil: steep ground is walked only downhill
	-- (uphill in reverse) and its crossing is pinned, so in a steep polygon the leg runs straight from the label's
	-- crossing to the point and must descend
	local function onto(id, x, y)
		local tile, P = Tl[id], Pl[id]
		local slope = steep(tile, P)
		if slope then
			local mx, my = EB[6 * id + 4], EB[6 * id + 5]
			if mx ~= x or my ~= y then
				local sx, sy = downhill(tile, slope)
				if reverse then
					sx, sy = -sx, -sy
				end
				if not descends(sx * (x - mx) + sy * (y - my)) then
					return nil
				end
			end
		end
		return toPoint(id, x, y)
	end
	local hf, hk, hn = {}, {}, 0
	local popKey
	local function push(key, f)
		hn = hn + 1
		local i = hn
		while i > 1 do
			local j = floor(i / 2)
			if hf[j] <= f then
				break
			end
			hf[i], hk[i] = hf[j], hk[j]
			i = j
		end
		hf[i], hk[i] = f, key
	end
	local fallOn
	-- the next label off the heap; a queued step or fall coming up is resolved into its label (fallOn) on the way, so
	-- nil when only those were left
	local function pop()
		local top = popKey()
		while top and top < 0 do
			fallOn(-top)
			top = hn > 0 and popKey() or nil
		end
		return top
	end
	function popKey()
		local top, lf, lk = hk[1], hf[hn], hk[hn]
		hf[hn], hk[hn], hn = nil, nil, hn - 1
		if hn > 0 then
			local i = 1
			while true do
				local l = 2 * i
				if l > hn then
					break
				end
				local c = (l < hn and hf[l + 1] < hf[l]) and l + 1 or l
				if hf[c] >= lf then
					break
				end
				hf[i], hk[i] = hf[c], hk[c]
				i = c
			end
			hf[i], hk[i] = lf, lk
		end
		return top
	end
	for i, p in ipairs(starts) do
		local P = polyOf(p.tile, p.t)
		local key = p.tile.key * KEY + P
		local g = p.g or 0
		local id = label(key, g)
		if id then
			set(id, g, false, p.tile, P, p.x, p.y, g, nil, nil, nil, nil, p.x, p.y, p.x, p.y, p.x, p.y)
			root[id] = i
			push(id, g + h(p.x, p.y))
		end
	end
	-- queued steps and falls (negative heap keys): from label pendId, record pendF of pendTile, at pendG to its ledge
	local pendId, pendTile, pendF, pendG, npend = {}, {}, {}, {}, 0
	local function queueFall(id, tile, f, g0, key)
		npend = npend + 1
		pendId[npend], pendTile[npend], pendF[npend], pendG[npend] = id, tile, f, g0
		push(-npend, key)
	end
	function fallOn(n)
		local id, tile, f, g0 = pendId[n], pendTile[n], pendF[n], pendG[n]
		pendId[n], pendTile[n], pendF[n], pendG[n] = nil, nil, nil, nil
		local rec = T.Row(tile, f)
		local land = use(rec.row, rec.col)
		if land then
			Mesh.FallEnds(tile, f, land)
			local Q = polyOf(land, rec.finish)
			local key2 = land.key * KEY + Q
			local c = rec.cost
			local g2 = g0 + c
			local id2 = label(key2, g2)
			if id2 then
				set(
					id2,
					g2,
					id,
					land,
					Q,
					rec.lx,
					rec.ly,
					g2,
					nil,
					nil,
					nil,
					nil,
					rec.lx,
					rec.ly,
					rec.lx,
					rec.ly,
					rec.lx,
					rec.ly,
					false,
					{ ledge = { rec.qx, rec.qy }, link = c, fall = not rec.step, land = land, landT = rec.finish }
				)
				push(id2, g2 + h(rec.lx, rec.ly))
			end
		end
	end
	local function links(id, tile, P)
		-- steps and falls from this polygon: walk to the ledge, the link's cost, on from the landing (in reverse, from
		-- a landing here back to its ledge, within the tile)
		if reverse then
			for _, f in ipairs(tile.fallFrom and T.LandInto(tile, P) or EMPTY) do
				local rec = T.Row(tile, f)
				if rec.step or S.falls then
					Mesh.FallEnds(tile, f, tile)
					local Q = polyOf(tile, rec.start)
					local key2 = tile.key * KEY + Q
					local c = T.Record(tile, f).cost
					local g0 = onto(id, rec.lx, rec.ly)
					local id2 = g0 and label(key2, g0 + c)
					local g2 = g0 and g0 + c
					if id2 then
						set(
							id2,
							g2,
							id,
							tile,
							Q,
							rec.qx,
							rec.qy,
							g2,
							nil,
							nil,
							nil,
							nil,
							rec.qx,
							rec.qy,
							rec.qx,
							rec.qy,
							rec.qx,
							rec.qy,
							false,
							{
								ledge = { rec.lx, rec.ly },
								link = c,
								fall = not rec.step,
								land = tile,
								landT = rec.start,
							}
						)
						push(id2, g2 + h(rec.qx, rec.qy))
					end
				end
			end
		end
		-- a step or fall is queued at a bound on its label's key, the walk to its ledge and the straight line on from
		-- there (the link's cost is at least its run), and its landing is derived when that entry comes up: a link the
		-- search never reaches costs no landing search and loads no tile
		for _, f in ipairs(not reverse and tile.fallFrom and tile.fallFrom[P] or EMPTY) do
			local rec = T.Row(tile, f)
			if rec.step or S.falls then
				local ox, oy = T.Ledge(tile, f)
				local g0 = onto(id, ox, oy)
				if g0 then
					queueFall(id, tile, f, g0, g0 + h(ox, oy))
				end
			end
		end
	end
	-- labels popped over the limit wait in `deferred` for a resume under a higher one: a target left without a cost
	-- may yet have one over the limit while any wait
	local deferred = {}
	local function defer(id)
		deferred[#deferred + 1] = id
		return true
	end
	local expanded = 0
	-- settle on until every target is settled
	local function advance()
		while hn > 0 do
			local id = pop()
			if
				id
				and not done[id]
				and not (limit and G[id] + dist(EB[6 * id + 4], EB[6 * id + 5], limX, limY) >= limit and defer(id))
			then
				done[id] = true
				expanded = expanded + 1
				if expanded % 4 == 0 then
					Check()
				end
				local tile, P = Tl[id], Pl[id]
				local goals = goalOf[tile.key * KEY + P]
				local arrived = false
				for _, i in ipairs(goals or EMPTY) do
					arrived = arrived or onto(id, targets[i].x, targets[i].y) ~= nil
				end
				-- a goal polygon counts once its label reaches a target there (steep ground may refuse the leg)
				if arrived then
					left = left - 1
					if left == 0 then
						break
					end
				end
				local mx, my, g = EB[6 * id + 4], EB[6 * id + 5], G[id]
				links(id, tile, P)
				-- steep ground is walked only downhill: its crossing is pinned to the points the search chose, entry to exit
				local slope = steep(tile, P)
				local sx, sy
				if slope then
					sx, sy = downhill(tile, slope)
					if reverse then
						sx, sy = -sx, -sy
					end
				end
				-- the walk crosses P at its rate; a crossing into ground of another rate is pinned like a steep one, so each
				-- funnel runs on ground of one rate
				local rate = rateOf(tile, P)
				local _, m = polygon(tile, P)
				for k = 0, m - 1 do
					for n = 1, beyond(tile, P, k, use, reverse) do
						local mode = bMode[n]
						local t2, P2 = bTile[n], bPoly[n]
						local key2 = t2.key * KEY + P2
						-- A settled label cannot accept another crossing, regardless of its price.
						if not done[idOf[key2]] then
							local s2 = steep(t2, P2)
							local ax, ay, bx, by, near
							if mode == PORTAL then
								-- a step across a gap: in through this edge's span of the row, out on the far edge's
								local row = bRow[n]
								local nl, nr, fl, fr = row[bNL[n]], row[bNR[n]], row[bFL[n]], row[bFR[n]]
								near = { nl.x, nl.y, nr.x, nr.y }
								ax, ay, bx, by = fl.x, fl.y, fr.x, fr.y
							elseif mode == SHARED then
								-- read straight from the tile: a search expands each polygon once, so a cached edge is never
								-- read again
								local v0 = polygon(tile, P)
								ax, ay = vertex(tile, cornerOf(tile, slot(tile, v0 + k)))
								bx, by = vertex(tile, cornerOf(tile, slot(tile, v0 + (k + 1) % m)))
							else
								local cx, cy, ex, ey = bCx[n], bCy[n], bDx[n] - bCx[n], bDy[n] - bCy[n]
								ax, ay, bx, by = cx + bU0[n] * ex, cy + bU0[n] * ey, cx + bU1[n] * ex, cy + bU1[n] * ey
							end
							-- the edge point nearest the previous one; out of steep ground, the nearest that is downhill of it
							local ex, ey = bx - ax, by - ay
							local k0, k1 = 0, 1
							if slope then
								-- downhill: (a + k e - m) . s > 0, linear in k
								local c0, c1 = (ax - mx) * sx + (ay - my) * sy, ex * sx + ey * sy
								if c1 > 0 then
									k0 = math.max(k0, -c0 / c1)
								elseif c1 < 0 then
									k1 = math.min(k1, -c0 / c1)
								elseif c0 <= 0 then
									k0 = 2
								end
							end
							local cx, cy, g2, F1, F2, F3, F4, F5, F6, F7, bank
							if slope then
								-- Leave steep ground downhill from the pinned entry point.
								local u = ((mx - ax) * ex + (my - ay) * ey) / (ex * ex + ey * ey)
								u = u < k0 and k0 or u > k1 and k1 or u
								cx, cy = ax + u * ex, ay + u * ey
								if
									k0 <= k1
									and (cx ~= mx or cy ~= my)
									and not descends(sx * (cx - mx) + sy * (cy - my))
								then
									u = Mesh.Inside(ex, ey, k0, k1, u)
									cx, cy = ax + u * ex, ay + u * ey
								end
								g2 = k0 <= k1 and g + rate * dist(mx, my, cx, cy) or nil
								F1, F2, F3 = cx, cy, g2
							else
								-- the label's funnel through this edge (and a gap's near span first): its cost is the walk
								-- along the corridor, not a sum of hops between chosen points
								local f = 7 * id
								local AX, AY, AG, LX, LY, RX, RY =
									FN[f], FN[f + 1], FN[f + 2], FN[f + 3], FN[f + 4], FN[f + 5], FN[f + 6]
								if near then
									AX, AY, AG, LX, LY, RX, RY =
										fstep(AX, AY, AG, LX, LY, RX, RY, near[1], near[2], near[3], near[4], rate)
								end
								AX, AY, AG, LX, LY, RX, RY = fstep(AX, AY, AG, LX, LY, RX, RY, ax, ay, bx, by, rate)
								-- the part of the edge inside the funnel, k0..k1 along a -> b
								local k0v, k1v = 0, 1
								if LX then
									for sd = 0, 1 do
										local px, py = sd == 0 and LX or RX, sd == 0 and LY or RY
										local sg = sd == 0 and -1 or 1
										local c0 = sg * cross(AX, AY, px, py, ax, ay)
										local c1 = sg * cross(AX, AY, px, py, bx, by)
										-- inside: c >= 0, linear in k from c0 to c1
										if c0 < 0 and c1 < 0 then
											k0v, k1v = 2, -1
										elseif c0 < 0 then
											k0v = math.max(k0v, c0 / (c0 - c1))
										elseif c1 < 0 then
											k1v = math.min(k1v, c0 / (c0 - c1))
										end
									end
									if k0v > k1v then
										-- rounding at a ray through an end: the nearer end
										k0v = (k0v + k1v) / 2
										k0v = k0v < 0 and 0 or k0v > 1 and 1 or k0v
										k1v = k0v
									end
								end
								local u
								if one then
									-- the edge point on the shortest line from the apex to the goal that touches the edge's line:
									-- the goal mirrored across it when both are on one side
									local tx, ty = gx, gy
									local cm, cq = cross(ax, ay, bx, by, AX, AY), cross(ax, ay, bx, by, gx, gy)
									if cm * cq > 0 then
										local fm = 2 * cq / (ex * ex + ey * ey)
										tx, ty = gx + fm * ey, gy - fm * ex
										cq = -cq
									end
									local ix, iy = AX + (tx - AX) * cm / (cm - cq), AY + (ty - AY) * cm / (cm - cq)
									if cm == cq then
										ix, iy = AX, AY
									end
									u = ((ix - ax) * ex + (iy - ay) * ey) / (ex * ex + ey * ey)
								else
									u = ((AX - ax) * ex + (AY - ay) * ey) / (ex * ex + ey * ey)
								end
								u = u < k0v and k0v or u > k1v and k1v or u
								cx, cy = ax + u * ex, ay + u * ey
								g2 = AG + rate * dist(AX, AY, cx, cy)
								F1, F2, F3, F4, F5, F6, F7 = AX, AY, AG, LX, LY, RX, RY
								-- Enter steep ground through the approach funnel before pinning the new crossing.
								if s2 or rateOf(t2, P2) ~= rate then
									F1, F2, F3, F4, F5, F6, F7 = cx, cy, g2, nil, nil, nil, nil
									bank = true
								end
							end
							if
								g2
								and slope
								and (cx ~= mx or cy ~= my)
								and not descends(sx * (cx - mx) + sy * (cy - my))
							then
								g2 = nil
							end
							local id2 = g2 and label(key2, g2)
							if id2 then
								local x
								if near or slope or s2 or bank then
									x = {
										near = near,
										from = slope and { sx, sy },
										into = s2 and { downhill(t2, s2) },
										pin = bank,
									}
									if s2 and reverse then
										x.into[1], x.into[2] = -x.into[1], -x.into[2]
									end
								end
								set(
									id2,
									g2,
									id,
									t2,
									P2,
									F1,
									F2,
									F3,
									F4,
									F5,
									F6,
									F7,
									ax,
									ay,
									bx,
									by,
									cx,
									cy,
									mode == SHARED,
									x
								)
								push(id2, g2 + h(cx, cy))
							end
						end
					end
				end
			end
		end
	end
	advance()
	local costOf = {}
	local function costAll()
		for k, list in pairs(goalOf) do
			local id = idOf[k]
			if id and done[id] then
				for _, i in ipairs(list) do
					costOf[i] = costOf[i] or onto(id, targets[i].x, targets[i].y)
				end
			end
		end
	end
	costAll()
	-- The line through a target's chain of edges: the funnel, its crossings free. Steep ground is walked only downhill,
	-- so a crossing whose line climbs the steep polygon on either side is pinned to the point the search chose and the
	-- funnel run again, until no line climbs.
	local function funnel(sx, sy, chain, tx, ty, pinned)
		local portals, at, linkCosts, cutAt = { { sx, sy, sx, sy } }, {}, {}, {}
		for c, e in ipairs(chain) do
			if e.ledge then
				portals[#portals + 1] = { e.ledge[1], e.ledge[2], e.ledge[1], e.ledge[2] }
				-- a link is not walked: the walked stretches either side are funnelled apart, and the landing (the
				-- next portal) is marked with the link
				cutAt[#cutAt + 1] = c
				linkCosts[#linkCosts + 1] = e.link - dist(e.ledge[1], e.ledge[2], e[1], e[2])
			end
			if e.near then
				portals[#portals + 1] = e.near
			end
			if pinned[c] then
				portals[#portals + 1] = { e[5], e[6], e[5], e[6] }
			elseif e.shared then
				-- edges shared with the polygon left run along its winding; a join, border span or gap's far edge along
				-- the far one
				portals[#portals + 1] = { e[3], e[4], e[1], e[2] }
			else
				portals[#portals + 1] = { e[1], e[2], e[3], e[4] }
			end
			at[c] = #portals
		end
		portals[#portals + 1] = { tx, ty, tx, ty }
		-- funnel (left = positive cross) over portals lo..hi, both points; each corner keeps the index of the portal
		-- it bends on
		local path = { { sx, sy, i = 1 } }
		local function stretch(lo, hi)
			local ax, ay = portals[lo][1], portals[lo][2]
			local lx, ly, rx, ry = ax, ay, ax, ay
			local li, ri, i, guard = lo, lo, lo + 1, 0
			while i <= hi do
				guard = guard + 1
				if guard > 1000000 then
					error("funnel loop")
				end
				local p = portals[i]
				local restart = false
				-- right side tightens when the new right is left of (or on) the current right ray
				if cross(ax, ay, rx, ry, p[3], p[4]) >= 0 then
					if (ax == rx and ay == ry) or cross(ax, ay, lx, ly, p[3], p[4]) < 0 then
						rx, ry, ri = p[3], p[4], i
					else
						ax, ay = lx, ly
						path[#path + 1] = { ax, ay, i = li }
						i = li
						lx, ly, rx, ry, ri = ax, ay, ax, ay, li
						restart = true
					end
				end
				if not restart and cross(ax, ay, lx, ly, p[1], p[2]) <= 0 then
					if (ax == lx and ay == ly) or cross(ax, ay, rx, ry, p[1], p[2]) > 0 then
						lx, ly, li = p[1], p[2], i
					else
						ax, ay = rx, ry
						path[#path + 1] = { ax, ay, i = ri }
						i = ri
						lx, ly, rx, ry, li = ax, ay, ax, ay, ri
					end
				end
				i = i + 1
			end
			path[#path + 1] = { portals[hi][1], portals[hi][2], i = hi }
		end
		local lo = 1
		for _, c in ipairs(cutAt) do
			local e, land = chain[c], at[c]
			stretch(lo, land - 1 - (e.near and 1 or 0))
			path[#path + 1] = {
				portals[land][1],
				portals[land][2],
				i = land,
				link = e.link,
				fall = e.fall,
				tile = e.land,
				t = e.landT,
			}
			lo = land
		end
		stretch(lo, #portals)
		return path, at, linkCosts
	end
	local function climbs(path, j, dir, before)
		-- the segment crossing portal j: the one ending at or past it (before) or starting at or before it (after)
		for k = 1, #path - 1 do
			local i0, i1 = path[k].i, path[k + 1].i
			if before and i0 < j and j <= i1 or not before and i0 <= j and j < i1 then
				local dx, dy = path[k + 1][1] - path[k][1], path[k + 1][2] - path[k][2]
				return (dx ~= 0 or dy ~= 0) and not descends(dx * dir[1] + dy * dir[2])
			end
		end
		return false
	end
	local function path(i)
		local tx, ty = targets[i].x, targets[i].y
		local goalKey = targets[i].tile.key * KEY + polyOf(targets[i].tile, targets[i].t)
		local id = idOf[goalKey]
		if not (id and done[id]) then
			return nil
		end
		local chain = {}
		while par[id] do
			local b = 6 * id
			local e = { EB[b], EB[b + 1], EB[b + 2], EB[b + 3], EB[b + 4], EB[b + 5], shared = sh[id], label = id }
			local x = extra[id]
			if x then
				e.near, e.from, e.into, e.pin = x.near, x.from, x.into, x.pin
				e.ledge, e.link, e.fall, e.land, e.landT = x.ledge, x.link, x.fall, x.land, x.landT
			end
			table.insert(chain, 1, e)
			id = par[id]
		end
		local sx, sy = EB[6 * id], EB[6 * id + 1]
		-- a crossing onto ground of another rate stays where the search put it
		local pinned = {}
		local line, linkCosts, at
		for c, e in ipairs(chain) do
			pinned[c] = e.pin
		end
		while true do
			line, at, linkCosts = funnel(sx, sy, chain, tx, ty, pinned)
			local more = false
			for c, e in ipairs(chain) do
				if
					not pinned[c]
					and (e.from and climbs(line, at[c], e.from, true) or e.into and climbs(line, at[c], e.into, false))
				then
					pinned[c], more = true, true
				end
			end
			if not more then
				break
			end
		end
		-- a straight stretch through steep ground gets a point on each steep edge it crosses, so every stretch on steep
		-- ground lies in one polygon (the length is unchanged)
		local steepAt = {}
		for c, e in ipairs(chain) do
			if not pinned[c] and (e.from or e.into) then
				steepAt[at[c]] = e
			end
		end
		if next(steepAt) then
			local split = { line[1] }
			for k = 2, #line do
				local p, q = line[k - 1], line[k]
				for j = p.i + 1, q.i - 1 do
					local e = steepAt[j]
					if e then
						-- where p - q meets the edge's line
						local cp, cq =
							cross(e[1], e[2], e[3], e[4], p[1], p[2]), cross(e[1], e[2], e[3], e[4], q[1], q[2])
						if cp ~= cq then
							local u = cp / (cp - cq)
							split[#split + 1] = { p[1] + u * (q[1] - p[1]), p[2] + u * (q[2] - p[2]), i = j }
						end
					end
				end
				split[#split + 1] = q
			end
			line = split
		end
		-- A funnel corner belongs to the corridor polygon at its portal, even on stacked ground. A reverse
		-- corner can also coincide with a preceding tile crossing; that tile owns the departing walk.
		local cursor, owner = 1, id
		for k, point in ipairs(line) do
			local x, y = point[1], point[2]
			local epsilon = 8 * 2 ^ -52 * (math.abs(x) + math.abs(y) + 1)
			local prior = line[k - 1]
			while at[cursor] and at[cursor] <= point.i do
				local edge = chain[cursor]
				if
					reverse
					and prior
					and at[cursor] > prior.i
					and Tl[owner] ~= Tl[edge.label]
					and not point.departure
					and not edge.near
					and not edge.ledge
				then
					local dx, dy = edge[3] - edge[1], edge[4] - edge[2]
					local px, py = x - edge[1], y - edge[2]
					local length = sqrt(dx * dx + dy * dy)
					local projection = px * dx + py * dy
					if
						length > 0
						and math.abs(px * dy - py * dx) <= epsilon * length
						and projection >= -epsilon * length
						and projection <= (length + epsilon) * length
					then
						point.departure = Tl[owner]
						-- Price the next segment on the surface the search crossed. The display floor
						-- can lie on the other side of the seam, even at a different height.
						local tile = point.departure
						local first = polygon(tile, Pl[owner])
						local triangle = slot(tile, first)
						local piece, kind = T.piece(tile, triangle), class(tile, triangle)
						T.Stack(tile, x, y, function(candidate)
							if
								T.piece(tile, candidate) == piece
								and class(tile, candidate) == kind
								and (not point.departureTriangle or candidate < point.departureTriangle)
							then
								point.departureTriangle = candidate
							end
						end)
					end
				end
				owner = edge.label
				cursor = cursor + 1
			end
			if not point.tile then
				local tile, poly = Tl[owner], Pl[owner]
				point.tile = tile
				T.Stack(tile, x, y, function(triangle)
					if polyOf(tile, triangle) == poly and (not point.t or triangle < point.t) then
						point.t = triangle
					end
				end)
				-- Rounding at a split intersection can place the point just past its polygon's edge.
				if not point.t then
					local first, count = polygon(tile, poly)
					local best = epsilon * epsilon
					for k2 = first, first + count - 1 do
						local triangle, edge = slot(tile, k2)
						local ax, ay = vertex(tile, cornerOf(tile, triangle, edge))
						local bx, by = vertex(tile, cornerOf(tile, triangle, (edge + 1) % 3))
						local dx, dy = bx - ax, by - ay
						local len2 = dx * dx + dy * dy
						if len2 > 0 then
							local t = math.max(0, math.min(1, ((x - ax) * dx + (y - ay) * dy) / len2))
							local edgeX, edgeY = ax + t * dx, ay + t * dy
							local d2 = (x - edgeX) ^ 2 + (y - edgeY) ^ 2
							if d2 <= best then
								best, point.t, point.z = d2, triangle, T.Height(tile, triangle, edgeX, edgeY)
							end
						end
					end
				end
			end
		end

		local len = 0
		for j = 2, #line do
			len = len + dist(line[j - 1][1], line[j - 1][2], line[j][1], line[j][2])
		end
		for _, d in ipairs(linkCosts) do
			len = len + d
		end
		return len, line, root[id]
	end
	-- pruned: a target still lacks a cost and a label waits over the limit
	local res = { cost = costOf, path = path, pruned = left > 0 and deferred[1] ~= nil }
	-- res.resume(limit): the search goes on under the higher `limit` (nil for none) from the labels it set aside, as
	-- if it had run under that limit from the start; returns the states it settled
	function res.resume(newLimit)
		limit = newLimit
		local waiting, before = deferred, expanded
		deferred = {}
		for _, id in ipairs(waiting) do
			if not done[id] then
				push(id, G[id] + h(EB[6 * id + 4], EB[6 * id + 5]))
			end
		end
		advance()
		costAll()
		res.pruned = left > 0 and deferred[1] ~= nil
		return expanded - before
	end
	return res, expanded
end

-- A negative reachability proof for a forward search in its allowed tiles. Each exact successor is a polygon
-- across an edge or portal, around a shared vertex, down a recorded link, or in the same polygon. Ignoring the
-- angle and downhill restrictions admits extra walks, so a hit needs the exact search but a miss is definitive.
function Mesh.MayReach(starts, targets)
	local wanted = {}
	for _, target in ipairs(targets) do
		for _, P in ipairs(target.polys or polysAt(target)) do
			wanted[target.tile.key * KEY + P] = true
		end
	end
	local tiles, polys, seen = {}, {}, {}
	local function visit(tile, P)
		local key = tile.key * KEY + P
		if not seen[key] then
			seen[key] = true
			tiles[#tiles + 1], polys[#polys + 1] = tile, P
		end
	end
	for _, start in ipairs(starts) do
		local tile = use(start.tile.row, start.tile.col)
		for _, P in ipairs(polysAt(start)) do
			visit(tile, P)
		end
	end
	local i = 1
	while tiles[i] do
		local tile, P = tiles[i], polys[i]
		if wanted[tile.key * KEY + P] then
			return true
		end
		local first, count = polygon(tile, P)
		for e = 0, count - 1 do
			for n = 1, beyond(tile, P, e, use, false) do
				visit(bTile[n], bPoly[n])
			end
			local v = cornerOf(tile, slot(tile, first + e))
			if bitAt(tile.slope, v) then
				local x, y = vertex(tile, v)
				for _, Q in ipairs(polysRound(tile, P, v, x, y)) do
					visit(tile, Q)
				end
			end
		end
		for _, f in ipairs(tile.fallFrom and tile.fallFrom[P] or EMPTY) do
			local row = T.Row(tile, f)
			if row.step or S.falls then
				local land = use(row.row, row.col)
				if land then
					-- An unresolved landing leaves reachability to the exact search.
					local finish = T.ProbeFinish(row)
					if not finish then
						return true
					end
					visit(land, polyOf(land, finish))
				end
			end
		end
		i = i + 1
		if i % 4 == 0 then
			Check()
		end
	end
	return false
end

-- The search: from placed starts, each at no cost, to placed targets, until each is reached or nothing is left; with
-- `any`, until the first is reached, the cheapest from any start. With one target, or with `any` and targets at one
-- plane point (the floors of a point given no height), the search is A* toward it; else it settles them all (h = 0).
local function run(starts, targets, any)
	local s = S
	local found, pops = 0, 0
	for i, p in ipairs(targets) do
		s.target[i] = p
		for _, P in ipairs(p.polys or polysAt(p)) do
			local key = p.tile.key * KEY + P
			s.targets[key] = s.targets[key] or {}
			table.insert(s.targets[key], i)
		end
		if i % 16 == 0 then
			Check()
		end
	end
	local hx, hy = targets[1] and targets[1].x, targets[1] and targets[1].y
	for _, p in ipairs(targets) do
		if p.x ~= hx or p.y ~= hy or not any and p ~= targets[1] then
			hx, hy = nil, nil
		end
	end
	if s.limit or s.watch then
		hx, hy = nil, nil
	end
	s.hx, s.hy = hx, hy
	if hx then
		s.h0 = 1e18
		for _, p in ipairs(starts) do
			local d = dist(p.x, p.y, hx, hy)
			if d < s.h0 then
				s.h0 = d
			end
		end
	end
	for i, p in ipairs(starts) do
		local r = newRoot(p.x, p.y, p.z, p.g0 or 0, nil, 0.5 - i)
		for _, P in ipairs(polysAt(p)) do
			pushPoint(r, p.tile, P)
		end
	end
	while heap[1] do
		if s.pinned then
			s.pinned = false
			trim(starts, targets)
		end
		local id = heapPop()
		if s.limit and nF[id] > s.limit then
			break
		end
		local root = nRoot[id]
		if nKind[id] == GOAL then
			local p = s.target[nEdge[id]]
			if not p.g then
				p.g, p.root = goalG[id], root
				found = found + 1
				if any or found == #targets or p.stop then
					break
				end
			end
		elseif not rDead[root] and not (s.visible and rParent[root]) then
			local tile = nodeTile(id)
			here = rateOf(tile, nPoly[id])
			if nKind[id] == POINT then
				s.expanded = s.expanded + 1
				expandPoint(id)
			else
				local e = edgeOf(tile, nPoly[id], nEdge[id])
				-- cones expanded on its edge since it was pushed may win all of it
				if e.n == nSeen[id] or not beaten(e, root, nLo[id], nHi[id], here) then
					s.expanded = s.expanded + 1
					local n = e.n * 3 + 5
					e[n], e[n + 1], e[n + 2] = nLo[id], nHi[id], root
					e.n = e.n + 1
					expandCone(id)
				end
			end
		end
		nTile[id] = nil
		free[#free + 1] = id
		-- a slice is counted in pops: a pruned one also costs a dominance test, or a decode of its tile
		pops = pops + 1
		if pops % 4 == 0 then
			Check()
		end
	end
	return found
end

-- The walk to a reached target: world points from the start, horizontal and 3D lengths in yards. Each point keeps its
-- global steps X and Y too: yards are steps / 15, which a float cannot turn back into the lattice exactly, and the
-- line walk (MeshSight) tells a mesh corner only by exact coordinates. A step's or fall's landing point has `link`,
-- the link's cost in yards of running (for a fall the run and the time falling) that the walk's cost counts instead
-- of the plane distance to it, and a fall's `fall` too.
local function trace(p)
	local chain = { { x = p.x / STEPS, y = p.y / STEPS, X = p.x, Y = p.y, z = p.z } }
	local r = p.root
	while r do
		chain[#chain + 1] = {
			x = rX[r] / STEPS,
			y = rY[r] / STEPS,
			X = rX[r],
			Y = rY[r],
			z = rZ[r],
			fall = rFall[r],
			link = rLink[r] and rLink[r] / STEPS,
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
		run({ placed(start) }, list)
		for i, p in ipairs(list) do
			targets[i].g = p.g
		end
		release()
	end)
end

---Drops the running search's state and unpins its tiles: Routing/MeshQueue.lua calls it when a sliced search fails or
---is cancelled mid-search.
Mesh.Release = release

-- The search for walks between world points (Routing/MeshWalk.lua).
Mesh.Begin, Mesh.Run, Mesh.Trace, Mesh.Use, Mesh.Guarded, Mesh.PolysAt = begin, run, trace, use, guarded, polysAt

---The running search's state: its options, allowed and held tiles and counts; nil between searches.
function Mesh.Running()
	return S
end
