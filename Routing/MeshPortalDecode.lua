---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- Walking mesh tiles, S2's portals (docs/nav-format.md): the open edges, ledges and landings a gate row's portals are
-- derived from. Decoded by Routing/MeshGates.lua's MeshTile.Gates.
---@class SPFMeshTile
local MeshTile = ns.MeshTile
local T = MeshTile

local byte, floor, min, max = string.byte, math.floor, math.min, math.max
local varint, onLine, Check, Packer = T.varint, T.onLine, T.Check, T.Packer
local STEP_UP = T.STEP_UP
local across, cornerOf = T.across, T.cornerOf
local OPEN = T.OPEN

local PORTAL_REACH = 8 -- steps a landing edge may lie from its ledge's ends (mesh_sections.PORTAL_REACH)
local PORTAL_CELL = 64 -- steps: the side of the landing search's cells, which change only its speed

-- The ends of open edge i (1-based place) in opens.E, 12 bytes an edge: x, y and twice the height (a half yard) of
-- each end, in tile steps.
local function endsOf(E, i)
	local o = i * 12 - 11
	local a, b, c, d, e, f, g, h, j, k, l, m = byte(E, o, o + 11)
	return a + b * 256, c + d * 256, (e + f * 256) / 2, g + h * 256, j + k * 256, (l + m * 256) / 2
end

-- The edges a portal may use, ascending key (mesh_sections.open_edges): no triangle across, off the tile's sides and
-- not joined. Returns their keys K and their ends E (endsOf), by place, and their count n.
local function openEdges(tile)
	local Joined = T.Joined
	local lv, ends, K, n = T.LocalVertex, Packer(), {}, 0
	for t = 0, tile.nt - 1 do
		for e = 0, 2 do
			if across(tile, t, e) == OPEN then
				local k = t * 3 + e
				local ax, ay, az = lv(tile, cornerOf(tile, t, e))
				local bx, by, bz = lv(tile, cornerOf(tile, t, (e + 1) % 3))
				local _, joined = Joined(tile, k)
				if joined == 0 and not onLine(ax, ay, bx, by) then
					n = n + 1
					K[n] = k
					ends.u16x3(ax, ay, az * 2)
					ends.u16x3(bx, by, bz * 2)
				end
			end
		end
		if t % 64 == 0 then
			Check()
		end
	end
	return { K = K, E = ends.done(), n = n }
end

-- The ledges: the places of the open edges whose bit is set, in key order; there are np.
local function ledgesOf(tile, s, pos, opens, np)
	local ledges, n = {}, opens.n
	for i = 0, n - 1 do
		local b = byte(s, pos + floor(i / 8))
		if floor(b / 2 ^ (i % 8)) % 2 == 1 then
			ledges[#ledges + 1] = i + 1
		end
	end
	if #ledges ~= np then
		error(string.format("mesh tile %d_%d marks %d ledges, S0 counts %d portals", tile.row, tile.col, #ledges, np))
	end
	return ledges, pos + floor((n + 7) / 8)
end

-- The landings of the ledge at place l, nearest first, as places (mesh_sections.portal_landings): of the open edges
-- facing the ledge, every pair of ends one from each edge within the player's step in height and both ledge ends within
-- PORTAL_REACH of the edge's box, by the doubled midpoints' squared distance, then key. cells holds each open edge
-- in every cell its grown box meets, for the cells a ledge's first end lies in, and cells.F each edge's ends and grown
-- box. Fills found (and dist, scratch) from 1 when given, else new lists; returns found and how many it holds.
local function landings(cells, l, found, dist)
	local C, F = PORTAL_CELL, cells.F
	local f = l * 10 - 10
	local ax, ay, az, bx, by, bz = F[f + 1], F[f + 2], F[f + 3], F[f + 4], F[f + 5], F[f + 6]
	found, dist = found or {}, dist or {}
	local n = 0
	local list = cells[floor(ax / C) * 4096 + floor(ay / C)]
	for m = 1, #list do
		local i = list[m]
		f = i * 10 - 10
		local cx, cy, cz, dx, dy, dz = F[f + 1], F[f + 2], F[f + 3], F[f + 4], F[f + 5], F[f + 6]
		local x0, x1, y0, y1 = F[f + 7], F[f + 8], F[f + 9], F[f + 10]
		if
			i ~= l
			and ax >= x0
			and ax <= x1
			and bx >= x0
			and bx <= x1
			and ay >= y0
			and ay <= y1
			and by >= y0
			and by <= y1
			and az - cz <= STEP_UP
			and cz - az <= STEP_UP
			and az - dz <= STEP_UP
			and dz - az <= STEP_UP
			and bz - cz <= STEP_UP
			and cz - bz <= STEP_UP
			and bz - dz <= STEP_UP
			and dz - bz <= STEP_UP
		then
			local s1 = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)
			local s2 = (bx - ax) * (dy - ay) - (by - ay) * (dx - ax)
			local u1 = (dx - cx) * (ay - cy) - (dy - cy) * (ax - cx)
			local u2 = (dx - cx) * (by - cy) - (dy - cy) * (bx - cx)
			if max(s1, s2) <= 0 and max(u1, u2) <= 0 and min(s1, s2) < 0 and min(u1, u2) < 0 then
				local ex, ey = cx + dx - ax - bx, cy + dy - ay - by
				-- insertion by (distance, key); places ascend with keys
				local d, q = ex * ex + ey * ey, n
				while q > 0 and (dist[q] > d or dist[q] == d and found[q] > i) do
					found[q + 1], dist[q + 1], q = found[q], dist[q], q - 1
				end
				found[q + 1], dist[q + 1], n = i, d, n + 1
			end
		end
	end
	return found, n
end

-- The cells landings reads: each open edge in every cell of PORTAL_CELL steps its box grown by PORTAL_REACH meets,
-- for the cells some ledge's first end lies in; F holds every edge's ends then its grown box (x0, x1, y0, y1), ten
-- numbers an edge, so landings reads no bytes.
local function landingCells(o, ledges)
	local R, C, E = PORTAL_REACH, PORTAL_CELL, o.E
	local F = {}
	local cells = { F = F }
	for p = 1, #ledges do
		local x, y = endsOf(E, ledges[p])
		cells[floor(x / C) * 4096 + floor(y / C)] = {}
		if p % 256 == 0 then
			Check()
		end
	end
	for i = 1, o.n do
		local cx, cy, cz, dx, dy, dz = endsOf(E, i)
		local x0, x1, y0, y1 = min(cx, dx) - R, max(cx, dx) + R, min(cy, dy) - R, max(cy, dy) + R
		local f = i * 10 - 10
		F[f + 1], F[f + 2], F[f + 3], F[f + 4], F[f + 5] = cx, cy, cz, dx, dy
		F[f + 6], F[f + 7], F[f + 8], F[f + 9], F[f + 10] = dz, x0, x1, y0, y1
		for x = floor(x0 / C), floor(x1 / C) do
			for y = floor(y0 / C), floor(y1 / C) do
				local list = cells[x * 4096 + y]
				if list then
					list[#list + 1] = i
				end
			end
		end
		if i % 256 == 0 then
			Check()
		end
	end
	return cells
end

-- The np portals from S2 at pos (docs/nav-format.md 4.3): a bit per open edge on each ledge, each landing as its
-- place among the ledge's landings, then the flags. Puts each row, in stream order (by ledge key), into rows as
-- (ledge key, landing key, flags), and fills lands and landOf. Returns the position past them.
function MeshTile.DecodePortals(tile, s, pos, np, jw, rows, lands, landOf)
	MeshTile.Geometry(tile) -- the portals' edges are read off S1, past its joins
	local opens = tile.opens or openEdges(tile)
	tile.opens = nil
	local ledges
	ledges, pos = ledgesOf(tile, s, pos, opens, np)
	local fpos = pos
	for _ = 1, np do
		_, fpos = varint(s, fpos)
	end
	local cells = landingCells(opens, ledges)
	local found, dist = {}, {}
	for p = 1, np do
		local lk = opens.K[ledges[p]]
		local rank
		rank, pos = varint(s, pos)
		local _, n = landings(cells, ledges[p], found, dist)
		local kb = rank < n and opens.K[found[rank + 1]]
		if not kb then
			error(string.format("mesh tile %d_%d portal %d has no landing %d", tile.row, tile.col, lk, rank))
		end
		rows.put(lk, jw)
		rows.put(kb, jw)
		local bits = byte(s, fpos + floor((p - 1) / 8))
		rows.u8(floor(bits / 2 ^ ((p - 1) % 8)) % 2)
		lands[p], landOf[lk] = kb * np + p - 1, kb
		if landOf[kb] == lk then
			error(
				string.format(
					"mesh tile %d_%d stores the portal between edges %d and %d twice",
					tile.row,
					tile.col,
					kb,
					lk
				)
			)
		end
		-- each landing scans its cell's open edges
		if p % 16 == 0 then
			Check()
		end
	end
	return fpos + floor((np + 7) / 8)
end
-- tests/mesh_build.lua writes built tiles' portals with these
MeshTile.PortalEdges, MeshTile.PortalCells, MeshTile.PortalLandings = openEdges, landingCells, landings
