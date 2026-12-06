---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- The convex polygons the walk search expands (Routing/Mesh.lua), merged at decode from a tile's triangles
-- (Routing/MeshGeometry.lua). Loads after MeshGeometry and before the modules that read polygons.
---@class SPFMeshTile
local MeshTile = ns.MeshTile

local byte, floor = string.byte, math.floor
local onLine = MeshTile.onLine
local OPEN, STEEP = MeshTile.OPEN, 1
local LIQUID = 2 -- classes 2 (water) and 3 (ocean) are swum unless the player walks on water
local Check, Packer, u16, wordAt, word = MeshTile.Check, MeshTile.Packer, MeshTile.u16, MeshTile.wordAt, MeshTile.word
local vertex, cornerOf, corners, cross = MeshTile.vertex, MeshTile.cornerOf, MeshTile.corners, MeshTile.cross
local across, class, piece = MeshTile.across, MeshTile.class, MeshTile.piece

-- Polygons ----------------------------------------------------------------------------------------------------------

-- The search walks convex polygons, not triangles: adjacent non-steep triangles of one class and piece are merged
-- while their union stays strictly convex, tested with exact lattice cross products. A polygon grows from its lowest
-- free triangle across its longest edge that keeps it convex, until no edge does. Steep triangles stay alone: the
-- search clips them by their own plane. Merging only crosses shared edges, so every open edge (joins, gates) is a
-- polygon edge, and strict convexity keeps every corner a turn (no corner lies on another edge's line). A triangle
-- wound clockwise or flat stays alone too.
-- Strings, with w the tile's index width (2 or 3 bytes): q (the polygon of each triangle), ps (u32 first slot of each
-- polygon, then one past the last) and slots, w + 1 bytes each, one a corner from corner 0 counter-clockwise: the
-- triangle edge from it to the next corner (triangle, u8 edge).

---Polygon corner slot s: triangle t and edge e, the edge from the corner (vertex cornerOf(t, e)) to the next.
local function slot(tile, s)
	local w = tile.w
	local o = s * (w + 1) + 1
	return wordAt(tile.slots, o, w), byte(tile.slots, o + w)
end
MeshTile.slot = slot

---The first slot of polygon P and its corner count.
local function polygon(tile, P)
	local o = P * 4 + 1
	local first = u16(tile.ps, o) + u16(tile.ps, o + 2) * 65536
	return first, u16(tile.ps, o + 4) + u16(tile.ps, o + 6) * 65536 - first
end
MeshTile.polygon = polygon

local function polyOf(tile, t)
	return word(tile.q, tile.w, t)
end
MeshTile.polyOf = polyOf

---The corner of polygon P whose edge is triangle edge (t, e).
local function edgeIn(tile, P, t, e)
	local first, m = polygon(tile, P)
	for k = 0, m - 1 do
		local st, se = slot(tile, first + k)
		if st == t and se == e then
			return k
		end
	end
end
MeshTile.EdgeIn = edgeIn

---The polygon across triangle edge (t, e) and the corner there whose edge is the same edge reversed, or OPEN.
function MeshTile.Across(tile, t, e)
	local u = across(tile, t, e)
	if u == OPEN then
		return OPEN
	end
	local b = cornerOf(tile, t, (e + 1) % 3)
	local j = cornerOf(tile, u, 0) == b and 0 or cornerOf(tile, u, 1) == b and 1 or 2
	local Q = polyOf(tile, u)
	return Q, edgeIn(tile, Q, u, j)
end

-- Whether triangle t winds counter-clockwise with some area: only those merge, as the convexity tests assume it.
local function turns(tile, t)
	local a, b, c = corners(tile, t)
	local ax, ay = vertex(tile, a)
	local bx, by = vertex(tile, b)
	local cx, cy = vertex(tile, c)
	return cross(ax, ay, bx, by, cx, cy) > 0
end

function MeshTile.Polygons(tile)
	MeshTile.Geometry(tile) -- packs the polygons with the triangles
	if tile.q then
		return tile
	end
	local nt, iw = tile.nt, tile.w
	local own = {} -- own[t + 1]: the polygon holding triangle t, false for none yet
	for t = 1, nt do
		own[t] = false
	end
	local vs, ks, xs, ys = {}, {}, {}, {} -- the polygon growing
	local slots, ps, q = Packer(), Packer(), Packer() -- each polygon's corners are packed as it closes
	local np, total = 0, 0
	for t0 = 0, nt - 1 do
		if not own[t0 + 1] then
			own[t0 + 1] = np
			local m = 3
			for k = 1, 3 do
				vs[k], ks[k] = cornerOf(tile, t0, k - 1), t0 * 3 + k - 1
				xs[k], ys[k] = vertex(tile, vs[k])
			end
			local cls, own0 = class(tile, t0), piece(tile, t0)
			while cls ~= STEEP and turns(tile, t0) do
				local best, bestLen, bu, bj
				for k = 1, m do
					local key = ks[k]
					local u = across(tile, floor(key / 3), key % 3)
					if
						u ~= OPEN
						and not own[u + 1]
						and class(tile, u) == cls
						and piece(tile, u) == own0
						and turns(tile, u)
					then
						local n1 = k % m + 1
						local j = cornerOf(tile, u, 0) == vs[n1] and 0 or cornerOf(tile, u, 1) == vs[n1] and 1 or 2
						local wx, wy = vertex(tile, cornerOf(tile, u, (j + 2) % 3))
						local p0, n2 = (k + m - 2) % m + 1, n1 % m + 1
						if
							cross(xs[p0], ys[p0], xs[k], ys[k], wx, wy) > 0
							and cross(wx, wy, xs[n1], ys[n1], xs[n2], ys[n2]) > 0
						then
							local dx, dy = xs[n1] - xs[k], ys[n1] - ys[k]
							local len = dx * dx + dy * dy
							if not best or len > bestLen then
								best, bestLen, bu, bj = k, len, u, j
							end
						end
					end
				end
				if not best then
					break
				end
				-- corner w goes in after corner `best`: edges best -> w and w -> next are u's other two
				for k = m, best + 1, -1 do
					vs[k + 1], ks[k + 1], xs[k + 1], ys[k + 1] = vs[k], ks[k], xs[k], ys[k]
				end
				local w = cornerOf(tile, bu, (bj + 2) % 3)
				ks[best] = bu * 3 + (bj + 1) % 3
				vs[best + 1], ks[best + 1] = w, bu * 3 + (bj + 2) % 3
				xs[best + 1], ys[best + 1] = vertex(tile, w)
				m = m + 1
				own[bu + 1] = np
			end
			ps.u16(total % 65536)
			ps.u16(floor(total / 65536))
			for k = 1, m do
				slots.put(floor(ks[k] / 3), iw)
				slots.u8(ks[k] % 3)
			end
			total = total + m
			np = np + 1
		end
		if t0 % 64 == 0 then
			Check()
		end
	end
	ps.u16(total % 65536)
	ps.u16(floor(total / 65536))
	for t = 1, nt do
		q.put(own[t], iw)
	end
	tile.np, tile.slots, tile.ps, tile.q = np, slots.done(), ps.done(), q.done()
	return MeshTile.Grew(tile)
end

-- The corners, where a shortest walk can bend, flagged in `flag` (a boolean a vertex), and the shore's vertices
-- in `shore`: read off the decoded arrays xs and ys and `out`, a half-edge leaving each vertex (MeshGeometry's
-- adjacency). A swept tile (`swept`) has its corners stored, so nothing is flagged.
function MeshTile.FlagCorners(tile, xs, ys, out, flag, shore, swept)
	local nv = tile.nv
	local Joined, JoinTo = MeshTile.Joined, MeshTile.JoinTo
	-- Corners, where a shortest walk can bend: the vertices of steep ground (walked one way only), the ends of open edges
	-- on a tile border (a walk goes on into the next tile), and the obstacle corners that jut into the walkable ground.
	-- A vertex's ground is its fan in plan, followed across shared edges and across the joins that cover the point (a
	-- join carries a cone across, so ground joined to ground is one floor to a walk). With ground all round the point
	-- once, nothing blocks a walk there; a fan that closes only after turning more than once (ground overlapping itself
	-- round the point) is a corner, as is any fan holding steep ground. Otherwise the fan runs from a wall out to a wall
	-- in, and the corner juts when it rounds through more than half a circle between them; a walk only touches the
	-- others. The turn is followed edge by edge, not read from the two walls, as the fan can pass a whole circle. A
	-- vertex on two open edges out keeps its flag, as the search cannot pass between its fans, and so does one whose fan
	-- meets two joins over the same ground. The shore's vertices are kept apart in tile.shore, one bit a vertex
	-- (MeshTile.bitAt): only a weighted walk bends there (a swum yard costs more than a run one, Routing/MeshPath.lua);
	-- a walk whose cost is its length bends only where something blocks it. The vertices of steep ground are kept in
	-- tile.slope's bits as well: the search roots each one it reaches (Routing/Mesh.lua rootSlope).
	local fanSteep, fanWet, fanDry
	-- One way round the point (ax, ay) from corner e of triangle t, counter-clockwise when ccw. Each sector is a
	-- triangle with the point at its corner j, or inside its edge j; a step leaves by the edge on the turning side and
	-- appends that edge's direction from the point to dirs. Returns "wall" and the leaving edge's far end q, "loop" back
	-- at the start, or "lost" where two joins cover one stretch of ground.
	local function sweep(t, e, ccw, ax, ay, dirs)
		local u, j, inner, seen = t, e, false, {}
		while true do
			local c = class(tile, u)
			fanSteep = fanSteep or c == STEEP
			fanWet, fanDry = fanWet or c >= LIQUID, fanDry or c < LIQUID
			local g = ccw and not inner and (j + 2) % 3 or j
			local q = cornerOf(tile, u, ccw and g or (j + 1) % 3)
			local qx, qy = xs[q + 1] - ax, ys[q + 1] - ay
			local beyond = not inner and across(tile, u, g) or OPEN
			if beyond ~= OPEN then
				local v = cornerOf(tile, u, j)
				u = beyond
				j = cornerOf(tile, u, 0) == v and 0 or cornerOf(tile, u, 1) == v and 1 or 2
			else
				-- a join's edge runs the other way along the line; it covers the point when it holds it and goes on
				-- from it towards q
				local n, nu, nj, ni = 0, nil, nil, false
				local first, m = Joined(tile, u * 3 + g)
				for i = first, first + m - 1 do
					local kb = JoinTo(tile, i)
					local o, h = floor(kb / 3), kb % 3
					local cv, dv = cornerOf(tile, o, h) + 1, cornerOf(tile, o, (h + 1) % 3) + 1
					local sc = (xs[cv] - ax) * qx + (ys[cv] - ay) * qy
					local sd = (xs[dv] - ax) * qx + (ys[dv] - ay) * qy
					if ccw and sc <= 0 and sd > 0 then
						n, nu, nj, ni = n + 1, o, h, sc ~= 0
					elseif not ccw and sd <= 0 and sc > 0 then
						n, nu, nj, ni = n + 1, o, sd == 0 and (h + 1) % 3 or h, sd ~= 0
					end
				end
				if n == 0 then
					return "wall", q
				elseif n > 1 then
					return "lost"
				end
				u, j, inner = nu, nj, ni
			end
			local n = #dirs
			dirs[n + 1], dirs[n + 2] = qx, qy
			if u == t and j == e and not inner then
				return "loop"
			end
			local key = (u * 3 + j) * 2 + (inner and 1 or 0)
			if seen[key] then
				return "lost"
			end
			seen[key] = true
		end
	end
	-- Whether direction (dx, dy) lies at or past half a circle counter-clockwise from (ux, uy).
	local function past(ux, uy, dx, dy)
		local d = ux * dy - uy * dx
		return d < 0 or d == 0 and ux * dx + uy * dy < 0
	end
	-- each corner's sweep walks its whole fan, so the deadline is checked every few corners
	for a = 0, swept and -1 or nv - 1 do
		local k = out[a + 1]
		if a % 32 == 0 then
			Check()
		end
		if k < 0 then
			flag[a + 1] = true
		elseif k > 0 and not flag[a + 1] then
			k = k - 1
			local t, e = floor(k / 3), k % 3
			local ax, ay = xs[a + 1], ys[a + 1]
			local b = cornerOf(tile, t, (e + 1) % 3)
			local ccw, cw = {}, {}
			fanSteep, fanWet, fanDry = false, false, false
			local how, x = sweep(t, e, true, ax, ay, ccw)
			if how == "loop" then
				-- rounds: the times the fan comes round past the start's edge again, a half circle on from it first
				local sx, sy, rounds, half = xs[b + 1] - ax, ys[b + 1] - ay, 0, false
				for i = 1, #ccw, 2 do
					local dx, dy = ccw[i], ccw[i + 1]
					if not half then
						half = past(sx, sy, dx, dy)
					elseif not past(sx, sy, dx, dy) then
						rounds, half = rounds + 1, false
					end
				end
				flag[a + 1] = fanSteep or rounds > 1
			elseif how == "wall" then
				local back, o = sweep(t, e, false, ax, ay, cw)
				if back ~= "wall" or fanSteep then
					flag[a + 1] = true
				else
					local ox, oy, wx, wy = xs[o + 1], ys[o + 1], xs[x + 1], ys[x + 1]
					local ux, uy = ox - ax, oy - ay
					local half = false
					for i = 1, #cw, 2 do
						half = half or past(ux, uy, cw[i], cw[i + 1])
					end
					for i = 1, #ccw, 2 do
						half = half or past(ux, uy, ccw[i], ccw[i + 1])
					end
					wx, wy = wx - ax, wy - ay
					local turn = ux * wy - uy * wx
					flag[a + 1] = onLine(ax, ay, ox, oy) ~= nil
						or onLine(wx + ax, wy + ay, ax, ay) ~= nil
						or half
						or turn < 0
						or (turn == 0 and ux * wx + uy * wy > 0)
				end
			else
				flag[a + 1] = true
			end
			shore[a + 1] = shore[a + 1] or fanWet and fanDry
		end
	end
end
