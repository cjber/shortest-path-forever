---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- Walks on the triangle mesh (docs/nav-format.md). The search is exact and any-angle over convex polygons merged from
-- the tiles' triangles: a search node is a root point and an interval of a polygon edge the root sees through, so a
-- walk bends only at mesh corners and is as short as the mesh allows; across steep ground it is a walk the mesh allows,
-- not proven the shortest (tests/mesh_steep_spec.lua). A long walk first picks its tiles on the gate graph each tile
-- bakes (S3) and searches only those. Steps and falls take the baked off-mesh records: every step, and the falls the
-- walk's fall policy allows.
---@class SPFMesh
local Mesh = {}
ns.Mesh = Mesh

local T = ns.MeshTile
local vertex, corners, cornerOf, class, isCorner, polyOf, polygon, slot =
	T.vertex, T.corners, T.cornerOf, T.class, T.corner, T.polyOf, T.polygon, T.slot
local floor, sqrt, huge = math.floor, math.sqrt, math.huge
local STEPS, TILE, OPEN = T.STEPS, T.TILE, T.OPEN
local KEY = 16777216 -- a tile id's scale in search keys, above any vertex, polygon or fall index
Mesh.KEY = KEY
local STEEP = 1
local Check = T.Check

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
-- through a corner tests exactly on it.
-- Coordinates are global lattice steps (docs/nav-format.md 2), costs steps of horizontal distance.
local CONE, POINT, GOAL = 0, 1, 2
local LV, RV = 1, 2 -- flags: the interval's L (R) end is the corner of the edge it lies on
local nRoot, nTile, nPoly, nEdge, nKind, nFlag, nF = {}, {}, {}, {}, {}, {}, {}
local nLdx, nLdy, nRdx, nRdy = {}, {}, {}, {}
local rX, rY, rZ, rG, rParent, rKey, rFall, rTurn = {}, {}, {}, {}, {}, {}, {}, {}
local heap, free = {}, {} -- free: node ids done with, for reuse
-- Whether the search weighs its walks (opts.cost). The turn shading in `rotate` and the corner roots `expandCone`
-- leaves out both assume a walk's cost is its length; with weights a corner the root sees past can still be cheaper
-- to bend at, so both prunes are off.
local weighted = false
local S -- the running search

-- Whether a walk may bend at vertex v: a corner (MeshTile.Geometry), or weighted also a shore vertex, where turning
-- can trade swimming for running.
local function bends(tile, v)
	return isCorner(tile, v) or weighted and tile.shore[v] == true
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
-- also roots where its parent sees past it, expanding only that cone's side, so a root that ties it keeps its own
-- expansion.
local function newRoot(x, y, z, g, parent, key, fall, turn)
	local best = S.best[key]
	if best and (best < g or best == g and not weighted) then
		return nil
	end
	S.best[key] = g
	local r = S.roots + 1
	S.roots = r
	rX[r], rY[r], rZ[r], rG[r], rParent[r], rKey[r], rFall[r], rTurn[r] = x, y, z, g, parent, key, fall, turn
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
	nRoot[id], nTile[id], nPoly[id], nEdge[id], nKind[id], nFlag[id], nF[id] = r, tile, P, k, kind, flag, f
	heapPush(id)
	return id
end

local function pushCone(r, lx, ly, rx, ry, tile, P, k, flag, ldx, ldy, rdx, rdy)
	if lx == rx and ly == ry then
		return
	end
	local id = pushNode(CONE, r, tile, P, k, flag, rG[r] + bound(r, lx, ly, rx, ry))
	nLdx[id], nLdy[id], nRdx[id], nRdy[id] = ldx, ldy, rdx, rdy
end

-- A root on polygon P sees all of it; each (root, polygon) is pushed once, which ends a rotation round a corner.
local function pushPoint(r, tile, P)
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

-- The far polygon edges beyond edge e of polygon P, into the reused buffer: far tile, polygon and edge, the far edge's
-- ends c (its corner) and d, the stretch u0..u1 of c -> d that touches this edge, and how to measure along it (SHARED:
-- the same edge reversed; JOIN: projection; ALONG_X, ALONG_Y: the border coordinate). Returns the count.
local SHARED, JOIN, ALONG_X, ALONG_Y = 0, 1, 2, 3
local bTile, bPoly, bEdge, bCx, bCy, bDx, bDy, bU0, bU1, bMode = {}, {}, {}, {}, {}, {}, {}, {}, {}, {}

local function put(n, far, Q, j, u0, u1, mode)
	n = n + 1
	local first, m = polygon(far, Q)
	bTile[n], bPoly[n], bEdge[n], bU0[n], bU1[n], bMode[n] = far, Q, j, u0, u1, mode
	bCx[n], bCy[n] = vertex(far, cornerOf(far, slot(far, first + j)))
	bDx[n], bDy[n] = vertex(far, cornerOf(far, slot(far, first + (j + 1) % m)))
	return n
end

-- The edge of a far polygon that is triangle edge key kb (t * 3 + e) of `far`.
local function putKey(n, far, kb, mode)
	local u, j = floor(kb / 3), kb % 3
	local Q = polyOf(far, u)
	return put(n, far, Q, T.EdgeIn(far, Q, u, j), 0, 1, mode)
end

local function beyond(tile, P, e)
	local t, te = slot(tile, polygon(tile, P) + e)
	local Q, j = T.Across(tile, t, te)
	if Q ~= OPEN then
		return put(0, tile, Q, j, 0, 1, SHARED)
	end
	local n = 0
	local list = tile.join[t * 3 + te]
	if list then
		for _, kb in ipairs(list) do
			n = putKey(n, tile, kb, JOIN)
		end
		return n
	end
	local g = tile.edgeGate[t * 3 + te]
	if not g then
		return 0
	end
	local row = tile.gate[g]
	local other = use(T.Beside(tile.row, tile.col, row.side))
	if not other then
		return 0
	end
	local alongY = row.side < 2
	local base = alongY and other.gy or other.gx
	local peers = row.peers
	for i = 1, #peers, 3 do
		local edges = other.gateEdges[peers[i] + 1]
		if edges then
			local lo, hi = base + peers[i + 1], base + peers[i + 2]
			for _, kb in ipairs(edges) do
				n = putKey(n, other, kb, alongY and ALONG_Y or ALONG_X)
				-- the peer overlap as a stretch of the far edge
				local ca = alongY and bCy[n] or bCx[n]
				local da = alongY and bDy[n] or bDx[n]
				local u0, u1 = (lo - ca) / (da - ca), (hi - ca) / (da - ca)
				if u0 > u1 then
					u0, u1 = u1, u0
				end
				if u1 <= 0 or u0 >= 1 then
					n = n - 1
				else
					bU0[n], bU1[n] = u0 > 0 and u0 or 0, u1 < 1 and u1 or 1
				end
			end
		end
	end
	return n
end

-- Where on far edge n (0 at its corner, 1 at the other end) the point (x, y) of this edge falls.
local function along(n, x, y)
	local mode, cx, cy, ex, ey = bMode[n], bCx[n], bCy[n], bDx[n] - bCx[n], bDy[n] - bCy[n]
	if mode == ALONG_Y then
		return (y - cy) / ey
	elseif mode == ALONG_X then
		return (x - cx) / ex
	end
	return ((x - cx) * ex + (y - cy) * ey) / (ex * ex + ey * ey)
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

-- The steep rule, the one definition the runtime and the bake share (tools/baker/mesh_costs.lua costs the gate graph
-- with this search): a move crosses steep ground only strictly downhill, `s` being the move's dot product with the
-- plane's downhill direction, so a level step on steep ground is refused. docs/nav-format.md (Known limitations).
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
	for n = 1, beyond(tile, P, e) do
		if bMode[n] == SHARED then
			pushCone(r, lx, ly, rx, ry, bTile[n], bPoly[n], bEdge[n], flag, ldx, ldy, rdx, rdy)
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
-- of the line through both, which a walk reaches straight from the parent or round some other corner.
local function rotate(r, tile, P, e)
	local ox, oy, turn = rX[r], rY[r], rTurn[r]
	local px, py = turn and rX[rParent[r]], turn and rY[rParent[r]]
	for n = 1, beyond(tile, P, e) do
		local s = bMode[n] ~= SHARED and along(n, ox, oy)
		if not s or (s >= bU0[n] and s <= bU1[n]) then
			local far, Q = bTile[n], bPoly[n]
			local shade = weighted or not turn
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
-- the weighted length opts.cost(tile, t, x, y, ox, oy, use) measures from that end back to the root.
local function cost(r, tile, t, x, y)
	local ox, oy = rX[r], rY[r]
	if S.cost then
		return S.cost(tile, t, x, y, ox, oy, use)
	end
	return dist(ox, oy, x, y)
end

-- One step or fall link from root r: a root at its near end `a` (the ledge, or in a reverse search the landing) on
-- triangle ta, then one at its far end b, whose search goes on in polygon Q of tile far. `damage` is the fall mark.
local function link(r, tile, f, ta, ax, ay, az, bx, by, bz, far, Q, damage)
	local key = -(tile.id * KEY + f) * 2
	local near = newRoot(ax, ay, az, rG[r] + cost(r, tile, ta, ax, ay), r, key - 1)
	if near then
		local down = newRoot(bx, by, bz, rG[near] + tile.fall[f].cost, near, key - 2, damage)
		if down then
			pushPoint(down, far, Q)
		end
	end
end

-- The fall mark of record rec: the share of maximum health its fall costs (0 for a ghost or slow fall), nil for a step.
local function damage(rec)
	if not rec.step then
		return (S.policy.ghost or S.policy.slowFall) and 0 or T.Damage(rec.height)
	end
end

-- Targets, and the step and fall ledges, in polygon P that root r sees, through the cone of rays along L and R when
-- given. Steps are walking and taken under every fall policy; a fall only under one that allows it, its far root
-- keeping its fall mark. A reverse search takes the steps and falls within the tile from their landings back to their
-- ledges under the same test. A target reached is a GOAL node, or in Mesh.Costs's searches its cheapest cost in S.hit.
local function reach(r, tile, P, ldx, ldy, rdx, rdy)
	local list = S.targets[tile.id * KEY + P]
	if list then
		local hit = S.hit
		for _, i in ipairs(list) do
			local p = S.target[i]
			if (hit or not p.g) and sees(r, tile, P, p.x, p.y, ldx, ldy, rdx, rdy) then
				local g = rG[r] + cost(r, tile, p.t, p.x, p.y)
				if not hit then
					pushNode(GOAL, r, tile, P, i, 0, g)
				elseif not hit[i] or g < hit[i] then
					hit[i] = g
				end
			end
		end
	end
	if not tile.fallFrom then
		return
	end
	if S.reverse then
		for _, f in ipairs(tile.landInto[P] or {}) do
			local rec = tile.fall[f]
			if rec.step or S.falls and T.Allowed(S.policy, rec.height) then
				Mesh.FallEnds(tile, f, tile)
				if sees(r, tile, P, rec.lx, rec.ly, ldx, ldy, rdx, rdy) then
					local Q = polyOf(tile, rec.start)
					link(r, tile, f, rec.finish, rec.lx, rec.ly, rec.lz, rec.qx, rec.qy, rec.qz, tile, Q, damage(rec))
				end
			end
		end
		return
	end
	for _, f in ipairs(tile.fallFrom[P] or {}) do
		local rec = tile.fall[f]
		if rec.step or S.falls and T.Allowed(S.policy, rec.height) then
			local land = use(rec.row, rec.col)
			if land and Mesh.FallEnds(tile, f, land) and sees(r, tile, P, rec.qx, rec.qy, ldx, ldy, rdx, rdy) then
				local Q = polyOf(land, rec.finish)
				link(r, tile, f, rec.start, rec.qx, rec.qy, rec.qz, rec.lx, rec.ly, rec.lz, land, Q, damage(rec))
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
-- reached across the polygon before, so P's own steep rule does not apply to it. Mesh.Costs's searches (S.slopes) keep
-- the root's key and cost instead of expanding it, with where it is in S.at.
local function rootSlope(r, tile, P, k, a, entry)
	local v, vx, vy = qv[a], qx[a], qy[a]
	if not tile.slope[v] or vx == rX[r] and vy == rY[r] or not entry and not sees(r, tile, P, vx, vy) then
		return
	end
	local first, m = polygon(tile, P)
	local _, _, vz = vertex(tile, v)
	local key = tile.id * KEY + v
	local b = newRoot(vx, vy, vz, rG[r] + cost(r, tile, slot(tile, first + (k + a) % m), vx, vy), r, key)
	if b and S.slopes then
		S.slopes[key] = rG[b]
		S.at[key] = S.at[key] or { tile = tile, P = P, x = vx, y = vy, z = vz }
	elseif b then
		pushPoint(b, tile, P)
	end
end

local function expandPoint(id)
	local r, tile, P = nRoot[id], nTile[id], nPoly[id]
	local ox, oy = rX[r], rY[r]
	reach(r, tile, P)
	local m = load(tile, P, -1)
	for a = 1, m do
		rootSlope(r, tile, P, -1, a, false)
	end
	for e = 0, m - 1 do
		local n = (e + 1) % m + 1
		local ax, ay, bx, by = qx[e + 1], qy[e + 1], qx[n], qy[n]
		if cross(ax, ay, bx, by, ox, oy) > 0 then
			pass(r, tile, P, e, bx, by, ax, ay, LV + RV)
		else
			rotate(r, tile, P, e)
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

-- A cone entering polygon P on edge k from A (corner k) to B (corner k + 1). Counter-clockwise from B the corners
-- are q1 = B, q2, ..., qm = A, and edge a runs q(a) -> q(a + 1). The ray o -> R leaves P on the edge into the first
-- corner left of it, the ray o -> L on the edge out of the last corner right of it; the root sees the edges between.
local function expandCone(id)
	local r, tile, P, k, flag = nRoot[id], nTile[id], nPoly[id], nEdge[id], nFlag[id]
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
	local first = polygon(tile, P)
	if rv and (i > 2 or weighted) and bends(tile, qv[1]) then
		local bx, by, bz = vertex(tile, qv[1])
		local tb = slot(tile, first + (k + 1) % m)
		local b = newRoot(bx, by, bz, rG[r] + cost(r, tile, tb, bx, by), r, tile.id * KEY + qv[1], nil, -1)
		if b then
			S.seen[b] = { [tile.id * KEY + P] = true }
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
	if lv and (j < m - 1 or weighted) and bends(tile, qv[m]) then
		local ax, ay, az = vertex(tile, qv[m])
		local ta = slot(tile, first + k)
		local a = newRoot(ax, ay, az, rG[r] + cost(r, tile, ta, ax, ay), r, tile.id * KEY + qv[m], nil, 1)
		if a then
			S.seen[a] = { [tile.id * KEY + P] = true }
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

local function begin(map, opts)
	S = {
		map = map,
		policy = opts.policy or { health = 1 },
		falls = opts.policy ~= false,
		cost = opts.cost,
		allow = opts.allow,
		reverse = opts.reverse,
		held = {},
		best = {},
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
	end
end

-- The search's placed targets, listed by the polygon each lies in.
local function aim(targets)
	for i, p in ipairs(targets) do
		S.target[i] = p
		local key = p.tile.id * KEY + polyOf(p.tile, p.t)
		S.targets[key] = S.targets[key] or {}
		table.insert(S.targets[key], i)
	end
end

-- Expands node id unless a cheaper root has the same key since.
local function expand(id)
	local root = nRoot[id]
	if rG[root] <= S.best[rKey[root]] then
		S.expanded = S.expanded + 1
		if nKind[id] == CONE then
			expandCone(id)
		else
			expandPoint(id)
		end
		if S.expanded % 256 == 0 then
			Check()
		end
	end
end

-- The search: from a placed start to placed targets, until each is reached or nothing is left. With one target the
-- search is A* toward it; with several it settles them all (h = 0), or with `first` it is A* toward the first and
-- stops there, the others reached on the way marked as reached.
local function run(start, targets, first)
	local s = S
	local found = 0
	aim(targets)
	if #targets == 1 or first then
		s.hx, s.hy = targets[1].x, targets[1].y
	end
	pushPoint(newRoot(start.x, start.y, start.z, 0, nil, -0.5), start.tile, polyOf(start.tile, start.t))
	while heap[1] do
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
		else
			expand(id)
		end
		free[#free + 1] = id
	end
	return found
end

-- The walk to a reached target: world points from the start, horizontal and 3D lengths in yards. A fall's landing
-- point has `fall` and `damage`, the share of maximum health the fall costs.
local function trace(p)
	local chain = { { x = p.x / STEPS, y = p.y / STEPS, z = p.z } }
	local r = p.root
	while r do
		chain[#chain + 1] =
			{ x = rX[r] / STEPS, y = rY[r] / STEPS, z = rZ[r], fall = rFall[r] and true, damage = rFall[r] }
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

-- Walks -------------------------------------------------------------------------------------------------------------

-- A world point { x, y, z, band } (yards, z and band optional) on the mesh: its tile, triangle and global position in
-- steps, on the triangle of the tile under it that the point stands or lands on (MeshTile.Locate), moved onto it when
-- the point stands off the mesh (`off`), or nil. Start and goal take the same rule: a goal is a place to stand. With
-- no height, the player's height band (Band.lua) picks among the floors holding the point the smallest triangle it
-- holds; a band holding none of them is no measurement, as in MeshFloor.lua.
local function place(p)
	local tile = use(31 - floor(p.x / TILE), 31 - floor(p.y / TILE))
	if not tile then
		return nil
	end
	local X, Y = p.x * STEPS, p.y * STEPS
	local t
	if p.z == nil and p.band then
		T.Stack(tile, X, Y, function(u)
			if (not t or u < t) and ns.Band.Holds(p.band, T.Height(tile, u, X, Y)) then
				t = u
			end
		end)
	end
	t = t or T.Locate(tile, X, Y, p.z)
	if not t then
		return nil
	end
	local x, y, d = T.Nearest(tile, t, X, Y)
	return { tile = tile, t = t, x = x, y = y, z = T.Height(tile, t, x, y), off = d > 0 }
end

local function count(set)
	local n = 0
	for _ in pairs(set) do
		n = n + 1
	end
	return n
end

local function walk(map, a, b, opts)
	begin(map, opts)
	local start, goal = place(a), place(b)
	if not start or not goal then
		release()
		return nil, "offmesh"
	end
	local stats = { expanded = 0 }
	if opts.corridor ~= false and start.tile ~= goal.tile then
		local set = Mesh.Corridor(start, goal, hold, S)
		if not set then
			-- every walk between tiles leaves through a gate the graph holds, so none exists
			release()
			return nil, "unreachable"
		end
		stats.corridor = count(set)
		S.allow = set
		if run(start, { goal }) == 0 then
			-- the corridor's tiles hold no walk the gate graph promised: search them all
			stats.expanded, stats.fallback = S.expanded, true
			local held = S.held
			begin(map, opts)
			S.held = held
		end
	end
	if not goal.g then
		run(start, { goal })
	end
	stats.expanded = stats.expanded + S.expanded
	stats.tiles = count(S.held)
	local result
	if goal.g then
		local points, flat, deep = trace(goal)
		result = {
			length = flat,
			length3d = deep,
			points = points,
			stats = stats,
			startOff = start.off,
			goalOff = goal.off,
		}
	end
	release()
	return result, not result and "unreachable" or nil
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

---The walk on `map` from a to b, each { x, y, z } in world yards: { length (horizontal yards, falls excluded),
---length3d, points, stats }, or nil and "offmesh" (an end has no tile) or "unreachable". Runs to completion; the game
---uses Request. opts: policy { ghost, slowFall, health } for falls (false for none); corridor = false to search every
---tile, for data without S3 edges. With the corridor, a walk between tiles the gate graph cannot join is unreachable at
---once.
function Mesh.Walk(map, a, b, opts)
	return guarded(walk, map, a, b, opts or {})
end

-- Costs below: one search from a root at (x, y, z) with key `key` on polygon P of `tile`, run until nothing is left. It
-- expands no steep vertex: it returns the ones it rooted, as keys ks with costs gs, and the targets it reached (target
-- index to cost). A steep vertex rooted and then rooted cheaper at the same key by a corner turned round is left out,
-- as the search expands only a key's cheapest root.
local function flood(x, y, z, key, tile, P)
	S.best, S.seen, S.slopes, S.hit, S.nodes, S.roots = {}, {}, {}, {}, 0, 0
	clear()
	pushPoint(newRoot(x, y, z, 0, nil, key), tile, P)
	while heap[1] do
		local id = heapPop()
		expand(id)
		free[#free + 1] = id
	end
	local ks, gs = {}, {}
	for k, g in pairs(S.slopes) do
		if g == S.best[k] then
			ks[#ks + 1], gs[#gs + 1] = k, g
		end
	end
	return ks, gs, S.hit
end

---Costs in steps between points inside the allowed tiles (the bake's gate graph edges). Each point is
---{ row, col, t, x, y, z, from, to }, x and y in global steps; each point with `from` gets .g, its cost to each point
---with `to` it reaches, by index in `points`. policy is the falls policy, as Mesh.Walk's; nil or false takes no falls.
---
---A walk bends at any steep vertex it reaches (`rootSlope`), and what a walk from a steep vertex reaches up to the next
---steep vertices is the same whatever the walk came from. So each steep vertex's search runs once, the first time a
---walk reaches it, and keeps the steep vertices and targets it reaches with their costs; a point's search stops at the
---steep vertices it reaches and joins those kept searches, cheapest first, to its targets.
function Mesh.Costs(map, points, allow, policy)
	guarded(function()
		begin(map, { policy = policy or false, allow = allow })
		S.at = {}
		local placed, to, targets = {}, {}, {}
		for i, p in ipairs(points) do
			placed[i] = { tile = use(p.row, p.col), t = p.t, x = p.x, y = p.y, z = p.z }
			if p.to then
				to[#to + 1] = i
				targets[#to] = placed[i]
			end
		end
		aim(targets)
		local memo = {}
		local hg, hk, cheapest, done = {}, {}, {}, {}
		local function push(k, g)
			if cheapest[k] and cheapest[k] <= g then
				return
			end
			cheapest[k] = g
			local n = #hg + 1
			while n > 1 do
				local q = floor(n / 2)
				if hg[q] <= g then
					break
				end
				hg[n], hk[n] = hg[q], hk[q]
				n = q
			end
			hg[n], hk[n] = g, k
		end
		local function pop()
			local g, k, n = hg[1], hk[1], #hg
			local lg, lk = hg[n], hk[n]
			hg[n], hk[n] = nil, nil
			n = n - 1
			if n > 0 then
				local i = 1
				while true do
					local c = i * 2
					if c > n then
						break
					end
					if c < n and hg[c + 1] < hg[c] then
						c = c + 1
					end
					if lg <= hg[c] then
						break
					end
					hg[i], hk[i] = hg[c], hk[c]
					i = c
				end
				hg[i], hk[i] = lg, lk
			end
			return g, k
		end
		for i, p in ipairs(points) do
			if p.from then
				local a = placed[i]
				local ks, gs, hits = flood(a.x, a.y, a.z, -0.5, a.tile, polyOf(a.tile, a.t))
				local got = {}
				for j, g in pairs(hits) do
					got[j] = g
				end
				for k in pairs(cheapest) do
					cheapest[k], done[k] = nil, nil
				end
				for n, k in ipairs(ks) do
					push(k, gs[n])
				end
				while hg[1] do
					local d, k = pop()
					if not done[k] and d == cheapest[k] then
						done[k] = true
						local m = memo[k]
						if not m then
							local at = S.at[k]
							local mk, mg, mh = flood(at.x, at.y, at.z, k, at.tile, at.P)
							m = { k = mk, g = mg, t = {}, tg = {} }
							for j, g in pairs(mh) do
								local n = #m.t + 1
								m.t[n], m.tg[n] = j, g
							end
							memo[k] = m
						end
						for n, j in ipairs(m.t) do
							local g = d + m.tg[n]
							if not got[j] or g < got[j] then
								got[j] = g
							end
						end
						for n, w in ipairs(m.k) do
							push(w, d + m.g[n])
						end
					end
				end
				p.g = {}
				for j, g in pairs(got) do
					if to[j] ~= i then
						p.g[to[j]] = g
					end
				end
			end
		end
		release()
	end)
end

---Inside a running walk, before its search: which placed targets in placed point p's tile an in-tile walk joins p to
---(from p, or with `reverse` from the target to p), under falls policy `policy` (nil or false for none), as Mesh.Costs
---walks the gate graph's edges. The search heads for the first target and stops there; each target it reached gets .g.
---When the first has none, the search ran out of ground, so no target without .g is joined to p. The walk keeps its
---tiles held.
function Mesh.Ends(p, targets, reverse, policy)
	local outer, scaled = S, weighted
	begin(outer.map, { policy = policy or false, allow = { [p.tile.key] = true }, reverse = reverse })
	S.held = outer.held
	run(p, targets, true)
	clear()
	S, weighted = outer, scaled
end

---The search arrays' sizes: the most nodes open at once and the most roots one search made.
function Mesh.Size()
	return #nRoot, #rX
end

-- Sliced requests ---------------------------------------------------------------------------------------------------

-- A request runs as a coroutine within a frame budget, as Routing/PathJobs.lua runs the cell grid's. Requests run one
-- at a time: the search state is shared.
local queue, scheduled = {}, false
Mesh.budget = 3 -- milliseconds a frame

Mesh.after = function(fn)
	C_Timer.After(0, fn)
end

local pump
local function schedule()
	if not scheduled and queue[1] then
		scheduled = true
		Mesh.after(pump)
	end
end

pump = function()
	scheduled = false
	local finish = T.clock() + Mesh.budget
	while queue[1] and T.clock() < finish do
		local job = queue[1]
		T.Deadline(finish)
		local ok, err = coroutine.resume(job.co)
		T.Deadline(huge)
		if coroutine.status(job.co) == "dead" then
			table.remove(queue, 1)
			if not ok then
				release()
				if geterrorhandler then
					geterrorhandler()(err)
				end
				job.callback(nil, "error")
			end
		end
	end
	schedule()
end
Mesh.Pump = pump

-- Queues coroutine fn as a job; callback(nil, "error") answers it when fn fails (reported to the error handler).
local function enqueue(callback, fn)
	local job = { callback = callback, co = coroutine.create(fn) }
	queue[#queue + 1] = job
	schedule()
	return job
end

---Queues fn to run sliced in the walks' frame budget, never inside this call; callback(nil, "error") answers when fn
---fails. Returns the job, which Mesh.Cancel drops.
Mesh.Queue = enqueue

---Queues a walk (arguments as Walk); callback(walk, reason) gets Walk's answer, or nil and "error" when the search
---failed (reported to the error handler).
function Mesh.Request(map, a, b, opts, callback)
	return enqueue(callback, function()
		callback(walk(map, a, b, opts or {}))
	end)
end

---Whether `map` has mesh tiles loaded.
function Mesh.Has(map)
	return ShortestPathForeverMesh ~= nil and ShortestPathForeverMesh[map] ~= nil
end

---Drops a queued walk; one already searching stops and releases its tiles. The job is marked cancelled, which
---callers test.
function Mesh.Cancel(job)
	job.cancelled = true
	for i = #queue, 1, -1 do
		if queue[i] == job then
			table.remove(queue, i)
			if i == 1 and coroutine.status(job.co) == "suspended" then
				release()
			end
		end
	end
end

---Queues decoding tiles `keys` (row * 100 + col) of `map` for a reader outside a walk, in the walks' frame budget:
---callback(tiles) gets each prepared tile (MeshTile.Prepare) by key, none for a key the map lacks; nil on an error.
function Mesh.Decode(map, keys, callback)
	return enqueue(callback, function()
		local tiles = {}
		for _, key in ipairs(keys) do
			local tile = T.Get(map, floor(key / 100), key % 100)
			if tile then
				tiles[key] = T.Prepare(tile)
			end
		end
		callback(tiles)
	end)
end
