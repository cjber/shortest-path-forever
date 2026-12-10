---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- ns.Path's walk contract (Routing/Path.lua) on the walking mesh: Mesh.Find, FindCost and Cancel take Path's
-- arguments and answer as it does. Points run from the start to the goal as given; the cost is real running yards,
-- a swum yard counted as SWIM unless the player walks on water; a hazard profile changes the route chosen, never the
-- cost; points.wet is the drawn yards over water.
---@class SPFMesh
local Mesh = ns.Mesh
local T, MeshSight, W = ns.MeshTile, ns.MeshSight, ns.MeshWalk
local Phase = ns.MeshPhase

local sqrt, abs, huge, floor = math.sqrt, math.abs, math.huge, math.floor
local STEPS, KEY = T.STEPS, Mesh.KEY
-- A swum yard counts as three running ones. Beyond the slower pace (4.7 against 7 yd/s),
-- swimming means climbing out at a bank that may be a cliff, aggro from things that cannot be outrun, and fatigue far
-- from shore. Walking on water is running.
local SWIM = T.SWIM
-- Triangle classes 2 (water) and 3 (ocean) are liquid surfaces, walked on their own floors (docs/nav-format.md).
local WATER = 2

local function dist(a, b)
	local dx, dy = a.x - b.x, a.y - b.y
	return sqrt(dx * dx + dy * dy)
end

-- The stretches of the segment (x0, y0) -> (x1, y1), global steps, from triangle t of `tile`, over one kind of
-- ground: run(s0, s1, wet) with the shares of the segment each covers. The line is one the search walked, so steep
-- ground passes either way. A portal's gap counts with the ground before it. Should the line stop short of its end,
-- the rest counts as dry ground.
local function stretches(tile, t, x0, y0, x1, y1, get, run)
	local from, upTo, wet = 0, 0, nil
	MeshSight.Walk(tile, t, x0, y0, x1, y1, get, function(far, u, s0, s1)
		local w = T.class(far, u) >= WATER
		if wet ~= nil and w ~= wet then
			run(from, s0, wet)
			from = s0
		end
		wet, upTo = w, s1
	end, true)
	if wet ~= nil then
		run(from, upTo, wet)
	end
	if upTo < 1 then
		run(upTo, 1, false)
	end
end

-- opts.rate for a rated search: what a step of triangle t of `tile` at (x, y) (global steps) costs, `swim` on water
-- and times the hazard profile's factor there.
local function rater(map, swim, hz)
	return function(tile, t, x, y)
		return (T.class(tile, t) >= WATER and swim or 1) * (hz and hz.Point(map, x / STEPS, y / STEPS) or 1)
	end
end

-- The walk's cost in running yards and its yards over water, the walk's own points measured over the mesh again
-- (the search's tiles are released by now; these are still cached). A fall counts the link the search charged: its
-- yards in the plane and the time falling at running pace, so no walk costs less than its length in the plane
-- (Path.LowerBound).
local function measure(map, points, swim)
	local function get(row, col)
		local tile = T.Get(map, row, col)
		return tile and T.Prepare(tile) or nil
	end
	local cost, wet = 0, 0
	for i = 2, #points do
		local a, b = points[i - 1], points[i]
		local length = dist(a, b)
		if b.link then
			cost = cost + b.link
		else
			local tile = get(a.row, a.col)
			local triangle = a.departureTriangle or T.Locate(tile, a.X, a.Y, a.z)
			stretches(tile, triangle, a.X, a.Y, b.X, b.Y, get, function(s0, s1, w)
				local yards = (s1 - s0) * length
				cost = cost + (w and swim or 1) * yards
				wet = wet + (w and yards or 0)
			end)
		end
		T.Check()
	end
	return cost, wet
end

-- The terrain over a point at height z: the depth (yd) of the lowest terrain floor above it, nil on the surface, over
-- open ground, or under a floor the client does not call terrain (a bridge, a canopy). A cave's floor has the
-- mountain's terrain above it (MeshTile.IsTerrain, docs/nav-format.md 4.7), which is the cover the walks' underground
-- cue reads (#1015). Runs inside a walk's job, so decoding the point's tile keeps to the frame budget.
local function depth(map, x, y, z)
	local tile = T.Get(map, T.At(x, y))
	if not tile then
		return nil
	end
	T.Prepare(tile)
	local X, Y = x * STEPS, y * STEPS
	local ceiling
	T.Stack(tile, X, Y, function(t)
		-- a walkable ground floor of the client's terrain over the point: a cave's roof, never a cliff face, which is
		-- steep and no floor
		if T.class(tile, t) == 0 and T.IsTerrain(tile, t) then
			local height = T.Height(tile, t, X, Y)
			if height > z and (not ceiling or height < ceiling) then
				ceiling = height
			end
		end
	end)
	return ceiling and ceiling - z or nil
end

-- The share of the segment a to b before it comes under the terrain, when one end is covered and the other is not, by
-- bisection on depth(); nil when both ends are alike. The walks' drawing fades the covered part from this point
-- (#1015).
local function entrance(map, a, b)
	local into = b.depth ~= nil
	if (a.depth ~= nil) == into then
		return nil
	end
	local lo, hi = 0, 1
	for _ = 1, 16 do
		local u = (lo + hi) / 2
		local x, y, z = a.x + (b.x - a.x) * u, a.y + (b.y - a.y) * u, a.z + (b.z - a.z) * u
		if (depth(map, x, y, z) ~= nil) == into then
			hi = u
		else
			lo = u
		end
	end
	return (lo + hi) / 2
end

-- Marks points[first..last] with their depth under the terrain, and each segment among them that crosses the cover
-- with the share of it before the entrance. A rough point and the straight line to it are left unmarked: where a rough
-- stretch goes underground is known once it is refined, and its tiles are not decoded until then.
local function annotate(map, points, first, last)
	local outer = Phase.Enter("measure")
	for i = first, last do
		local p = points[i]
		if not p.rough and p.z then
			p.depth = depth(map, p.x, p.y, p.z)
		end
		T.Check()
	end
	for i = first + 1, last do
		local a, b = points[i - 1], points[i]
		if not (a.rough or b.rough) and a.z and b.z then
			a.depthCut = entrance(map, a, b)
		end
	end
	Phase.Enter(outer)
	return points
end

-- A walk's answer (Mesh.Walk's, measured) as Path.Find gives it: points { map, x, y, z, fall } from `from` to `to`
-- with points.wet, and the cost, an end off the mesh adding its straight line to the mesh.
local function answer(map, from, to, w, snapGoal)
	local cost = w.cost
	local points = {}
	if w.startOff then
		points[1] = { map = map, x = from.x, y = from.y, z = from.z }
	end
	for _, p in ipairs(w.points) do
		points[#points + 1] =
			{ map = map, x = p.x, y = p.y, z = p.z, fall = p.fall, rough = p.rough, triangle = p.triangle }
	end
	if w.startOff then
		cost = cost + dist(from, points[2])
	else
		points[1].x, points[1].y = from.x, from.y
	end
	local last = points[#points]
	if w.goalOff and not snapGoal then
		cost = cost + dist(last, to)
		points[#points + 1] = { map = map, x = to.x, y = to.y, z = to.z }
	elseif not w.goalOff then
		last.x, last.y = to.x, to.y
	end
	points.wet = w.wet
	return points, cost
end

-- A walk's search options: the swim rate unless waterWalking, the hazard profile's rates, and measure.
local function optsFor(map, waterWalking, hazards)
	local swim = waterWalking and 1 or SWIM
	local opts = {
		measure = function(points)
			local outer = Phase.Enter("measure")
			local cost, wet = measure(map, points, swim)
			Phase.Enter(outer)
			return cost, wet
		end,
	}
	if swim ~= 1 or hazards then
		opts.rate, opts.hazards, opts.swim = rater(map, swim, hazards), hazards, swim ~= 1
	end
	return opts
end

-- The long-range layer's walk for each pair of ends a batch priced over it, by hazard profile and swimming: its
-- entrances in walking order and the yards between the first and the last, steps. Mesh.Find draws the walk's ends in
-- full and the stretch between them along those entrances, the walk the price was found for. A profile's routes go
-- with it.
local routes = setmetatable({}, { __mode = "k" })
local NO_HAZARDS, ROUTES_KEPT = {}, 256

---@return SPFLayerRoutes
local function routesOf(hazards, waterWalking)
	local byProfile = routes[hazards or NO_HAZARDS]
	if not byProfile then
		byProfile = { [true] = { n = 0 }, [false] = { n = 0 } }
		routes[hazards or NO_HAZARDS] = byProfile
	end
	return byProfile[waterWalking == true]
end

local function routeKey(map, a, b)
	return string.format("%d:%.17g:%.17g:%.17g:%.17g", map, a.x, a.y, b.x, b.y)
end

-- The long-range layer's route between two ends, by hazard profile and swimming mode. nil when no batch kept one.
function Mesh.LayerRoute(map, from, to, waterWalking, hazards)
	return routesOf(hazards, waterWalking)[routeKey(map, from, to)]
end

-- Entrance e of layer data d as a point { x, y, z } in yards on the triangle it names: its gate-graph node's place on
-- its tile, inside Mesh.Begin.
local function entrancePoint(map, d, e)
	local id = d.node[e]
	local key = floor(id / KEY)
	local tile = Mesh.Use(floor(key / T.ROW), key % T.ROW)
	local q = tile and W.node(map, tile, id % KEY)
	return q
		and tile
		and {
			map = map,
			x = q.x / STEPS,
			y = q.y / STEPS,
			z = q.z,
			triangle = { row = tile.row, col = tile.col, t = q.t },
		}
end

-- The walk along a layer route: from `from` in full to its first entrance and from its last entrance in full to `to`,
-- the stretches between its entrances drawn rough, as Mesh.Walk answers with cost and wet; nil when an end leg holds
-- no walk. A rough stretch ends at a point marked `rough`, the squares its walk lies in, which Mesh.Refine walks in
-- full. The cost is the layer's price, which the rough stretches' walks are the walk of.
local function layerWalk(map, from, to, route, opts)
	local d, chain, through = route.data, route.chain, {}
	Mesh.Begin(map, { falls = true })
	for i, e in ipairs(chain) do
		through[i] = entrancePoint(map, d, e)
	end
	Mesh.Release()
	if #through < #chain then
		return nil
	end
	for i = 2, #through do
		through[i].rough = { d.sq[chain[i - 1]], d.sq[chain[i]] }
	end
	local a = W.walk(map, from, through[1], opts)
	local b = a and W.walk(map, through[#through], to, opts)
	if not (a and b) then
		return nil
	end
	a.cost, a.wet = opts.measure(a.points)
	b.cost, b.wet = opts.measure(b.points)
	local points = a.points
	for i = 2, #through - 1 do
		points[#points + 1] = through[i]
	end
	b.points[1].rough = through[#through].rough
	for i = #through > 1 and 1 or 2, #b.points do
		points[#points + 1] = b.points[i]
	end
	return {
		points = points,
		cost = a.cost + route.middle / STEPS + b.cost,
		wet = a.wet + b.wet,
		startOff = a.startOff,
		goalOff = b.goalOff,
	}
end

-- The walk from `from` to `to` as Path.Find answers it: callback(points, cost) or callback(nil, reason).
local function search(map, from, to, waterWalking, hazards, snapGoal, callback)
	local opts, route
	if hazards and hazards.ConnectorWalk(from, to) then
		opts = optsFor(map, waterWalking, nil)
	else
		opts = optsFor(map, waterWalking, hazards)
		route = routesOf(hazards, waterWalking)[routeKey(map, from, to)]
	end
	-- The answer is built and marked inside the job, where its tile decodes keep to the frame budget.
	return Mesh.Queue(callback, function()
		local w = route and layerWalk(map, from, to, route, opts)
		if not w then
			local reason
			w, reason = W.walk(map, from, to, opts)
			if not w then
				return { nil, reason }
			end
			w.cost, w.wet = opts.measure(w.points)
		end
		local points, cost = answer(map, from, to, w, snapGoal)
		return { annotate(map, points, 1, #points), cost }
	end, function(found)
		callback(found[1], found[2])
	end)
end

-- A job that answers "nodata" for a map with no mesh, on a later frame as every answer comes.
local function noData(callback)
	local job
	job = Mesh.Queue(callback, function() end, function()
		callback(nil, "nodata", job)
	end)
	return job
end

---Path.Find on the mesh: callback(points, cost, job) with points { map, x, y, z } from `from` to `to` (a landing keeps
---`fall` and `damage`, the share of maximum health it costs), cost in running yards with each swum yard counted as
---SWIM unless waterWalking, and points.wet the yards over water; or callback(nil, reason, job), reason "nodata" (the
---map has no mesh), "offmesh", "unreachable" or "error". With snapGoal a goal off the mesh ends the walk where the
---mesh nearest it is. A hazard profile changes the route, not the cost; one the profile calls a connector walk is
---walked without it.
function Mesh.Find(map, from, to, callback, waterWalking, hazards, snapGoal)
	if not Mesh.Has(map) then
		return noData(callback)
	end
	local job
	job = search(map, from, to, waterWalking, hazards, snapGoal, function(points, cost)
		callback(points, cost, job)
	end)
	job.draw, job.kind = true, "find"
	return job
end

---Walks the next square of a walk Mesh.Find answered with rough stretches (each ended by a point marked `rough`, the
---squares it lies in, and drawn straight from the point before it): callback(points, nil, job), the same walk walked
---in full across the square ahead, or callback(nil, reason, job). The walk is searched on to the far side of the
---square after it, inside the squares on the way, and kept only to where it enters that square, so no entrance pins
---where it crosses a seam; the last square is walked to the end of the rough stretches. A stretch the squares hold
---no walk for is searched without them.
---@param map number
---@param points SPFWalkPoints
---@param callback fun(points: SPFWalkPoints?, reason: string?, job: SPFPathJob)
---@param waterWalking? boolean
---@param hazards? SPFHazards
function Mesh.Refine(map, points, callback, waterWalking, hazards)
	local at, last
	for i = 2, #points do
		if points[i].rough then
			at = at or i
			last = i
		end
	end
	assert(at, "no rough stretch to refine")
	-- here, the square the walk is in (a seam crossing's far one); ahead, the square after it, whose far side the
	-- search reaches (the stretch inside it, or the last rough point when it is the walk's last square).
	local here, ahead, to = points[at].rough[2], nil, at
	for i = at, last do
		local r = points[i].rough[2]
		if r ~= here then
			ahead = ahead or r
			if r ~= ahead then
				break
			end
		end
		to = i
	end
	local a, b, opts = points[at - 1], points[to], optsFor(map, waterWalking, hazards)
	local job
	job = Mesh.Queue(function(_, reason)
		callback(nil, reason, job)
	end, function()
		opts.inside = {}
		for i = at, to do
			for _, s in ipairs(points[i].rough) do
				for row, col in ns.MeshCoarse.Tiles(s) do
					opts.inside[row * T.ROW + col] = true
				end
			end
		end
		local w, reason = W.walk(map, a, b, opts)
		if not w then
			return { nil, reason }
		end
		-- The cut is the middle of the walk's first straight line inside the square ahead, not one of its turns: a turn
		-- sits on a tile's or polygon's border, where the next search could not place its start.
		local cut, kept = #w.points, {}
		if ahead and to < last then
			for i = 2, #w.points - 2 do
				local p, q = w.points[i], w.points[i + 1]
				if ns.MeshCoarse.Square(T.At(p.x, p.y)) == ahead and not (q.fall or q.link) then
					cut = i + 1
					kept[cut] = {
						x = (p.x + q.x) / 2,
						y = (p.y + q.y) / 2,
						z = p.z and q.z and (p.z + q.z) / 2,
						X = (p.X + q.X) / 2,
						Y = (p.Y + q.Y) / 2,
					}
					break
				end
			end
		end
		for i = 1, cut - (kept[cut] and 1 or 0) do
			kept[i] = w.points[i]
		end
		local _, wet = opts.measure(kept)
		local out = {}
		for i = 1, at - 1 do
			out[i] = points[i]
		end
		for i = 2, #kept - 1 do
			local p = kept[i]
			out[#out + 1] = { map = map, x = p.x, y = p.y, z = p.z, fall = p.fall }
		end
		local tail = kept[#kept]
		if cut < #w.points then
			-- Cut where it enters the square ahead: the rough stretch from here to that square's far side stays.
			out[#out + 1] = { map = map, x = tail.x, y = tail.y, z = tail.z, fall = tail.fall }
			out[#out + 1] = points[to]
		else
			out[#out + 1] = { map = map, x = b.x, y = b.y, z = b.z, fall = tail.fall }
		end
		-- the walked stretch and the segments joining it to the walk before and after it
		local walked = #out + 1
		for i = to + 1, #points do
			out[#out + 1] = points[i]
		end
		out.wet = (points.wet or 0) + wet
		return { annotate(map, out, at - 1, math.min(walked, #out)) }
	end, function(found)
		callback(found[1], found[2], job)
	end)
	job.draw, job.kind, job.phase = true, "refine", "refine"
	return job
end

---Path.FindCost on the mesh: callback(cost, reason, job), cost as Mesh.Find's or nil with the reason. Ends in squares
---apart are priced over the long-range layer, as a one-target Mesh.FindMany.
---@param connectors? SPFConnectorCache
function Mesh.FindCost(map, from, to, callback, waterWalking, hazards, connectors)
	if not Mesh.Has(map) then
		return noData(callback)
	end
	local Coarse = ns.MeshCoarse
	if Coarse.Has(map) and not (hazards and hazards.ConnectorWalk(from, to)) then
		local square = function(p)
			return Coarse.Square(T.At(p.x, p.y))
		end
		if not Coarse.Touching(square(from), square(to)) then
			local batch
			batch = Mesh.FindMany(map, from, { to }, waterWalking, false, hazards, function(_, cost, reason)
				callback(cost or nil, reason, batch.job)
			end, function()
				return false
			end, connectors)
			return batch.job
		end
	end
	local job
	job = search(map, from, to, waterWalking, hazards, nil, function(points, cost)
		callback(points and cost, not points and cost or nil, job)
	end)
	job.kind = "cost"
	return job
end

-- Batches -----------------------------------------------------------------------------------------------------------

-- One walk alone, measured: its cost as Mesh.FindCost gives it, or false and the reason.
local function single(map, a, b, waterWalking, hazards, localMiss)
	if hazards and hazards.ConnectorWalk(a, b) then
		hazards = nil
	end
	local opts = optsFor(map, waterWalking, hazards)
	opts.localMiss = localMiss
	local w, reason = W.walk(map, a, b, opts)
	if not w then
		return false, reason
	end
	w.cost, w.wet = opts.measure(w.points)
	local _, cost = answer(map, a, b, w)
	return cost
end

-- tile's nodes as a spread's targets: the list, and the node of each list place.
local function nodeTargets(map, tile)
	local list, nodeAt = {}, {}
	for n, p in pairs(W.tileNodes(map, tile) or {}) do
		if p then
			list[#list + 1] = { tile = tile, t = p.t, x = p.x, y = p.y, z = p.z }
			nodeAt[#list] = n
		end
	end
	return list, nodeAt
end

---Walk costs from `from` to every one of `targets` (each target's to `from` when reverse) in one sliced job:
---settle(i, cost, reason) as each is known, cost the running yards Mesh.FindCost gives or false with reason "offmesh"
---or "unreachable"; settle(nil, nil, "error") when the search fails. A target in a tile touching from's, or one the
---hazard profile calls a connector walk, is walked alone. The rest share one search of the gate graph, Dijkstra from
---from's tile nodes: a target settles once its cheapest node's cost plus its own tile's search on to it is no more than
---every bound still open, so no unsettled node is on a cheaper walk, and its walk is drawn and measured as a single
---walk's is; a far target's settle adds a fourth value, the yards (hazards charged) every target still open costs at
---least. A target in a square not touching from's is priced over the long-range layer (Routing/MeshCoarse.lua)
---instead: from's walks to its own square's entrances, the layer's ways, then the target's walks from its square's
---entrances, baked for a fixed place and searched in its square's tiles for any other. Each way is a real walk, so the
---cost is a walk's length, which the walk later drawn for a chosen leg measures exactly; a target the layer does not
---reach is walked alone. halt() is asked as the search runs; once it says stop the job ends,
---and batch.resume() queues the rest.
---Returns the batch, batch.job its queued job.
---@param connectors? SPFConnectorCache
function Mesh.FindMany(map, from, targets, waterWalking, reverse, hazards, settle, halt, connectors)
	local opts = optsFor(map, waterWalking, hazards)
	opts.falls = true
	local stats = { searches = 0, expanded = 0, middle = 0, runDrawn = 0 }
	local function ends(target)
		if reverse then
			return target, from
		end
		return from, target
	end
	local src, singles, far, nextSingle
	local connectorGroups, groupFor = {}, {}
	local C, st, srcR, srcIndex, want, starts
	-- the long-range layer: its targets, map data (decoded inside the job, so a first decode is sliced), search and
	-- the entrances its targets wait on
	local Coarse = ns.MeshCoarse
	local layer, layerData, lwant = {}, nil, {}
	local lst ---@type SPFCoarseSearch
	local begun, left, layerLeft, pops, backPops
	-- the batch's own point and every target placed; those near it, or connector walks, go alone
	local function setup()
		layerData = Coarse.Get(map)
		Mesh.Begin(map, { falls = true })
		src = W.place(map, from)
		Mesh.Release()
		singles, far, nextSingle = {}, {}, 1
		local s0 = src and Coarse.Square(src[1].tile.row, src[1].tile.col)
		for i, target in ipairs(targets) do
			local a, b = ends(target)
			local connector = hazards and hazards.ConnectorWalk(a, b)
			-- a baked place in a square apart from the batch's goes to the layer, which needs no tile of it
			local place = src and not connector and layerData and Coarse.PlaceOf(layerData, target)
			if place and not Coarse.Touching(s0, place.square) then
				layer[#layer + 1] = { i = i, place = place, target = target }
			else
				Mesh.Begin(map, { falls = true })
				local placed = src and W.place(map, target)
				Mesh.Release()
				if not placed then
					settle(i, false, "offmesh")
				else
					---@cast src -nil
					local tile, home = placed[1].tile, src[1].tile
					local near = abs(tile.row - home.row) <= 1 and abs(tile.col - home.col) <= 1
					if connector or near then
						singles[#singles + 1] = i
						if connector and near and not reverse then
							local group = connectorGroups[tile.key] or { count = 0, goals = {} }
							group.count, group.goals[i] = group.count + 1, placed
							connectorGroups[tile.key], groupFor[i] = group, group
						end
					elseif layerData and not Coarse.Touching(s0, Coarse.Square(tile.row, tile.col)) then
						layer[#layer + 1] = { i = i, target = target, ends = placed, tile = tile }
					else
						far[#far + 1] = { i = i, ends = placed, tile = tile }
					end
				end
			end
		end
	end
	-- Spread R's walk between its points `ends` and node k of `tile` measured, in steps, the off-mesh stretch to the
	-- point not counted; `back` when R ran backwards, a walk from the node to the points.
	local function spreadLength(R, k, points, tile, back)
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
	-- The entrances of square s a search of its tiles from seeds { graph, node, cost, length } reaches, backwards when
	-- `back`: for each, e, the seed state its walk starts from, the cost and the length.
	local function entrances(s, seeds, back)
		local inside = {}
		for row, col in Coarse.Tiles(s) do
			inside[row * T.ROW + col] = true
		end
		local p = C.pass(seeds, nil, nil, back, inside)
		p.run()
		local d = layerData --[[@as table]]
		local e, last = (d.first[s] or 1) - 1, d.last[s] or 0
		return function()
			while e < last do
				e = e + 1
				local id = d.node[e]
				if p.done[id] then
					local root = id
					while p.parent[root] do
						root = p.parent[root]
					end
					return e, root, p.done[id], p.real[id]
				end
			end
		end
	end
	-- Connect placed endpoints to their square by the gate graph. Retain only the entrance rows for
	-- later probes of the same floor, direction and rating. If the gate graph is needed for drawing,
	-- its full endpoint spread remains local to this batch.
	local sourceSeeds
	local function endSpread(points, back)
		local tile = points[1].tile
		local graph = C.graph(tile.row, tile.col)
		local list, nodeAt = nodeTargets(map, tile)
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
	local function sourceSpread()
		if not srcR then
			srcR, sourceSeeds, srcIndex = endSpread(src, reverse)
		end
		return srcR, sourceSeeds, srcIndex
	end
	local function connect(points, back, isSource)
		local rated, key
		if connectors and connectors.rows then
			-- A profile can be replaced, even when its options look the same. Only its exact identity
			-- and the ordered placed floors identify the rated search.
			local rating = hazards or false
			rated = connectors.rows[rating]
			if not rated then
				rated = {}
				connectors.rows[rating] = rated
			end
			local parts = { map, back and 1 or 0, waterWalking and 1 or 0 }
			for _, p in ipairs(points) do
				parts[#parts + 1] = string.format("%d/%d/%.17g/%.17g/%.17g", p.tile.key, p.t, p.x, p.y, p.z)
			end
			key = table.concat(parts, ":")
			if rated[key] then
				return rated[key]
			end
		end
		local R, seeds, index
		if isSource then
			R, seeds, index = sourceSpread()
		else
			R, seeds, index = endSpread(points, back)
		end
		local tile = points[1].tile
		local costs, walks, lengths = {}, {}, {}
		for e, root, c, r in entrances(Coarse.Square(tile.row, tile.col), seeds, back) do
			local k = index[root % KEY]
			if lengths[k] == nil then
				lengths[k] = spreadLength(R, k, points, tile, back)
			end
			costs[e], walks[e] = c, lengths[k] + r
		end
		local rows = { costs = costs, walks = walks }
		if rated then
			rated[key] = rows
		end
		return rows
	end
	-- The layer's search, seeded at the entrances of the batch's square with the gate-graph walks to them that keep to
	-- its tiles; each layer target waits on its square's entrances. With none of them reached the layer has nothing to
	-- start from, and its targets join the gate-graph search.
	local function startLayer()
		local d = layerData --[[@as table]]
		local entries = connect(src, reverse, true)
		local lseeds, lengths = entries.costs, entries.walks
		local any = next(lseeds) ~= nil
		local kept = {}
		for _, f in ipairs(layer) do
			if not f.place and any then
				f.entrances = connect(f.ends, not reverse)
			end
			if any and (f.place or next(f.entrances.costs)) then
				kept[#kept + 1] = f
			else
				if not f.ends then
					Mesh.Begin(map, { falls = true })
					f.ends = W.place(map, f.target)
					Mesh.Release()
					f.tile = f.ends[1].tile
				end
				far[#far + 1] = { i = f.i, ends = f.ends, tile = f.tile }
			end
		end
		layer = kept
		if not layer[1] then
			return
		end
		for _, f in ipairs(layer) do
			local place, x, y = f.place, f.target.x, f.target.y
			if place then
				-- a forward walk ends entrance to place, a reverse one starts place to entrance
				for e, c in pairs(reverse and place.to or place.from) do
					local factor = hazards and hazards.Segment(map, d.ex[e] / STEPS, d.ey[e] / STEPS, x, y) or 1
					lwant[e] = lwant[e] or {}
					lwant[e][#lwant[e] + 1] = { f, factor * c, c }
				end
			else
				for e, c in pairs(f.entrances.costs) do
					lwant[e] = lwant[e] or {}
					lwant[e][#lwant[e] + 1] = { f, c, f.entrances.walks[e] }
				end
			end
		end
		-- The one-target price still falls back to an exact walk when the coarse graph cannot connect its ends.
		if #targets == 1 and not Coarse.Connected(d, lseeds, lwant) then
			lseeds = {}
		end
		if reverse and next(lseeds) then
			Coarse.Reverse(d)
		end
		lst = Coarse.Search(map, d, lseeds, lengths, hazards, reverse)
		lst.halt = halt
	end
	-- A layer target's route, kept for Mesh.Find to draw it along.
	local function remember(f)
		local kept, chain, e = routesOf(hazards, waterWalking), {}, f.via
		local data = assert(layerData, "a layer target needs its layer data")
		while e do
			chain[#chain + 1] = e
			e = lst.parent[e]
		end
		local seed = chain[#chain]
		-- the search's parents run back to the batch's square; walking order starts at the walk's start
		if not reverse then
			for k = 1, #chain / 2 do
				chain[k], chain[#chain + 1 - k] = chain[#chain + 1 - k], chain[k]
			end
		end
		if kept.n >= ROUTES_KEPT then
			kept = { n = 0 }
			routes[hazards or NO_HAZARDS][waterWalking == true] = kept
		end
		local a, b = ends(f.target)
		kept[routeKey(map, a, b)] = { data = data, chain = chain, middle = lst.real[f.via] - lst.real[seed] }
		kept.n = kept.n + 1
	end
	-- the gate-graph search from the batch's tile, and each far target's search of its own tile on to it
	local function start()
		C = W.corridor(map, opts, stats)
		if layer[1] then
			startLayer()
		end
		if not far[1] then
			srcR, sourceSeeds, srcIndex = nil, nil, nil
			return
		end
		local _, seeded = sourceSpread()
		sourceSeeds = nil
		local seeds = {}
		for k, seed in ipairs(seeded) do
			seeds[k] = { seed[1], seed[2], seed[3] }
		end
		st = C.pass(seeds, nil, nil, reverse)
		-- each far target searched from its point to its tile's nodes, those nodes wanted, and a reverse search from them
		-- toward the batch's tile: run out with no start node settled, it proves there is no walk (an enclosed target, a
		-- mesa top, runs out within its own size, where the batch's search would settle the continent)
		want, starts = {}, {}
		for _, sd in ipairs(seeds) do
			starts[sd[1].key * KEY + sd[2]] = true
		end
		for _, f in ipairs(far) do
			local key = f.tile.key
			local g = C.graph(f.tile.row, f.tile.col)
			local flist, fNodeAt = nodeTargets(map, f.tile)
			f.R = C.endSpread({ [key] = true }, f.ends, flist, { reverse = not reverse })
			f.back, f.pops = C.pass({}, src[1].x, src[1].y, not reverse), 0
			for k, n in pairs(fNodeAt) do
				if g and f.R.cost[k] then
					local id = key * KEY + n
					want[id] = want[id] or {}
					want[id][#want[id] + 1] = { f, k }
					f.back.seed(g, n, f.R.cost[k])
				end
			end
		end
	end
	-- far target f's walk through the gate graph to its cheapest node, measured
	local function draw(f)
		local order, how, viaFall, crossX, crossY = {}, {}, {}, {}, {}
		local id = f.id
		while id do
			order[#order + 1] = id
			id = st.parent[id]
		end
		-- the search's parents run back to the batch's tile; walking order starts at the walk's start
		if not reverse then
			for k = 1, #order / 2 do
				order[k], order[#order + 1 - k] = order[#order + 1 - k], order[k]
			end
		end
		for k = 2, #order do
			-- a forward search keeps how a node is reached on the node, a reverse one on the node it leaves
			local o = reverse and order[k - 1] or order[k]
			how[k], viaFall[k], crossX[k], crossY[k] = st.how[o], st.viaFall[o], st.crossX[o], st.crossY[o]
		end
		local first, last
		local line = {}
		if reverse then
			local _, path, root = f.R.path(f.k)
			W.addPath(line, path, f.tile)
			W.pin(line[1], f.ends[root])
			W.middleLine(line, map, C, opts, stats, order, how, viaFall, crossX, crossY)
			_, path, root = srcR.path(srcIndex[order[#order] % KEY])
			W.addReversed(line, path, src[1].tile)
			W.pin(line[#line], src[root])
			first, last = f.ends, src
		else
			local _, path, root = srcR.path(srcIndex[order[1] % KEY])
			W.addPath(line, path, src[1].tile)
			W.pin(line[1], src[root])
			W.middleLine(line, map, C, opts, stats, order, how, viaFall, crossX, crossY)
			_, path, root = f.R.path(f.k)
			W.addReversed(line, path, f.tile)
			W.pin(line[#line], f.ends[root])
			first, last = src, f.ends
		end
		local w = { points = W.finish(line), startOff = first[1].off, goalOff = last[1].off }
		w.cost, w.wet = opts.measure(w.points)
		local a, b = ends(targets[f.i])
		local _, cost = answer(map, a, b, w)
		return cost
	end
	-- What every far target still open costs at least, in yards as the search charges them: the least open bound and
	-- each open target's cheapest walk found so far, since its walk passes an open node or is that walk.
	local function bound(top)
		local b = top or huge
		for _, f in ipairs(far) do
			if not f.settled and f.U and f.U < b then
				b = f.U
			end
		end
		return b / STEPS
	end
	local function go()
		if not singles then
			setup()
		end
		while nextSingle <= #singles do
			if halt() then
				return
			end
			local i = singles[nextSingle]
			nextSingle = nextSingle + 1
			local a, b = ends(targets[i])
			local group = groupFor[i]
			local localMiss
			if group and group.count > 1 then
				if not group.misses then
					group.misses = W.localMisses(map, src, group.goals, optsFor(map, waterWalking, nil).rate)
				end
				localMiss = group.misses[i]
			end
			settle(i, single(map, a, b, waterWalking, hazards, localMiss))
		end
		if not far[1] and not layer[1] then
			return
		end
		if not begun then
			begun = true
			start()
			left, layerLeft, pops, backPops = #far, #layer, 0, 0
		end
		while left > 0 do
			-- the batch's search runs to the next wanted node; the far targets' reverse searches between them take no more
			-- steps than it has, each turn going to the one with the fewest
			local r
			while st.top() and left > 0 do
				local id = st.pop()
				pops = pops + 1
				if id and want[id] then
					r = id
					break
				end
				while backPops < pops do
					local p
					for _, f in ipairs(far) do
						if f.back and (not p or f.pops < p.pops) then
							p = f
						end
					end
					if not p then
						break
					end
					local back = p.back --[[@as SPFGatePass]]
					-- a target that reaches no node of its tile starts with nothing open: no walk, as when it runs out
					local b = back.top() and back.pop()
					p.pops, backPops = p.pops + 1, backPops + 1
					if b and starts[b] then
						p.back = false
					elseif not back.top() then
						p.back, p.settled, left = false, true, left - 1
						settle(p.i, false, "unreachable", bound(st.top()))
					end
				end
				if halt() then
					return
				end
			end
			if left == 0 then
				break
			end
			for _, fk in ipairs(r and want[r] or {}) do
				local f, k = fk[1], fk[2]
				local c = st.done[r] + f.R.cost[k]
				if not f.U or c < f.U then
					f.U, f.id, f.k, f.back = c, r, k, false
				end
			end
			-- a settled cost plus the target tile's search is a walk; once the least open bound reaches it, none cheaper
			local top = st.top()
			for _, f in ipairs(far) do
				if not f.settled and (not r or f.U and (not top or f.U <= top)) then
					f.settled, f.back, left = true, false, left - 1
					if f.U then
						local cost = draw(f)
						settle(f.i, cost, nil, bound(top))
					else
						settle(f.i, false, "unreachable", bound(top))
					end
					if halt() then
						return
					end
				end
			end
		end
		while layerLeft > 0 do
			local r = lst.run(lwant, true)
			if r == "halt" then
				return
			end
			for _, wc in ipairs(r and lwant[r] or {}) do
				local f = wc[1]
				local c = lst.done[r] + wc[2]
				if not f.U or c < f.U then
					f.U, f.length, f.via = c, lst.real[r] + wc[3], r
				end
			end
			local top = lst.top()
			for _, f in ipairs(layer) do
				if not f.settled and (not r or f.U and (not top or f.U <= top)) then
					f.settled, layerLeft = true, layerLeft - 1
					if f.U then
						remember(f)
						local b = top or huge
						for _, g in ipairs(layer) do
							if not g.settled and g.U and g.U < b then
								b = g.U
							end
						end
						settle(f.i, f.length / STEPS, nil, b / STEPS)
					else
						local a, b = ends(f.target)
						settle(f.i, single(map, a, b, waterWalking, hazards))
					end
					if halt() then
						return
					end
				end
			end
		end
	end
	local batch = {}
	function batch.resume()
		batch.job = Mesh.Queue(function()
			settle(nil, nil, "error")
		end, go)
		batch.job.kind, batch.job.phase = "many", "far search"
		return batch.job
	end
	batch.resume()
	return batch
end
