---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- Walks between world points on the triangle mesh: each end placed on the mesh, the tiles picked on the gate graph
-- (Routing/MeshCorridor.lua), and the search in Routing/Mesh.lua run over them.
local Mesh = ns.Mesh
local T = ns.MeshTile
local floor, max = math.floor, math.max
local STEPS, TILE = T.STEPS, T.TILE

-- A world point { x, y, z, band } (yards, z and band optional) on the mesh: its tile, triangle and global position in
-- steps, on the triangle the point stands or lands on (MeshTile.Locate), moved onto the nearest triangle when it
-- stands off the mesh (`off`), or nil when the map has none. Start and goal take the same rule: a goal is a place to
-- stand. The bake keeps only the floors a walk reaches, so a point over a removed roof or island may have no floor in
-- its own tile: the nearest is searched in the tiles round it, ring by ring, until no tile left is nearer than the
-- best found. With no height, the player's height band (Band.lua) picks among the floors holding the point the
-- smallest triangle it holds; a band holding none of them is no measurement, as in MeshFloor.lua. With neither, a
-- point on the mesh names no floor: every floor holding it is an end, and the walk takes the cheapest. Returns the
-- placed ends, one or more, all at the point's plane position.
local function place(p)
	local row, col = 31 - floor(p.x / TILE), 31 - floor(p.y / TILE)
	local X, Y = p.x * STEPS, p.y * STEPS
	local tile, t, rank = Mesh.Use(row, col), nil, nil
	if tile and p.z == nil and p.band then
		T.Stack(tile, X, Y, function(u)
			if (not t or u < t) and ns.Band.Holds(p.band, T.Height(tile, u, X, Y), T.HEIGHT_ERROR) then
				t = u
			end
		end)
		rank = t and 0
	end
	local banded = t ~= nil
	if tile and not t then
		local _
		t, _, rank = T.Locate(tile, X, Y, p.z)
	end
	if not t then
		tile = nil
	end
	-- A tile's triangles lie inside its square widened by the bias (MeshTile.Parse's gx), so one whose square is no
	-- nearer in the plane than the best found holds none nearer in space either.
	local span, bias = T.TILE_STEPS, T.XY_BIAS
	local function probe(i, j)
		if i < 0 or i > 63 or j < 0 or j > 63 then
			return
		end
		local x0, y0 = (31 - i) * span - bias, (31 - j) * span - bias
		local gx = max(x0 - X, 0, X - x0 - span - 2 * bias)
		local gy = max(y0 - Y, 0, Y - y0 - span - 2 * bias)
		local u = (not tile or gx * gx + gy * gy < rank) and Mesh.Use(i, j)
		if u then
			local v, _, k = T.Locate(u, X, Y, p.z)
			if v and (not tile or k < rank) then
				tile, t, rank = u, v, k
			end
		end
	end
	for r = 1, 63 do
		if tile and rank <= max(0, (r - 1) * span - bias) ^ 2 then
			break
		end
		for d = -r, r do
			probe(row - r, col + d)
			probe(row + r, col + d)
		end
		for d = 1 - r, r - 1 do
			probe(row + d, col - r)
			probe(row + d, col + r)
		end
	end
	if not tile then
		return nil
	end
	local x, y, d = T.Nearest(tile, t, X, Y)
	if d > 0 or p.z ~= nil or banded then
		return { { tile = tile, t = t, x = x, y = y, z = T.Height(tile, t, x, y), off = d > 0 } }
	end
	local ends = {}
	T.Stack(tile, X, Y, function(u)
		ends[#ends + 1] = { tile = tile, t = u, x = x, y = y, z = T.Height(tile, u, x, y), off = false }
	end)
	return ends
end

-- Whether the reach arcs prove no walk inside their tile joins any of ends a to any of ends b (Mesh.Apart).
local function apart(a, b, falls)
	for _, p in ipairs(a) do
		for _, q in ipairs(b) do
			if p.tile ~= q.tile or not Mesh.Apart(p, q, falls) then
				return false
			end
		end
	end
	return true
end

-- The first of `ends` a search reached, or nil.
local function reached(ends)
	for _, p in ipairs(ends) do
		if p.g then
			return p
		end
	end
end

local function count(set)
	local n = 0
	for _ in pairs(set) do
		n = n + 1
	end
	return n
end

local function walk(map, a, b, opts)
	Mesh.Begin(map, opts)
	local starts, goals = place(a), place(b)
	if not starts or not goals then
		-- the map holds no triangle in reach of either: both ends are off it
		Mesh.Release()
		return nil, "offmesh"
	end
	local stats = { expanded = 0 }
	local S = Mesh.Running()
	if opts.corridor ~= false and (starts[1].tile ~= goals[1].tile or apart(starts, goals, S.falls)) then
		local set, seq = Mesh.Corridor(starts, goals, S)
		if not set then
			-- every walk out of a tile leaves through a gate the graph holds, so none exists
			Mesh.Release()
			return nil, "unreachable"
		end
		stats.corridor = count(set)
		S.allow = set
		local points, flat, deep, first, last
		if opts.refine ~= false then
			points, flat, deep, first, last = Mesh.Refine(map, opts, seq, stats)
		end
		if points then
			Mesh.Release()
			return {
				length = flat,
				length3d = deep,
				points = points,
				stats = stats,
				startOff = first.off,
				goalOff = last.off,
			}
		end
		-- refinement off, or a stretch the plan promised has no walk in its tile: search the corridor whole
		Mesh.Begin(map, opts, Mesh.Running().held)
		S = Mesh.Running()
		S.allow = set
		if Mesh.Run(starts, goals, true) == 0 then
			-- the corridor's tiles hold no walk the gate graph promised: search them all
			stats.expanded, stats.fallback = S.expanded, true
			Mesh.Begin(map, opts, S.held)
		end
	end
	if not reached(goals) then
		Mesh.Run(starts, goals, true)
	end
	S = Mesh.Running()
	stats.expanded = stats.expanded + S.expanded
	stats.tiles = count(S.held)
	local result
	local goal = reached(goals)
	if goal then
		local points, flat, deep = Mesh.Trace(goal)
		result = {
			length = flat,
			length3d = deep,
			points = points,
			stats = stats,
			startOff = starts[1].off,
			goalOff = goal.off,
		}
	end
	Mesh.Release()
	return result, not result and "unreachable" or nil
end

---The walk on `map` from a to b, each { x, y, z } in world yards: { length (horizontal yards, falls excluded),
---length3d, points, stats }, or nil and "offmesh" when the map holds no triangle to
---place its ends on, or nil and "unreachable". Runs to completion; the game
---uses Request. opts: falls = false to take none; corridor = false to search every
---tile, for data without S3 edges; refine = false to search the corridor's tiles whole rather than refine the gate
---plan a tile at a time (Mesh.Refine). With the corridor, a walk between tiles the gate graph cannot join is
---unreachable at once.
function Mesh.Walk(map, a, b, opts)
	return Mesh.Guarded(walk, map, a, b, opts or {})
end

---Queues a walk (arguments as Walk) in the walks' frame budget (Routing/MeshQueue.lua); callback(walk, reason)
---gets Walk's answer, or nil and "error" when the search failed (reported to the error handler).
function Mesh.Request(map, a, b, opts, callback)
	return Mesh.Queue(callback, function()
		callback(walk(map, a, b, opts or {}))
	end)
end

---Whether `map` has mesh tiles loaded.
function Mesh.Has(map)
	return ShortestPathForeverMesh ~= nil and ShortestPathForeverMesh[map] ~= nil
end
