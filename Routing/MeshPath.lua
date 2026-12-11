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

local sqrt, floor = math.sqrt, math.floor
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

-- The floor is part of a pair's identity: a place and a click at the same ground can stand on different floors.
local function routePoint(p)
	local z = p.z and string.format("%.17g", p.z) or ""
	local band = p.band and string.format("%.17g:%.17g", p.band.lo, p.band.hi) or ""
	return string.format("%.17g:%.17g:%s:%s", p.x, p.y, z, band)
end

local function routeKey(map, a, b)
	return string.format("%d:%s>%s", map, routePoint(a), routePoint(b))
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
---@param store SPFEndStore?
---@param role string? the journey endpoint the walk starts from
function Mesh.FindCost(map, from, to, callback, waterWalking, hazards, store, role)
	if not Mesh.Has(map) then
		return noData(callback)
	end
	local Coarse = ns.MeshCoarse
	if Coarse.Has(map) and not (hazards and hazards.ConnectorWalk(from, to)) then
		local square = function(p)
			return Coarse.Square(T.At(p.x, p.y))
		end
		if not Coarse.Touching(square(from), square(to)) then
			local targetRole = to.kind == "goal" and "goal" or to.kind == "start" and "start" or nil
			local batch
			batch = Mesh.FindMany(map, from, { to }, waterWalking, false, hazards, function(_, cost, reason)
				callback(cost or nil, reason, batch.job)
			end, function()
				return false
			end, store, role, targetRole)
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

-- An end's spread to the gate-graph nodes of its tile and the walk lengths back from each node are shared through the
-- journey's store (Routing/MeshEnds.lua), so a batch and a single walk that draws the leg price an end the same way.

-- The layer route cache's identity, so a spec can check the floor is part of it: a place and a click at the same
-- ground on different floors must never share a coarse route.
Mesh.RouteKey = routeKey

-- The endpoint batch (Routing/MeshBatch.lua) prices with the same walk, options and route store the single walks do.
Mesh.WalkOpts, Mesh.WalkAnswer, Mesh.WalkSingle = optsFor, answer, single
Mesh.WalkRoutes, Mesh.WalkRouteKey, Mesh.WalkRouteStore = routesOf, routeKey, routes
Mesh.NoHazards, Mesh.RoutesKept = NO_HAZARDS, ROUTES_KEPT
