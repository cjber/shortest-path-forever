---@type string, SPFNamespace
local addonName, ns = ...

if ns.broken then
	return
end
local Input = assert(ns.APIInput, "Core/APIInput.lua loads first")

-- Walking costs and paths for other addons, over the same data journeys use. The path queue owns frame scheduling
-- and the wait for combat. Each public search keeps its own requests by owner.

-- The most places one estimate may ask for. The searches share one frontier, so this bounds an answer rather than a
-- frame's work, which the path queue's own budget already does.
local MAX_TARGETS = 256

---@type table<string, fun()>
local estimates = {}
---@type table<string, fun()>
local paths = {}
---@type table<string, fun()>
local routes = {}

-- The walking data a cost is measured against. A release ships its navigation maps and baked walks in the zip, so
-- the build's own version names them, and every new build can change a cost. An unpackaged checkout has no version
-- token, so its loaded maps' shape stands in, which changes when a map is rebaked.
---@return string
function ns.NavVersion()
	local version = C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata(addonName, "Version")
	if type(version) == "string" and version ~= "" and not version:find("@", 1, true) then
		return version
	end
	local data = ShortestPathForeverPathData or {}
	local maps = {}
	for id in pairs(data) do
		maps[#maps + 1] = id
	end
	table.sort(maps)
	for index, id in ipairs(maps) do
		local map = data[id]
		local counts = map.counts or {}
		maps[index] = string.format("%d.%d.%d", id, map.format or 1, counts.graph or 0)
	end
	return "nav/" .. table.concat(maps, ",")
end

-- One walking search from `from` to every target on its map, under the path queue's own frame budget. Costs are the
-- real running yards of the walk the planner would take, without a journey's preferences: no hostile town is avoided
-- and no road is preferred. Every cost and the answer table itself are new.
---@param owner string
---@param from SPFPoint
---@param targets SPFPoint[]
---@param callback fun(costs: (number|false)[], reason: SPFAPIWalkReason?)
---@param water number
local function Find(owner, from, targets, callback, water)
	local count = #targets
	local previous = estimates[owner]
	if previous then
		previous()
	end
	local job
	local function cancel()
		if estimates[owner] == cancel then
			estimates[owner] = nil
			ns.Path.Cancel(job)
		end
	end
	job = ns.Path.FindMany(from.map, from, targets, function(costs, reason)
		if estimates[owner] ~= cancel then
			return
		end
		estimates[owner] = nil
		local answer = {}
		for index = 1, count do
			local cost = costs and costs[index]
			answer[index] = type(cost) == "number" and cost >= 0 and cost or false
		end
		ns.core.SafeCall("API walk estimate", callback, answer, reason)
	end, water, false, nil, nil)
	estimates[owner] = cancel
	return cancel
end

---@param owner any
---@param from any
---@param callback any
---@param opts any
---@return SPFPoint?, SPFAPIWalkRefusal?
local function StartPoint(owner, from, callback, opts)
	if
		not Input.Owner(owner)
		or not canaccessvalue(from)
		or type(callback) ~= "function"
		or (opts ~= nil and type(opts) ~= "table")
	then
		return nil
	end
	local water = opts and opts.waterWalking
	if water ~= nil and type(water) ~= "boolean" then
		return nil
	end
	if from == "player" then
		return Input.PlayerStart()
	end
	if type(from) == "table" then
		return Input.Point(from.map, from.x, from.y, from.z)
	end
end

---@param target any
---@param map number
---@return SPFPoint?
local function TargetPoint(target, map)
	if type(target) == "table" then
		local point = Input.Point(target.map, target.x, target.y, target.z)
		if point and point.map == map then
			return point
		end
	end
	return nil
end

---@param map number
---@param opts? SPFAPIWalkOptions
---@return number? waterCost, SPFAPIWalkRefusal?
local function ReadyWater(map, opts)
	if not Input.Loaded() then
		return Input.Loading()
	end
	if InCombatLockdown() then
		return nil, "combat"
	end
	if not ns.Path.HasData(map) then
		return nil, "nodata"
	end
	if opts and opts.waterWalking ~= nil then
		return opts.waterWalking and 1 or ns.PlanContext.SwimCost()
	end
	return (ns.JourneyWaterCost())
end

-- One walking search from `from` to every target on its map, all in uiMapIDs and 0-1 fractions. Returns a function
-- that cancels it, safe to call twice and never calling back once called, or nil and why it did not start.
---@param owner string
---@param from SPFAPIPlace|"player"
---@param targets SPFAPIPlace[]
---@param callback fun(costs: (number|false)[], reason: SPFAPIWalkReason?)
---@param opts? SPFAPIWalkOptions
---@return fun()? cancel, SPFAPIWalkRefusal? reason
function ns.EstimateWalks(owner, from, targets, callback, opts)
	-- Bad targets answer "invalid" even while a live origin is unavailable: asking again later cannot help.
	if type(targets) ~= "table" then
		return nil, "invalid"
	end
	local count = #targets
	if count < 1 or count > MAX_TARGETS then
		return nil, "invalid"
	end
	for key in pairs(targets) do
		if not Input.Number(key) or key % 1 ~= 0 or key < 1 or key > count then
			return nil, "invalid"
		end
	end
	local start, refusal = StartPoint(owner, from, callback, opts)
	if not start then
		return nil, refusal or "invalid"
	end
	local places = {}
	for index = 1, count do
		local point = TargetPoint(targets[index], start.map)
		if not point then
			return nil, "invalid"
		end
		places[index] = point
	end
	local water, reason = ReadyWater(start.map, opts)
	if water == nil then
		return nil, reason
	end
	return Find(owner, start, places, callback, water)
end

-- A walk's points as fresh places in uiMap fractions without heights, or nil when one cannot be projected.
---@param points SPFPoint[]
---@return SPFAPIPlace[]?
local function Waypoints(points)
	local waypoints = {}
	for _, point in ipairs(points) do
		-- A grade point only holds the ground's height on the straight way to a bend.
		if not point.grade then
			local place = Input.Place(point)
			if not place then
				return nil
			end
			place.z = nil
			waypoints[#waypoints + 1] = place
		end
	end
	return waypoints
end

---@param owner string
---@param from SPFAPIPlace|"player"
---@param to SPFAPIPlace
---@param callback fun(path: SPFAPIWalkPath?, reason: SPFAPIWalkReason?)
---@param opts? SPFAPIWalkOptions
---@return fun()? cancel, SPFAPIWalkRefusal? reason
function ns.WalkPath(owner, from, to, callback, opts)
	if type(to) ~= "table" then
		return nil, "invalid"
	end
	local start, refusal = StartPoint(owner, from, callback, opts)
	local goal = start and TargetPoint(to, start.map)
	if not start or not goal then
		return nil, refusal or "invalid"
	end
	local water, reason = ReadyWater(start.map, opts)
	if water == nil then
		return nil, reason
	end
	local previous = paths[owner]
	if previous then
		previous()
	end
	local job
	local function cancel()
		if paths[owner] == cancel then
			paths[owner] = nil
			ns.Path.Cancel(job)
		end
	end
	job = ns.Path.Find(start.map, start, goal, function(points, cost)
		if paths[owner] ~= cancel then
			return
		end
		paths[owner] = nil
		if not points or type(cost) ~= "number" then
			ns.core.SafeCall("API walk path", callback, nil, type(cost) == "string" and cost or "error")
			return
		end
		local waypoints = Waypoints(points)
		if not waypoints then
			ns.core.SafeCall("API walk path", callback, nil, "outside")
			return
		end
		ns.core.SafeCall(
			"API walk path",
			callback,
			{ waypoints = waypoints, yards = cost, navVersion = ns.NavVersion() }
		)
	end, water, nil, true)
	paths[owner] = cancel
	return cancel
end

-- Refine the winning route's endpoint walks before trusting its time. A short straight-line distance between
-- floors can hide a long detour, so keep planning on the measured cost until no candidate walk needs proof.
---@param job SPFPathJob
---@param from SPFPoint
---@param to SPFPoint
---@param measure fun(leg: SPFPendingWalk, options: SPFContextOptions): number|false|nil
---@return number?, SPFAPINoRoute?, SPFLeg[]?, number? waterCost
local function EstimateRoute(job, from, to, measure)
	local options, now = ns.EstimateOptions(from, to)
	local walks = {}
	options.walks, options.endpointBounds = walks, true
	if from.map == to.map and ns.Path.HasData(from.map) then
		walks[1] =
			{ from = from, to = to, cost = ns.Path.LowerBound(from.map, from, to), estimated = true, apart = true }
	end
	while true do
		local plan = ns.Planner.Plan(options, job)
		if not plan then
			return nil, "unreachable"
		end
		local pending
		for index = #plan.pendingWalks, 1, -1 do
			local walk = plan.pendingWalks[index]
			if ns.Path.HasData(walk.from.map) then
				pending = walk
				break
			end
		end
		if not pending then
			return math.max(0, (plan.arrive - now) / 1000), nil, plan.legs, options.waterCost
		end
		local cost = measure(pending, options)
		if cost == nil then
			return nil
		end
		walks[#walks + 1] = { from = pending.from, to = pending.to, cost = cost }
	end
end

-- The route a journey would take between two places, with every leg's ends and each walk's bends, without starting a
-- journey or touching the one under way. The plan is the estimate's own, in a path job; each walk is then searched like
-- WalkPath's, one after another. A walk the walking maps cannot search keeps no waypoints.
---@param owner string
---@param from SPFAPIPlace|"player"
---@param to SPFAPIPlace
---@param callback fun(route: SPFAPIPlannedRoute?, reason: SPFAPIWalkReason?)
---@return fun()? cancel, SPFAPIWalkRefusal? reason
function ns.PlanRoute(owner, from, to, callback)
	if type(to) ~= "table" then
		return nil, "invalid"
	end
	local start, refusal = StartPoint(owner, from, callback)
	local goal = start and Input.Point(to.map, to.x, to.y, to.z)
	if not start or not goal then
		return nil, refusal or "invalid"
	end
	if not Input.Loaded() then
		return Input.Loading()
	end
	if InCombatLockdown() then
		return nil, "combat"
	end
	local previous = routes[owner]
	if previous then
		previous()
	end
	local job, probe, waterCost
	local function cancel()
		if routes[owner] == cancel then
			routes[owner] = nil
			ns.Path.Cancel(job)
			if probe then
				ns.Path.Cancel(probe)
			end
		end
	end
	local function finish(route, reason)
		if routes[owner] == cancel then
			routes[owner] = nil
			ns.core.SafeCall("API route", callback, route, reason)
		end
	end
	local route, walks = nil, {}
	local function search(index)
		local walk = walks[index]
		if not walk then
			return finish(route)
		end
		local leg = walk.leg
		job = ns.Path.Find(leg.from.map, leg.from, leg.to, function(points, cost)
			if routes[owner] ~= cancel then
				return
			end
			walk.detail.waypoints = points and type(cost) == "number" and Waypoints(points) or nil
			search(index + 1)
		end, waterCost, nil, true)
	end
	-- Snapshot the arguments before the queued job runs. Plain places keep the EstimateDetail plan and cache.
	local hasHeight = (from ~= "player" and from.z ~= nil) or to.z ~= nil
	---@type string|integer, number?, number?
	local fromMap, fromX, fromY = "player", nil, nil
	if from ~= "player" then
		fromMap, fromX, fromY = from.map, from.x, from.y
	end
	local toMap, toX, toY = to.map, to.x, to.y
	job = ns.Path.Run(function(pathJob)
		local seconds, reason, legs
		if hasHeight then
			seconds, reason, legs, waterCost = EstimateRoute(pathJob, start, goal, function(leg, options)
				local cost
				probe = ns.Path.FindCost(leg.from.map, leg.from, leg.to, function(yards, failure)
					probe = nil
					cost = yards
					if failure == "unreachable" or failure == "offmesh" or failure == "outside" then
						cost = false
					end
					ns.Path.Resume(pathJob)
				end, options.waterCost, options.hazards)
				ns.Path.Wait()
				return cost
			end)
		else
			-- The walks are drawn at the price the route is planned at.
			waterCost = (ns.JourneyWaterCost())
			seconds, reason, legs = ns.EstimateIn(pathJob, fromMap, fromX, fromY, toMap, toX, toY)
		end
		return seconds and { seconds = seconds, legs = legs } or reason, nil
	end, function(plan)
		if routes[owner] ~= cancel then
			return
		end
		if type(plan) ~= "table" then
			return finish(nil, plan == "unreachable" and plan or "error")
		end
		local details = ns.JourneyLegDetails({ legs = plan.legs }, 1, Input.Place)
		route = { seconds = plan.seconds, legs = details, navVersion = ns.NavVersion() }
		for index, leg in ipairs(plan.legs) do
			if leg.mode == "walk" and leg.from.map == leg.to.map and ns.Path.HasData(leg.from.map) then
				walks[#walks + 1] = { leg = leg, detail = details[index] }
			end
		end
		search(1)
	end)
	routes[owner] = cancel
	return cancel
end
