---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- What lies beyond a polygon edge of the walking mesh, for the search (Routing/Mesh.lua): the polygon across it in
-- the same tile, the polygons it is joined to, the far tile's polygons along a gate on the tile border, and the
-- steps across gaps (docs/nav-format.md 4.3). The answers go into one reused buffer of parallel arrays.
---@class SPFMeshEdges
local Edges = {}
ns.MeshEdges = Edges

local T = ns.MeshTile
local vertex, cornerOf, polyOf, polygon, slot = T.vertex, T.cornerOf, T.polyOf, T.polygon, T.slot
local floor, min, max, OPEN = math.floor, math.min, math.max, T.OPEN

-- The far polygon edges beyond edge e of polygon P, into the reused buffer: far tile, polygon and edge, the far edge's
-- ends c (its corner) and d, the stretch u0..u1 of c -> d that touches this edge, and how to measure along it (SHARED:
-- the same edge reversed; JOIN: projection; ALONG_X, ALONG_Y: the border coordinate). A PORTAL entry is a step across
-- a gap (docs/nav-format.md 4.3), from this whole edge to the whole far edge: bRow is the portal row, bP its index,
-- and bNL, bNR, bFL, bFR the row's ends at this edge's L and R sides (L toward corner e + 1) and the far edge's L and
-- R sides (L at c). Returns the count.
local SHARED, JOIN, ALONG_X, ALONG_Y, PORTAL = 0, 1, 2, 3, 4
local bTile, bPoly, bEdge, bCx, bCy, bDx, bDy, bU0, bU1, bMode = {}, {}, {}, {}, {}, {}, {}, {}, {}, {}
local bRow, bP, bNL, bNR, bFL, bFR = {}, {}, {}, {}, {}, {}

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

-- Portal row p as entry n + 1, crossing from its ends `near` and near + 1 on edge e of P to the others on edge key kb.
local function putPortal(n, tile, P, e, p, row, kb, near)
	n = putKey(n, tile, kb, PORTAL)
	local far = 4 - near
	local first, m = polygon(tile, P)
	local ax, ay = vertex(tile, cornerOf(tile, slot(tile, first + e)))
	local bx, by = vertex(tile, cornerOf(tile, slot(tile, first + (e + 1) % m)))
	local a, b = row[near], row[near + 1]
	local nl = (a.x - b.x) * (bx - ax) + (a.y - b.y) * (by - ay) > 0 and near or near + 1
	local c, d = row[far], row[far + 1]
	local fl = (c.x - d.x) * (bDx[n] - bCx[n]) + (c.y - d.y) * (bDy[n] - bCy[n]) < 0 and far or far + 1
	bRow[n], bP[n], bNL[n], bNR[n], bFL[n], bFR[n] = row, p, nl, 2 * near + 1 - nl, fl, 2 * far + 1 - fl
	return n
end

-- The portals across edge key k (of edge e of P) after entry n: a forward search crosses a ledge to its landing, and a
-- landing back to its ledge where the step is walkable both ways; a reverse search, whose walks run from their ends,
-- the other way round.
local function portals(n, tile, P, e, k, reverse)
	local first, m = T.Portals(tile, k)
	for p = first, first + m - 1 do
		local row = T.Portal(tile, p)
		if not reverse or row.both then
			n = putPortal(n, tile, P, e, p, row, row.land, 1)
		end
	end
	first, m = T.PortalsInto(tile, k)
	for i = first, first + m - 1 do
		local p = T.PortalInto(tile, i)
		local row = T.Portal(tile, p)
		if reverse or row.both then
			n = putPortal(n, tile, P, e, p, row, row.ledge, 3)
		end
	end
	return n
end

function Edges.Beyond(tile, P, e, use, reverse)
	local t, te = slot(tile, polygon(tile, P) + e)
	local Q, j = T.Across(tile, t, te)
	if Q ~= OPEN then
		return put(0, tile, Q, j, 0, 1, SHARED)
	end
	local k = t * 3 + te
	local n, first, m = 0, T.Joined(tile, k)
	for i = first, first + m - 1 do
		n = putKey(n, tile, T.JoinTo(tile, i), JOIN)
	end
	local g = m == 0 and tile.edgeGate[k]
	local row = g and tile.gate[g]
	local other = row and use(T.Beside(tile.row, tile.col, row.side))
	if row and other then
		local alongY = row.side < 2
		local base = alongY and other.gy or other.gx
		-- A gate can bind several polygon edges. Its peer overlap may extend beyond this edge.
		local start, count = polygon(tile, P)
		local ax, ay = vertex(tile, cornerOf(tile, t, te))
		local bx, by = vertex(tile, cornerOf(tile, slot(tile, start + (e + 1) % count)))
		local sourceA, sourceB = alongY and ay or ax, alongY and by or bx
		local sourceLo, sourceHi = min(sourceA, sourceB), max(sourceA, sourceB)
		local peers = row.peers
		for i = 1, #peers, 3 do
			local edges = other.gateEdges[peers[i] + 1]
			local lo, hi = max(sourceLo, base + peers[i + 1]), min(sourceHi, base + peers[i + 2])
			if edges and lo < hi then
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
	end
	return portals(n, tile, P, e, k, reverse)
end

-- Where on far edge n (0 at its corner, 1 at the other end) the point (x, y) of this edge falls.
function Edges.Along(n, x, y)
	local mode, cx, cy, ex, ey = bMode[n], bCx[n], bCy[n], bDx[n] - bCx[n], bDy[n] - bCy[n]
	if mode == ALONG_Y then
		return (y - cy) / ey
	elseif mode == ALONG_X then
		return (x - cx) / ex
	end
	return ((x - cx) * ex + (y - cy) * ey) / (ex * ex + ey * ey)
end

Edges.SHARED, Edges.JOIN, Edges.ALONG_X, Edges.ALONG_Y, Edges.PORTAL = SHARED, JOIN, ALONG_X, ALONG_Y, PORTAL
Edges.bTile, Edges.bPoly, Edges.bEdge, Edges.bCx, Edges.bCy = bTile, bPoly, bEdge, bCx, bCy
Edges.bDx, Edges.bDy, Edges.bU0, Edges.bU1, Edges.bMode = bDx, bDy, bU0, bU1, bMode
Edges.bRow, Edges.bP, Edges.bNL, Edges.bNR, Edges.bFL, Edges.bFR = bRow, bP, bNL, bNR, bFL, bFR
