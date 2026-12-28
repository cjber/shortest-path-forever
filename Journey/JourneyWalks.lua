---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- The walks a journey's search has measured, kept behind JourneySearch.lua: the drawn path of each walking leg,
-- searched once and shared by every plan that walks it, and the walks on from a bind point.
local WALK_CACHE_LIMIT = 64

---@class SPFJourneyWalks
local Walks = ns.JourneySearch.Walks
local SamePlace = ns.JourneySearch.SamePlace
local Context = ns.PlanContext

-- A finished leg search: the path it found (or the one it failed to replace), why it failed, its running yards.
---@class SPFMeasuredWalk
---@field points? SPFWalkPoints
---@field reason? string
---@field cost? number
---@field notes? string[]

---@type table<string, SPFMeasuredWalk>
local walkCache = {}
local walkOrder, walkPending, walkJobs = {}, {}, {}
-- What each plan's last Prepare was asked to do, so a later walking leg can be prepared when Follow reaches it.
-- Weak keys: an abandoned plan's entry goes with the plan.
local prepareArgs = setmetatable({}, { __mode = "k" })
local pathJobs, pathVersion = {}, 0
local pendingWalks = 0
-- What every walk here is searched to keep away from (Hazards.lua), and the walks on from bind points.
---@type SPFHazards?
local hazards
local landings

-- The same journey replanned from a few yards on: every leg goes the same way to the same place.
function Walks.SameJourney(a, b, start, here)
	if not (a and b) or a.waterCost ~= b.waterCost or #a.legs ~= #b.legs - start + 1 then
		return false
	end
	for index, leg in ipairs(a.legs) do
		local other = b.legs[index + start - 1]
		local teleport, previous = leg.teleport, other.teleport
		if teleport and previous and (teleport.item or previous.item) then
			if teleport.item ~= previous.item or teleport.equip ~= previous.equip then
				return false
			end
		end
		if
			leg.mode ~= other.mode
			or leg.route ~= other.route
			or not SamePlace(leg.to, other.to)
			or (index > 1 and not SamePlace(leg.from, other.from))
		then
			return false
		end
	end
	-- A walk you have strayed from is searched again from where you are.
	local walk = b.legs[start]
	if walk and walk.walkError then
		return here and SamePlace(walk.from, here)
	end
	return not (walk and walk.mode == "walk" and walk.measured) or ns.OnWalk(walk.walkPoints, here) ~= nil
end

local function WalkKey(from, to)
	return table.concat({ from.map, from.x, from.y, from.z or "", to.x, to.y, to.z or "" }, ":")
end

local function CacheWalk(key, entry)
	if not walkCache[key] then
		walkOrder[#walkOrder + 1] = key
		if #walkOrder > WALK_CACHE_LIMIT then
			walkCache[table.remove(walkOrder, 1)] = nil
		end
	end
	walkCache[key] = entry
end

local function FindWalk(planned, leg, key, water, done)
	local version, previous = pathVersion, leg.walkPoints
	-- A straight placeholder is not a drawn walk: only points an earlier search measured are kept through this one.
	local measuredBefore = previous ~= nil and not leg.walkPlaceholder
	if not previous then
		previous = ns.Planner.WalkPoints(leg.from, leg.to)
		leg.walkPoints, leg.walkPlaceholder = previous, true
	end
	leg.walkDrawn = measuredBefore
	local function apply(points, cost)
		leg.walkError = not points and cost or nil
		if points then
			leg.walkPoints, leg.walkPlaceholder = points, nil
			leg.measured, leg.walkDrawn, leg.wet, leg.walkCost = true, true, points.wet, cost
			leg.hazardNotes = hazards and ns.Hazards.Notes(hazards, leg, points) or nil
			if planned.preview or planned.offerOnly then
				leg.yards = cost
			end
		else
			-- A failed search drops its straight placeholder: what is left is not a walk to draw or keep (#894).
			leg.walkPoints = measuredBefore and previous or {}
			leg.walkDrawn, leg.walkPlaceholder = measuredBefore, not measuredBefore
		end
	end
	if walkPending[key] then
		walkPending[key][#walkPending[key] + 1] = { plan = planned, apply = apply, done = done }
		return
	end
	local waiting = { { plan = planned, apply = apply, done = done } }
	walkPending[key] = waiting
	pendingWalks = pendingWalks + 1
	local job = ns.Path.Find(leg.from.map, leg.from, leg.to, function(points, cost, finished)
		pathJobs[finished] = nil
		if version ~= pathVersion or finished.cancelled then
			return
		end
		pendingWalks = pendingWalks - 1
		walkPending[key], walkJobs[key] = nil, nil
		for _, entry in ipairs(waiting) do
			entry.apply(points, cost)
		end
		CacheWalk(key, {
			-- A failed search never stores its straight placeholder as a measured walk (#894).
			points = points or (measuredBefore and previous or nil),
			reason = not points and cost or nil,
			cost = points and cost,
			notes = points and leg.hazardNotes,
		})
		if ns.db.debug and ns.Planner.WalkContradicts(leg, points and cost) then
			ns.Print(string.format("walking cost mismatch: planned %.1f, found %s", leg.yards, tostring(cost)))
		end
		-- Every plan waiting on this walk hears it land, so each one's staged walks carry on (Prepare).
		local told = {}
		for _, entry in ipairs(waiting) do
			if not told[entry.done] then
				told[entry.done] = true
				entry.done()
			end
		end
	end, water, hazards, leg.to.z == nil and "blocked" or nil)
	pathJobs[job], walkJobs[key], job.onError = true, job, ns.JourneySearch.JobFailed
end

-- A plan that will not be followed: the searches only it waited for stop.
---@param planned SPFPlan
function Walks.Drop(planned)
	planned.walksDropped = true
	for key, waiting in pairs(walkPending) do
		for at = #waiting, 1, -1 do
			if waiting[at].plan == planned then
				table.remove(waiting, at)
			end
		end
		if #waiting == 0 then
			local job = walkJobs[key]
			pathJobs[job], walkPending[key], walkJobs[key] = nil, nil, nil
			pendingWalks = pendingWalks - 1
			ns.Path.Cancel(job)
		end
	end
end

-- The walk to draw now: the first one at or after the leg being followed. A walk whose map was not loaded when the
-- plan was made is searched when it becomes this one.
---@param planned SPFPlan
---@param index integer?
---@return integer?
local function ActiveWalk(planned, index)
	for at = index or 1, #planned.legs do
		if planned.legs[at].mode == "walk" and planned.legs[at].travel ~= "fly" then
			return at
		end
	end
end

-- Whether the walk to draw now was put off until you could reach it.
---@param planned SPFPlan?
---@param index integer? the leg being followed
---@return boolean
function Walks.NeedsPrepare(planned, index)
	local _, _, _, map = ns.JourneyPosition()
	local at = planned and ActiveWalk(planned, index)
	local leg = planned and at and planned.legs[at]
	return leg ~= nil and leg.walkDeferred == true and leg.from.map == map
end

-- Gives one walking leg its path: the cached walk, or a search for it with the best drawing there is meanwhile. A
-- walk on a map not read yet keeps a straight hint until arrival, since exact costs already prove it. Returns true
-- when a search started. drawn are the legs on show, whose paths stand in for the walks that replace them.
local function PrepareLeg(planned, leg, drawn, water, done, map)
	local staged = leg.walkStaged
	leg.walkDeferred, leg.walkStaged = nil, nil
	local key = WalkKey(leg.from, leg.to)
	local entry = walkCache[key]
	leg.measured, leg.walkError, leg.walkCost = false, nil, leg.yards
	if entry then
		leg.walkPoints, leg.measured = entry.points or {}, entry.reason == nil
		leg.walkDrawn = entry.points ~= nil
		leg.walkPlaceholder = entry.reason ~= nil and entry.points == nil or nil
		leg.wet, leg.walkError = entry.points and entry.points.wet, entry.reason
		leg.hazardNotes = entry.notes
		if entry.cost then
			leg.walkCost = entry.cost
			if planned.preview then
				leg.yards = entry.cost
			end
		end
	elseif not leg.estimated and map and leg.from.map ~= map and not ns.Path.IsLoaded(leg.from.map) then
		-- A staged walk stays staged, so a later stage searches it once its map has been read.
		leg.walkDeferred, leg.walkStaged = true, staged
		leg.walkPoints, leg.walkDrawn, leg.walkPlaceholder = ns.Planner.WalkPoints(leg.from, leg.to), false, true
	elseif leg.from.map == leg.to.map and ns.Path.HasData(leg.from.map) then
		-- A replacement may itself still be pending while drawing an older result; preserve that too.
		for _, previous in ipairs(drawn or {}) do
			if
				previous.mode == "walk"
				and SamePlace(previous.to, leg.to)
				and previous.walkDrawn
				and not previous.walkPlaceholder
			then
				leg.walkPoints = previous.walkPoints
				break
			end
		end
		FindWalk(planned, leg, key, water, done)
		return true
	else
		leg.walkPoints, leg.walkError = {}, "nodata"
	end
	return false
end

-- Measures the plan's later walks one at a time, in route order, once the walk on show has landed: the route draws
-- walked end to end soon after it is followable, without the later walks slowing the first (#1641). A straight hint
-- left on a later leg reads as the pathing breaking (#1566). Walks on maps not read yet stay put off until arrival.
local function StageNext(planned)
	local saved = prepareArgs[planned]
	-- A plan replaced, dropped or cleared since its walks were put off stages nothing more. An offer-only route
	-- keeps its later walks unmeasured until the proof settles, so it does not draw them beside the goal's probe.
	if
		not saved
		or planned.walksDropped
		or saved.version ~= pathVersion
		or (planned.offerOnly and planned.provisional)
	then
		return
	end
	local _, _, _, map = ns.JourneyPosition()
	for at, leg in ipairs(planned.legs) do
		-- A walk behind the leg being followed is never walked again.
		if leg.mode == "walk" and leg.walkStaged and at >= (saved.index or 1) then
			local function landed()
				saved.done()
				StageNext(planned)
			end
			if PrepareLeg(planned, leg, saved.drawn, saved.water, landed, map) then
				return
			end
		end
	end
end

-- Stages the walks an offer-only route held back once its proof has settled. A replan while the offer was followed
-- bumped pathVersion, so take the current version before continuing its staged walks.
---@param planned SPFPlan?
function Walks.Continue(planned)
	local saved = planned and prepareArgs[planned]
	if saved then
		saved.version = pathVersion
		StageNext(planned)
	end
end

-- Gives the plan's walking legs their paths in stages. The first walk at or after the leg being followed is
-- searched now; each later walk is searched in turn once the one before it lands (StageNext). done runs after each
-- search lands, once its legs are updated. drawn are the legs on show, whose paths stand in for the walks that
-- replace them.
---@param planned SPFPlan?
---@param drawn SPFLeg[]?
---@param water number? what a yard of water costs in yards on land
---@param done fun()
---@param index integer? the leg being followed
function Walks.Prepare(planned, drawn, water, done, index)
	if not planned or (planned.prepared and not Walks.NeedsPrepare(planned, index)) then
		return
	end
	local resume = planned.prepared
	planned.prepared = true
	prepareArgs[planned] = { drawn = drawn, water = water, done = done, index = index, version = pathVersion }
	local _, _, _, map = ns.JourneyPosition()
	local active = ActiveWalk(planned, index)
	local searching = false
	for at, leg in ipairs(planned.legs) do
		if
			leg.mode == "walk"
			and leg.travel ~= "fly"
			and (not resume or at == active and leg.walkDeferred and leg.from.map == map)
		then
			if at == active or walkCache[WalkKey(leg.from, leg.to)] then
				searching = PrepareLeg(planned, leg, drawn, water, function()
					done()
					StageNext(planned)
				end, map) or searching
			else
				-- Put off until the walk on show lands (StageNext), so the plan's first frame carries one walk. A walk
				-- behind the leg being followed is never walked again, so it is not staged.
				leg.walkDeferred, leg.walkStaged = true, active ~= nil and at > active or nil
				leg.measured, leg.walkError, leg.walkCost = false, nil, leg.yards
				leg.walkPoints, leg.walkDrawn, leg.walkPlaceholder =
					ns.Planner.WalkPoints(leg.from, leg.to), false, true
			end
		end
	end
	if not searching then
		StageNext(planned)
	end
end

-- Follow reached a leg whose walk was put off at plan time: search it now, so it draws within a frame or two. The
-- plan and its costs do not change; only that leg's geometry was deferred (Prepare).
---@param planned SPFPlan
---@param index integer? the leg being followed
function Walks.PrepareActive(planned, index)
	local saved = planned and prepareArgs[planned]
	if saved then
		saved.index = index
	end
	if saved and Walks.NeedsPrepare(planned, index) then
		Walks.Prepare(planned, saved.drawn, saved.water, saved.done, index)
	end
end

-- What the search for a leg's walk found, once it has landed.
---@param leg SPFLeg
---@return SPFMeasuredWalk?
function Walks.Measured(leg)
	return walkCache[WalkKey(leg.from, leg.to)]
end

-- Leg searches still running.
---@return number
function Walks.Pending()
	return pendingWalks
end

-- Stops the leg searches in flight; their legs keep what they drew.
function Walks.Cancel()
	pathVersion = pathVersion + 1
	for job in pairs(pathJobs) do
		ns.Path.Cancel(job)
	end
	pathJobs, walkPending, walkJobs, pendingWalks = {}, {}, {}, 0
end

-- Measured at another water cost, or for a journey that is over.
function Walks.Clear()
	walkCache, walkOrder = {}, {}
end

-- Walks from now on keep away from these hazards; walks and landings measured with others are forgotten.
---@param profile SPFHazards?
function Walks.SetHazards(profile)
	hazards = profile
	Walks.Clear()
	Walks.ClearLandings()
end

function Walks.ClearLandings()
	for _, entry in pairs(landings) do
		if entry.job then
			ns.Path.Cancel(entry.job)
		end
	end
	landings = {}
end

-- The bind point moves, so its walks on to the fixed places cannot be baked like a class teleport's: each is searched
-- once per bind point and water cost, alongside the journey's own endpoint searches.
landings = {}

---@class SPFLanding
---@field targets SPFPlace[]
---@field costs? (number|false)[]
---@field waiting? fun()[]
---@field beyond? table<fun(), number>
---@field custom? SPFPortal[]
---@field job SPFPathJob

---@param place SPFTeleportPlace
---@param water number?
---@return SPFLanding?
local function Landing(place, water)
	if not (place.bind and ns.Path.HasData(place.map)) then
		return nil
	end
	local key = string.format("%d:%.17g:%.17g:%s", place.map, place.x, place.y, tostring(water))
	local custom = ns.PortalProviders and ns.PortalProviders.Snapshot() or nil
	local entry = landings[key]
	if entry and entry.custom ~= custom then
		ns.Path.Cancel(entry.job)
		landings[key] = nil
		entry = nil
	end
	if not entry then
		local mass, targets = Context.Landmass(place), {}
		-- Without the teleports' own destinations: a landing walks on to docks, flight points and portals.
		for _, target in ipairs((Context.Places())) do
			if target.map == place.map and Context.Landmass(target) == mass then
				targets[#targets + 1] = target
			end
		end
		-- waiting: called when the search ends; beyond: called once its frontier passes their radius, or it ends.
		entry = { targets = targets, waiting = {}, beyond = {}, custom = custom }
		landings[key] = entry
		local function wake(radius)
			local due = {}
			for callback, reach in pairs(entry.beyond or {}) do
				if radius >= reach then
					due[#due + 1] = callback
				end
			end
			for _, callback in ipairs(due) do
				entry.beyond[callback] = nil
				callback()
			end
		end
		entry.job = ns.Path.FindMany(
			place.map,
			place,
			targets,
			function(costs)
				local waiting = entry.waiting or {}
				entry.costs, entry.waiting = costs, nil
				for _, callback in ipairs(waiting) do
					callback()
				end
				wake(math.huge)
				entry.beyond = nil
			end,
			water,
			nil,
			function(_, _, job)
				wake(job.radius)
			end,
			hazards
		)
		entry.job.onError = ns.JourneySearch.JobFailed
	end
	return entry
end

-- Whether a bind point's walks are still being searched for a teleport that could still beat a route arriving at
-- `before`. A walk the search has not settled is at least its frontier (job.radius) long, so a way on from the landing
-- arrives no sooner than the teleport is ready, cast and that walk at speed: past that the landing cannot win and the
-- journey need not wait for its walks to every flight point on the continent (#1154). callback, when given, runs once
-- the search ends, or with speed once its frontier passes the walk that would tie `before`.
---@param teleports SPFTeleportPlace[]?
---@param water number?
---@param callback? fun()
---@param ready? table<number, number>
---@param before? number
---@param speed? number yards a second a walk is timed at
---@return boolean
function Walks.LandingPending(teleports, water, callback, ready, before, speed)
	local pending = false
	for index, place in ipairs(teleports or {}) do
		local entry = Landing(place, water)
		local reach = math.huge
		if ready and speed then
			reach = ready[index] and (before - ready[index] - (place.cast or 0)) * speed / 1000 or -math.huge
		elseif ready then
			reach = ready[index] and ready[index] < before and math.huge or -math.huge
		end
		if entry and entry.waiting and entry.job.radius < reach then
			pending = true
			if callback and reach < math.huge then
				entry.beyond[callback] = reach
			elseif callback then
				entry.waiting[#entry.waiting + 1] = callback
			end
		end
	end
	return pending
end

-- The measured walks on from each usable bind point. While its search runs, a walk it has settled is exact and one it
-- has not is at least the frontier's radius: LandingPending lets a plan go on once that bound rules the landing out,
-- and the plan still sees the near walks that let a hearth win.
---@param teleports SPFTeleportPlace[]?
---@param water number?
---@return SPFWalkCost[]
function Walks.Landings(teleports, water)
	local walks = {}
	for _, place in ipairs(teleports or {}) do
		local entry = Landing(place, water)
		local costs = entry and (entry.costs or entry.job.costs)
		local radius = entry and not entry.costs and entry.job.radius or 0
		for i, target in ipairs(entry and entry.targets or {}) do
			local cost = costs and costs[i]
			if cost ~= nil then
				walks[#walks + 1] = { from = place, to = target, cost = cost }
			elseif radius > math.sqrt((target.x - place.x) ^ 2 + (target.y - place.y) ^ 2) then
				walks[#walks + 1] = { from = place, to = target, cost = radius, estimated = true }
			end
		end
	end
	return walks
end

-- A walk whose drawn line runs this many yards above or below the floor you are on (Floor.lua) is not the one you are
-- on: it is on another floor of the same spot. The walking search's own height tolerance.
local OTHER_FLOOR = 10

---@param height (number|false)?
---@param other number?
---@return boolean
function ns.SameFloor(height, other)
	return not (height and other) or math.abs(height - other) <= OTHER_FLOOR
end

-- The height of a walk's segment from a to b at t along it, from whichever ends have one.
local function SegmentHeight(a, b, t)
	local az, bz = a.z or a.ground, b.z or b.ground
	if az and bz then
		return az + t * (bz - az)
	end
	return az or bz
end

-- Segment lengths of a walk, built once per points table: OnWalk runs on every progress tick for the same
-- walk, and rebuilding them allocated a table and re-rooted every segment each time (WFA-13). Weak keys let
-- a replaced walk's lengths go with it. The cache keeps each point's coordinates too, so a points table edited
-- in place is measured again; comparing them costs no square roots and allocates nothing.
local walkLengths = setmetatable({}, { __mode = "k" })

-- Where here falls on a walk: the segment ending at points[index], how far along it (t), and the yards still to walk
-- from there, or nil when here is farther from the walk than reach. Measured walks share the saved tolerance for
-- replanning, rejoining and corpse runs. Unmeasured walks rejoin at the nearest point, and arrival keeps its own
-- distance check. A player with a known height can only match a segment on the same floor.
function ns.OnWalk(points, here, reach)
	if not here then
		return nil
	end
	local cached = walkLengths[points]
	local fresh = cached ~= nil and cached.count == #points
	if fresh then
		local xs, ys = cached.xs, cached.ys
		for index = 1, #points do
			local point = points[index]
			if point.x ~= xs[index] or point.y ~= ys[index] then
				fresh = false
				break
			end
		end
	end
	local lengths, total
	if fresh then
		lengths, total = cached.lengths, cached.total
	else
		lengths, total = {}, 0
		local xs, ys = {}, {}
		for index = 1, #points do
			xs[index], ys[index] = points[index].x, points[index].y
		end
		for index = 2, #points do
			local a, b = points[index - 1], points[index]
			lengths[index] = math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2)
			total = total + lengths[index]
		end
		walkLengths[points] = { lengths = lengths, total = total, count = #points, xs = xs, ys = ys }
	end
	reach = reach or ns.db.offPathTolerance
	local walked, best, found, along, after = 0, nil, nil, nil, nil
	for index = 2, #points do
		local a, b = points[index - 1], points[index]
		local dx, dy, length = b.x - a.x, b.y - a.y, lengths[index]
		local t = length > 0 and math.max(0, math.min(1, ((here.x - a.x) * dx + (here.y - a.y) * dy) / length ^ 2)) or 0
		local off = math.sqrt((a.x + t * dx - here.x) ^ 2 + (a.y + t * dy - here.y) ^ 2)
		local height = here.z and SegmentHeight(a, b, t)
		if here.map == a.map and off <= reach and (not best or off < best) and ns.SameFloor(height, here.z) then
			best, found, along, after = off, index, t, total - walked - t * length
		end
		walked = walked + length
	end
	return found, along, after, total, best
end
