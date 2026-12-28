---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end
local L = ns.L
local Bearing = ns.JourneyBearing

-- A map click with the journey key held: the fastest way there from here, by foot, flight, boat, zeppelin, tram and
-- portal,
-- with the boats' live waits. JourneySearch.lua finds the way; this follows it: the goal, the route and how far
-- along it you are, Guide and the frame driver. The tracker owns the list; closing the map leaves the journey running.
local REPLAN_EVERY = 5
local REPLAN_DUE = REPLAN_EVERY - 0.5 -- from here Itinerary.lua leaves the frames to the timed replan
local DRAW_EVERY = 0.5

local goal, result
-- The held route can guide while its replacement plans, but it cannot complete the new stop.
local replacingGoal, journeyHeld = false, false -- journeyHeld: suspended with waitingGuided kept
local policyChanged, transportChanged
local nextPoint
local progress = { index = 1 }
local withoutHearth = false
---@class SPFJourneyDriver : Frame
---@field elapsed number
---@field replannedAt? number GetTime of the last timed replan
---@field speed? number run speed seen on the last frame
---@field progressElapsed number
---@field riding? number
---@field flying? boolean
---@field drawAt? number
---@field drawX? number
---@field drawY? number
---@field drawMap? number
---@type SPFJourneyDriver
local driver
local ARRIVAL = 15
local Search, Guide = ns.JourneySearch, ns.JourneyGuide
local RefreshTracker, StopGuide = Guide.RefreshTracker, Guide.Stop
---@class SPFTrackingReport
---@field waypoint? boolean
---@field waypointChanged? boolean
---@field captureStop? fun(): boolean
---@field superTracking? boolean
---@type SPFTrackingReport?
local pendingTracking
-- Whether the waypoint slot holds another addon's pin, or one whose ownership is still being resolved. That pin
-- going is not the player's doing.
local foreignPin = false
-- A walk whose drawn line runs this many yards above or below the floor you are on (Floor.lua) is not the one you are
-- on: it is on another floor of the same spot. The walking search's own height tolerance.
local OTHER_FLOOR = 10
-- Water Walking, Levitate and the Elixir of Water Walking make water ground. A spell you know counts too: the step
-- asks you to cast it.
local WATER_AURAS = { 546, 1706, 11319 }
local WATER_SPELLS = { 546, 1706 }
local WALK_FAILURE = ns.WalkFailure

-- While you are a ghost, Corpse.lua's run borrows the route drawing, the tracker and Guide; the journey waits.
local function CorpseRun()
	return ns.Corpse ~= nil and ns.Corpse.Active()
end

local function Suspended()
	return ns.JourneySuspended ~= nil and ns.JourneySuspended() == true
end
---@return boolean
function ns.HasJourney()
	return goal ~= nil or CorpseRun()
end

-- The plan being followed and the step under way, whatever the tracker shows (paused or behind a corpse run).
-- departed: the player has boarded that step's transport.
---@return SPFPlan? plan, integer index, boolean? departed
function ns.JourneyPlan()
	return result, progress.index, progress.departed
end

-- Where the journey goes, also while it waits behind a corpse run; nil with no journey.
---@return SPFPoint?
function ns.JourneyGoal()
	return goal
end

function ns.JourneyWithoutHearth()
	return withoutHearth
end

function ns.TravelPolicyChanged()
	policyChanged = true
	if ns.ItineraryChanged then
		ns.ItineraryChanged(true)
	end
	if ns.ServicesChanged then
		ns.ServicesChanged()
	end
	ns.WakeTravel()
end

-- An avoided transport (Journey/AvoidTransport.lua) changed the planner's inputs: replan, and drop a route that
-- may use it.
function ns.TransportAvoided()
	transportChanged = goal ~= nil
	ns.TravelPolicyChanged()
end

-- Whether journeys may use the Hearthstone. The saved switch, flipped from the tracker's journey menu and the map's
-- innkeeper button (UI/HearthPin.lua); off, class teleports and bind items still apply (Transport/Teleports.lua).
---@return boolean
function ns.HearthstoneEnabled()
	return ns.db == nil or ns.db.useHearthstone ~= false
end

---@param enabled boolean
function ns.SetHearthstoneEnabled(enabled)
	if not ns.db then
		return
	end
	ns.db.useHearthstone = enabled == true
	-- Turning it back on forgives a Hearthstone step skipped by hand earlier in this journey.
	if ns.db.useHearthstone then
		withoutHearth = false
	end
	ns.TravelPolicyChanged()
	RefreshTracker()
	if ns.RefreshHearthPin then
		ns.RefreshHearthPin()
	end
end

function ns.ToggleHearthstone()
	ns.SetHearthstoneEnabled(not ns.HearthstoneEnabled())
end

-- What a yard of water costs a walk, in yards on land: 1 when you walk on it, with the spell to cast first when none is
-- up, else the swim. Shared by the public estimator and the guided planner.
---@return number cost, number? spell
function ns.JourneyWaterCost()
	if ns.db.useWaterWalking == false then
		return ns.PlanContext.SwimCost()
	end
	for _, id in ipairs(WATER_AURAS) do
		if C_UnitAuras.GetPlayerAuraBySpellID(id) then
			return 1
		end
	end
	for _, id in ipairs(WATER_SPELLS) do
		-- IsPlayerSpell is a deprecation fallback, defined only while the loadDeprecationFallbacks CVar is on.
		if C_SpellBook.IsSpellKnown(id) then
			return 1, id
		end
	end
	return ns.PlanContext.SwimCost()
end

-- The player's world position, from UnitPosition or the map the client puts the player on. The client may withhold
-- UnitPosition from addons (its values are secret) while the map APIs still answer with the same place; the journey,
-- its route, the minimap and the arrow then keep working instead of silently waiting for a sample that never comes
-- (#553).
---@return number? x, number? y, number? z, number? map
function ns.PlayerPosition()
	local x, y, z, map = UnitPosition("player")
	if canaccessvalue(x) and canaccessvalue(y) and canaccessvalue(map) and x and y and map then
		return x, y, canaccessvalue(z) and z or nil, map
	end
	local uiMap = C_Map.GetBestMapForUnit("player")
	if not (uiMap and canaccessvalue(uiMap)) then
		return nil
	end
	local position = C_Map.GetPlayerMapPosition(uiMap, "player")
	if not (position and canaccessvalue(position)) then
		return nil
	end
	local mapX, mapY = position:GetXY()
	if not (canaccessvalue(mapX) and canaccessvalue(mapY)) or not (mapX and mapY) then
		return nil
	end
	local continent, world = C_Map.GetWorldPosFromMapPos(uiMap, CreateVector2D(mapX, mapY))
	if not (continent and world and canaccessvalue(continent) and canaccessvalue(world)) then
		return nil
	end
	x, y = world:GetXY()
	if not (canaccessvalue(x) and canaccessvalue(y)) or not (x and y) then
		return nil
	end
	return x, y, nil, continent
end

-- Planning, Guide and lines share this gate. UnitPosition's third value is no floor to plan from, so the player's
-- height is unknown here.
---@return number? x, number? y, nil z, number? map
function ns.JourneyPosition()
	local x, y, _, map = ns.PlayerPosition()
	return x, y, nil, map
end

local function Here()
	local x, y, _, map = ns.JourneyPosition()
	return x and { map = map, x = x, y = y }
end

local function Near(node, reach)
	local x, y, _, map = ns.JourneyPosition()
	if not (x and y and map == node.map and (x - node.x) ^ 2 + (y - node.y) ^ 2 <= (reach or ARRIVAL) ^ 2) then
		return false
	end
	-- The goal under or over you is not reached: crossing the Ruins of Lordaeron's hall above a stop in the Undercity
	-- never arrives there. Where the floor is unknown, the spot alone decides, as before. Only the goal: a dock's or
	-- a landing's height is the transport's, and boarding and landing have their own tests.
	local atGoal = goal and node.z and node.map == goal.map and node.x == goal.x and node.y == goal.y
	local height = atGoal and map and ns.Floor and ns.Floor.Height(map, x, y)
	return not (height and math.abs(height - node.z) > OTHER_FLOOR)
end

---@type SPFRoutePolicy
local journeyPolicy = "normal"

-- A report held back belongs to the journey it arrived in. Once another starts or it ends, only the guide still
-- answers the waypoint, and the focus it named starts nothing.
local function ForgetPendingFocus()
	if pendingTracking then
		pendingTracking.waypointChanged = nil
		if ns.FocusedTrackingReset then
			ns.FocusedTrackingReset()
		end
	end
end

---@param reason "arrived"|"cleared"|"skipped"
local function EndJourney(reason)
	ForgetPendingFocus()
	Search.Reset()
	goal, result, nextPoint = nil, nil, nil
	Bearing.Reset()
	replacingGoal, journeyHeld = false, false
	transportChanged = nil
	ns.AvoidTransport.Forget()
	journeyPolicy = "normal"
	withoutHearth = false
	if ns.JourneyChanged then
		ns.JourneyChanged(nil, reason)
	end
	progress.index, progress.departed = 1, false
	driver:Hide()
	if not CorpseRun() then
		StopGuide(reason)
		ns.SetJourneyRoute(nil)
	end
	RefreshTracker()
end

---@param hold? boolean false for the addon's own clears, which do not hold off automatic starts inside an instance
function ns.ClearJourney(hold)
	if ns.JourneyHoldClear then
		ns.JourneyHoldClear(hold)
	end
	EndJourney("cleared")
end

---@param reason "arrived"|"skipped"
local function AdvanceStop(reason)
	nextPoint = ns.NextJourneyStop and ns.NextJourneyStop(goal)
	if not nextPoint then
		EndJourney(reason)
	end
end

-- Completion may run inside a planner callback. Start at most one next stop on the driver's next step,
-- after that callback unwinds; coincident stops must never recurse through the whole route in one frame.
local function Arrive()
	local reached = goal
	if ns.JourneyStopObserved then
		local alive = ns.JourneyStopObserved("arrived", reached)
		-- An observer may cancel, replace or hand over the route: that journey, not this arrival, is what goes on.
		if alive == false or goal ~= reached then
			return
		end
	end
	AdvanceStop("arrived")
end

local function UpdateProgress()
	if not (goal and result) or replacingGoal or nextPoint or CorpseRun() then
		return
	end
	local inside = goal.hold and ns.StopInside(goal)
	local canReach = ns.CanReachJourneyStop()
	local changed, riding, flying = ns.JourneyProgressChanged(goal, result, progress, inside, canReach)
	if not changed then
		return
	end
	if inside then
		Guide.Pause(goal)
		return
	end
	-- A dungeon's door is reached by going in (EnteredInstance), never by standing beside it: the stop it stands for
	-- is inside, and the next stop may be too.
	local reach
	if not goal.hold and not goal.entrance then
		-- The player's own arrival distance is for the journey's final destination. The stops before the last on a
		-- multi-stop route keep the fixed 15 yards.
		local final = not (ns.NextJourneyStop and ns.NextJourneyStop(goal))
		reach = final and ns.db.arrivalDistance or nil
		if canReach and Near(goal, reach) then
			Arrive()
			return
		end
	end
	if
		ns.AdvanceJourneyProgress(result.legs, progress, goal, riding, flying, Near, Guide, reach, not canReach)
		or goal.entrance
	then
		return
	end
	Arrive()
end

-- Going in through the door of the instance a journey's stop is inside completes that stop.
local function EnteredInstance()
	if goal and goal.entrance and not nextPoint and select(8, GetInstanceInfo()) == goal.entrance then
		Arrive()
		if nextPoint then
			ns.StartJourney(nextPoint, journeyPolicy)
		end
	end
end

---@return boolean
function ns.IsJourneyGuided()
	return Guide.Active() and not Suspended()
end

-- costError says why no walk could be measured, if one could not; loading says a first search is still working or
-- waiting for the floor it starts on. timing is the search's own clock since the journey started, to its first and
-- latest route (JourneySearch.lua).
---@return boolean pending, integer settleRound, string? costError, boolean loading, table? timing, boolean replanning
function ns.JourneyStatus()
	local pending, settleRound, costError, loading = Search.Status()
	return pending > 0, settleRound, costError, loading, Search.timing, Search.Replanning()
end

local function StartGuide()
	Guide.Start()
	if not Bearing.Show() then
		UpdateProgress()
	end
	if ns.RefreshJourneyPin then
		ns.RefreshJourneyPin()
	end
end

function ns.ToggleJourneyGuide()
	if Guide.Active() then
		StopGuide()
	elseif CorpseRun() then
		Guide.Start()
		ns.Corpse.Steer()
	elseif goal and not Suspended() then
		StartGuide()
	end
	RefreshTracker()
	-- The goal's pin is gold while Guide tracks it and bronze while the route waits unguided.
	if ns.RefreshJourneyPin then
		ns.RefreshJourneyPin()
	end
end

---@return number?
function ns.JourneyMapID()
	local place = CorpseRun() and ns.Corpse.Point() or goal
	local location = place and ns.Locate(place)
	return location and location.uiMap
end

-- The journey's name. `formatPlace` wraps the place this addon named inside the same locale sentence; a caller's
-- own title (`routeTitle`) keeps its words, since only a title this addon built knows where its place sits.
---@param point SPFPoint
---@param formatPlace? fun(place: string): string
---@return string
function ns.JourneyTitle(point, formatPlace)
	local function place(text)
		return formatPlace and formatPlace(text) or text
	end
	if point.routeTitleFormat and point.stopLabel then
		return string.format(point.routeTitleFormat, point.number, point.routeCount, place(point.stopLabel))
	end
	if point.routeTitle then
		return point.routeTitle
	end
	return string.format(L["Journey to %s"], place(ns.PlaceLabel(point)))
end

-- Shared by the tracker and the goal pin, including on a fullscreen map. `formatPlace` asks for the places in the
-- title and each step already wrapped in the tracker's colour; the plain text is left as it is.
---@param formatPlace? fun(place: string): string
---@return string? title, SPFRow[]? rows, SPFPlan? plan, number? index, boolean? loading
function ns.JourneyInfo(formatPlace)
	if Suspended() then
		return nil
	elseif CorpseRun() then
		return ns.Corpse.Info(formatPlace)
	elseif not goal or Guide.Paused() then
		return nil
	end
	local title = ns.JourneyTitle(goal, formatPlace)
	local rows = {}
	local _, _, costError, loading = Search.Status()
	-- Only this goal's own steps: a new goal lists none until its plan lands, never the journey it replaced.
	if result then
		ns.StepRows(rows, result, progress.index, formatPlace, loading)
	elseif loading then
		rows[1] = { key = "searching", text = L["Finding the fastest way…"], grey = true }
	else
		rows[1] = (costError ~= "error" and ns.AvoidTransport.Row(goal))
			or { key = "unreachable", text = costError and WALK_FAILURE[costError] or L["No way there from here."] }
	end
	return title, rows, result, progress.index, loading
end

-- The height of a walk's segment from a to b at t along it, from whichever ends have one.
local function SegmentHeight(a, b, t)
	local az, bz = a.z or a.ground, b.z or b.ground
	if az and bz then
		return az + t * (bz - az)
	end
	return az or bz
end

-- Where here falls on a walk: the segment ending at points[index], how far along it (t), and the yards still to walk
-- from there, or nil when here is farther from the walk than reach. Measured walks share the saved tolerance for
-- replanning, rejoining and corpse runs. Unmeasured walks rejoin at the nearest point, and arrival keeps its own
-- distance check. A player with a known height can only match a segment on the same floor.
-- Segment lengths of a walk, built once per points table: OnWalk runs on every progress tick for the same
-- walk, and rebuilding them allocated a table and re-rooted every segment each time (WFA-13). Weak keys let
-- a replaced walk's lengths go with it. The cache keeps each point's coordinates too, so a points table edited
-- in place is measured again; comparing them costs no square roots and allocates nothing.
local walkLengths = setmetatable({}, { __mode = "k" })
local function OnWalk(points, here, reach)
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
		if
			here.map == a.map
			and off <= reach
			and (not best or off < best)
			and not (height and math.abs(height - here.z) > OTHER_FLOOR)
		then
			best, found, along, after = off, index, t, total - walked - t * length
		end
		walked = walked + length
	end
	return found, along, after, total, best
end

ns.OnWalk = OnWalk -- Corpse.lua trims its walk the same way.
-- The route last handed to the map, kept so a retime moves its arrival without redrawing it, and a first search's
-- rough route, drawn while nothing is followed yet until a followable route or a new search replaces it.
local drawn, rough
local function Refresh()
	local remaining
	if result then
		remaining = { now = result.now, arrive = result.arrive, legs = {} }
		for index = progress.index, #result.legs do
			remaining.legs[#remaining.legs + 1] = result.legs[index]
		end
		-- Drop passed segments while keeping the measured segment underfoot intact.
		local leg, here = remaining.legs[1], Here()
		if here then
			driver.drawAt, driver.drawX, driver.drawY, driver.drawMap = GetTime(), here.x, here.y, here.map
		end
		if leg and leg.mode == "walk" and here then
			local points = leg.walkPoints or ns.Planner.WalkPoints(leg.from, leg.to)
			-- A walk still being searched may be the one it replaces, which you have strayed from: join it where it is
			-- nearest.
			local found = OnWalk(points, here, not leg.measured and math.huge or nil)
			if found and (not leg.measured or found > 2) then
				local ahead = { leg.measured and points[found - 1] or here }
				for index = found, #points do
					ahead[#ahead + 1] = points[index]
				end
				remaining.legs[1] = setmetatable({ walkPoints = ahead }, { __index = leg })
			end
		end
	end
	if not CorpseRun() then
		drawn = remaining
		ns.SetJourneyRoute(goal, remaining or goal and rough)
	end
	RefreshTracker()
end

---@return boolean
function ns.IsFarmingJourney()
	return ns.Farming ~= nil and ns.JourneyOwner ~= nil and ns.Farming.Owns(ns.JourneyOwner())
end

local function CanSkip()
	return goal ~= nil and result ~= nil and not (replacingGoal or nextPoint or CorpseRun() or InCombatLockdown())
end

-- Pass a farming tour's stop without having reached it. The driver plans the next one on its next update.
---@param expectedGoal SPFPoint the stop the menu was opened on
---@return boolean
function ns.SkipJourneyStop(expectedGoal)
	if not (CanSkip() and goal == expectedGoal and ns.IsFarmingJourney()) then
		return false
	end
	AdvanceStop("skipped")
	return true
end

-- Advance only the current leg. A refused Hearthstone stays out of this journey's later plans,
-- which still start at the player's actual position.
---@param index integer?
---@return boolean
function ns.SkipJourneyStep(index)
	if not CanSkip() then
		return false
	end
	local current = progress.index
	if index ~= nil and index ~= current then
		return false
	end
	if not result.legs[current] then
		return false
	end
	-- Completing a farming stop's last leg by hand is no arrival: the tour accepts it only as a skip.
	if current == #result.legs and ns.IsFarmingJourney() then
		return ns.SkipJourneyStop(goal)
	end
	if result.legs[current].teleport and result.legs[current].teleport.bind then
		withoutHearth = true
	end
	progress.index = current + 1
	progress.departed = false
	if progress.index > #result.legs then
		Arrive()
	else
		UpdateProgress()
	end
	Refresh()
	-- The leg under way moved on without the goal changing: subscribers hear "leg" (Core/API.lua).
	if ns.JourneyLegChanged then
		ns.JourneyLegChanged()
	end
	return true
end

local SamePlace = Search.SamePlace

-- Everything the search changes about what to follow arrives here, possibly while it is being started or stepped.
---@param route SPFPlan?
---@param news SPFSearchNews
local function Follow(route, news)
	if news == "searching" or news == "rough" then
		-- The rough line is display-only.
		rough = news == "rough" and route or nil
		return Refresh()
	end
	if news == "route" then
		result, rough = route, nil
		replacingGoal = false
		if route and not transportChanged then
			ns.AvoidTransport.Forget()
		end
		progress.index, progress.departed = 1, false
		Guide.Retarget()
		if result then
			Bearing.Reset()
		elseif not Bearing.Failed(goal) then
			StopGuide()
		end
		-- The plan is ready or has been replaced: the legs Journey() reports, and where each starts and ends, may
		-- differ from the last answer, whether or not the goal changed.
		if ns.JourneyReplanned then
			ns.JourneyReplanned()
		end
	elseif news == "walks" then
		Guide.Retarget()
		-- A redrawn walk can move the leg's own ends, which Journey() copies.
		if ns.JourneyReplanned then
			ns.JourneyReplanned()
		end
	end
	-- A provisional route is followed while the proof runs; stop observers hear only the proved one.
	local settled = goal
	local observe = ns.JourneyStopObserved and not (result and result.provisional)
	if (observe and ns.JourneyStopObserved("settled", settled) == false) or goal ~= settled then
		return
	end
	UpdateProgress()
	ns.AnnounceUnsyncedFlightPoints(result, goal)
	if news == "times" then
		if drawn and result then
			drawn.now, drawn.arrive = result.now, result.arrive
		end
		return RefreshTracker()
	end
	return Refresh()
end

-- The timed replan in Update plans in the frame, and from just before it Itinerary.lua keeps off that frame (a frame's
-- GetTime is fixed). A corpse run holds the replan, so a route queued behind it plans its hops meanwhile.
---@return boolean
function ns.JourneyReplanning()
	return not CorpseRun() and not Suspended() and (driver.elapsed >= REPLAN_DUE or driver.replannedAt == GetTime())
end

---@param self SPFJourneyDriver
---@param elapsed number
-- One throttled frame step; keeping its gates together preserves the search/draw cadence
local function Update(self, elapsed)
	if ns.JourneySyncInstance and ns.JourneySyncInstance() then
		return
	end
	if CorpseRun() then
		return
	end
	if InCombatLockdown() then
		self.progressElapsed = self.progressElapsed + elapsed
		if self.progressElapsed >= 0.1 then
			self.progressElapsed = 0
			-- Progress is the guide's own, not planning or drawing: a bend passed in combat still moves the arrow
			-- under way and tells guidance subscribers, which writes nothing.
			if ns.AdvanceGuide then
				ns.AdvanceGuide()
			end
			local x, y, _, map = ns.JourneyPosition()
			if ns.Floor and x and y and map then
				ns.Floor.Sample(map, x, y)
			end
			if goal and not replacingGoal and ns.StopInside(goal) then
				Guide.Pause(goal)
			end
		end
		return
	end
	if not ns.db.journey then
		ns.ClearJourney(false)
		return
	end
	self.elapsed = self.elapsed + elapsed
	self.progressElapsed = self.progressElapsed + elapsed
	if self.progressElapsed < 0.1 then
		return
	end
	self.progressElapsed = 0
	local x, y, _, map = ns.JourneyPosition()
	if not x then
		return
	end
	-- The guide's bend under way advances from this existing progress tick too, so an arrow that is off still keeps
	-- the compass and the public guidance read current. A read advances it as well; there is no poll of its own.
	if ns.AdvanceGuide then
		ns.AdvanceGuide()
	end
	if ns.Floor and y and map then
		ns.Floor.Sample(map, x, y)
	end
	local changed, replace = policyChanged, transportChanged
	policyChanged, transportChanged = nil, nil
	if Bearing.Active() and not nextPoint then
		return Bearing.Update(self, x, y, map, changed, replace, Near, Arrive, Follow, progress, journeyPolicy)
	end
	if goal and Search.ShouldRetry(changed, map, x, y) then
		Search.Start(goal, result, progress, Follow, replace, journeyPolicy)
	else
		Search.Poll(changed, replace)
	end
	local index = progress.index
	UpdateProgress()
	-- The leg being followed may have moved on to a walk whose geometry was put off when the route was planned: search
	-- it now, so it draws within a frame or two. A walk on a map that has only just loaded is reached here too.
	Search.Walks.PrepareActive(result, progress.index)
	if nextPoint then
		ns.StartJourney(nextPoint, journeyPolicy)
		return
	end
	if not goal then
		return
	end
	local riding, flying = ns.CurrentRide(), UnitOnTaxi("player")
	local changedRide = riding ~= self.riding or flying ~= self.flying
	self.riding, self.flying = riding, flying
	-- Edge-triggered like the ride: comparing against the last planned speed would retrigger every frame
	-- while a search is still settling and no plan has run.
	local speed = ns.PlanContext.RunSpeed()
	local changedSpeed = speed ~= (self.speed or Search.Speed())
	self.speed = speed
	if self.elapsed >= REPLAN_EVERY or changedRide or changedSpeed then
		self.elapsed, self.replannedAt = 0, GetTime()
		Search.Replan(riding, flying, changedRide, changedSpeed)
	elseif index ~= progress.index then
		Refresh()
	end
	-- Trimming is presentation work, independent of the five-second planning/search cadence.
	if
		goal
		and result
		and GetTime() - (self.drawAt or 0) >= DRAW_EVERY
		and (x ~= self.drawX or y ~= self.drawY or map ~= self.drawMap)
	then
		Refresh()
	end
end

-- Whether the journey waiting out a corpse run was guided; one asked for while you are a ghost starts guided.
local waitingGuided = false
-- The run is starting: searches stop, and the journey keeps its goal, route and progress for later.
function ns.SuspendJourney()
	if not journeyHeld then
		waitingGuided = goal ~= nil and Guide.Active()
	end
	journeyHeld = true
	Bearing.Reset()
	Search.Cancel()
end

-- You are alive again: the journey plans afresh from wherever that is, guided as it was.
function ns.ResumeJourney()
	if goal and not Suspended() then
		ns.StartJourney(goal, journeyPolicy)
		-- A route submitted while dead used the corpse run's effective policy for its previews.
		if ns.ItineraryChanged then
			ns.ItineraryChanged()
		end
		-- The route you were on shows again at once, until the new plan replaces it.
		if result then
			Refresh()
		end
		if not waitingGuided then
			StopGuide()
		end
	else
		StopGuide()
		ns.SetJourneyRoute(nil)
	end
	RefreshTracker()
end

-- An owner moved the destination of a journey it already owns (a guide's next objective in the area, or the same
-- waypoint re-pointed). The owner, the stop and the progress stay, and so does the route already drawn, until the
-- search for the new place settles: tearing all of it down and starting again flashed the arrow, the line and the
-- tracker for every objective the guide moved to (#693).
---@param point SPFPoint
---@return boolean
function ns.RetargetJourney(point)
	if CorpseRun() or not goal then
		return ns.StartJourney(point, journeyPolicy)
	end
	point = ns.InstanceEntrance(point)
	local same = SamePlace(goal, point)
	goal, nextPoint = point, nil
	if not same then
		Bearing.Reset()
		replacingGoal = result ~= nil
		withoutHearth = false
	end
	if ns.JourneyChanged then
		ns.JourneyChanged(point)
	end
	if Suspended() then
		replacingGoal, journeyHeld, waitingGuided = false, true, true
		ns.JourneySyncInstance(true)
		return true
	end
	-- The hops after this stop start from where it now is.
	ns.ItineraryChanged()
	if same then
		Refresh()
		return true
	end
	driver.elapsed, driver.progressElapsed = 0, 0
	if not InCombatLockdown() then
		driver:Show()
	end
	ns.WakeTravel()
	-- Replacing: the plan under way leads to the place this one leaves, so the next plan takes over whatever it costs.
	Search.Start(goal, result, progress, Follow, true, journeyPolicy)
	-- A guide that yielded to the player's own destination leads again for a destination the player did not choose.
	if Guide.Yielded() then
		StopGuide()
	end
	if not Guide.Active() then
		StartGuide()
	end
	Refresh()
	return true
end

---@param point SPFPoint
---@param policy? SPFRoutePolicy
---@return boolean
function ns.StartJourney(point, policy)
	ForgetPendingFocus()
	Bearing.Reset()
	policy = policy or "normal"
	point = ns.InstanceEntrance(point)
	if CorpseRun() then
		-- Queued behind the corpse run, which ResumeJourney plans from where you come back to life.
		if not (goal and SamePlace(goal, point) and journeyPolicy == policy) then
			result = nil
			replacingGoal = false
			withoutHearth = false
			Search.Clear(false, policy)
			progress.index, progress.departed = 1, false
		end
		journeyPolicy = policy
		goal, nextPoint, waitingGuided = point, nil, true
		if ns.JourneyChanged then
			ns.JourneyChanged(point)
		end
		RefreshTracker()
		return true
	end
	local previous = Search.Clear(goal and SamePlace(goal, point), policy) and result
	replacingGoal = previous and replacingGoal or false
	journeyPolicy = policy
	withoutHearth = false
	if previous and not replacingGoal then
		for _, leg in ipairs(previous.legs) do
			if leg.to.kind == "goal" then
				leg.to.label = point.label
			end
		end
	end
	local index, departed = progress.index, progress.departed
	if Guide.Active() then
		StopGuide()
	end
	goal, nextPoint = point, nil
	if ns.JourneyChanged then
		ns.JourneyChanged(point)
	end
	result, journeyHeld = previous or nil, false
	progress.index, progress.departed = previous and index or 1, previous and departed or false
	driver.elapsed, driver.progressElapsed = 0, 0
	if Suspended() then
		replacingGoal, journeyHeld, waitingGuided = false, true, true
		ns.JourneySyncInstance(true)
		return true
	end
	if not InCombatLockdown() then
		driver:Show()
	end
	ns.WakeTravel()
	Search.Start(goal, result, progress, Follow, replacingGoal, journeyPolicy)
	-- Every journey starts guided; the tracker header turns it off.
	if goal then
		StartGuide()
		RefreshTracker()
	end
	return true
end

---@param event string
---@param waypointChanged? boolean
---@param waypointOwner? "guide"|"RestedXP"
---@param captureStop? fun(): boolean
local function ReportTracking(event, waypointChanged, waypointOwner, captureStop)
	local captured = not waypointOwner and captureStop and captureStop()
	Guide.TrackingChanged(event, captured and "stops" or waypointOwner)
	if ns.FocusedTrackingChanged then
		ns.FocusedTrackingChanged(event, waypointOwner ~= nil, waypointChanged, captured)
	end
end

---@param pending SPFTrackingReport
local function ResolveWaypoint(pending)
	pendingTracking = nil
	if pending.waypoint then
		local owner = ns.RestedXPOwnsWaypoint() and "RestedXP" or nil
		foreignPin = owner ~= nil
		ReportTracking("USER_WAYPOINT_UPDATED", pending.waypointChanged, owner, pending.captureStop)
	end
	if pending.superTracking then
		ReportTracking("SUPER_TRACKING_CHANGED")
	end
end

---@param event string
local function TrackingChanged(event)
	if event == "SUPER_TRACKING_CHANGED" then
		if pendingTracking and pendingTracking.waypoint then
			pendingTracking.superTracking = true
		else
			ReportTracking(event)
		end
		return
	end
	-- Capture our own write while Guide's synchronous guards are live. RestedXP records its pin after the event.
	local owned = Guide.OwnsReported(event)
	local changed = ns.FocusedWaypointChanged and ns.FocusedWaypointChanged()
	local captureStop = changed and ns.JourneyStopsEditor and ns.JourneyStopsEditor.WaypointReceiver(owned) or nil
	if not owned and C_Map.HasUserWaypoint() and ns.RestedXPHasActiveSteps and ns.RestedXPHasActiveSteps() then
		if not pendingTracking then
			local pending = {}
			pendingTracking = pending
			C_Timer.After(0, function()
				ResolveWaypoint(pending)
			end)
		end
		-- The client has one waypoint slot, so only the latest write can still be acted on.
		foreignPin = true
		pendingTracking.waypoint = true
		if changed then
			pendingTracking.waypointChanged, pendingTracking.captureStop = true, captureStop
		end
	else
		if pendingTracking then
			pendingTracking.waypoint, pendingTracking.waypointChanged, pendingTracking.captureStop = nil, nil, nil
		end
		local owner = owned and "guide" or nil
		if not owner and foreignPin and not C_Map.HasUserWaypoint() then
			owner = "RestedXP"
		end
		foreignPin = false
		ReportTracking(event, changed, owner, captureStop)
	end
end

ns.Init(function()
	local journeyDriver = CreateFrame("Frame", "ShortestPathForeverJourneyDriver", UIParent)
	---@cast journeyDriver SPFJourneyDriver
	driver = journeyDriver
	driver.elapsed, driver.progressElapsed = 0, 0
	driver:SetScript("OnUpdate", Update)
	driver:RegisterEvent("PLAYER_REGEN_DISABLED")
	driver:RegisterEvent("PLAYER_REGEN_ENABLED")
	driver:RegisterEvent("QUEST_TURNED_IN")
	driver:RegisterEvent("QUEST_REMOVED")
	driver:RegisterEvent("SUPER_TRACKING_CHANGED")
	driver:RegisterEvent("USER_WAYPOINT_UPDATED")
	driver:RegisterEvent("PLAYER_LOGIN")
	driver:RegisterEvent("PLAYER_ENTERING_WORLD")
	driver:SetScript("OnEvent", function(self, event, questID)
		if event == "PLAYER_LOGIN" or event == "PLAYER_ENTERING_WORLD" then
			ForgetPendingFocus()
			Guide.ClearOrphan()
			EnteredInstance()
			if ns.FocusedTrackingReset then
				ns.FocusedTrackingReset()
			end
		elseif
			event == "PLAYER_REGEN_DISABLED"
			and not (goal and goal.hold and (goal.radius or goal.shapes or goal.questIDs))
		then
			self:Hide()
		elseif event == "PLAYER_REGEN_ENABLED" and goal then
			self:Show()
		end
		local questGone = event == "QUEST_TURNED_IN" or event == "QUEST_REMOVED"
		if questGone then
			Guide.QuestGone(questID)
		end
		if questGone and goal and goal.questID == questID then
			ns.ClearJourney(false)
		elseif event == "SUPER_TRACKING_CHANGED" or event == "USER_WAYPOINT_UPDATED" then
			TrackingChanged(event)
		end
	end)
	driver:Hide()
end)
