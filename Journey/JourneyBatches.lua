---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- The endpoint batches JourneySearch.lua runs: one FindMany from where you stand and one back from the goal, each
-- with the fixed places it may price. What builds a batch, reads its measured costs as walks and asks it for one more
-- target lives here; when to ask stays in the search.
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
	return SamePlace(batch.point, point) and (reverse or SamePlace(batch.goal, scope.goal))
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

-- Asks the batch for `target`'s walk, appending the target when its point was not one of the fixed places. The cost
-- arrives through the batch's progress callback, as every measure does.
---@param batch SPFBatch
---@param target SPFPoint
function Batches.Add(batch, target)
	local index
	for i, known in ipairs(batch.targets) do
		if SamePlace(known, target) then
			index = i
			break
		end
	end
	if not index then
		index = #batch.targets + 1
		batch.targets[index] = target
	end
	print("DIAGADD", batch.reverse and "goal" or "start", index, target.kind, target.id, target.map, target.x, target.y)
	if batch.job then
		if batch.job.paused then
			ns.Path.Resume(batch.job)
		end
		batch.job.add(batch.targets[index])
	end
	return index
end

-- The batch's measured costs as walks. A target not yet asked for has no walk: the planner holds it as a pending edge
-- at its plane length until the search asks for it.
function Batches.Walks(batch)
	local list = {}
	if not ns.Path.HasData(batch.point.map) then
		return list
	end
	for i, target in ipairs(batch.targets) do
		local cost = batch.costs[i]
		if cost ~= nil then
			list[#list + 1] = {
				from = batch.reverse and target or batch.point,
				to = batch.reverse and batch.point or target,
				cost = cost,
			}
		end
	end
	return list
end

-- A batch's answer so far: its costs, why it found none, and the job they arrived on.
---@param batch SPFBatch
function Batches.Settle(batch, costs, reason, job)
	batch.costs, batch.reason, batch.job = costs or {}, reason, job
end
