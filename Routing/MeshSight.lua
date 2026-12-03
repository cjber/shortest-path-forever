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
local Mesh, T = ns.Mesh, ns.MeshTile
local MeshSight = {}
ns.MeshSight = MeshSight

local floor, abs = math.floor, math.abs
local vertex, corners, class, STEPS, TILE = T.vertex, T.corners, T.class, T.STEPS, T.TILE
local STEEP = 1
local KEY = Mesh.KEY
-- Two surfaces over a point are one floor when their planes differ by at most one z step (docs/nav-format.md 4.2).
local Z_STEP = 0.5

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

-- Where the line crosses the segment (x0, y0) - (x1, y1), ends included: the share of the walked segment there, or
-- nil when the line misses it or runs along it.
local function crossing(x0, y0, x1, y1)
	local s0, s1 = side(x0, y0), side(x1, y1)
	if s0 == s1 or s0 * s1 > 0 then
		return nil
	end
	local k = s0 / (s0 - s1)
	return (dx * (x0 + k * (x1 - x0) - ax) + dy * (y0 + k * (y1 - y0) - ay)) / (dx * dx + dy * dy)
end

local pastVertex

-- The triangle past portal `row` of `tile` (MeshTile.Portal) the line goes on into from the row's ends `near` and
-- near + 1 to its other two, its tile, and the share of the segment where the line reaches the far edge; nil when the
-- line misses either edge or ends in the gap. Sets the walk's point to the far edge's crossing or corner.
local function jump(tile, row, near, get)
	local a, b, c, d = row[near], row[near + 1], row[4 - near], row[5 - near]
	local s0, s1 = crossing(a.x, a.y, b.x, b.y), crossing(c.x, c.y, d.x, d.y)
	if not s0 or not s1 or s1 <= s0 or s1 > 1 then
		return nil
	end
	local kb = near == 1 and row.land or row.ledge
	local u, j = floor(kb / 3), kb % 3
	if not load(tile, u) then
		return nil
	end
	kind, px, py, qx, qy = EDGE, cx[j], cy[j], cx[(j + 1) % 3], cy[(j + 1) % 3]
	local k = cornerAtCrossing()
	if k then
		kind, px, py = VERTEX, cx[k], cy[k]
	end
	if onward() and not climbs(tile, u) then
		return tile, u, s1
	elseif k then
		local far, v = pastVertex(tile, u, get)
		return far, v, far and s1
	end
end

-- The triangle past the portals (docs/nav-format.md 4.3) on edge e of `tile`'s triangle t the line goes on into, its
-- tile and the share of the segment where it lands, or nil. The line crosses a ledge to its landing, and a landing
-- back to its ledge where the step is walkable both ways or under `either`.
local function across(tile, t, e, get)
	local k = t * 3 + e
	local first, m = T.Portals(tile, k)
	for p = first, first + m - 1 do
		local far, u, s = jump(tile, T.Portal(tile, p), 1, get)
		if far then
			return far, u, s
		end
	end
	first, m = T.PortalsInto(tile, k)
	for i = first, first + m - 1 do
		local row = T.Portal(tile, T.PortalInto(tile, i))
		if either or row.both then
			local far, u, s = jump(tile, row, 3, get)
			if far then
				return far, u, s
			end
		end
	end
end

-- The triangle past vertex (px, py) the line goes on into, among those holding it that edges through it join to
-- `tile`'s triangle t, or past a portal from an edge holding it, and that triangle's tile, with the share of the
-- segment where a portal lands; nil when none does (a wall, or steep ground uphill).
function pastVertex(tile, t, get)
	local queue, seen, edges = { tile, t }, { [tile.id * KEY + t] = true }, {}
	local i = 1
	while queue[i] do
		local qt, qu = queue[i], queue[i + 1]
		i = i + 2
		local solid = load(qt, qu)
		if solid and i > 3 and onward() and not climbs(qt, qu) then
			return qt, qu
		end
		for e = 0, 2 do
			if holds(e, (e + 1) % 3) then
				edges[#edges + 1] = qu * 3 + e
				edges[#edges + 1] = qt
				T.Beyond(qt, qu, e, get, function(far, u)
					local key = far.id * KEY + u
					if not seen[key] then
						seen[key] = true
						queue[#queue + 1], queue[#queue + 2] = far, u
					end
				end)
			end
		end
	end
	for n = 1, #edges, 2 do
		local far, u, s = across(edges[n + 1], floor(edges[n] / 3), edges[n] % 3, get)
		if far then
			return far, u, s
		end
	end
end

-- The triangle past the crossing of edge e of `tile`'s triangle t the line goes on into, its tile, and the share of
-- the segment where a portal lands, or nil.
local function pastEdge(tile, t, e, get)
	local nextTile, nextT, landed
	local ex, ey = px, py
	T.Beyond(tile, t, e, get, function(far, u)
		if nextTile or not load(far, u) then
			return
		end
		local k = cornerAtCrossing()
		if k then
			kind, px, py = VERTEX, cx[k], cy[k]
			nextTile, nextT, landed = pastVertex(far, u, get)
			if not nextTile then
				kind, px, py = EDGE, ex, ey
			end
		elseif onward() and not climbs(far, u) then
			nextTile, nextT = far, u
		end
	end)
	if nextTile then
		return nextTile, nextT, landed
	end
	return across(tile, t, e, get)
end

---Walks the segment from (x0, y0) in triangle t of `tile` to (x1, y1), global steps, over the triangles it crosses:
---fn(tile, t, s0, s1), when given, for each with the shares of the segment where it enters and leaves, a portal's gap
---between two of them in neither. `get(row,
---col)` gives the tiles a border gate leads into (nil: not entered). Returns the tile and triangle holding the far end,
---or nil when a wall or steep ground uphill stops the line first. `either`: steep ground passes both ways, to measure
---a line the search already walked from its far end.
function MeshSight.Walk(tile, t, x0, y0, x1, y1, get, fn, either_)
	ax, ay, dx, dy, either = x0, y0, x1 - x0, y1 - y0, either_
	local length2 = dx * dx + dy * dy
	if length2 == 0 then
		if fn then
			fn(tile, t, 0, 1)
		end
		return tile, t
	end
	if climbs(tile, t) then
		return nil
	end
	local s, entered = 0, {}
	while true do
		local key = tile.id * KEY + t
		if entered[key] then
			return nil
		end
		entered[key] = true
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
			reached = (flip and -at or at) >= 0
			local a0 = (jx - ix) * (y0 - iy) - (jy - iy) * (x0 - ix)
			local a1 = (jx - ix) * (y1 - iy) - (jy - iy) * (x1 - ix)
			cut = a0 / (a0 - a1)
		else
			reached = dx * (x1 - cx[i]) + dy * (y1 - cy[i]) <= 0
			cut = (dx * (cx[i] - x0) + dy * (cy[i] - y0)) / length2
		end
		if reached then
			if fn then
				fn(tile, t, s, 1)
			end
			return tile, t
		end
		cut = cut > s and cut or s
		if fn then
			fn(tile, t, s, cut)
		end
		local landed
		if how == EDGE then
			kind, px, py, qx, qy = EDGE, cx[i], cy[i], cx[j], cy[j]
			tile, t, landed = pastEdge(tile, t, edgeOf(i, j), get)
		else
			kind, px, py = VERTEX, cx[i], cy[i]
			tile, t, landed = pastVertex(tile, t, get)
		end
		if not tile then
			return nil
		end
		s = landed or cut
	end
end

---Whether the walk can go straight from (x, y) on `map`, standing on the floor at `height`, to `point` { x, y, z }
---(world yards) over walking ground, on the point's own floor: the arrow's shortcut past bends (UI/Arrow.lua). Reads
---only the tiles the player's floor keeps decoded (Routing/MeshFloor.lua), so a line into a tile not decoded fails.
function Mesh.Sight(map, x, y, height, point)
	local get = ns.Floor.Held(map)
	local tile = get(31 - floor(x / TILE), 31 - floor(y / TILE))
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
