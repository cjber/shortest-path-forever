---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end
local APIKit = assert(ForeverCore.APIKit)

-- This topology belongs exclusively to estimates: Planner.Plan mutates its cache between calls.
-- Never borrow the active journey's cache, path jobs, progress, waypoint or route drawing.
local plannerCache, knownSnapshot = {}, {}
-- legs are the planner's own, read only to build EstimateDetail's copies; they never leave this file.
---@type table<string, {at: number, seconds: number|false, legs?: SPFLeg[]}>
local estimates, order, slot = {}, {}, 1
local anchorSnapshot, context = {}, {}
local teleportReadySnapshot = {}
local estimateRevision = 0
local revisionPartyPortals

-- Incremental callers compare this after each estimate, which refreshes its context.
---@return integer
function ns.EstimateContextRevision()
	return estimateRevision
end
local CACHE_LIMIT, CACHE_MS = 256, 5000
-- Teleports are cast from where you stand, now: only an estimate that starts within this many yards of you counts
-- them. Anywhere else is a later leg of the caller's route, when their cooldowns are unknown.
local HERE = 15
local CONTEXT_KEYS = {
	"walkSpeed",
	"faction",
	"class",
	"otherFaction",
	"waterWalking",
	"docks",
	"routes",
	"taxiNodes",
	"taxiPaths",
	"portals",
	"teleports",
	"partyPortals",
	"landmasses",
	"baked",
	"hearthMinimumSavings",
	"teleportMinimumSavings",
}

-- Core/APIInput.lua checks what callers send and answers while there is nothing to read; the walk estimates share it.
local Input = assert(ns.APIInput, "Core/APIInput.lua loads first")
local Number, Point, Place, Quests = Input.Number, Input.Point, Input.Place, Input.Quests
local Stops = assert(ns.APIStops, "Core/APIStops.lua loads first")
local Loaded, Ready, Loading, None, Owner = Input.Loaded, Input.Ready, Input.Loading, Input.None, Input.Owner

-- Only this module owns the caller's itinerary. Journey handles one destination at a time.
-- A loop's walked counts the stops it has moved on from, which the map dims behind the player (Itinerary.lua).
---@type SPFAPIRoute?
local route
-- A loop is a whole zone's gathering round, sent once; any other route is a list a player reads.
local MAX_STOPS, MAX_LOOP_STOPS = 64, 2048
-- Why each owner's last journey ended, and when (GetTime); an owner's new journey forgets it.
---@type table<string, {reason: SPFAPIEnded, at: number}>
local ended = {}

-- Subscribe's hub (ForeverCore.APIKit): told once per burst what happened to guidance, after every change in it has
-- landed. Each channel is a comparable key the hub reads when it dispatches. The event channels count the notices
-- queued, so a caller hears the same changes it used to, and "active" is the answer itself, so a guide switched off and
-- on again within one burst stays quiet. "guidance" counts the arrow's own progress: a bend passed, the source walk
-- replaced, or the guideStops setting changing what the arrow draws. "replan" counts a plan worked out again: the first
-- one is ready, a new route replaced the followed one, or its walks were redrawn.
local notices = { started = 0, changed = 0, ended = 0, stop = 0, leg = 0, guidance = 0, replan = 0 }

---@param name "started"|"changed"|"ended"|"stop"|"leg"|"guidance"|"replan"
---@return fun(): integer|false
local function Counter(name)
	return function()
		return notices[name] ~= 0 and notices[name] or false
	end
end

local hub = APIKit.Hub("ShortestPathForever", {
	started = Counter("started"),
	changed = Counter("changed"),
	ended = Counter("ended"),
	stop = Counter("stop"),
	leg = Counter("leg"),
	guidance = Counter("guidance"),
	replan = Counter("replan"),
	active = function()
		return ns.IsJourneyGuided() == true
	end,
})

-- What subscribers were last told about, kept whether or not anyone listens: the destination (to tell a start from
-- a change), the owner and stop CurrentStop answers for, and Active().
---@type SPFPoint?
local guided
---@type string?
local stopOwner
---@type integer?
local stopIndex
local active = false

---@param kind "started"|"changed"|"ended"|"stop"|"leg"|"guidance"|"replan"
local function Notify(kind)
	notices[kind] = notices[kind] + 1
	hub.Queue()
end

---@param a SPFPoint?
---@param b SPFPoint?
local function SamePlace(a, b)
	return a == b or (a and b and a.map == b.map and a.x == b.x and a.y == b.y and a.z == b.z) or false
end

-- The stop and guide state as callers read them, compared with what subscribers last heard.
local function Settle()
	local owner, index = route and route.owner, route and route.index
	if owner ~= stopOwner or index ~= stopIndex then
		stopOwner, stopIndex = owner, index
		Notify("stop")
	end
	local now = ns.IsJourneyGuided() == true
	if now ~= active then
		active = now
		hub.Queue()
	end
end

-- JourneyGuide.lua: the guide started or stopped, which Active() reports.
function ns.GuideChanged()
	Settle()
end

-- Journey.lua: the leg under way moved on, skipped from the tracker or by another addon's SkipLeg. A stop changing
-- already says "changed"; this says the leg within the same stop is not the one a subscriber last read.
function ns.JourneyLegChanged()
	Notify("leg")
	-- The leg under way is also what Guidance reports, even if its point happens not to move.
	Notify("guidance")
end

-- UI/Arrow.lua: the bend under way moved on, the source walk was replaced, or guideStops changed what it draws. The
-- stop and leg are unchanged, so the public guidance read is the one that now answers differently.
function ns.GuideGuidanceChanged()
	Notify("guidance")
end

-- Journey.lua: the search settled a plan for the journey under way. The first plan is ready, a new route replaced the
-- followed one, or its walks were redrawn, so the legs Journey() reports, and where each starts and ends, may have
-- changed. The goal and the leg under way need not have.
function ns.JourneyReplanned()
	Notify("replan")
end

-- The stop after the current one; a loop's last leads back to its first.
---@param running SPFAPIRoute
local function After(running)
	return running.points[running.loop and running.index % #running.points + 1 or running.index + 1]
end

---@param point SPFPoint?
---@param reason? "arrived"|"cleared"|"skipped" -- why a nil point ended the journey
function ns.JourneyChanged(point, reason)
	if ns.ProgressJourneyChanged then
		ns.ProgressJourneyChanged(point, reason)
	end
	if not SamePlace(point, guided) then
		Notify(not point and "ended" or guided and "changed" or "started")
	end
	guided = point
	if not route then
		Settle()
		return
	end
	point = point and (point.stop or point)
	if point and point == After(route) then
		route.index, route.walked = route.index % #route.points + 1, route.walked + 1
	elseif not point or point ~= route.points[route.index] then
		ended[route.owner] = { reason = point and "replaced" or reason or "cleared", at = GetTime() }
		route = nil
	else
		Settle()
		return
	end
	Settle()
	ns.ItineraryChanged()
end

-- Journey.lua: the stop under way was reached ("arrived") or the planner settled a plan for it ("settled"), inside the
-- same call that did it (Core/APIStops.lua).
---@param phase "arrived"|"settled"
---@param point SPFPoint
---@return boolean? alive false when an observer replaced or ended the route, so the caller must not go on with it
function ns.JourneyStopObserved(phase, point)
	return Stops.Dispatch(phase, point, function()
		return route
	end)
end

-- A running route's stop was relabelled in place (API.RenameStop, from a guide renaming its step): the tracker names
-- it. The label is cosmetic, so a tracker that cannot draw is not this journey's problem.
local function Relabel()
	ns.RefreshTracker()
end

function ns.JourneyRelabeled()
	if ns.RefreshTracker then
		ns.core.SafeCall("journey relabel", Relabel)
	end
end

-- Corpse guidance uses its own normal policy while the queued route retains its policy.
---@return SPFRoutePolicy
function ns.JourneyRoutePolicy()
	return not (ns.Corpse and ns.Corpse.Active()) and route and route.policy or "normal"
end

-- Which addon owns the journey under way, if one does (Resume.lua keeps only the player's own).
---@return string?
function ns.JourneyOwner()
	return route and route.owner
end

---@param point SPFPoint
---@return SPFPoint?
function ns.NextJourneyStop(point)
	-- A door stands in for the stop inside its instance (JourneyInput.lua).
	point = point.stop or point
	return route and route.points[route.index] == point and After(route) or nil
end

-- Internal read-only map view; the public API never exposes these private world points.
---@return SPFPoint[]? points, integer? index, integer? walked walked is a loop's alone
function ns.JourneyStops()
	if route and #route.points > 1 then
		return route.points, route.index, route.loop and route.walked or nil
	end
end

---@class SPFPublicAPI
local API = { version = 2, minor = 17 }

local function Differs(a, b)
	for key, value in pairs(a) do
		if b[key] ~= value then
			return true
		end
	end
	for key, value in pairs(b) do
		if a[key] ~= value then
			return true
		end
	end
	return false
end

-- Absolute cooldown deadlines stay stable as the clock advances. A missing slot
-- means unavailable, and zero means ready, so expiry changes the routing input.
local function ReadyDiffers(a, b)
	for key, value in pairs(a or {}) do
		if not (b and b[key] == value) then
			return true
		end
	end
	for key in pairs(b or {}) do
		if not (a and a[key] ~= nil) then
			return true
		end
	end
	return false
end

-- The planner options from here and now; a changed context drops every cached estimate.
---@param from SPFPoint
---@param to SPFPoint
---@param policy? SPFRoutePolicy
local function Options(from, to, policy)
	local options = ns.PlanContext.Options(from, to, policy)
	local known, now, anchors = options.taxiKnown, options.now, options.anchors
	local readiness = options.teleportState or {}
	-- Discovery updates the same saved table in place; topology identity alone cannot detect it.
	local changed = Differs(known, knownSnapshot)
	local revisionChanged = changed
	if changed then
		plannerCache, knownSnapshot = {}, {}
		for id, value in pairs(known) do
			knownSnapshot[id] = value
		end
	end
	local x, y, _, map = ns.JourneyPosition()
	if not (x and map == from.map and (x - from.x) ^ 2 + (y - from.y) ^ 2 <= HERE ^ 2) then
		options.teleportReady = {}
	end
	if options.routePolicy ~= "walking" and ReadyDiffers(readiness, teleportReadySnapshot) then
		changed, revisionChanged = true, true
		teleportReadySnapshot = {}
		for index, value in pairs(readiness) do
			teleportReadySnapshot[index] = value
		end
	end
	for id, anchor in pairs(anchors) do
		local previous = anchorSnapshot[id]
		if not previous or previous.epoch ~= anchor.epoch or previous.period ~= anchor.period then
			changed, revisionChanged = true, true
		end
	end
	for id in pairs(anchorSnapshot) do
		if not anchors[id] then
			changed, revisionChanged = true, true
		end
	end
	-- Same multimodal planner and baked walks as the arrow's initial plan. Endpoint terrain searches
	-- are asynchronous and deliberately omitted: this is an estimate, not a settled walking path.
	options.cache, options.waterWalking = plannerCache, ns.JourneyWaterWalking()
	for _, name in ipairs(CONTEXT_KEYS) do
		if context[name] ~= options[name] then
			changed = true
			if name ~= "partyPortals" then
				revisionChanged = true
			end
		end
	end
	-- Party portals are intentionally unavailable from later itinerary origins.
	-- Compare their declaration at the player, so changing an estimate endpoint
	-- clears its cache without pretending the player's routing inputs changed.
	local party = x and y and map and ns.PartyPortalPlaces and ns.PartyPortalPlaces({ map = map, x = x, y = y }) or nil
	if revisionPartyPortals ~= party then
		revisionPartyPortals, revisionChanged = party, true
	end
	if revisionChanged then
		estimateRevision = estimateRevision + 1
	end
	if changed then
		estimates, order, slot, anchorSnapshot = {}, {}, 1, {}
		for id, anchor in pairs(anchors) do
			anchorSnapshot[id] = anchor
		end
		context = options
	end
	return options, now
end

-- Behind API.Estimate and EstimateDetail. Uncached, LuaJIT -joff: Auberdine -> Eastern Plaguelands 2.45 ms cold /
-- 0.51 ms warm; JIT compilation can make the first call ~4 ms. Callers should make at most one uncached call per
-- frame; AGF fetches its card estimates one per frame while its panel is open. Results are cached, 256 (origin
-- rounded to 0.0001, exact destination) for at most five seconds; cached calls measured ~0.003 ms.
---@param from SPFPoint
---@param to SPFPoint
---@param key string
---@param job? SPFPathJob the path job asking, whose plan pauses at the frame budget; nil plans whole
---@param walk? number|false the walk from `from` to `to` the journey's own search measured, in running yards; false
---when it found none. Without one the walk is the planner's lower bound.
---@param bound? boolean the soonest any route could arrive, `walk` being only a lower bound on the walk
---@param place? SPFNearbyPlace a Nearby place, whose ride endpoint walks are measured on its NPC's floor
---@param ceiling? number seconds the place's ranking has already beaten: its walks stop being measured once its time is
---above them, and that time, only a lower bound, stays out of the cache
local function Answer(from, to, key, job, walk, bound, place, ceiling)
	local options, now = Options(from, to)
	options.walks = walk ~= nil and { { from = from, to = to, cost = walk } } or nil
	options.lowerBound = bound or nil
	local cached = estimates[key]
	if cached and now >= cached.at and now - cached.at < CACHE_MS then
		if cached.seconds then
			return cached
		end
		return nil, "unreachable"
	end
	local generation = estimates
	local plan, partial
	if place then
		-- Only a Nearby ranking job passes a place.
		plan, partial =
			ns.NearbyRank.Plan(job --[[@as SPFPathJob]], options, place, walk, bound, ceiling and now + ceiling * 1000)
	else
		plan = ns.Planner.Plan(options, job)
	end
	local seconds = plan and math.max(0, (plan.arrive - now) / 1000) or nil
	local entry = { at = now, seconds = seconds or false, legs = plan and plan.legs }
	-- A plan that paused may answer for inputs another estimate has since replaced: it keeps its answer
	-- out of the cache that replaced them.
	if estimates == generation and not partial then
		if not estimates[key] then
			if order[slot] then
				estimates[order[slot]] = nil
			end
			order[slot] = key
			slot = slot % CACHE_LIMIT + 1
		end
		estimates[key] = entry
	end
	if seconds then
		return entry
	end
	return nil, "unreachable"
end

---@return { at: number, seconds: number|false, legs?: SPFLeg[] }?, SPFAPINoRoute?
local function Lookup(fromMap, fromX, fromY, toMap, toX, toY, job, walk, bound, place, ceiling)
	if not Ready() then
		if InCombatLockdown() then
			return nil, "combat"
		end
		return Loading()
	end
	local to = Point(toMap, toX, toY)
	if not to then
		return APIKit.Invalid()
	end
	local from, origin, refusal = Input.Origin(fromMap, fromX, fromY)
	if refusal then
		return nil, refusal
	end
	if not from then
		return APIKit.Invalid()
	end
	local key = string.format(
		"%s:%d:%.17g:%.17g:%s:%s:%s",
		origin,
		toMap,
		toX,
		toY,
		tostring(walk),
		tostring(bound == true),
		tostring(place ~= nil)
	)
	return Answer(from, to, key, job, walk, bound, place, ceiling)
end

-- Itinerary.lua draws the hops between later stops with this cheap planner; no terrain searches. It keeps each
-- hop's legs itself, so they stay out of the estimate cache the public API answers from.
---@param from SPFPoint
---@param to SPFPoint
---@param policy? SPFRoutePolicy
---@param job? SPFPathJob the path job asking, whose plan pauses at the frame budget; nil plans whole
---@return SPFLeg[]?
function ns.EstimateLegs(from, to, policy, job)
	local plan = ns.Planner.Plan((Options(from, to, policy)), job)
	return plan and plan.legs
end

-- API.Estimate for the addon's own callers, which ask from inside a path job (ns.Path.Run): an uncached plan pauses at
-- the frame budget instead of taking the asking frame. Same answers and cache as API.Estimate. walk is the walk there
-- the journey's own search measured (UI/NearbyRank.lua), so the time is the one the journey will show. With bound,
-- walk is only a lower bound on a walk still searched, and the answer the soonest any route could arrive.
---@param job SPFPathJob
---@param walk? number|false
---@param bound? boolean
---@param place? SPFNearbyPlace refine Nearby's transit endpoint walks on the NPC's floor
---@param ceiling? number with place, the seconds to beat: above them the answer is only a lower bound
---@return number?, SPFAPINoRoute?, SPFLeg[]?
function ns.EstimateIn(job, fromMap, fromX, fromY, toMap, toX, toY, walk, bound, place, ceiling)
	local entry, reason = Lookup(fromMap, fromX, fromY, toMap, toX, toY, job, walk, bound, place, ceiling)
	if not entry then
		return nil, reason
	end
	local seconds = entry.seconds --[[@as number]]
	return seconds, nil, entry.legs
end

-- Refine the winning route's endpoint walks before trusting its time. A short straight-line distance between
-- floors can hide a long detour, so keep planning on the measured cost until no candidate walk needs proof.
---@param job SPFPathJob
---@param from SPFPoint
---@param to SPFPoint
---@param measure fun(leg: SPFPendingWalk, options: SPFContextOptions): number|false|nil
---@return number?, SPFAPINoRoute?, SPFLeg[]?, boolean?
function ns.EstimateRouteIn(job, from, to, measure)
	local options, now = Options(from, to)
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
			return math.max(0, (plan.arrive - now) / 1000), nil, plan.legs, options.waterWalking
		end
		local cost = measure(pending, options)
		if cost == nil then
			return nil
		end
		walks[#walks + 1] = { from = pending.from, to = pending.to, cost = cost }
	end
end

function API.Estimate(fromMap, fromX, fromY, toMap, toX, toY)
	local entry, reason = Lookup(fromMap, fromX, fromY, toMap, toX, toY)
	if not entry then
		return nil, reason
	end
	return entry.seconds --[[@as number]] -- Lookup returns only answered entries.
end

-- Built on demand so plain estimates stay as cheap as before. Every table is new: a caller that edits or keeps
-- the result can never reach the planner's nodes or a later caller's copy.
function API.EstimateDetail(fromMap, fromX, fromY, toMap, toX, toY)
	local entry, reason = Lookup(fromMap, fromX, fromY, toMap, toX, toY)
	if not entry then
		return nil, reason
	end
	local legs, previous = {}, entry.at
	for index, leg in ipairs(entry.legs) do
		-- Planner legs carry arrival times; each span runs from the previous arrival, so it includes the wait.
		legs[index] = {
			mode = leg.mode,
			to = ns.LegLabel(leg),
			seconds = (leg.arrive - previous) / 1000,
			wait = leg.wait and leg.wait >= 60000 and leg.wait / 1000 or nil,
			newFlightPath = leg.mode == "walk" and leg.to.undiscovered or nil,
		}
		previous = leg.arrive
	end
	return {
		seconds = entry.seconds --[[@as number]],
		legs = legs,
	}
end

-- Core/APIWalks.lua owns walking searches and the identity of the data they use.
API.EstimateWalks = ns.EstimateWalks
API.WalkPath = ns.WalkPath
API.PlanRoute = ns.PlanRoute
API.NavVersion = ns.NavVersion
API.SuspendMapPins = ns.SuspendMapPins
API.ResumeMapPins = ns.ResumeMapPins
API.SetArrowShown = ns.SetArrowShown

---@param options SPFRouteSwitches
---@param checked? SPFPoint[] the stops' points, validated ahead by ns.RoutePoints
local function NavigateRoute(owner, stops, options, checked)
	local policy, loop = options.policy, options.loop or nil
	if not Owner(owner) or not Loaded() or not ns.db.journey or type(stops) ~= "table" then
		return false
	end
	local count = #stops
	if count < (loop and 2 or 1) or count > (loop and MAX_LOOP_STOPS or MAX_STOPS) or not ns.JourneyPosition() then
		return false
	end
	local points = checked or Stops.Points(stops, options)
	if not points then
		return false
	end
	-- Another owner asking for the place the journey already goes to hands the journey over: a guide or TomTom
	-- re-pointing at the destination under its own name used to stop the guide, take the native waypoint away and
	-- search again for a place that had not moved, so guidance blinked off and on while the journey scanned (#826).
	-- The stop, the progress and the drawn route stay; only who owns them changes. A route with several stops is a
	-- different itinerary, and a journey waiting behind a corpse run is not this submission's to take.
	if
		count == 1
		and ns.JourneyRoutePolicy() == policy
		and (route == nil or route.owner ~= owner)
		and (route == nil or #route.points == 1)
		and ns.HasJourney
		and ns.HasJourney()
		and not (ns.Corpse and ns.Corpse.Active())
	then
		local goal = ns.JourneyGoal and ns.JourneyGoal()
		goal = goal and (goal.stop or goal)
		local stop = points[1]
		if goal and goal.map == stop.map and goal.x == stop.x and goal.y == stop.y then
			local redraw = goal.unmarked ~= stop.unmarked or goal.tourLine ~= stop.tourLine
			goal.unmarked, goal.tourLine = stop.unmarked, stop.tourLine
			if route then
				ended[route.owner] = { reason = "replaced", at = GetTime() }
			end
			ended[owner] = nil
			-- Keep the tracked stop's identity so journey events still match it after the handover.
			route = { owner = owner, points = { goal }, index = 1, policy = policy, walked = 0 }
			Settle()
			if redraw and ns.RefreshRouteLines then
				ns.RefreshRouteLines()
			end
			return true
		end
	end
	-- Validate and copy every stop before replacing guidance. Caller mutations cannot redirect a journey.
	if route and route.owner ~= owner then
		ended[route.owner] = { reason = "replaced", at = GetTime() }
	end
	if
		route
		and route.owner == owner
		and route.policy == policy
		and route.loop == loop
		and ns.HasJourney
		and ns.HasJourney()
		and not (ns.Corpse and ns.Corpse.Active())
		and ns.ResubmitRoute
		and ns.ResubmitRoute(route, points)
	then
		return true
	end
	ended[owner] = nil
	route = { owner = owner, points = points, index = 1, policy = policy, loop = loop, walked = 0 }
	ns.ItineraryChanged()
	return ns.StartJourney(points[1], policy)
end

---@param owner string
---@param stops SPFAPIStop[]
---@param options? SPFAPIRouteOptions
---@return boolean|nil, ForeverCoreAPIInvalid?
function API.NavigateRoute(owner, stops, options)
	local switches = Input.RouteOptions(options)
	if not switches then
		return APIKit.Invalid()
	end
	return not InCombatLockdown() and NavigateRoute(owner, stops, switches)
end

-- A saved route restored at login (Journey/Resume.lua) validates its stops first, in a path job: one stop to each
-- checkpoint, so the frame budget holds however many there are. Nil when a stop is refused.
---@param stops SPFAPIStop[]
---@param checkpoint fun()
---@return SPFPoint[]?
function ns.RoutePoints(stops, checkpoint)
	return Stops.Points(stops, assert(Input.RouteOptions()), checkpoint)
end

-- The route those points came from, started as API.NavigateRoute starts it.
---@param owner string
---@param stops SPFAPIStop[]
---@param points SPFPoint[]
---@return boolean
function ns.NavigateCheckedRoute(owner, stops, points)
	return not InCombatLockdown() and NavigateRoute(owner, stops, assert(Input.RouteOptions()), points)
end

function API.Navigate(owner, map, x, y, title, kind)
	local stop = { map = map, x = x, y = y, title = title, kind = kind }
	return not InCombatLockdown() and NavigateRoute(owner, { stop }, assert(Input.RouteOptions()))
end

local pickGuideWait
-- The player's own pick of a place mid-fight (UI/Nearby.lua), planned when the fight ends. The public calls are
-- refused then (docs/api.md).
---@param stop SPFAPIStop
---@return boolean
function ns.PickInCombat(stop)
	local owner = "Shortest Path Forever"
	local accepted = NavigateRoute(owner, { stop }, assert(Input.RouteOptions()))
	if accepted then
		ns.PlayerPicked()
		-- Reusing a route preserves its guidance state. A player pick asks to resume it after combat.
		if not ns.IsJourneyGuided() then
			pickGuideWait = pickGuideWait or CreateFrame("Frame")
			local pickedRoute, pickedGoal = route, ns.JourneyGoal()
			pickGuideWait:SetScript("OnEvent", function(self)
				self:UnregisterEvent("PLAYER_REGEN_ENABLED")
				self:SetScript("OnEvent", nil)
				if route == pickedRoute and ns.JourneyGoal() == pickedGoal then
					API.Resume(owner)
				end
			end)
			pickGuideWait:RegisterEvent("PLAYER_REGEN_ENABLED")
		end
	end
	return accepted
end

function API.CurrentStop(owner)
	if not Loaded() then
		return Loading()
	end
	if Owner(owner) and route and route.owner == owner then
		return route.index
	end
	return None()
end

function API.Cancel(owner)
	if not API.CurrentStop(owner) then
		return false
	end
	ns.ClearJourney()
	ended[owner] = { reason = "cancelled", at = GetTime() }
	return true
end

-- Mountbound already submits its own step through Navigate. This preference
-- lets its bridge respect the Guides checkbox without taking over its quest engine.
function API.MountboundFollowing()
	return not ns.db or ns.db.mountbound ~= false
end

function ns.RefreshMountbound()
	if not API.MountboundFollowing() then
		API.Cancel("Mountbound")
	end
	local guide = _G["Mountbound"]
	if type(guide) == "table" and type(guide.RefreshShortestPathIntegration) == "function" then
		return guide:RefreshShortestPathIntegration()
	end
	return false
end

function ns.ResumeMountbound()
	if not API.MountboundFollowing() then
		ns.SetOption("mountbound", true)
		return API.CurrentStop("Mountbound") ~= nil
	end
	return ns.RefreshMountbound()
end

-- A corpse run is the journey under way while you are a ghost. Corpse.Info already names it, its one plan and the
-- step under way, so the run is read as the tracker draws it; the journey waiting behind it keeps its goal.
---@return SPFAPIJourney?
local function CorpseJourney()
	local title, _, plan, index = ns.Corpse.Info()
	local point = ns.Corpse.Point()
	local goal = point and ns.JourneyGoalDetails(Place, point)
	if not (title and plan and goal and index) then
		return nil
	end
	goal.title = title
	return {
		owner = nil,
		goal = goal,
		legs = ns.JourneyLegDetails(plan, index, Place),
		index = index,
		guided = ns.IsJourneyGuided() == true,
		secondsLeft = ns.JourneyTime(plan.legs, index) / 1000,
	}
end

-- Copy the journey under way; its first plan has nothing to read until ready.
---@return SPFAPIJourney?, SPFAPINotReady?
function API.Journey()
	if not Loaded() then
		return Loading()
	end
	if ns.Corpse and ns.Corpse.Active() then
		local run = CorpseJourney()
		if run then
			return run
		end
		-- A run with no corpse place or plan has nothing to read: the tracker likewise shows no run until it can.
		return Loading()
	end
	local goal = ns.JourneyGoal()
	if not goal then
		return None()
	end
	local plan, index = ns.JourneyPlan()
	index = index or 1
	if not plan and select(4, ns.JourneyStatus()) then
		return Loading()
	end
	local place = ns.JourneyGoalDetails(Place, goal)
	if not place then
		return None()
	end
	return {
		owner = ns.JourneyOwner(),
		goal = place,
		legs = plan and ns.JourneyLegDetails(plan, index, Place) or {},
		index = index,
		guided = ns.IsJourneyGuided() == true,
		secondsLeft = plan and ns.JourneyTime(plan.legs, index) / 1000 or 0,
	}
end

-- What a consumer driving its own route reads to tell busy, still working, failed and blocked apart.
---@return SPFAPIJourneyState?, SPFAPINotReady?
function API.JourneyState()
	if not Loaded() then
		return Loading()
	end
	return Stops.State(route)
end

-- A synchronous, owner-scoped per-stop observer: called inside the planner's own step, so what it reads is what the
-- phase is about. Subscribe's coalesced next-frame changes cannot say which stop, or whether the plan behind an
-- arrival was a measured one.
---@param owner string
---@param callback fun(phase: "arrived"|"settled", index: integer, stop: SPFAPIObservedStop, state: SPFAPIJourneyState)
---@return (fun())?, ForeverCoreAPIInvalid?
function API.ObserveStops(owner, callback)
	if not Owner(owner) or type(callback) ~= "function" then
		return APIKit.Invalid()
	end
	return Stops.Observe(owner, callback)
end

---@return SPFAPIGuidance?, SPFAPIGuidanceReason?
function API.Guidance()
	if not Loaded() then
		return Loading()
	end
	return ns.JourneyGuidance(Place)
end

-- Only the owner may steer its journey, and only while the player is alive to be guided: a corpse run is the
-- player's own guidance and the owner's journey waits behind it.
---@param owner string
---@return boolean
local function Steerable(owner)
	return Owner(owner)
		and route ~= nil
		and route.owner == owner
		and ns.JourneyGoal() ~= nil
		and not (ns.Corpse and ns.Corpse.Active())
end

-- Pause guidance while preserving the goal and route for Resume.
---@param owner string
---@return boolean
function API.Pause(owner)
	if not (Loaded() and not InCombatLockdown() and Steerable(owner)) or not ns.IsJourneyGuided() then
		return false
	end
	ns.ToggleJourneyGuide()
	return true
end

---@param owner string
---@return boolean
function API.Resume(owner)
	if not (Loaded() and not InCombatLockdown() and Steerable(owner)) or ns.IsJourneyGuided() then
		return false
	end
	ns.ToggleJourneyGuide()
	return true
end

-- Advance the current leg through the tracker menu action.
---@param owner string
---@param index? integer
---@return boolean
function API.SkipLeg(owner, index)
	if not (Loaded() and Steerable(owner)) or (index ~= nil and not (Number(index) and index % 1 == 0)) then
		return false
	end
	return ns.SkipJourneyStep(index) == true
end

-- Resume the displayed RestedXP guide through the same action as its tracker menu.
---@return true?, ("none"|"combat")?
function API.ResumeRestedXP()
	if not Loaded() then
		return nil, "none"
	end
	if InCombatLockdown() then
		return nil, "combat"
	end
	if ns.ResumeRestedXP() ~= true then
		return nil, "none"
	end
	return true
end

-- Relabel a running route's stop in place: a guide renames a step whose position did not move, which must not cost a
-- replan. renamePoints says which later stops are that same place, so they keep the name too. The titles only a
-- multi-stop route draws stay as they were.
---@param owner string
---@param index integer the stop to rename, usually API.CurrentStop
---@param title string
---@param renamePoints? fun(point: SPFPoint): boolean?
---@return boolean
function API.RenameStop(owner, index, title, renamePoints)
	if not Owner(owner) or not route or route.owner ~= owner or type(title) ~= "string" then
		return false
	end
	if (title ~= "" and not canaccessvalue(title)) or not route.points[index] then
		return false
	end
	-- Our own points, written before the guard above saw them: nothing to re-read here.
	local current, shares = route.points[index], nil
	if renamePoints then
		shares = {}
		for _, point in ipairs(route.points) do
			shares[point] = not not renamePoints(point)
		end
	end
	for _, point in ipairs(route.points) do
		if point == current or (shares and shares[point]) then
			point.label = title
		end
	end
	ns.JourneyRelabeled()
	return true
end

-- A guide's step moved on without moving the player (a turn-in at the same NPC): the stop under way now stands for
-- other quests. Its lines are read live from the client, so only the stop's quest list and any action lines change.
-- Not part of the public API: the Guidelime, RestedXP and TomTom bridges use it to keep a stop's objectives current.
---@param owner string
---@param index integer the stop to update, usually API.CurrentStop
---@param quests? number[] the quests the stop now stands for; nil clears them
---@param details? string[] the stop's own action lines, as API.NavigateRoute's tooltip gives them; nil clears them
---@return boolean
function ns.SetStopQuests(owner, index, quests, details)
	if not Owner(owner) or not route or route.owner ~= owner then
		return false
	end
	local point = route.points[index]
	if not point then
		return false
	end
	local ids
	if quests ~= nil then
		if type(quests) ~= "table" or not Quests(quests) then
			return false
		end
		ids = {}
		for quest = 1, #quests do
			ids[quest] = quests[quest]
		end
	end
	local lines
	if details ~= nil then
		if type(details) ~= "table" then
			return false
		end
		lines = {}
		for line = 1, #details do
			if type(details[line]) ~= "string" then
				return false
			end
			lines[line] = details[line]
		end
		if not lines[1] then
			lines = nil
		end
	end
	point.questIDs, point.questID, point.details = ids, nil, lines
	-- The map's marks, the game's quest pins it hides and the arrow all read the stop's quests. RefreshRouteLines
	-- repaints the map and minimap without replanning; the arrow re-reads its lines.
	if ns.RefreshRouteLines then
		ns.RefreshRouteLines()
	end
	if ns.RefreshArrowLines then
		ns.RefreshArrowLines()
	end
	return true
end

function API.Ended(owner)
	if not Loaded() then
		return Loading()
	end
	local entry = Owner(owner) and ended[owner]
	if entry then
		return entry.reason, entry.at
	end
	return None()
end

-- Core/Progress.lua's travel journal, by the field its snapshot keeps. The API names the metrics and Progress keeps
-- the totals; the journal records no event time, so eventUnix is left out rather than invented.
local TRAVEL_METRICS = {
	{ metric = "distance_yards", field = "walkedYards" },
	{ metric = "routes_completed", field = "routesCompleted" },
	{ metric = "transports_used", field = "transportsUsed" },
	{ metric = "flights_taken", field = "flightsTaken" },
	{ metric = "portals_used", field = "portalsUsed" },
}

-- This character's own travel records, one fresh row per metric (Core/Progress.lua keeps them).
---@return SPFAPIStat[]?, SPFAPINotReady?
function API.Stats()
	if not Loaded() then
		return Loading()
	end
	local stats = ns.TravelStats()
	if not stats then
		return Loading()
	end
	local rows = {}
	for index, entry in ipairs(TRAVEL_METRICS) do
		rows[index] = {
			addon = "ShortestPathForever",
			metric = entry.metric,
			subject = "all",
			value = stats[entry.field],
		}
	end
	return rows
end

API.Subscribe = hub.Subscribe

-- Anyone's journey counts, the player's own included, so a caller can ask before replacing it.
function API.Active()
	return ns.IsJourneyGuided() == true
end

ShortestPathForever = ShortestPathForever or {}
ShortestPathForever.API = API
if (ForeverCore.APIKit.minor or 1) >= 2 then
	ForeverCore.APIKit.Publish("ShortestPathForever", API)
end
