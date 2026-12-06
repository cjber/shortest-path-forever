---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- The endpoint batches JourneySearch.lua runs: one FindMany from where you stand and one back from the goal, each
-- with the fixed places it measures to. What builds a batch, reads its costs as walks and answers a finished job lives
-- here; when to run them stays in the search.
---@class SPFJourneyBatches
local Batches = {}
ns.JourneyBatches = Batches

local Context = ns.PlanContext
local SamePlace = ns.JourneyEstimate.SamePlace

-- Both directions only search fixed places on the endpoint's own landmass.
function Batches.EndpointTargets(point, places)
	local list, mass = {}, Context.Landmass(point)
	for _, place in ipairs(places) do
		if place.map == point.map and Context.Landmass(place) == mass then
			list[#list + 1] = place
		end
	end
	return list, mass
end

-- A batch reads from the search it was made for: its goal, the places and portals it measures to and the policy, water
-- mode and hazards it was searched in.
---@class SPFBatchScope
---@field goal SPFPoint
---@field places table[]
---@field faction any
---@field teleports any
---@field partyPortals any
---@field portals any
---@field policy SPFRoutePolicy
---@field water boolean?
---@field hazardKey any

local function targets(scope, point, withGoal)
	local list, mass = Batches.EndpointTargets(point, scope.places)
	local goal = scope.goal
	if withGoal and goal.map == point.map and Context.Landmass(goal) == mass then
		list[#list + 1] = goal
	end
	return list
end

local function reuse(scope, batch, point, reverse)
	if
		not batch
		or batch.policy ~= scope.policy
		or batch.water ~= scope.water
		or batch.faction ~= scope.faction
		or batch.teleports ~= scope.teleports
		or batch.partyPortals ~= scope.partyPortals
		or batch.portals ~= scope.portals
		or batch.hazards ~= scope.hazardKey
	then
		return false
	end
	if not reverse and not SamePlace(batch.goal, scope.goal) then
		return false
	end
	-- A start whose floor was not known was searched from every surface it may be on: once the floor settles, or
	-- is lost, those costs no longer describe it, however near the new position (#1530).
	if (batch.point.z == nil) ~= (point.z == nil) then
		return false
	end
	return SamePlace(batch.point, point) or (not reverse and ns.Path.ReuseMany(batch.job, point))
end

-- The batch from point: the previous one when its search still applies, else a new one.
---@param scope SPFBatchScope
function Batches.Create(scope, previous, point, reverse)
	if reuse(scope, previous, point, reverse) then
		return previous
	end
	if previous and previous.job then
		ns.Path.Cancel(previous.job)
	end
	return {
		point = point,
		goal = scope.goal,
		targets = targets(scope, point, not reverse),
		reverse = reverse,
		policy = scope.policy,
		water = scope.water,
		faction = scope.faction,
		teleports = scope.teleports,
		partyPortals = scope.partyPortals,
		portals = scope.portals,
		hazards = scope.hazardKey,
		costs = {},
	}
end

function Batches.FixedPlace(batch, places)
	if batch.fixedChecked or not (batch.job and batch.job.valid) then
		return
	end
	batch.fixedChecked = true
	for _, place in ipairs(places) do
		if
			place.map == batch.point.map
			and math.abs(place.x - batch.point.x) < 0.00001
			and math.abs(place.y - batch.point.y) < 0.00001
			and ns.Path.ReuseMany(batch.job, place, true)
		then
			batch.fixedKey = place.kind .. place.id
			return
		end
	end
end

local function bakedBound(batch, target, goal, goalBatch, waterMode)
	local first = batch.fixedKey
	local last = target.kind and target.kind .. target.id or target == goal and goalBatch.fixedKey
	local baked = first and last and ns.Walks[batch.point.map]
	if not baked then
		return 0
	end
	if first == last then
		return 0
	end
	if batch.reverse then
		first, last = last, first
	end
	local pair = baked[first < last and first .. " " .. last or last .. " " .. first]
	local cost = pair and pair[(waterMode and 2 or 1) + (first > last and pair[3] ~= nil and 2 or 0)]
	-- Baked costs round to whole yards. They strengthen the bound but never stand in for exact endpoint costs.
	return cost and math.max(0, cost - 0.5) or 0
end

-- The batch's settled costs as walks, a lower bound standing in for each target not yet measured.
function Batches.Walks(batch, goal, goalBatch, waterMode)
	local list = {}
	if not ns.Path.HasData(batch.point.map) then
		return list
	end
	local radius = batch.job and batch.job.radius or 0
	for i, target in ipairs(batch.reason ~= "nodata" and batch.targets or {}) do
		local cost = batch.probes and batch.probes[i]
		if cost == nil then
			cost = batch.costs[i]
		end
		local estimated = cost == nil
		if estimated then
			local lower = ns.Path.LowerBound(batch.point.map, batch.point, target)
			cost = math.max(lower, radius, bakedBound(batch, target, goal, goalBatch, waterMode))
		end
		list[#list + 1] = {
			from = batch.reverse and target or batch.point,
			to = batch.reverse and batch.point or target,
			cost = cost,
			estimated = estimated,
			-- The batch settles the targets where its point stands first: an unmeasured one is a real walk away.
			apart = estimated and batch.job and batch.job.valid or nil,
		}
	end
	return list
end

-- A finished batch's answer: its costs, why it found none, and false for each target it never reached.
function Batches.Settle(batch, costs, reason, job)
	batch.costs, batch.reason, batch.job = costs or {}, reason, job
	if job.done then
		batch.done = true
		for i = 1, #batch.targets do
			if batch.costs[i] == nil then
				batch.costs[i] = false
			end
		end
	end
end

-- The walks a plan still needs, each one a probe to queue, and whether one is already being probed.
---@return table[] probes, boolean waiting
function Batches.Probes(planned, startBatch, goalBatch)
	local probes, waiting = {}, false
	for _, leg in ipairs(planned and planned.pendingWalks or {}) do
		local batch = leg.from.kind == "start" and startBatch or goalBatch
		local target = batch.reverse and leg.from or leg.to
		for i, point in ipairs(batch.targets) do
			if SamePlace(point, target) and batch.costs[i] == nil and (not batch.probes or batch.probes[i] == nil) then
				batch.probing = batch.probing or {}
				if batch.probing[i] then
					waiting = true
				else
					batch.probing[i] = true
					probes[#probes + 1] = { batch = batch, index = i, leg = leg }
				end
				break
			end
		end
	end
	return probes, waiting
end
