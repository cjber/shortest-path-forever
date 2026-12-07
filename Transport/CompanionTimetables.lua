---@class SPFNamespace
local ns = select(2, ...)
if ns.broken then
	return
end

-- SPF docks and Nauticus platforms are in our route's stop order. Voyager's service
-- and side name the departure used to align the route with SPF's clock.
local routes = {
	[241] = { docks = { 1, 2 }, service = "boat-bootybay-ratchet", side = "b", id = 4, platforms = { 1, 2 } },
	[285] = { docks = { 3, 4 }, service = "zeppelin-orgrimmar-gromgol", side = "b", id = 2, platforms = { 2, 1 } },
	[292] = { docks = { 5, 6 }, service = "boat-menethil-theramore", side = "a", id = 6, platforms = { 1, 2 } },
	[293] = { docks = { 7, 8 }, service = "boat-auberdine-ruttheran", side = "b", id = 7, platforms = { 1, 2 } },
	[301] = { docks = { 11, 12 }, service = "zeppelin-undercity-gromgol", side = "b", id = 3, platforms = { 2, 1 } },
	[302] = { docks = { 13, 14 }, service = "zeppelin-orgrimmar-undercity", side = "a", id = 1, platforms = { 1, 2 } },
	[303] = { docks = { 15, 16 }, service = "boat-feathermoon", side = "a", id = 8, platforms = { 1, 2 } },
	[11167] = {
		docks = { 9, 17, 10 },
		service = "boat-menethil-southshore",
		side = "a",
		id = 5,
		platforms = { 1, 2, 3 },
	},
	[11391] = { docks = { 18, 19 }, service = "boat-tanaris-powderfuse", side = "a", id = 14, platforms = { 2, 1 } },
	[11398] = { docks = { 20, 21 }, service = "airship-zephras-dalaran", side = "b", id = 13, platforms = { 2, 1 } },
	-- Voyager models a shorter dwell at Zephras than the route in SPF.
	[11457] = { docks = { 22, 23 }, id = 12, platforms = { 2, 1 } },
	[11616] = { docks = { 24, 25 }, service = "boat-stormwind-auberdine", side = "b", id = 11, platforms = { 2, 1 } },
}
-- Match Voyager's two-hour sighting lifetime for both companion feeds.
local MAX_AGE = 7200

local function Finite(value)
	return type(value) == "number" and math.abs(value) < math.huge
end

local function Fresh(age)
	return Finite(age) and age >= 0 and age <= MAX_AGE
end

---@param api SPFVoyagerAPI
---@param route SPFRoute
---@return SPFCompanionAnchor?
local function ReadVoyager(api, id, mapping, route, now, server)
	if api:GetAPIVersion() < 1 or not mapping.service then
		return
	end
	local _, seconds, timed, _, path, age = api:GetNextArrival(mapping.service, mapping.side)
	if
		timed == true
		and path == "path-" .. id
		and Fresh(age)
		and Finite(seconds)
		and seconds >= 0
		and seconds <= math.ceil(route.period / 1000)
	then
		-- A rounded countdown at either end of the cycle can land on the wrong side of departure.
		local untilDeparture = math.min(route.period - 1, seconds == 0 and 250 or seconds * 1000)
		local seen = server - age
		return { epoch = now + untilDeparture - route.stops[1].depart, seen = seen, expires = seen + MAX_AGE }
	end
end

---@param api SPFNauticus
---@return SPFCompanionAnchor?
local function ReadNauticus(api, mapping, now, server)
	local id = mapping.id
	local period = api.rtts[id]
	local platforms = api.platforms[id]
	local synced = api:GetLastSync(id)
	local cycle = api:GetKnownCycle(id)
	if not (Finite(period) and period > 0 and platforms and Finite(synced) and Finite(cycle)) then
		return
	end
	local age = time() - synced
	if not Fresh(age) then
		return
	end
	local stops = {}
	for i, dock in ipairs(mapping.docks) do
		local stop = platforms[mapping.platforms[i]]
		if not (stop and stop.index) then
			return
		end
		local arrival = api:GetCycleByIndex(id, stop.index - 1)
		local departure = api:GetCycleByIndex(id, stop.index)
		if
			not (Finite(arrival) and Finite(departure) and arrival >= 0 and departure > arrival and departure <= period)
		then
			return
		end
		stops[dock] = { dock = dock, arrive = arrival * 1000, depart = departure * 1000 }
	end
	local seen = server - age
	return {
		epoch = math.floor(now - cycle * 1000 + 0.5),
		seen = seen,
		expires = seen + MAX_AGE,
		period = period * 1000,
		stops = stops,
	}
end

local function Matches(route, docks)
	if not route or #route.stops ~= #docks then
		return false
	end
	for index, dock in ipairs(docks) do
		if route.stops[index].dock ~= dock then
			return false
		end
	end
	return true
end

local lastRead
---@type table<number, SPFCompanionAnchor>
local snapshot = {}

-- Map tooltips and new journeys can ask while the travel ticker is asleep.
-- Share one reading per countdown second across tooltips, the tracker and planner estimates.
function ns.CompanionTimetables()
	local voyager, nauticus = VoyagerForeverAPI, NauticusClassic
	if not voyager and not nauticus then
		return snapshot
	end
	local server = GetServerTime()
	if server == lastRead or InCombatLockdown() then
		return snapshot
	end
	lastRead = server
	local now = ns.NowMs()
	snapshot = {}
	for id, mapping in pairs(routes) do
		local route = ns.Routes[id]
		if Matches(route, mapping.docks) then
			local fromVoyager, fromNauticus
			if voyager then
				local ok, result = pcall(ReadVoyager, voyager, id, mapping, route, now, server)
				fromVoyager = ok and result or nil
			end
			if nauticus then
				local ok, result = pcall(ReadNauticus, nauticus, mapping, now, server)
				fromNauticus = ok and result or nil
			end
			snapshot[id] = fromNauticus and ns.Model.Newer(fromNauticus, fromVoyager) and fromNauticus or fromVoyager
		end
	end
	return snapshot
end
