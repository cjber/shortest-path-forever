---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- What JourneySearch.lua knows about the route being followed, kept apart from its search state: the timings it keeps
-- from where you stand, the plan copies it draws and the gain that makes a challenger worth switching to. Each reads
-- only what it is given.
---@class SPFJourneyEstimate
local Estimate = {}
ns.JourneyEstimate = Estimate

-- Timed replans replace the followed route only for a worthwhile gain; endpoint costs stay unchanged between
-- the infrequent batches, except for Remaining() along the walk you are following.
local SWITCH_GAIN, SWITCH_SHARE = 30000, 0.1

-- A followed route yields to a challenger for a gain worth the change: a tenth of the trip left, or 30 seconds,
-- whichever is the smaller. The floor alone is unreachable on a trip under half a minute, so there the share decides.
function Estimate.Worthwhile(gain, remaining)
	return gain >= SWITCH_GAIN or gain >= remaining * SWITCH_SHARE
end

-- A change to a measured band changes which floors this endpoint can name.
function Estimate.SamePlace(a, b)
	local one, other = a.band, b.band
	return a.map == b.map
		and a.x == b.x
		and a.y == b.y
		and a.z == b.z
		and (one == other or (one ~= nil and other ~= nil and one.lo == other.lo and one.hi == other.hi))
end
local SamePlace = Estimate.SamePlace

-- Rejoin the walk at the projected point, then price its remaining share in running yards so water keeps its weight.
function Estimate.Remaining(leg, here, basis)
	local found, _, after, total, rejoin = ns.OnWalk(leg.walkPoints, here)
	if found and total > 0 then
		return rejoin + basis * (after / total)
	end
end
local Remaining = Estimate.Remaining

-- Only the timings move, so the drawn route, Guide and any walk still being searched carry on undisturbed. index is
-- the followed leg the planned legs start at.
function Estimate.Retime(followed, planned, index)
	followed.now, followed.arrive = planned.now, planned.arrive
	for i, leg in ipairs(planned.legs) do
		local kept = followed.legs[i + index - 1]
		kept.depart, kept.arrive, kept.wait, kept.estimated = leg.depart, leg.arrive, leg.wait, leg.estimated
		kept.aboard, kept.yards, kept.ready = leg.aboard, leg.yards, leg.ready
	end
end

-- Compare against this route's own measured legs, at the same departure time as the challenger.
-- Reusing an earlier arrival would make the first offered route unfairly hard to replace.
---@param followed SPFPlan the route being followed
---@param progress {index: integer, departed?: boolean}
---@param here SPFPoint?
---@param now number
---@param speed number the run speed legs without yards assume
---@param measured fun(leg: table): table? the measured walk a leg has
function Estimate.Kept(followed, progress, here, now, speed, measured)
	local estimate = { now = now, arrive = now, legs = {} }
	for index = progress.index, #followed.legs do
		local leg = followed.legs[index]
		if
			index == progress.index
			and leg.route
			and not progress.departed
			and (leg.mode == "boat" and (not here or not SamePlace(leg.from, here)) or leg.depart < now)
		then
			-- An unboarded boat still needs an approach from here. This estimate starts at the boat and has
			-- no measured approach, so only a fresh plan can price the walk back to its dock.
			return nil
		end
		local duration, wait = leg.arrive - leg.depart, leg.wait or 0
		local ready = leg.ready
		local teleport = leg.teleport
		if teleport and teleport.item and not teleport.bind then
			-- Reprice the item from the current equipment and cooldown. A changed action needs a new step.
			local places, departures = ns.UsableTeleports(now)
			ready = nil
			for id, place in ipairs(places) do
				if place.item == teleport.item and place.equip == teleport.equip then
					ready = departures[id]
					break
				end
			end
			if not ready then
				return nil
			end
		end
		local yards = leg.yards or duration / 1000 * speed
		if leg.walkError then
			return nil
		end
		if leg.mode == "walk" then
			local entry = measured(leg)
			if entry and entry.reason then
				return nil
			end
			local basis = entry and entry.cost or leg.walkCost or yards
			if index == progress.index and leg.measured then
				yards = Remaining(leg, here, basis)
				if not yards then
					return nil
				end
			else
				yards = basis
			end
			duration, wait = yards / speed * 1000, 0
		elseif leg.route and not leg.aboard then
			wait = ns.Routes[leg.route].period / 2
			if leg.boarding then
				local _, _, departIn = ns.Timetable.Visit(leg.route, leg.boarding, estimate.arrive)
				wait = departIn or wait
			end
		elseif index == progress.index and leg.aboard then
			duration, wait = math.max(0, leg.arrive - now), 0
		elseif ready then
			wait = math.max(0, ready - estimate.arrive)
		end
		local depart = estimate.arrive + wait
		estimate.arrive = depart + duration
		estimate.legs[#estimate.legs + 1] = {
			depart = depart,
			arrive = estimate.arrive,
			wait = wait,
			yards = yards,
			estimated = leg.estimated,
			aboard = leg.aboard,
			ready = ready,
		}
	end
	return estimate
end

-- Since the journey's search started: wall milliseconds, frames that ran path work, their milliseconds and the
-- frame rate, for the report.
function Estimate.Elapsed(timing)
	local work = ns.Path.work
	return {
		ms = ns.Path.clock() - timing.at,
		frames = work.frames - timing.frames,
		cpu = work.cpu - timing.cpu,
		fps = GetFramerate and GetFramerate() or nil,
	}
end

-- The displayed plan has its own legs, so drawing geometry cannot change the proof's candidate.
---@param planned SPFPlan
---@return SPFPlan
function Estimate.CopyPlan(planned)
	local copy = {}
	for key, value in pairs(planned) do
		copy[key] = value
	end
	copy.legs = {}
	for index, leg in ipairs(planned.legs) do
		local legCopy = {}
		for key, value in pairs(leg) do
			legCopy[key] = value
		end
		copy.legs[index] = legCopy
	end
	return copy
end

function Estimate.Rough(planned)
	local rough = Estimate.CopyPlan(planned)
	for _, leg in ipairs(rough.legs) do
		if leg.mode == "walk" and not leg.measured then
			leg.walkPlaceholder = true
		end
	end
	rough.preview, rough.rough = nil, true
	return rough
end

-- The followed route stays: it takes the proof's notes and timings, and the measured walks of its legs when the
-- proof refined them or the water mode changed.
---@param followed SPFPlan
---@param planned SPFPlan?
---@param estimate table? the followed route's own timings
---@param same boolean the proof is the same journey
---@param refine boolean?
---@param mode boolean? the water mode of the walks
---@param index integer the leg being followed
---@param measured fun(leg: table): table? the measured walk a leg has
function Estimate.Keep(followed, planned, estimate, same, refine, mode, index, measured)
	followed.provisional = nil
	if same and planned then
		followed.unknownFlight, followed.unknownFlightMaps = planned.unknownFlight, planned.unknownFlightMaps
		followed.rideNote = planned.rideNote
	end
	local retimed = same and planned or estimate
	if retimed then
		Estimate.Retime(followed, retimed, index)
	end
	local changedWater = followed.waterMode ~= mode
	followed.waterMode = mode
	if refine or changedWater then
		for _, leg in ipairs(followed.legs) do
			if leg.mode == "walk" then
				local entry = measured(leg)
				if entry then
					if refine then
						leg.walkPoints = entry.points or {}
					end
					leg.walkError, leg.wet = entry.reason, entry.points and entry.points.wet
					leg.measured, leg.walkCost = entry.reason == nil, entry.cost or leg.walkCost
				end
			end
		end
		followed.prepared = true
	end
end
