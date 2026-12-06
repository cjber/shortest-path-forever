---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- Straight lines over the walking mesh: the triangles a segment crosses, in order, for the arrow's line of sight
-- (Mesh.Sight) and the weighted walks (Routing/MeshPath.lua). The walk reads only which side of the line each mesh
-- vertex lies on, one expression per vertex, so every triangle that shares a vertex agrees where the line passes it:
-- the line leaves a triangle (corners counter-clockwise) through the edge from a vertex right of it to one left of
-- it, or through a vertex on it. A step across a gap is a portal between two open edges, crossed straight. Steep
-- ground passes only downhill, as the search walks it (Routing/Mesh.lua).
-- It also locates an end on a tile: the triangle it stands on (MeshTile.Stand, Locate).
---@class SPFMesh
local Mesh = ns.Mesh
---@class SPFMeshTile
local T = ns.MeshTile
local MeshSight = {}
ns.MeshSight = MeshSight

local floor, abs = math.floor, math.abs
local vertex, corners, class, STEPS = T.vertex, T.corners, T.class, T.STEPS
local STEEP = 1
local KEY = Mesh.KEY
-- Two surfaces over a point are one floor when their planes differ by at most one z step (docs/nav-format.md 4.2).
local Z_STEP = 0.5

-- Locating an end ---------------------------------------------------------------------------------------------------

local min, max, sqrt, huge = math.min, math.max, math.sqrt, math.huge
local XY_BIAS, XY_STEPS, STEP_UP, FALL_SAFE = T.XY_BIAS, T.STEPS, T.STEP_UP, T.FALL_SAFE
local LIQUID = 2 -- classes 2 (water) and 3 (ocean) are swum unless the player walks on water
local Check, word, cross = T.Check, T.word, T.cross
local buckets, offset, cellOf, CELLS, CELL = T.buckets, T.offset, T.cellOf, T.CELLS, T.CELL

---The point of triangle t nearest global (x, y), in steps.
local function nearest(tile, t, x, y)
	local a, b, c = corners(tile, t)
	local p = { a, b, c }
	local inside = true
	local bx_, by_, bd = nil, nil, huge
	for k = 1, 3 do
		local ux, uy = vertex(tile, p[k])
		local vx, vy = vertex(tile, p[k % 3 + 1])
		if cross(ux, uy, vx, vy, x, y) < 0 then
			inside = false
		end
		local ex, ey = vx - ux, vy - uy
		local s = max(0, min(1, ((x - ux) * ex + (y - uy) * ey) / (ex * ex + ey * ey)))
		local qx, qy = ux + s * ex, uy + s * ey
		local dx, dy = qx - x, qy - y
		local d = dx * dx + dy * dy
		if d < bd then
			bx_, by_, bd = qx, qy, d
		end
	end
	if inside then
		return x, y, 0
	end
	return bx_, by_, sqrt(bd)
end
T.Nearest = nearest

-- The squared distance in steps from (x, y, z) to the segment from corner a (vertex ia) to corner b (vertex ib),
-- measured from the smaller vertex, so both triangles sharing an edge give it the same distance bit for bit.
local function toEdge(ia, ax, ay, az, ib, bx, by, bz, x, y, z)
	if ib < ia then
		ax, ay, az, bx, by, bz = bx, by, bz, ax, ay, az
	end
	local ex, ey, ez = bx - ax, by - ay, bz - az
	local s = max(0, min(1, ((x - ax) * ex + (y - ay) * ey + (z - az) * ez) / (ex * ex + ey * ey + ez * ez)))
	local dx, dy, dz = ax + s * ex - x, ay + s * ey - y, az + s * ez - z
	return dx * dx + dy * dy + dz * dz
end

-- Whether the foot (fx, fy, fz) lies strictly left of corner a to corner b, seen along normal (nx, ny, nz).
local function leftOf(ax, ay, az, bx, by, bz, fx, fy, fz, nx, ny, nz)
	local ex, ey, ez = bx - ax, by - ay, bz - az
	local qx, qy, qz = fx - ax, fy - ay, fz - az
	return (ey * qz - ez * qy) * nx + (ez * qx - ex * qz) * ny + (ex * qy - ey * qx) * nz > 0
end

-- The squared distance in steps from (x, y, z), z in steps, to triangle t: to its face where the point's foot on the
-- face's plane falls strictly inside it, else to its nearest edge. A foot on a shared edge is measured to that edge
-- in both triangles, so they tie exactly; where rounding puts it inside one, both hold the same nearest point.
local function apart(tile, t, x, y, z)
	local ia, ib, ic = corners(tile, t)
	local ax, ay, az = vertex(tile, ia)
	local bx, by, bz = vertex(tile, ib)
	local cx, cy, cz = vertex(tile, ic)
	az, bz, cz = az * XY_STEPS, bz * XY_STEPS, cz * XY_STEPS
	local ux, uy, uz, vx, vy, vz = bx - ax, by - ay, bz - az, cx - ax, cy - ay, cz - az
	local nx, ny, nz = uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx
	local nn = nx * nx + ny * ny + nz * nz
	local h = ((x - ax) * nx + (y - ay) * ny + (z - az) * nz) / nn
	local fx, fy, fz = x - h * nx, y - h * ny, z - h * nz
	if
		leftOf(ax, ay, az, bx, by, bz, fx, fy, fz, nx, ny, nz)
		and leftOf(bx, by, bz, cx, cy, cz, fx, fy, fz, nx, ny, nz)
		and leftOf(cx, cy, cz, ax, ay, az, fx, fy, fz, nx, ny, nz)
	then
		return h * h * nn
	end
	return min(
		toEdge(ia, ax, ay, az, ib, bx, by, bz, x, y, z),
		toEdge(ib, bx, by, bz, ic, cx, cy, cz, x, y, z),
		toEdge(ic, cx, cy, cz, ia, ax, ay, az, x, y, z)
	)
end

---The triangle of `tile` an end at global (x, y) steps and height z yards stands on, or nil when it stands on none. An
---end in the air lands where it would fall: on the triangle holding (x, y) whose surface there is nearest in height
---among those less than FALL_SAFE below z and at most STEP_UP above it, so a falling player lands on the ground under
---them, not the ledge they left. A stored height is within HEIGHT_ERROR of the client's surface (docs/nav-format.md
---2.2), so an end standing on its floor may lie under it; the player's step lifts them onto it, the bound off-mesh
---ends attach within. An end's height has an error of its own besides: a spawn's or another navmesh's height stands
---off the client's surface by its source's bounds, under a sloped floor most, and nothing here knows which source gave
---it. So where the lowest surface overhead is dry, the end is either in the air under that floor or on it with its
---height low, and it takes whichever surface, that floor or the one it would land on, its height is nearer: the one
---that needs the smaller error to explain it. With nothing in reach below, an end whose lowest surface overhead is a
---liquid's is in that liquid, swimming, and stands on its surface above it (the client's liquid status: a point under
---a liquid's surface with nothing solid between is submerged in it); under a liquid with ground in reach below, it
---stands on that ground; a dry surface lower than any liquid over it, the bed of a lake over a cave, keeps the end out
---of the water. An exact tie goes to the smaller triangle.
function T.Stand(tile, x, y, z)
	local best, bestD
	local over, overH, wet -- the lowest triangle overhead, its height there, and whether a liquid's lies that low
	T.Stack(tile, x, y, function(t)
		local h = T.Height(tile, t, x, y)
		if h <= z + STEP_UP and z - h < FALL_SAFE then
			local d = (h - z) * (h - z)
			if not best or d < bestD or d == bestD and t < best then
				best, bestD = t, d
			end
		elseif h > z + STEP_UP then
			local liquid = class(tile, t) >= LIQUID
			if not over or h < overH or h == overH and (liquid and not wet or liquid == wet and t < over) then
				over, overH, wet = t, h, liquid
			end
		end
	end)
	if best then
		local d = over and not wet and (overH - z) * (overH - z)
		if d and (d < bestD or d == bestD and over < best) then
			return over
		end
		return best
	elseif wet then
		return over
	end
end

---The triangle of `tile` an end at global (x, y) steps and height z yards (nil: unknown) stands on, its distance in
---the plane from (x, y) in steps, and the squared distance it was ranked by; nil for a tile with no triangles. With a
---height, the triangle T.Stand gives, at distance 0; otherwise, or where it gives none, the triangle nearest in
---space (heights in steps, as tools/baker/mesh_in.py snap ranks a fall's ends); with no height, the nearest in the
---plane. The point may lie outside the tile. An exact tie goes to the smaller triangle.
function T.Locate(tile, x, y, z)
	if z then
		local t = T.Stand(tile, x, y, z)
		if t then
			return t, 0, 0
		end
	end
	local bi, bo = buckets(tile)
	local best, bestD = nil, huge
	local function consider(t, d)
		if d < bestD or d == bestD and t < best then
			best, bestD = t, d
		end
	end
	local ci, cj = cellOf(x - tile.gx), cellOf(y - tile.gy)
	local lx, ly = x - tile.gx - XY_BIAS, y - tile.gy - XY_BIAS
	local zs = z and z * XY_STEPS
	local seen, scanned = {}, 0
	local function visit(i, j)
		if i < 0 or i >= CELLS or j < 0 or j >= CELLS then
			return
		end
		local k = i * CELLS + j + 1
		for s = offset(bo, k), offset(bo, k + 1) - 1 do
			local t = word(bi, tile.w, s)
			if not seen[t] then
				seen[t] = true
				scanned = scanned + 1
				if scanned % 64 == 0 then
					Check()
				end
				if zs then
					consider(t, apart(tile, t, x, y, zs))
				else
					local _, _, plan = nearest(tile, t, x, y)
					consider(t, plan * plan)
				end
			end
		end
	end
	-- Rings of cells around the point's own: a triangle in no cell within ring r lies wholly beyond those cells, so at
	-- least `room` from the point in the plane, and no nearer in space.
	for r = 0, CELLS - 1 do
		local i0, i1, j0, j1 = ci - r, ci + r, cj - r, cj + r
		for i = i0, i1 do
			visit(i, j0)
			if r > 0 then
				visit(i, j1)
			end
		end
		for j = j0 + 1, j1 - 1 do
			visit(i0, j)
			visit(i1, j)
		end
		local room = huge
		if i0 > 0 then
			room = min(room, lx - i0 * CELL)
		end
		if i1 < CELLS - 1 then
			room = min(room, (i1 + 1) * CELL - lx)
		end
		if j0 > 0 then
			room = min(room, ly - j0 * CELL)
		end
		if j1 < CELLS - 1 then
			room = min(room, (j1 + 1) * CELL - ly)
		end
		if room == huge or best and bestD < room * room then
			break
		end
	end
	if not best then
		return nil
	end
	local _, _, d = nearest(tile, best, x, y)
	return best, d, bestD
end

-- Lines ----------------------------------------------------------------------------------------------------------

local EDGE, VERTEX = 1, 2

-- The walked line: from (ax, ay) along (dx, dy), global steps; `either` lets steep ground pass both ways.
local ax, ay, dx, dy, either

-- Which side of the line (x, y) lies on: > 0 left, < 0 right, 0 on it. A line's ends off the lattice (an edge's
-- crossing, a gate's middle) are rationals rounded to doubles, so a vertex the search saw the line touch can land a
-- rounding error off it, on a wall's side. Coordinates stay under 2^19 steps, so each end is within 2^-33 of its
-- exact value, which moves the side by at most that times the distances summed here; a lattice vertex truly off the
-- line is far further out, at least one over the ends' denominator.
local ROUND = 2 ^ -32
local function side(x, y)
	local v = dx * (y - ay) - dy * (x - ax)
	local bound = (abs(x - ax) + abs(y - ay) + abs(dx) + abs(dy)) * ROUND
	if v < bound and v > -bound then
		return 0
	end
	return v
end

local function collinear(px, py, qx, qy, x, y)
	return (qx - px) * (y - py) - (qy - py) * (x - px) == 0
end

-- The corners of triangle t: coordinates, sides of the line, and the next corner counter-clockwise (nil when flat).
local cx, cy, cs, cn = {}, {}, {}, {}
local function load(tile, t)
	local a, b, c = corners(tile, t)
	cx[0], cy[0] = vertex(tile, a)
	cx[1], cy[1] = vertex(tile, b)
	cx[2], cy[2] = vertex(tile, c)
	for k = 0, 2 do
		cs[k] = side(cx[k], cy[k])
	end
	local turn = (cx[1] - cx[0]) * (cy[2] - cy[0]) - (cy[1] - cy[0]) * (cx[2] - cx[0])
	if turn == 0 then
		return false
	end
	for k = 0, 2 do
		cn[k] = turn > 0 and (k + 1) % 3 or (k + 2) % 3
	end
	return true
end

-- Where the line leaves the loaded triangle going forward: EDGE and the corners i (right) and j (left) of the edge it
-- crosses, VERTEX and the corner it passes, or nil for a flat triangle or one the line misses.
local function leave()
	for k = 0, 2 do
		local n = cn[k]
		if cs[k] < 0 and cs[n] > 0 then
			return EDGE, k, n
		end
	end
	local best, far
	for k = 0, 2 do
		if cs[k] == 0 then
			local along = dx * (cx[k] - ax) + dy * (cy[k] - ay)
			if not best or along > far then
				best, far = k, along
			end
		end
	end
	return best and VERTEX, best
end

-- The stored edge of a triangle between corners i and j.
local function edgeOf(i, j)
	return (i + 1) % 3 == j and i or j
end

-- Whether the line passes steep triangle t uphill, which the walk refuses.
local function climbs(tile, t)
	if either or class(tile, t) ~= STEEP then
		return false
	end
	local nx, ny = Mesh.Downhill(tile, t)
	return not Mesh.Descends(nx * dx + ny * dy)
end

-- The point the walk stands at between triangles: vertex (px, py), or the crossing of edge (px, py) - (qx, qy).
local kind, px, py, qx, qy

-- Whether loaded triangle t carries the line on past that point: its own exit is not at the point.
local function onward()
	local how, i, j = leave()
	if not how then
		return false
	end
	if kind == VERTEX then
		if how == VERTEX then
			return cx[i] ~= px or cy[i] ~= py
		end
		return not collinear(cx[i], cy[i], cx[j], cy[j], px, py)
	end
	if how == VERTEX then
		return not collinear(px, py, qx, qy, cx[i], cy[i])
	end
	return not (collinear(px, py, qx, qy, cx[i], cy[i]) and collinear(px, py, qx, qy, cx[j], cy[j]))
end

-- Whether edge (u, w) of loaded triangle holds vertex (px, py): an end of it, or inside it.
local function holds(u, w)
	local ux, uy, wx, wy = cx[u], cy[u], cx[w], cy[w]
	if (ux == px and uy == py) or (wx == px and wy == py) then
		return true
	end
	return collinear(ux, uy, wx, wy, px, py)
		and (px - ux) * (wx - ux) + (py - uy) * (wy - uy) > 0
		and (px - wx) * (ux - wx) + (py - wy) * (uy - wy) > 0
end

-- A corner of the loaded triangle on the line at the crossing of edge (px, py) - (qx, qy): a joined triangle's
-- corner where the line crosses the join. Nil when none.
local function cornerAtCrossing()
	for k = 0, 2 do
		if cs[k] == 0 and collinear(px, py, qx, qy, cx[k], cy[k]) then
			return k
		end
	end
end

-- Where the line meets the segment (x0, y0) - (x1, y1), ends included: the share of the walked segment there, or nil
-- when the line misses it. A line along the segment meets it over the whole segment: the share where it leaves it
-- (`last`) or first reaches it.
local function crossing(x0, y0, x1, y1, last)
	local s0, s1 = side(x0, y0), side(x1, y1)
	local length2 = dx * dx + dy * dy
	if s0 == 0 and s1 == 0 then
		local u0 = (dx * (x0 - ax) + dy * (y0 - ay)) / length2
		local u1 = (dx * (x1 - ax) + dy * (y1 - ay)) / length2
		if last then
			return u0 > u1 and u0 or u1
		end
		return u0 < u1 and u0 or u1
	end
	if s0 == s1 or s0 * s1 > 0 then
		return nil
	end
	local k = s0 / (s0 - s1)
	return (dx * (x0 + k * (x1 - x0) - ax) + dy * (y0 + k * (y1 - y0) - ay)) / length2
end

local pastVertex

-- Where the line can go on from the point the walk stands at: each is { tile, triangle, share of the segment where a
-- portal lands (nil: the crossing's own) }. The mesh may hold more than one, a triangle of its own ground and the far
-- side of a gap's step over the same spot, and only one of them may carry the line to its end, so the walk tries each.
local function add(out, tile, u, s)
	out[#out + 1] = { tile, u, s }
end

-- The triangles past portal `row` of `tile` (MeshTile.Portal) the line goes on into from the row's ends `near` and
-- near + 1 to its other two, added to `out` with the share of the segment where the line reaches the far edge; none
-- when the line misses either edge or ends in the gap. Sets the walk's point to the far edge's crossing or corner.
local function jump(tile, row, near, get, out)
	local a, b, c, d = row[near], row[near + 1], row[4 - near], row[5 - near]
	-- the gap is the closed quad between the edges: the line is in it from where it leaves the near edge until it
	-- reaches the far one
	local s0, s1 = crossing(a.x, a.y, b.x, b.y, true), crossing(c.x, c.y, d.x, d.y)
	if not s0 or not s1 or s1 <= s0 or s1 > 1 then
		return
	end
	local kb = near == 1 and row.land or row.ledge
	local u, j = floor(kb / 3), kb % 3
	if not load(tile, u) then
		return
	end
	kind, px, py, qx, qy = EDGE, cx[j], cy[j], cx[(j + 1) % 3], cy[(j + 1) % 3]
	local k = cornerAtCrossing()
	if k then
		kind, px, py = VERTEX, cx[k], cy[k]
	end
	if s1 == 1 or onward() and not climbs(tile, u) then
		-- the far end on the far edge is in the landing triangle (the walk takes no step inside it)
		add(out, tile, u, s1)
	elseif k then
		local m = #out
		pastVertex(tile, u, get, out)
		for i = m + 1, #out do
			out[i][3] = s1
		end
	end
end

-- The triangles past the portals (docs/nav-format.md 4.3) on edge e of `tile`'s triangle t the line goes on into,
-- added to `out`. The line crosses a ledge to its landing, and a landing back to its ledge where the step is walkable
-- both ways or under `either`.
local function across(tile, t, e, get, out)
	local k = t * 3 + e
	local first, m = T.Portals(tile, k)
	for p = first, first + m - 1 do
		jump(tile, T.Portal(tile, p), 1, get, out)
	end
	first, m = T.PortalsInto(tile, k)
	for i = first, first + m - 1 do
		local row = T.Portal(tile, T.PortalInto(tile, i))
		if either or row.both then
			jump(tile, row, 3, get, out)
		end
	end
end

-- The triangles past vertex (px, py) the line goes on into, added to `out`: those holding it that edges through it
-- join to `tile`'s triangle t, then those past a portal from an edge holding it (none: a wall, or steep ground uphill).
function pastVertex(tile, t, get, out)
	local vx, vy = px, py
	local queue, seen, edges = { tile, t }, { [tile.key * KEY + t] = true }, {}
	local i = 1
	while queue[i] do
		local qt, qu = queue[i], queue[i + 1]
		i = i + 2
		local solid = load(qt, qu)
		if solid and i > 3 and onward() and not climbs(qt, qu) then
			add(out, qt, qu)
		else
			for e = 0, 2 do
				if holds(e, (e + 1) % 3) then
					edges[#edges + 1] = qu * 3 + e
					edges[#edges + 1] = qt
					T.Beyond(qt, qu, e, get, function(far, u)
						local key = far.key * KEY + u
						if not seen[key] then
							seen[key] = true
							queue[#queue + 1], queue[#queue + 2] = far, u
						end
					end)
				end
			end
		end
	end
	for n = 1, #edges, 2 do
		kind, px, py = VERTEX, vx, vy
		across(edges[n + 1], floor(edges[n] / 3), edges[n] % 3, get, out)
	end
end

-- The triangles past the crossing of edge e of `tile`'s triangle t the line goes on into, added to `out`: the joined
-- triangles, then those past the edge's portals.
local function pastEdge(tile, t, e, get, out)
	local ex, ey, fx, fy = px, py, qx, qy
	T.Beyond(tile, t, e, get, function(far, u)
		if not load(far, u) then
			return
		end
		local k = cornerAtCrossing()
		if k then
			kind, px, py = VERTEX, cx[k], cy[k]
			pastVertex(far, u, get, out)
			kind, px, py, qx, qy = EDGE, ex, ey, fx, fy
		elseif onward() and not climbs(far, u) then
			add(out, far, u)
		end
	end)
	kind, px, py, qx, qy = EDGE, ex, ey, fx, fy
	across(tile, t, e, get, out)
end

-- relative float rounding: 64 ulps of a double
local ULPS = 64 * 2 ^ -52

---Walks the segment from (x0, y0) in triangle t of `tile` to (x1, y1), global steps, over the triangles it crosses:
---fn(tile, t, s0, s1), when given, for each with the shares of the segment where it enters and leaves, a portal's gap
---between two of them in neither. `get(row,
---col)` gives the tiles a border gate leads into (nil: not entered). Returns the tile and triangle holding the far end,
---or nil when a wall or steep ground uphill stops the line first. `either`: steep ground passes both ways, to measure
---a line the search already walked from its far end.
function MeshSight.Walk(tile0, t0, x0, y0, x1, y1, get, fn, either_)
	ax, ay, dx, dy, either = x0, y0, x1 - x0, y1 - y0, either_
	local length2 = dx * dx + dy * dy
	if length2 == 0 then
		if fn then
			fn(tile0, t0, 0, 1)
		end
		return tile0, t0
	end
	-- a start in steep ground uphill stops the walk, unless the start is on the edge or corner the line leaves by
	-- (a crossing point the search stored): the line then never runs inside that triangle
	local steepStart = climbs(tile0, t0)
	-- Where the line goes on from a triangle depends only on the triangle and the line, so a triangle a try failed
	-- from fails every later try that reaches it: `dead` keeps them, so branching ways on are each searched once.
	local dead = {}
	local go
	-- from triangle t of `tile` at share s, with the triangles this try entered (also kept in `mine`) and the fn
	-- calls it owes
	local function try(tile, t, s, entered, calls, mine)
		while true do
			local key = tile.key * KEY + t
			if entered[key] or dead[key] then
				return nil
			end
			entered[key] = true
			mine[#mine + 1] = key
			if not load(tile, t) then
				return nil
			end
			local how, i, j = leave()
			if not how then
				return nil
			end
			local reached, cut
			if how == EDGE then
				local ix, iy, jx, jy = cx[i], cy[i], cx[j], cy[j]
				-- the far end against the crossed edge, read the same way whichever triangle asks
				local flip = ix > jx or (ix == jx and iy > jy)
				local lx, ly, hx, hy = ix, iy, jx, jy
				if flip then
					lx, ly, hx, hy = jx, jy, ix, iy
				end
				local at = (hx - lx) * (y1 - ly) - (hy - ly) * (x1 - lx)
				-- a far end on the edge itself (a crossing point the search stored) is in this triangle too: its
				-- distance off the edge's line is then float rounding of the coordinates, a few ulps of their size
				local ex, ey = hx - lx, hy - ly
				local scale = math.max(math.abs(x1), math.abs(y1), 1)
				reached = (flip and -at or at) >= 0 or at * at <= (ex * ex + ey * ey) * (ULPS * scale) ^ 2
				local a0 = (jx - ix) * (y0 - iy) - (jy - iy) * (x0 - ix)
				local a1 = (jx - ix) * (y1 - iy) - (jy - iy) * (x1 - ix)
				cut = a0 / (a0 - a1)
				if
					steepStart
					and a0 * a0 > (ex * ex + ey * ey) * (ULPS * math.max(math.abs(x0), math.abs(y0), 1)) ^ 2
				then
					return nil
				end
			else
				reached = dx * (x1 - cx[i]) + dy * (y1 - cy[i]) <= 0
				cut = (dx * (cx[i] - x0) + dy * (cy[i] - y0)) / length2
				local ox, oy = cx[i] - x0, cy[i] - y0
				if steepStart and ox * ox + oy * oy > (ULPS * math.max(math.abs(x0), math.abs(y0), 1)) ^ 2 then
					return nil
				end
			end
			if steepStart and reached then
				return nil
			end
			steepStart = false
			if reached then
				calls[#calls + 1] = { tile, t, s, 1 }
				return tile, t, calls
			end
			cut = cut > s and cut or s
			calls[#calls + 1] = { tile, t, s, cut }
			local out = {}
			if how == EDGE then
				kind, px, py, qx, qy = EDGE, cx[i], cy[i], cx[j], cy[j]
				pastEdge(tile, t, edgeOf(i, j), get, out)
			else
				kind, px, py = VERTEX, cx[i], cy[i]
				pastVertex(tile, t, get, out)
			end
			if not out[2] then
				if not out[1] then
					return nil
				end
				tile, t, s = out[1][1], out[1][2], out[1][3] or cut
			else
				-- more than one way on: the first that reaches the far end
				for _, c in ipairs(out) do
					local e2, c2 = {}, {}
					for k in pairs(entered) do
						e2[k] = true
					end
					for n, v in ipairs(calls) do
						c2[n] = v
					end
					local far, u, done = go(c[1], c[2], c[3] or cut, e2, c2)
					if far then
						return far, u, done
					end
				end
				return nil
			end
		end
	end
	function go(tile, t, s, entered, calls)
		local mine = {}
		local far, u, done = try(tile, t, s, entered, calls, mine)
		if not far then
			for _, key in ipairs(mine) do
				dead[key] = true
			end
		end
		return far, u, done
	end
	local far, u, calls = go(tile0, t0, 0, {}, {})
	if far and fn then
		---@cast calls -nil
		for _, c in ipairs(calls) do
			fn(c[1], c[2], c[3], c[4])
		end
	end
	return far, u
end

---Whether the walk can go straight from (x, y) on `map`, standing on the floor at `height`, to `point` { x, y, z }
---(world yards) over walking ground, on the point's own floor: the arrow's shortcut past bends (UI/Arrow.lua). Reads
---only the tiles the player's floor keeps decoded (Routing/MeshFloor.lua), so a line into a tile not decoded fails.
function Mesh.Sight(map, x, y, height, point)
	local get = ns.Floor.Held(map)
	local tile = get(T.At(x, y))
	if not tile then
		return false
	end
	local X, Y = x * STEPS, y * STEPS
	local t, d = T.Locate(tile, X, Y, height)
	if not t or d > 0 or abs(T.Height(tile, t, X, Y) - height) > Z_STEP then
		return false
	end
	local BX, BY = point.x * STEPS, point.y * STEPS
	local far, u = MeshSight.Walk(tile, t, X, Y, BX, BY, get)
	return far ~= nil and abs(T.Height(far, u, BX, BY) - point.z) <= Z_STEP
end
