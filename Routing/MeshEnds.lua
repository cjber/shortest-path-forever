---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- The spread from a placed end to the gate-graph nodes of its own tile. The walking mesh's batches
-- (Routing/MeshPath.lua) and the fixed places' baked rows (Mesh.EndGates, Data/PlaceGates.lua) both go through here, so
-- a place costs what a batch's end search costs.
---@class SPFMeshEnds
local Ends = {}
ns.MeshEnds = Ends
local Mesh, T, W, Phase = ns.Mesh, ns.MeshTile, ns.MeshWalk, ns.MeshPhase
local STEPS = T.STEPS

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

---The gate-graph nodes of `place`'s own tile that an end spread reaches, each with its walk's cost and length in steps:
---rows[node] = { cost, length }, the place to the node or, with `back`, the node to the place, priced as a batch's end
---is under waterWalking and hazards. A node the spread does not reach has no entry. nil when `map` has no mesh or the
---place stands off it. The bake records these rows in Data/PlaceGates.lua.
---@param map number
---@param place SPFPoint
---@param optsFor fun(map: number, waterWalking?: boolean, hazards?: SPFHazards): table
---@param waterWalking? boolean
---@param hazards? SPFHazards
---@param back? boolean
---@return table<integer, number[]>?
function Ends.EndGates(map, place, optsFor, waterWalking, hazards, back)
	if not Mesh.Has(map) then
		return nil
	end
	local opts = optsFor(map, waterWalking, hazards)
	opts.falls = true
	Mesh.Begin(map, { falls = true })
	local ends = W.place(map, place)
	Mesh.Release()
	if not ends then
		return nil
	end
	local stats = { searches = 0, expanded = 0, middle = 0, runDrawn = 0 }
	local C = W.corridor(map, opts, stats)
	local R, seeds, index = Ends.spread(map, C, ends, back)
	local tile = ends[1].tile
	local rows = {}
	for _, seed in ipairs(seeds) do
		local n = seed[2]
		rows[n] = { seed[3], Ends.length(opts, R, index[n], ends, tile, back) }
	end
	return rows
end
