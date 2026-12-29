---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- What a plan starts from, read from the client and the shipped data in one place: your run speed, faction, known
-- flight points, fresh sightings, usable teleports and the ride you are on, plus the static tables every plan
-- crosses. The journey search, the estimate, the bind-point landings and the corpse run ask here; Planner.lua's wide
-- option table stays the planner's own interface, filled by Options.
---@class SPFPlanContext
local Context = {}
ns.PlanContext = Context

local lastSpeed = 7
-- Stable identities let the planner reuse its walking topology between frames.
local empty = {}
---@return SPFAvoidedTransport[]
function Context.Avoided()
	return ns.charDB and ns.charDB.avoided or empty
end

---@param path SPFTaxiPath
---@return string
function Context.TaxiHopID(path)
	return path.from .. ":" .. path.to
end

-- The planner's portal index addresses baked walks. Persist the named entrance instead.
---@param portal SPFPortal
---@return string
function Context.PortalID(portal)
	local from = portal.from
	return ("%d:%.17g:%.17g:%s:%s"):format(from.map, from.x, from.y, portal.kind, portal.name)
end

-- Each edit replaces the saved list. Its identity versions the filtered tables, which in turn version
-- the planner topology and the public estimate cache.
local routeSource, taxiSource, portalSource, portalCustom, routeFaction, version
local routes, taxiPaths, portals

-- Companion portals (Core/PortalProviders.lua) are numbered past the shipped ones, because Data/Walks.lua addresses
-- the static portals' endpoints by their own indexes. They have no baked walks and are measured like any other place.
local CUSTOM_PORTAL = 1000000

-- The shipped portals, then the providers' routes now, without the ones the player avoids. Without a provider answer
-- and with nothing avoided this is the shipped table itself, so a plan with no companion addons allocates nothing.
---@param source table<number, SPFPortal>
---@param custom SPFPortal[]?
---@param excluded table<string, boolean>
---@return table<number, SPFPortal>
local function MergePortals(source, custom, excluded)
	local merged = source
	if custom then
		merged = {}
		for id, portal in ipairs(source or empty) do
			merged[id] = portal
		end
		for index, portal in ipairs(custom) do
			merged[CUSTOM_PORTAL + index - 1] = portal
		end
	end
	if not next(excluded) then
		return merged
	end
	local remaining, matched = {}, false
	for id, portal in pairs(merged or empty) do
		if excluded[Context.PortalID(portal)] then
			matched = true
		else
			-- Keep the original keys: baked walks address static portal endpoints by these IDs.
			remaining[id] = portal
		end
	end
	return matched and remaining or merged
end

local function Transport(faction)
	local avoided = Context.Avoided()
	local source = ns.RetailPortals and ns.RetailPortals() or ns.Portals
	-- Asked on every plan, so a companion's routes follow the quest state it owns. The snapshot is stable by value,
	-- so an unchanged answer keeps this plan, and every later one, on the same topology.
	local custom = ns.PortalProviders and ns.PortalProviders.Snapshot() or nil
	if
		routeSource == ns.Routes
		and taxiSource == ns.TaxiPaths
		and portalSource == source
		and portalCustom == custom
		and routeFaction == faction
		and version == avoided
	then
		return routes, taxiPaths, portals
	end
	routeSource, taxiSource, portalSource, portalCustom, routeFaction, version =
		ns.Routes, ns.TaxiPaths, source, custom, faction, avoided
	local excludedRoutes, excludedHops, excludedPortals = {}, {}, {}
	for _, entry in ipairs(avoided) do
		local excluded = entry.kind == "flight" and excludedHops
			or (entry.kind == "portal" or entry.kind == "passage") and excludedPortals
			or excludedRoutes
		for _, id in ipairs(entry.ids) do
			excluded[id] = true
		end
	end
	routes, taxiPaths, portals = routeSource, taxiSource, portalSource
	for id, route in pairs(routeSource or empty) do
		-- Landing guards and avoids affect boarding. The dock remains a walking destination.
		if excludedRoutes[id] or (route.guardedFaction and route.guardedFaction ~= faction) then
			routes = {}
			break
		end
	end
	if routes ~= routeSource then
		for id, route in pairs(routeSource) do
			if not excludedRoutes[id] and (not route.guardedFaction or route.guardedFaction == faction) then
				routes[id] = route
			end
		end
	end
	if next(excludedHops) and taxiSource then
		taxiPaths = {}
		for _, path in ipairs(taxiSource) do
			if not excludedHops[Context.TaxiHopID(path)] then
				taxiPaths[#taxiPaths + 1] = path
			end
		end
	end
	portals = MergePortals(portalSource, custom, excludedPortals)
	return routes, taxiPaths, portals
end

-- The speed on foot, which a mount skill or a form's percent adds to.
local BASE_SPEED = 7
-- Mounts and forms are read from the client at most this often; a plan, and the journey's tick, ask far more
-- often than the answer changes.
local REACH_EVERY = 1000
local reachAt, reachSpeed = -math.huge, 0

-- The percent a mount skill adds, for the best one this character knows.
---@return number
local function MountPercent()
	local best = 0
	for spell, percent in pairs(ns.MountSkills or empty) do
		if percent > best and C_SpellBook.IsSpellKnown(spell) then
			best = percent
		end
	end
	return best
end

-- The better of a percent and the best travel form this character knows, or knows and can use here.
---@param percent number
---@param usable? boolean
---@return number
local function FormPercent(percent, usable)
	for spell, formPercent in pairs(ns.TravelForms or empty) do
		if
			formPercent > percent
			and C_SpellBook.IsSpellKnown(spell)
			and (not usable or C_Spell.IsSpellUsable(spell))
		then
			percent = formPercent
		end
	end
	return percent
end

---@return boolean
local function MountUsable()
	for _, id in ipairs(C_MountJournal.GetMountIDs()) do
		-- isUsable is the client's own answer for here: riding skill, indoors, combat and zone included.
		local _, _, _, _, usable, _, _, _, _, _, collected = C_MountJournal.GetMountInfoByID(id)
		if collected and usable then
			return true
		end
	end
	return false
end

-- The fastest ground speed this character can reach from where it stands: its best usable mount, or a known and
-- usable travel form, each as the shipped percent over running. Zero when it can only run.
---@return number
local function ReachableSpeed()
	local now = ns.NowMs()
	if now - reachAt < REACH_EVERY then
		return reachSpeed
	end
	local percent = MountPercent()
	if percent > 0 and not MountUsable() then
		percent = 0
	end
	percent = FormPercent(percent, true)
	reachAt, reachSpeed = now, percent > 0 and BASE_SPEED * (1 + percent / 100) or 0
	return reachSpeed
end

-- The speed the character will travel an outdoor walk at: what it runs at now, or the best mount or form it can
-- reach, so standing in a city or just off a flight plans the same walk as sitting on the mount. Secret combat
-- values retain the last readable speed.
---@return number
function Context.RunSpeed()
	local _, speed = GetUnitSpeed("player")
	if canaccessvalue(speed) and type(speed) == "number" and speed > 0 and speed < math.huge then
		lastSpeed = speed
	end
	return math.max(lastSpeed, ReachableSpeed())
end

-- What swimming a yard costs beside running or riding it, for the best mount skill or travel form this character
-- knows. A mount does not swim faster; Aquatic Form does, which is left out, so a druid's swims are priced high. It
-- asks what the character knows, never what it can use here or how fast it moves now, so a route does not change its
-- mind on entering the water, a building or a fight.
---@return number
function Context.SwimCost()
	return ns.Planner.FOOT_SWIM * (1 + FormPercent(MountPercent()) / 100)
end

-- The inputs every plan from here shares, read now. The caller adds what is its own: cache (topology is never
-- shared between callers), waterCost, and the journey's ride and measured walks. teleportReady is as the client
-- reports it for where you stand; a caller planning from elsewhere clears it.
---@class SPFContextOptions : SPFPlanOptions
---@field taxiKnown table<number, boolean>
---@field anchors table<number, SPFAnchor>
---@field teleports SPFTeleportPlace[]
---@field teleportReady table<number, number>
---@field teleportState table<number, number>
---@field partyPortals SPFPartyPortal[]
---@field routePolicy? SPFRoutePolicy
---@field estimateOnly? true -- the plan is priced through landmark estimates, so it only supports an offer

---@param from SPFPoint
---@param to SPFPoint
---@param policy? SPFRoutePolicy
---@return SPFContextOptions
function Context.Options(from, to, policy)
	local walking = policy == "walking"
	if ns.RetailFlightRegion then
		local clock = GetTime()
		local now = ns.RetailNumber(clock) and clock * 1000 or nil
		local teleports, ready, state = empty, empty, empty
		if not walking and now then
			teleports, ready, state = ns.UsableTeleports(now)
		end
		return {
			from = from,
			to = to,
			now = now or 0,
			routePolicy = walking and "walking" or nil,
			flightRegion = ns.RetailFlightRegion,
			flySpeed = not walking and ns.RetailFlightSpeed() or nil,
			portals = walking and empty or select(3, Transport(nil)),
			taxiKnown = empty,
			anchors = empty,
			teleports = teleports,
			teleportReady = ready,
			teleportState = state,
			partyPortals = empty,
		}
	end
	local now = ns.NowMs()
	local teleports, ready, state, partyPortals
	if not walking then
		teleports, ready, state = ns.UsableTeleports(now)
		partyPortals = ns.PartyPortalPlaces and ns.PartyPortalPlaces(from) or nil
	end
	local faction = UnitFactionGroup("player")
	local useRoutes, useTaxiPaths, usePortals = empty, empty, empty
	if not walking then
		useRoutes, useTaxiPaths, usePortals = Transport(faction)
	end
	return {
		routePolicy = walking and "walking" or nil,
		class = select(2, UnitClass("player")),
		raceID = (select(3, UnitRace("player"))),
		from = from,
		to = to,
		now = now,
		walkSpeed = Context.RunSpeed(),
		faction = faction,
		otherFaction = ns.db and ns.db.otherFaction or false,
		taxiKnown = walking and empty or ns.KnownTaxiNodes(),
		anchors = walking and empty or ns.Timetable.Anchors(),
		docks = walking and empty or ns.Docks,
		routes = useRoutes,
		taxiNodes = walking and empty or ns.TaxiNodes,
		taxiPaths = useTaxiPaths,
		taxiTimes = walking and empty or ns.TaxiTimes and ns.TaxiTimes.Snapshot(),
		portals = usePortals,
		teleports = walking and empty or teleports,
		teleportReady = walking and empty or ready,
		teleportState = walking and empty or state or empty,
		partyPortals = walking and empty or partyPortals,
		hearthMinimumSavings = ns.db and ns.db.hearthMinimumSavings or 0,
		teleportMinimumSavings = ns.db and ns.db.teleportMinimumSavings or 0,
		landmasses = ns.Landmasses,
		baked = ns.Walks,
		bakedZones = ns.WalkZones,
	}
end

-- The transport you are aboard and where it next stops, for a plan from where you stand.
---@param options SPFContextOptions from Options, planned from where you stand
---@return SPFCurrentRide?
function Context.Ride(options)
	if options.routePolicy == "walking" or options.flightRegion then
		return nil
	end
	local here, now = options.from, options.now
	local routeID = ns.CurrentRide()
	if not routeID then
		return nil
	end
	if ns.Timetable.Anchor(routeID) then
		for _, stop in ipairs(ns.Routes[routeID].stops) do
			-- The observer retains a ride for 30 seconds after disembarking, enough to run 210 yards away.
			local dock = ns.Docks[stop.dock]
			if
				ns.Timetable.Visit(routeID, stop, now)
				and here.map == dock.map
				and (here.x - dock.x) ^ 2 + (here.y - dock.y) ^ 2 <= 250 ^ 2
			then
				return nil
			end
		end
	end
	local dock, arriveIn = ns.Timetable.NextStop(routeID)
	-- Already aboard is separate from boarding eligibility: restrictions must still let this ride alight.
	return dock and { route = routeID, dock = dock, arrive = now + arriveIn, data = (ns.Routes or {})[routeID] } or nil
end

-- The fixed places your faction can use, with these teleport destinations (none for a bind point's own landing).
---@param teleports? SPFTeleportPlace[]
---@param partyPortals? SPFPartyPortal[]
---@param policy? SPFRoutePolicy
---@return SPFPlace[] places, string faction the faction they were chosen for
function Context.Places(teleports, partyPortals, policy)
	local faction = UnitFactionGroup("player")
	if ns.RetailFlightRegion then
		local offered = policy == "walking" and empty or select(3, Transport(nil))
		return ns.Planner.Places({ portals = offered, teleports = policy == "walking" and empty or teleports }),
			canaccessvalue(faction) and faction or ""
	end
	local walking = policy == "walking"
	local usePortals = empty
	if not walking then
		usePortals = select(3, Transport(faction))
	end
	return ns.Planner.Places({
		docks = walking and empty or ns.Docks,
		taxiNodes = walking and empty or ns.TaxiNodes,
		portals = usePortals,
		teleports = walking and empty or teleports,
		partyPortals = walking and empty or partyPortals,
		faction = faction,
		class = select(2, UnitClass("player")),
		raceID = (select(3, UnitRace("player"))),
	}),
		faction
end

---@param point SPFPoint
---@return number?
function Context.Landmass(point)
	return ns.Planner.Landmass(point, ns.Landmasses or {})
end

---@param leg SPFLeg
---@return SPFWalkPoints
function Context.LegPoints(leg)
	return ns.Planner.LegPoints(leg, ns.Routes)
end
