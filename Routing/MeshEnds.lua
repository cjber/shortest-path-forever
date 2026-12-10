---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- The spread from a placed end to the gate-graph nodes of its own tile, kept in the journey's store so an end spreads
-- once and every later search at the same endpoint reuses it. The walking mesh's batches (Routing/MeshPath.lua) and
-- single walks (Routing/MeshWalk.lua) both go through here, so a place costs what a batch's end search costs.
---@class SPFMeshEnds
---@field Current SPFEndStore? the journey's current end store, read by single walks in Routing/MeshWalk.lua
local Ends = {}
ns.MeshEnds = Ends
local T, W, Phase = ns.MeshTile, ns.MeshWalk, ns.MeshPhase
local STEPS = T.STEPS

-- How the bench's runs priced each end: a store hit, and a new store entry.
Ends.stats = { hit = 0, miss = 0 }

function Ends.ResetStats()
	for name in pairs(Ends.stats) do
		Ends.stats[name] = 0
	end
end

-- tile's nodes as a spread's targets: the list, and the node of each list place.
---@param map number
---@param tile SPFMeshTile
---@return table[], table<integer, integer>
function Ends.targets(map, tile)
	local list, nodeAt = {}, {}
	for n, p in pairs(W.tileNodes(map, tile) or {}) do
		if p then
			list[#list + 1] = { tile = tile, t = p.t, x = p.x, y = p.y, z = p.z }
			nodeAt[#list] = n
		end
	end
	return list, nodeAt
end

-- Spread R's walk between its points `ends` and node k of `tile` measured, in steps, the off-mesh stretch to the
-- point not counted; `back` when R ran backwards, a walk from the node to the points.
---@param opts table
---@param R table
---@param k integer
---@param points table[]
---@param tile SPFMeshTile
---@param back? boolean
---@return number
function Ends.length(opts, R, k, points, tile, back)
	local _, path, root = R.path(k)
	local line = {}
	if back then
		W.addReversed(line, path, tile)
		W.pin(line[#line], points[root])
	else
		W.addPath(line, path, tile)
		W.pin(line[1], points[root])
	end
	local walked = W.finish(line)
	return walked[2] and opts.measure(walked) * STEPS or 0
end

-- An end's spread from its points (one per floor) to the gate-graph nodes of its own tile, `back` the other way: the
-- spread R, the seeds { graph, node, cost, 0 } the gate-graph search starts from, and the node of each target list
-- place.
---@param map number
---@param C table
---@param points table[]
---@param back? boolean
---@return table, table[], table<integer, integer>
function Ends.spread(map, C, points, back)
	local tile = points[1].tile
	local graph = C.graph(tile.row, tile.col)
	local list, nodeAt = Ends.targets(map, tile)
	local outer = Phase.Enter("end search")
	local R = C.endSpread({ [tile.key] = true }, points, list, { reverse = back })
	Phase.Enter(outer)
	local seeds, index = {}, {}
	for k, n in pairs(nodeAt) do
		index[n] = k
		if graph and R.cost[k] then
			seeds[#seeds + 1] = { graph, n, R.cost[k], 0 }
		end
	end
	return R, seeds, index
end

-- A placed end's points as one key: the ordered tile, triangle and global steps, exactly as a batch's connect() keyed
-- its rows.
local function pointsKey(points)
	local parts = {}
	for _, p in ipairs(points) do
		parts[#parts + 1] = string.format("%d/%d/%.17g/%.17g/%.17g", p.tile.key, p.t, p.x, p.y, p.z)
	end
	return table.concat(parts, ":")
end

---The key a spread is cached under: its map, direction, swimming mode and the ordered placed points. Any change in
---any of them is a different spread.
---@param map number
---@param points table[]
---@param back? boolean
---@param waterWalking? boolean
---@return string
function Ends.Key(map, points, back, waterWalking)
	return string.format("%d:%d:%d:%s", map, back and 1 or 0, waterWalking and 1 or 0, pointsKey(points))
end

---The end a spread belongs to, whatever direction or swimming mode priced it: its map, placed points and the rating
---that charged it. A start is dropped when this changes.
---@param map number
---@param points table[]
---@param waterWalking? boolean
---@param hazards? SPFHazards
---@return string
function Ends.EndpointId(map, points, waterWalking, hazards)
	return string.format("%d:%d:%s:%s", map, waterWalking and 1 or 0, tostring(hazards or false), pointsKey(points))
end

---The spread result stored for an end, its end lengths filled as they are asked for.
---@class SPFEndSpread
---@field R table Mesh.Spread's answer
---@field seeds table[] the gate-graph search's seeds
---@field index table<integer, integer> node number -> target index
---@field lengths table<integer, number> target index -> walk length in steps
---@field rows? SPFEndEntrances connect()'s square-entrance rows

---A journey's end spreads: one per endpoint, direction, swimming mode and hazard profile, bounded by the journey's
---current start and goal. A start's spreads are dropped when a new start replaces it; the journey drops the lot when
---it ends or its goal changes.
---@class SPFEndStore
---@field spreads table<SPFHazards|false, table<string, SPFEndSpread>>
---@field start table<string, true> the keys stored for the current start
---@field startId? string the current start's identity

---A new, empty store for one journey.
---@return SPFEndStore
function Ends.Store()
	return { spreads = {}, start = {} }
end

---The stored spread for an end, or nil: it is read, never filled.
---@param store SPFEndStore?
---@param map number
---@param points table[]
---@param back? boolean
---@param waterWalking? boolean
---@param hazards? SPFHazards
---@return SPFEndSpread?
function Ends.Get(store, map, points, back, waterWalking, hazards)
	if not store then
		return nil
	end
	local rated = store.spreads[hazards or false]
	local entry = rated and rated[Ends.Key(map, points, back, waterWalking)] or nil
	if entry then
		Ends.stats.hit = Ends.stats.hit + 1
	end
	return entry
end

-- A spread result as the target list nodeAt (list index -> node number) reads it: its costs by list index and its
-- paths by the same. A stored spread fills it.
---@class SPFEndTargets
---@field cost table<integer, number>
---@field pruned boolean
---@field resume fun(limit?: number): number
---@field path fun(i: integer): number?, table?, integer?

---A stored spread read through a target list, its paths already searched.
---@param entry SPFEndSpread
---@param nodeAt table<integer, integer>
---@return SPFEndTargets
function Ends.EntrySpread(entry, nodeAt)
	local cost = {}
	for i, n in pairs(nodeAt) do
		local k = entry.index[n]
		if k and entry.R.cost[k] then
			cost[i] = entry.R.cost[k]
		end
	end
	return {
		cost = cost,
		pruned = false,
		resume = function()
			return 0
		end,
		path = function(i)
			local k = entry.index[nodeAt[i]]
			if not k then
				return nil
			end
			return entry.R.path(k)
		end,
	}
end

---An end's spread for a batch's connect(): a stored spread, or a new store spread. The spread keeps its R, seeds and
---node index, and the store entry it filled.
---@param store SPFEndStore?
---@param owner string? the journey endpoint the end is ("start", "goal" or nil)
---@param map number
---@param C table
---@param waterWalking? boolean
---@param points table[]
---@param back? boolean
---@param hazards? SPFHazards
---@return table
function Ends.ConnectSpread(store, owner, map, C, waterWalking, points, back, hazards)
	if owner == "start" then
		Ends.KeepStart(store, map, points, waterWalking, hazards)
	end
	local stored = Ends.Get(store, map, points, back, waterWalking, hazards)
	if stored then
		-- The stored seeds name the corridor that made them; this search's pass reads only its own graphs.
		local tile = points[1].tile
		local graph = C.graph(tile.row, tile.col)
		local seeds = {}
		for n, k in pairs(stored.index) do
			if graph and stored.R.cost[k] then
				seeds[#seeds + 1] = { graph, n, stored.R.cost[k], 0 }
			end
		end
		return { R = stored.R, seeds = seeds, index = stored.index, entry = stored }
	end
	local entry = Ends.Spread(store, owner, map, C, waterWalking, points, back, hazards)
	return { R = entry.R, seeds = entry.seeds, index = entry.index, entry = entry }
end

---A far target's spread through its own target list (list index -> node in nodeAt): a stored spread or a new store
---spread under `role`. Its paths are already searched.
---@param store SPFEndStore?
---@param role string?
---@param map number
---@param C table
---@param waterWalking? boolean
---@param points table[]
---@param back? boolean
---@param hazards? SPFHazards
---@param nodeAt table<integer, integer>
---@return SPFEndTargets
function Ends.NodeSpread(store, role, map, C, waterWalking, points, back, hazards, nodeAt)
	if role == "start" then
		Ends.KeepStart(store, map, points, waterWalking, hazards)
	end
	local stored = Ends.Get(store, map, points, back, waterWalking, hazards)
	if stored then
		return Ends.EntrySpread(stored, nodeAt)
	end
	local entry = Ends.Spread(store, role, map, C, waterWalking, points, back, hazards)
	return Ends.EntrySpread(entry, nodeAt)
end

---Drops the previous start's spreads when this is another start, so a journey that moves keeps only its current
---start's.
---@param store SPFEndStore?
---@param map number
---@param points table[]
---@param waterWalking? boolean
---@param hazards? SPFHazards
function Ends.KeepStart(store, map, points, waterWalking, hazards)
	if not store then
		return
	end
	local id = Ends.EndpointId(map, points, waterWalking, hazards)
	if store.startId ~= id then
		for old in pairs(store.start) do
			for _, profile in pairs(store.spreads) do
				profile[old] = nil
			end
		end
		store.start = {}
		store.startId = id
	end
end

---An end's spread in `store`: the stored one, or a new spread kept under `role` ("start", "goal" or nil to price it
---without keeping it). The callers drop a moved start's old spreads first (Ends.KeepStart).
---@param store SPFEndStore?
---@param role string?
---@param map number
---@param C table
---@param waterWalking? boolean
---@param points table[]
---@param back? boolean
---@param hazards? SPFHazards
---@return SPFEndSpread
function Ends.Spread(store, role, map, C, waterWalking, points, back, hazards)
	local key = Ends.Key(map, points, back, waterWalking)
	if store then
		local rated = store.spreads[hazards or false]
		local stored = rated and rated[key]
		if stored then
			Ends.stats.hit = Ends.stats.hit + 1
			return stored
		end
		Ends.stats.miss = Ends.stats.miss + 1
		local R, seeds, index = Ends.spread(map, C, points, back)
		local entry = { R = R, seeds = seeds, index = index, lengths = {} }
		if role then
			rated = rated or {}
			store.spreads[hazards or false] = rated
			rated[key] = entry
			if role == "start" then
				store.start[key] = true
			end
		end
		return entry
	end
	Ends.stats.miss = Ends.stats.miss + 1
	local R, seeds, index = Ends.spread(map, C, points, back)
	return { R = R, seeds = seeds, index = index, lengths = {} }
end

---The walk between `entry`'s target k and its end, measured once and kept.
---@param entry SPFEndSpread
---@param opts table
---@param k integer
---@param points table[]
---@param tile SPFMeshTile
---@param back? boolean
---@return number
function Ends.Length(entry, opts, k, points, tile, back)
	local length = entry.lengths[k]
	if length == nil then
		length = Ends.length(opts, entry.R, k, points, tile, back)
		entry.lengths[k] = length
	end
	return length
end
