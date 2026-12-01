---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- The convex polygons the walk search expands (Routing/Mesh.lua), merged at decode from a tile's triangles
-- (Routing/MeshGeometry.lua). Loads after MeshGeometry and before the modules that read polygons.
local MeshTile = ns.MeshTile

local byte, floor = string.byte, math.floor
local OPEN, STEEP = MeshTile.OPEN, 1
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
	if tile.q then
		return tile
	end
	MeshTile.Geometry(tile)
	local nt = tile.nt
	local own = {} -- own[t + 1]: the polygon holding triangle t
	local fk, start = {}, {} -- corners' edge keys (t * 3 + e), flat; start[P + 1]: P's first
	local vs, ks, xs, ys = {}, {}, {}, {} -- the polygon growing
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
							local len = (xs[n1] - xs[k]) ^ 2 + (ys[n1] - ys[k]) ^ 2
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
			start[np + 1] = total
			for k = 1, m do
				fk[total + k] = ks[k]
			end
			total = total + m
			np = np + 1
		end
		if t0 % 1024 == 0 then
			Check()
		end
	end
	start[np + 1] = total
	local slots, ps, q = Packer(), Packer(), Packer()
	for i = 1, total do
		local key = fk[i]
		slots.put(floor(key / 3), tile.w)
		slots.u8(key % 3)
		if i % 4096 == 0 then
			Check()
		end
	end
	for P = 0, np do
		local first = start[P + 1]
		ps.u16(first % 65536)
		ps.u16(floor(first / 65536))
	end
	for t = 0, nt - 1 do
		q.put(own[t + 1], tile.w)
	end
	tile.np, tile.slots, tile.ps, tile.q = np, slots.done(), ps.done(), q.done()
	return tile
end
