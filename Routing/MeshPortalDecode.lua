---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- Walking mesh tiles, S2's portals (docs/nav-format.md): the open edges, ledges and landings a gate row's portals are
-- derived from. Decoded by Routing/MeshGates.lua's MeshTile.Gates.
local MeshTile = ns.MeshTile
local T = MeshTile

local byte, floor, min, max = string.byte, math.floor, math.min, math.max
local varint, onLine, Check = T.varint, T.onLine, T.Check
local vertex, abs, STEP_UP = T.vertex, math.abs, T.STEP_UP
local across, cornerOf = T.across, T.cornerOf
local OPEN = T.OPEN

local PORTAL_REACH = 8 -- steps a landing edge may lie from its ledge's ends (mesh_sections.PORTAL_REACH)
local PORTAL_CELL = 64 -- steps: the side of the landing search's cells, which change only its speed

-- The edges a portal may use, ascending key (mesh_sections.open_edges): no triangle across, off the tile's sides and
-- not joined. Returns their keys and their ends in tile steps (x, y and the stored height in yards), by place.
local function openEdges(tile)
	local Joined, gx, gy = T.Joined, tile.gx, tile.gy
	local K, X1, Y1, Z1, X2, Y2, Z2, n = {}, {}, {}, {}, {}, {}, {}, 0
	for t = 0, tile.nt - 1 do
		for e = 0, 2 do
			if across(tile, t, e) == OPEN then
				local k = t * 3 + e
				local ax, ay, az = vertex(tile, cornerOf(tile, t, e))
				local bx, by, bz = vertex(tile, cornerOf(tile, t, (e + 1) % 3))
				ax, ay, bx, by = ax - gx, ay - gy, bx - gx, by - gy
				local _, joined = Joined(tile, k)
				if joined == 0 and not onLine(ax, ay, bx, by) then
					n = n + 1
					K[n], X1[n], Y1[n], Z1[n], X2[n], Y2[n], Z2[n] = k, ax, ay, az, bx, by, bz
				end
			end
		end
		if t % 4096 == 0 then
			Check()
		end
	end
	return { K = K, X1 = X1, Y1 = Y1, Z1 = Z1, X2 = X2, Y2 = Y2, Z2 = Z2, n = n }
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
-- in every cell its grown box meets, for the cells a ledge's first end lies in.
local function landings(o, cells, l)
	local R, C, X1, Y1, Z1, X2, Y2, Z2 = PORTAL_REACH, PORTAL_CELL, o.X1, o.Y1, o.Z1, o.X2, o.Y2, o.Z2
	local ax, ay, az, bx, by, bz = X1[l], Y1[l], Z1[l], X2[l], Y2[l], Z2[l]
	local found, dist, n = {}, {}, 0
	for _, i in ipairs(cells[floor(ax / C) * 4096 + floor(ay / C)]) do
		local cx, cy, cz, dx, dy, dz = X1[i], Y1[i], Z1[i], X2[i], Y2[i], Z2[i]
		local x0, x1, y0, y1 = min(cx, dx) - R, max(cx, dx) + R, min(cy, dy) - R, max(cy, dy) + R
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
			and abs(az - cz) <= STEP_UP
			and abs(az - dz) <= STEP_UP
			and abs(bz - cz) <= STEP_UP
			and abs(bz - dz) <= STEP_UP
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
	return found
end

-- The cells landings reads: each open edge in every cell of PORTAL_CELL steps its box grown by PORTAL_REACH meets,
-- for the cells some ledge's first end lies in.
local function landingCells(o, ledges)
	local R, C, X1, Y1, X2, Y2 = PORTAL_REACH, PORTAL_CELL, o.X1, o.Y1, o.X2, o.Y2
	local cells = {}
	for p = 1, #ledges do
		local l = ledges[p]
		cells[floor(X1[l] / C) * 4096 + floor(Y1[l] / C)] = {}
	end
	for i = 1, o.n do
		local cx, cy, dx, dy = X1[i], Y1[i], X2[i], Y2[i]
		for x = floor((min(cx, dx) - R) / C), floor((max(cx, dx) + R) / C) do
			for y = floor((min(cy, dy) - R) / C), floor((max(cy, dy) + R) / C) do
				local list = cells[x * 4096 + y]
				if list then
					list[#list + 1] = i
				end
			end
		end
		if i % 1024 == 0 then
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
	local opens = openEdges(tile)
	local ledges
	ledges, pos = ledgesOf(tile, s, pos, opens, np)
	local fpos = pos
	for _ = 1, np do
		_, fpos = varint(s, fpos)
	end
	local cells = landingCells(opens, ledges)
	for p = 1, np do
		local lk = opens.K[ledges[p]]
		local rank
		rank, pos = varint(s, pos)
		local kb = opens.K[landings(opens, cells, ledges[p])[rank + 1] or 0]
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
