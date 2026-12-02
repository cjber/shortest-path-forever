---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- ns.Path's walk contract (Routing/Path.lua) on the walking mesh: Mesh.Find, FindCost and Cancel take Path's
-- arguments and answer as it does. Points run from the start to the goal as given; the cost is real running yards,
-- a swum yard counted as SWIM unless the player walks on water; a hazard profile changes the route chosen, never the
-- cost; points.wet is the drawn yards over water.
local Mesh, T, MeshSight = ns.Mesh, ns.MeshTile, ns.MeshSight

local floor, sqrt = math.floor, math.sqrt
local STEPS, TILE = T.STEPS, T.TILE
-- A swum yard counts as three running ones. Beyond the slower pace (4.7 against 7 yd/s),
-- swimming means climbing out at a bank that may be a cliff, aggro from things that cannot be outrun, and fatigue far
-- from shore. Walking on water is running.
local SWIM = 3.0
-- Triangle classes 2 (water) and 3 (ocean) are liquid surfaces, walked on their own floors (docs/nav-format.md).
local WATER = 2

local function dist(a, b)
	return sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2)
end

-- The stretches of the segment (x0, y0) -> (x1, y1), global steps, from triangle t of `tile`, over one kind of
-- ground: run(s0, s1, wet) with the shares of the segment each covers. The line is one the search walked, so steep
-- ground passes either way. A portal's gap counts with the ground before it. Where the line grazes a corner whose side
-- rounds to the wall, the walk stops short; the rest counts as dry ground.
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

-- opts.cost and opts.plain for a weighted search. cost: the steps from (x, y) in triangle t of `tile` back to the root
-- at (ox, oy), each swum stretch times `swim`, and each stretch times the hazard profile's mean factor along it where
-- the profile charges anything. plain: whether ground of triangle t's class inside a box (global steps) costs its
-- length, being neither swum nor charged.
local function weigher(map, swim, hz)
	local function plain(tile, t, x0, y0, x1, y1)
		return (swim == 1 or T.class(tile, t) < WATER)
			and not (hz and hz.Charged(map, x0 / STEPS, y0 / STEPS, x1 / STEPS, y1 / STEPS))
	end
	return function(tile, t, x, y, ox, oy, use)
		local dx, dy = ox - x, oy - y
		local length = sqrt(dx * dx + dy * dy)
		local total = 0
		stretches(tile, t, x, y, ox, oy, use, function(s0, s1, wet)
			local factor = wet and swim or 1
			if hz then
				local ax, ay = (x + s0 * dx) / STEPS, (y + s0 * dy) / STEPS
				local bx, by = (x + s1 * dx) / STEPS, (y + s1 * dy) / STEPS
				if hz.Charged(map, math.min(ax, bx), math.min(ay, by), math.max(ax, bx), math.max(ay, by)) then
					factor = factor * hz.Segment(map, ax, ay, bx, by)
				end
			end
			total = total + (s1 - s0) * length * factor
		end)
		return total
	end,
		plain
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
		if b.fall then
			cost = cost + b.link
		else
			local tile = get(31 - floor(a.x / TILE), 31 - floor(a.y / TILE))
			local X, Y = a.x * STEPS, a.y * STEPS
			stretches(tile, T.Locate(tile, X, Y, a.z), X, Y, b.x * STEPS, b.y * STEPS, get, function(s0, s1, w)
				local yards = (s1 - s0) * length
				cost = cost + (w and swim or 1) * yards
				wet = wet + (w and yards or 0)
			end)
		end
	end
	return cost, wet
end

-- The walk from `from` to `to` as Path.Find answers it: callback(points, cost) or callback(nil, reason, side), side
-- the end off the mesh when reason is "offmesh" (Mesh.Walk).
local function search(map, from, to, waterWalking, hazards, snapGoal, callback)
	if hazards and hazards.ConnectorWalk(from, to) then
		hazards = nil
	end
	local swim = waterWalking and 1 or SWIM
	local opts = {}
	if swim ~= 1 or hazards then
		opts.cost, opts.plain = weigher(map, swim, hazards)
	end
	return Mesh.Request(map, from, to, opts, function(answer, reason, side)
		if not answer then
			return callback(nil, reason, side)
		end
		local cost, wet = measure(map, answer.points, swim)
		local points = {}
		if answer.startOff then
			points[1] = { map = map, x = from.x, y = from.y, z = from.z }
		end
		for _, p in ipairs(answer.points) do
			points[#points + 1] = { map = map, x = p.x, y = p.y, z = p.z, fall = p.fall, damage = p.damage }
		end
		if answer.startOff then
			cost = cost + dist(from, points[2])
		else
			points[1].x, points[1].y = from.x, from.y
		end
		local last = points[#points]
		if answer.goalOff and not snapGoal then
			cost = cost + dist(last, to)
			points[#points + 1] = { map = map, x = to.x, y = to.y, z = to.z }
		elseif not answer.goalOff then
			last.x, last.y = to.x, to.y
		end
		points.wet = wet
		callback(points, cost)
	end)
end

-- A job that answers "nodata" for a map with no mesh, on a later frame as every answer comes.
local function noData(callback)
	local job
	job = Mesh.Queue(callback, function()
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
	job.draw = true
	return job
end

---Path.FindCost on the mesh: callback(cost, reason, job), cost as Mesh.Find's or nil with the reason; job.offSide
---names the end off the mesh when the reason is "offmesh" (Mesh.Walk).
function Mesh.FindCost(map, from, to, callback, waterWalking, hazards)
	if not Mesh.Has(map) then
		return noData(callback)
	end
	local job
	job = search(map, from, to, waterWalking, hazards, nil, function(points, cost, side)
		job.offSide = side
		callback(points and cost, not points and cost or nil, job)
	end)
	return job
end
