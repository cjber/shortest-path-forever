---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- The planner's walk edges between its endpoints and the fixed places: a measured walk a journey's batch has settled,
-- an established gap where the map has no walking data, or, under lazyWalks, a lower bound the planner may ask to have
-- measured (Routing/Planner.lua). The edges are built once per topology and refreshed in place each Solve, so a label
-- waiting on a pending walk keeps the same edge object when its exact cost arrives.
---@class SPFPlannerWalks
local Walks = {}
ns.PlannerWalks = Walks

local function Gap(a, b)
	local dz = a.z and b.z and a.z - b.z or 0
	return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + dz ^ 2)
end

-- Endpoint batches supply exact costs or lower bounds in running yards. Index once per plan: repeatedly scanning
-- every measurement for every edge made frequent bounded plans more expensive than their searches.
---@param options SPFPlanOptions
---@return number|false yards, boolean? estimated, boolean? apart, number? pendingLower
function Walks.Cost(options, a, b, index)
	local from = index[a.pointKey]
	local walk = from and from[b.pointKey]
	if walk then
		-- A feasible-only plan keeps just the walks that are known: a lower bound is no route to follow.
		if options.feasibleOnly and walk.estimated then
			return false, false
		end
		return walk.cost, walk.estimated or false, walk.apart
	end
	if options.feasibleOnly or (options.exactMaps and options.exactMaps[a.map]) then
		return false, false
	end
	-- Only a walk an endpoint or a custom portal joins may be left pending: a fixed place's walk to another is baked,
	-- and a straight-line gap there is the established estimate.
	if
		options.lazyWalks
		and ns.Path.HasData(a.map)
		and (a.kind == "start" or b.kind == "goal" or a.custom or b.custom)
	then
		local lower = ns.Path.LowerBound(a.map, a, b)
		return lower, true, nil, lower
	end
	if options.endpointBounds and ((a.kind == "start") ~= (b.kind == "goal")) and ns.Path.HasData(a.map) then
		-- A zero bound is not a proved transfer between walks.
		return ns.Path.LowerBound(a.map, a, b), true, true
	end
	return Gap(a, b), true
end

-- One edge per dynamic pair direction, in the pair order the topology lists. The endpoints can move to another map or
-- landmass between plans on a cached topology, so whether a pair is a walk is decided when the edge is refreshed.
---@param nodes table[]
---@param pairs number[]
---@return table[]
function Walks.NewEdges(nodes, pairs)
	local walkEdges = {}
	for pair = 1, #pairs, 2 do
		local from, to = pairs[pair], pairs[pair + 1]
		for direction = 1, 2 do
			local first, last = direction == 1 and from or to, direction == 1 and to or from
			walkEdges[#walkEdges + 1] = {
				first = first,
				last = last,
				from = nodes[first],
				to = nodes[last],
				edge = { mode = "walk", to = last },
			}
		end
	end
	return walkEdges
end

-- Refreshes each walk edge from this plan's measurements and appends it to its node's edges. A pending edge is present
-- at its lower bound so no label through it can overestimate the route; the goal zone's charge is only counted on a
-- measured walk, though a pending one still widens the cutoff by the same amount.
---@param topology table
---@param edges table[]
---@param options SPFPlanOptions
---@param index table
---@param speed number
---@param ride table?
---@param goal number
---@param check fun()
---@return table? direct the charged start-to-goal walk, once measured
---@return number maxCharge
function Walks.Refresh(topology, edges, options, index, speed, ride, goal, check)
	local direct, maxCharge = nil, 0
	local masses = topology.masses
	for _, item in ipairs(topology.walkEdges) do
		check()
		local first, last, origin, destination = item.first, item.last, item.from, item.to
		local edge = item.edge
		edge.present = nil
		if
			origin.map == destination.map
			and masses[first] == masses[last]
			and first ~= goal
			and last ~= 1
			and not (ride and first == 1)
		then
			local yards, estimated, apart, pending = Walks.Cost(options, origin, destination, index)
			if yards then
				local extra = 0
				if last == goal and options.hazards and options.hazards.goalZone then
					extra = options.hazards.Charge(origin.map, origin.x, origin.y, destination.x, destination.y)
				end
				edge.present, edge.pending =
					true, pending and { from = origin, to = destination, lower = pending } or nil
				edge.duration = (yards + (pending and 0 or extra)) / speed * 1000
				edge.yards, edge.estimated = yards, estimated
				-- Zero yards join two walks unless the walk's batch knows the ends are on different nodes: an estimate
				-- of zero is then only a lower bound on a real walk.
				edge.transfer = not pending and yards == 0 and not apart or nil
				edge.charge = not pending and extra > 0 and extra / speed * 1000 or nil
				edges[first][#edges[first] + 1] = edge
				if extra > 0 then
					-- A pending edge's charge is still this much when it resolves, so a cutoff keeps its distance.
					maxCharge = math.max(maxCharge, extra / speed * 1000)
					if first == 1 and not pending then
						direct = edge
					end
				end
			else
				edge.pending = nil
			end
		end
	end
	return direct, maxCharge
end
