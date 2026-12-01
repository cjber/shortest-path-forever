---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- Walks between world points on the triangle mesh: each end placed on the mesh, the tiles picked on the gate graph
-- (Routing/MeshCorridor.lua), and the search in Routing/Mesh.lua run over them.
local Mesh = ns.Mesh
local T = ns.MeshTile
local floor = math.floor
local STEPS, TILE = T.STEPS, T.TILE

-- A world point { x, y, z, band } (yards, z and band optional) on the mesh: its tile, triangle and global position in
-- steps, on the triangle of the tile under it that the point stands or lands on (MeshTile.Locate), moved onto it when
-- the point stands off the mesh (`off`), or nil. Start and goal take the same rule: a goal is a place to stand. With
-- no height, the player's height band (Band.lua) picks among the floors holding the point the smallest triangle it
-- holds; a band holding none of them is no measurement, as in MeshFloor.lua.
local function place(p)
	local tile = Mesh.Use(31 - floor(p.x / TILE), 31 - floor(p.y / TILE))
	if not tile then
		return nil
	end
	local X, Y = p.x * STEPS, p.y * STEPS
	local t
	if p.z == nil and p.band then
		T.Stack(tile, X, Y, function(u)
			if (not t or u < t) and ns.Band.Holds(p.band, T.Height(tile, u, X, Y), T.HEIGHT_ERROR) then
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
	Mesh.Begin(map, opts)
	local start, goal = place(a), place(b)
	if not start or not goal then
		Mesh.Release()
		return nil, "offmesh", not start and (goal and "start" or "both") or "goal"
	end
	local stats = { expanded = 0 }
	if opts.corridor ~= false and start.tile ~= goal.tile then
		local S = Mesh.Running()
		local set = Mesh.Corridor(start, goal, S)
		if not set then
			-- every walk between tiles leaves through a gate the graph holds, so none exists
			Mesh.Release()
			return nil, "unreachable"
		end
		stats.corridor = count(set)
		S.allow = set
		if Mesh.Run(start, { goal }) == 0 then
			-- the corridor's tiles hold no walk the gate graph promised: search them all
			stats.expanded, stats.fallback = S.expanded, true
			Mesh.Begin(map, opts, S.held)
		end
	end
	if not goal.g then
		Mesh.Run(start, { goal })
	end
	local S = Mesh.Running()
	stats.expanded = stats.expanded + S.expanded
	stats.tiles = count(S.held)
	local result
	if goal.g then
		local points, flat, deep = Mesh.Trace(goal)
		result = {
			length = flat,
			length3d = deep,
			points = points,
			stats = stats,
			startOff = start.off,
			goalOff = goal.off,
		}
	end
	Mesh.Release()
	return result, not result and "unreachable" or nil
end

---The walk on `map` from a to b, each { x, y, z } in world yards: { length (horizontal yards, falls excluded),
---length3d, points, stats }, or nil and "offmesh" with the end that has no tile ("start", "goal" or "both"), or nil
---and "unreachable". Runs to completion; the game
---uses Request. opts: policy { ghost, slowFall, health } for falls (false for none); corridor = false to search every
---tile, for data without S3 edges. With the corridor, a walk between tiles the gate graph cannot join is unreachable at
---once.
function Mesh.Walk(map, a, b, opts)
	return Mesh.Guarded(walk, map, a, b, opts or {})
end

---Queues a walk (arguments as Walk) in the walks' frame budget (Routing/MeshQueue.lua); callback(walk, reason, side)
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
