---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- Timetable arithmetic uses server milliseconds. A route's `epoch` is the
-- server time at which its loop was at 0 ms, so its phase is (now - epoch) % period.
---@class SPFModel
local Model = {}
ns.Model = Model

-- Cars on the same lift can share landings. Cache the route-connected group under each dock.
local liftStops = {}
---@param dock number
---@return number[]?
function Model.LiftStops(dock)
	if liftStops[dock] ~= nil then
		return liftStops[dock] or nil
	end
	local docks = { [dock] = true }
	local changed = true
	while changed do
		changed = false
		for _, route in pairs(ns.Routes or {}) do
			if route.kind == "lift" then
				for _, stop in ipairs(route.stops) do
					if docks[stop.dock] then
						for _, other in ipairs(route.stops) do
							if not docks[other.dock] then
								docks[other.dock], changed = true, true
							end
						end
						break
					end
				end
			end
		end
	end
	local ends = {}
	for id in pairs(docks) do
		local spot = ns.Docks and ns.Docks[id]
		if spot and spot.z then
			ends[#ends + 1] = id
		end
	end
	for id in pairs(docks) do
		liftStops[id] = #ends >= 2 and ends or false
	end
	return liftStops[dock] or nil
end

-- Frequent Flier is a hidden passive. Its spell data gives +20% taxi speed.
-- Live detection and timing for a character with the perk still need confirmation (#1199).
---@return number
function Model.FlightSpeed()
	return C_SpellBook and C_SpellBook.IsSpellKnown(1225490) and 1.2 or 1
end

---@param path SPFTaxiPath
---@param measured number?
---@param speed number
---@return number seconds, boolean? estimated
function Model.FlightTime(path, measured, speed)
	if measured then
		return measured, false
	end
	return path.seconds / speed, speed ~= 1 or path.estimated
end

-- Samples of one ride whose phase offsets agree this closely are one boat.
local AGREE = 8000
-- A position this far from every leg of a route is not on that route.
local NEAR = 40
local MIN_SAMPLES = 10
local MIN_SPAN = 30000
local CLEAR_LEAD = 1.25

---@param ms number
---@return string
function Model.FormatCountdown(ms)
	local seconds = math.max(0, math.ceil(ms / 1000))
	return string.format("%d:%02d", math.floor(seconds / 60), seconds % 60)
end

-- The next visit of a stop, as of server time `at`. Companion cycles can supply
-- measured stop offsets and periods. Local sightings use SPF's route data.
---@param route SPFRoute
---@param stop SPFStop
---@param anchor SPFAnchor
---@param at number
---@return boolean docked, number? arriveIn, number departIn
function Model.VisitAt(route, stop, anchor, at)
	local period = anchor.period or route.period
	stop = anchor.stops and anchor.stops[stop.dock] or stop
	local phase = (at - anchor.epoch) % period
	local stay = (stop.depart - stop.arrive) % period
	local since = (phase - stop.arrive) % period
	if since < stay then
		return true, nil, stay - since
	end
	local arriveIn = (stop.arrive - phase) % period
	return false, arriveIn, arriveIn + stay
end

-- The docks visited after stop `index`, in order, until the route returns to it.
---@param route SPFRoute
---@param index number
---@return number[]
function Model.Onward(route, index)
	local stops, onward, seen = route.stops, {}, { [route.stops[index].dock] = true }
	for offset = 1, #stops - 1 do
		local dock = stops[(index + offset - 1) % #stops + 1].dock
		if not seen[dock] then
			onward[#onward + 1] = dock
			seen[dock] = true
		end
	end
	return onward
end

-- Ride time excludes the boarding stop's dwell and includes intermediate stops, across phase zero.
---@param route SPFRoute
---@param from SPFStop
---@param to SPFStop
---@param anchor? SPFAnchor
---@return number
function Model.RideTime(route, from, to, anchor)
	local stops = anchor and anchor.stops
	if stops then
		from, to = stops[from.dock] or from, stops[to.dock] or to
	end
	return (to.arrive - from.depart) % (anchor and anchor.period or route.period)
end

-- Every phase at which the route passes within NEAR yards of (map, x, y) while moving. A docked boat is
-- still for a minute, so a stop's own point yields no phase.
---@param route SPFRoute
---@param map number
---@param x number
---@param y number
---@param z? number
---@param scratch? number[]
---@return number[]
function Model.Phases(route, map, x, y, z, scratch)
	local frames, phases = route.frames, scratch
	if phases then
		for i = #phases, 1, -1 do
			phases[i] = nil
		end
	end
	-- Adjacent lift shafts can run different periods; a boat-sized radius confuses their cars.
	local near = route.kind == "lift" and 10 or NEAR
	for i = 1, #frames - 1 do
		local a, b = frames[i], frames[i + 1]
		if a[3] == map and not a[6] then
			local dx, dy = b[4] - a[4], b[5] - a[5]
			local dz, oz = 0, 0
			if z and a[7] and b[7] then
				dz, oz = b[7] - a[7], z - a[7]
			end
			local length = dx * dx + dy * dy + dz * dz
			local t = length > 0 and math.min(1, math.max(0, ((x - a[4]) * dx + (y - a[5]) * dy + oz * dz) / length))
				or 0
			local px, py = a[4] + t * dx - x, a[5] + t * dy - y
			local pz = t * dz - oz
			if px * px + py * py + pz * pz <= near * near and t > 0 and t < 1 then
				phases = phases or {}
				phases[#phases + 1] = a[2] + t * (b[1] - a[2])
			end
		end
	end
	return phases or {}
end

-- The epoch most samples of one ride agree on, and how many agree (nil, support when too few do). Each
-- sample is { now = ms, phases = {...} } from Model.Phases. The agreeing samples must span MIN_SPAN: offsets
-- of someone standing near a leg drift one second per second, so they agree only briefly, while a rider's
-- hold for the whole leg.
---@param route SPFRoute
---@param samples SPFSample[]
---@return number? epoch, number support
function Model.FitEpoch(route, samples)
	local period, offsets = route.period, {}
	local fit = route.fit or {}
	-- A UC ride lasts only 3.5 s; the boat window also fits its opposite-direction phases.
	local agree = route.kind == "lift" and 2000 or AGREE
	for _, sample in ipairs(samples) do
		for _, phase in ipairs(sample.phases) do
			offsets[#offsets + 1] = { offset = (sample.now - phase) % period, now = sample.now }
		end
	end
	local best, support = nil, 0
	for _, center in ipairs(offsets) do
		local members, sum, first, last = 0, 0, math.huge, -math.huge
		for _, other in ipairs(offsets) do
			local delta = (other.offset - center.offset + period / 2) % period - period / 2
			if math.abs(delta) <= agree / 2 then
				members, sum = members + 1, sum + delta
				first, last = math.min(first, other.now), math.max(last, other.now)
			end
		end
		if members > support and last - first >= (fit.span or MIN_SPAN) then
			best, support = (center.offset + sum / members) % period, members
		end
	end
	if support < (fit.samples or MIN_SAMPLES) then
		return nil, support
	end
	return best, support
end

-- The route a ride was on. Routes sharing a lane (Menethil's two Auberdine boats) both fit the shared part,
-- so only a clear winner counts: the most supported fit, well ahead of every other.
---@param fits table<number, {epoch: number, support: number}>
---@return number?
function Model.RideRoute(fits)
	local best, runnerUp
	for routeID, fit in pairs(fits) do
		if not best or fit.support > fits[best].support then
			best, runnerUp = routeID, best and fits[best].support or runnerUp
		elseif not runnerUp or fit.support > runnerUp then
			runnerUp = fit.support
		end
	end
	if best and (not runnerUp or fits[best].support >= CLEAR_LEAD * runnerUp) then
		return best
	end
end

-- Whether a sighting replaces the one held: only a newer one does.
---@param incoming SPFAnchor
---@param held SPFAnchor?
---@return boolean
function Model.Newer(incoming, held)
	return held == nil or incoming.seen > held.seen
end
