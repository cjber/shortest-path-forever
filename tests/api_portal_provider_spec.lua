-- Companion portal providers: registration, per-plan availability, one-way semantics, fault isolation and the planner
-- cache. The routes go through the published API and the real PlanContext, Planner and journey search.
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns, env = driver.ns, driver.env
driver.load("UI/Looks.lua")
driver.load("Core/APIInput.lua")
driver.load("Core/APIWalks.lua")
driver.load("Core/APIStops.lua")
driver.load("Core/API.lua")
driver.load("Journey/Itinerary.lua")
local API = env.ShortestPathForever.API
local Providers = ns.PortalProviders

local checks = 0
local function equal(actual, expected, label)
	checks = checks + 1
	assert(actual == expected, label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
end
local function near(actual, expected, label)
	checks = checks + 1
	assert(type(actual) == "number" and math.abs(actual - expected) < 1e-6, label)
end
local function invalid(...)
	local ok, reason = API.RegisterPortalProvider(...)
	equal(ok, nil, "invalid registration answers nil")
	equal(reason, "invalid", "invalid registration names its reason")
end
local function modes(detail)
	local list = {}
	for _, leg in ipairs(detail and detail.legs or {}) do
		list[#list + 1] = leg.mode
	end
	return table.concat(list, ",")
end
local function hasMode(detail, mode)
	for _, leg in ipairs(detail and detail.legs or {}) do
		if leg.mode == mode then
			return true
		end
	end
	return false
end

-- The client stub projects uiMapID 1 and 0-1 fractions onto world points 0,0 and 0,-20000: 2857 walking seconds
-- apart, so a 5-second shortcut is unmistakable.
local START = { uiMap = 1, x = 0.5, y = 0.5 }
local GOAL = { uiMap = 1, x = 0.9, y = 0.5 }
local WALKING = 20000 / 7

ns.Portals = {}
ns.charDB.avoided = nil

-- Registration: a name and a function, replaced under the same id, removed by a returned function that is safe twice.
do
	invalid(nil, function() end)
	invalid("", function() end)
	invalid("  ", function() end)
	invalid("Companion", nil)
	invalid("Companion", 7)

	local first = API.RegisterPortalProvider("Companion", function()
		return { { name = "Old route", from = START, to = GOAL, seconds = 5 } }
	end)
	equal(type(first), "function", "a valid registration returns its removal")
	local snapshot = assert(Providers.Snapshot())
	assert(#snapshot == 1 and snapshot[1].name == "Old route", "the first callback answers")

	local second = API.RegisterPortalProvider("Companion", function()
		return { { name = "New route", from = START, to = GOAL, seconds = 5 } }
	end)
	equal(type(second), "function", "re-registration answers its own removal")
	first()
	first()
	snapshot = assert(Providers.Snapshot())
	assert(#snapshot == 1 and snapshot[1].name == "New route", "the replaced callback stays removed by the old removal")
	second()
	second()
	equal(Providers.Snapshot(), nil, "removal is idempotent and no providers answer nothing")
end

-- Route validation: optional fields default, bad routes are skipped instead of reaching the planner.
do
	local unregister = API.RegisterPortalProvider("Companion", function()
		return {
			{ name = "Defaults", from = START, to = GOAL },
			{ name = "Travel field", from = START, to = GOAL, travel = 9 },
			{ name = "Time field", from = START, to = GOAL, time = 12.5 },
			{ name = "Passage", from = START, to = GOAL, seconds = 4, kind = "passage" },
			{ from = START, to = GOAL, seconds = 5 },
			{ name = "", from = START, to = GOAL, seconds = 5 },
			{ name = "Bad start", from = { uiMap = 1, x = 2, y = 0.5 }, to = GOAL, seconds = 5 },
			{ name = "Bad end", from = START, to = { uiMap = 0, x = 0.5, y = 0.5 }, seconds = 5 },
			{ name = "Bad time", from = START, to = GOAL, seconds = -1 },
			{ name = "Zero time", from = START, to = GOAL, seconds = 0 },
			{ name = "Bad kind", from = START, to = GOAL, seconds = 5, kind = "teleport" },
			"not a route",
		}
	end)
	local snapshot = assert(Providers.Snapshot())
	assert(#snapshot == 4, "only the four well-formed routes survive")
	near(snapshot[1].seconds, 5, "the shipped portal allowance is the default")
	near(snapshot[2].seconds, 9, "travel is read when seconds is absent")
	near(snapshot[3].seconds, 12.5, "time is read when seconds and travel are absent")
	equal(snapshot[4].kind, "passage", "a passage keeps its kind")
	equal(snapshot[1].kind, "portal", "a route defaults to a portal")
	equal(snapshot[1].custom, true, "a companion route is marked as its own")
	unregister()
end

-- World coordinates are accepted beside uiMapID fractions (including map 0, Eastern Kingdoms), and the points are
-- copies the caller can change.
do
	local worldFrom = { map = 1, x = 100, y = -50, z = 12 }
	local worldTo = { map = 0, x = 2345.6, y = -3456.7 }
	local originEK = { map = 0, x = 0.5, y = 0.5 }
	local unregister = API.RegisterPortalProvider("Companion", function()
		return {
			{ name = "World", from = worldFrom, to = worldTo, seconds = 6 },
			{ name = "Origin EK", from = originEK, to = worldTo, seconds = 5 },
		}
	end)
	local snapshot = assert(Providers.Snapshot())
	equal(#snapshot, 2, "world coordinates accept map 0 (Eastern Kingdoms) at any yards")
	equal(snapshot[1].from.map, 1, "world map Kalimdor")
	equal(snapshot[1].to.map, 0, "world map Eastern Kingdoms")
	near(snapshot[1].from.z, 12, "world height")
	near(snapshot[1].to.y, -3456.7, "world yards")
	equal(snapshot[2].from.map, 0, "world map 0 near origin is not dropped")
	near(snapshot[2].from.x, 0.5, "world map 0 near origin keeps x")
	worldFrom.x = 12345
	worldTo.y = 12345
	near(snapshot[1].from.x, 100, "the snapshot copied the start")
	near(snapshot[1].to.y, -3456.7, "the snapshot copied the landing")
	unregister()
end

-- One-way planning: the shortcut from START to GOAL is five seconds, and the reverse is 2857 seconds on foot.
do
	local unregister = API.RegisterPortalProvider("Companion", function()
		return { { name = "Haleh's Shortcut", from = START, to = GOAL, seconds = 5 } }
	end)
	near(API.Estimate(1, 0.5, 0.5, 1, 0.9, 0.5), 5, "the estimate takes the one-way shortcut")
	local detail = assert(API.EstimateDetail(1, 0.5, 0.5, 1, 0.9, 0.5))
	equal(modes(detail), "portal", "the plan is one portal leg")
	equal(detail.legs[1].to, "Haleh's Shortcut", "the step names the shortcut")
	near(detail.legs[1].seconds, 5, "the portal leg carries its travel time")

	detail = assert(API.EstimateDetail(1, 0.9, 0.5, 1, 0.5, 0.5))
	equal(hasMode(detail, "portal"), false, "the reverse direction never uses the one-way route")
	near(detail.seconds, WALKING, "the reverse is the walk")

	-- The planner sees it too, not only the estimate path.
	local from = assert(ns.APIInput.Point(1, 0.5, 0.5))
	local to = assert(ns.APIInput.Point(1, 0.9, 0.5))
	local options = ns.PlanContext.Options(from, to)
	local plan = assert(ns.Planner.Plan(options))
	local portalLeg
	for _, leg in ipairs(plan.legs) do
		if leg.mode == "portal" then
			portalLeg = leg
		end
	end
	assert(portalLeg, "Planner.Plan takes the custom portal")
	near((plan.arrive - options.now) / 1000, 5, "the planner's arrival is the shortcut's")
	assert(portalLeg.portalData, "the leg keeps its companion portal for the avoid menu")
	equal(
		ns.PlanContext.PortalID(portalLeg.portalData),
		ns.PlanContext.PortalID({
			name = "Haleh's Shortcut",
			kind = "portal",
			from = from,
		}),
		"the avoid identity is the route's own"
	)

	-- Avoiding the shortcut removes it from the next plan.
	ns.charDB.avoided = {
		{ kind = "portal", ids = { ns.PlanContext.PortalID(portalLeg.portalData) }, name = "Haleh's Shortcut" },
	}
	plan = assert(ns.Planner.Plan(ns.PlanContext.Options(from, to)))
	for _, leg in ipairs(plan.legs) do
		equal(leg.mode ~= "portal", true, "an avoided shortcut is not planned")
	end
	ns.charDB.avoided = nil
	unregister()
end

-- Availability is asked again on every plan: an ineligible character walks, then the shortcut returns.
do
	local eligible = true
	local unregister = API.RegisterPortalProvider("Companion", function()
		if not eligible then
			return {}
		end
		return { { name = "Haleh's Shortcut", from = START, to = GOAL, seconds = 5 } }
	end)
	near(API.Estimate(1, 0.5, 0.5, 1, 0.9, 0.5), 5, "eligible: the shortcut")
	eligible = false
	near(API.Estimate(1, 0.5, 0.5, 1, 0.9, 0.5), WALKING, "ineligible: the walk, with the estimate cache cleared")
	eligible = true
	near(API.Estimate(1, 0.5, 0.5, 1, 0.9, 0.5), 5, "eligible again: the shortcut returns")
	unregister()
	near(API.Estimate(1, 0.5, 0.5, 1, 0.9, 0.5), WALKING, "unregistered: the walk")
end

-- Fault isolation: a throwing provider and malformed entries do not stop another provider or the planner.
do
	local throw = API.RegisterPortalProvider("Thrower", function()
		error("companion failure")
	end)
	local bad = API.RegisterPortalProvider("Malformed", function()
		return {
			{ name = "Broken", from = { uiMap = 1, x = -1, y = 0.5 }, to = GOAL, seconds = 5 },
			{ name = "Also broken", seconds = 5 },
		}
	end)
	local hostile = API.RegisterPortalProvider("Hostile", function()
		return setmetatable({}, {
			__len = function()
				error("hostile answer")
			end,
		})
	end)
	local good = API.RegisterPortalProvider("Companion", function()
		return { { name = "Good route", from = START, to = GOAL, seconds = 7 } }
	end)
	near(API.Estimate(1, 0.5, 0.5, 1, 0.9, 0.5), 7, "the well-formed provider still answers")
	local detail = assert(API.EstimateDetail(1, 0.5, 0.5, 1, 0.9, 0.5))
	equal(modes(detail), "portal", "the malformed entries are skipped")
	equal(detail.legs[1].to, "Good route", "the good route is the one planned")
	good()
	bad()
	throw()
	hostile()
	near(API.Estimate(1, 0.5, 0.5, 1, 0.9, 0.5), WALKING, "nothing left: the walk")
end

-- The same answer keeps the same planner table; a changed answer makes a new one. No providers leave the shipped
-- portal table itself in place.
do
	local travel = 8
	local unregister = API.RegisterPortalProvider("Companion", function()
		return { { name = "Stable route", from = START, to = GOAL, seconds = travel } }
	end)
	local from = assert(ns.APIInput.Point(1, 0.5, 0.5))
	local to = assert(ns.APIInput.Point(1, 0.9, 0.5))
	local cache = {}
	local first = ns.PlanContext.Options(from, to)
	first.cache = cache
	ns.Planner.Plan(first)
	local topology = assert(cache.topology)
	local second = ns.PlanContext.Options(from, to)
	second.cache = cache
	ns.Planner.Plan(second)
	assert(first.portals == second.portals, "the same routes reuse the same planner table")
	assert(cache.topology == topology, "the same routes keep the planner topology")

	near(API.Estimate(1, 0.5, 0.5, 1, 0.9, 0.5), 8, "first estimate")
	local revision = ns.EstimateContextRevision()
	near(API.Estimate(1, 0.5, 0.5, 1, 0.9, 0.5), 8, "same routes, same estimate")
	equal(ns.EstimateContextRevision(), revision, "an unchanged answer leaves the estimate context alone")

	travel = 12
	near(API.Estimate(1, 0.5, 0.5, 1, 0.9, 0.5), 12, "a changed answer invalidates the estimate")
	assert(ns.EstimateContextRevision() > revision, "a changed answer changes the estimate context")
	local changed = ns.PlanContext.Options(from, to)
	changed.cache = cache
	ns.Planner.Plan(changed)
	assert(cache.topology ~= topology, "a changed answer rebuilds the planner topology")
	unregister()

	local portalless = ns.PlanContext.Options(from, to)
	assert(portalless.portals == ns.Portals, "no providers leave the shipped portal table itself in place")
	assert(ns.PlanContext.Options(from, to).portals == ns.Portals, "and keep it across plans")
end

-- The fixed places include the custom portals for endpoint searches, named as the tracker will word them, without
-- renumbering the shipped portals that baked walks address.
do
	local static = {
		name = "Portal to Static",
		kind = "portal",
		from = { map = 1, x = 0, y = 0 },
		to = { map = 1, x = 0, y = 100 },
		seconds = 5,
	}
	ns.Portals = { static }
	local unregister = API.RegisterPortalProvider("Companion", function()
		return { { name = "Portal to Haleh's Shortcut", from = START, to = GOAL, seconds = 5 } }
	end)
	local from = assert(ns.APIInput.Point(1, 0.5, 0.5))
	local to = assert(ns.APIInput.Point(1, 0.9, 0.5))
	local options = ns.PlanContext.Options(from, to)
	equal(options.portals[1], static, "the shipped portal keeps index 1")
	assert(options.portals[1000000], "the custom portal starts outside the shipped indexes")
	local places = ns.PlanContext.Places()
	local custom, shipped
	for _, place in ipairs(places) do
		if place.kind == "portal" and place.label == "Portal to Haleh's Shortcut" then
			custom = place
		elseif place.kind == "portal" and place.id == 1 then
			shipped = place
		end
	end
	assert(custom, "the start of the custom portal is a planner place")
	assert(custom.id >= 1000000 * 2 - 1, "custom places sit outside the shipped portal indexes")
	assert(shipped and shipped.id == 1, "the shipped portal keeps its baked-walk index")
	unregister()
	ns.Portals = {}
end

-- Out-of-range uiMapID coordinates (such as 0-100 percentages) and unknown world maps are rejected.
do
	local unregister = API.RegisterPortalProvider("Companion", function()
		return {
			{ name = "Percent uiMap", from = { map = 1411, x = 52.3, y = 41.8 }, to = GOAL, seconds = 5 },
			{ name = "Out of range uiMap", from = { map = 1411, x = 2, y = 0.5 }, to = GOAL, seconds = 5 },
			{ name = "Unknown world", from = { map = 999999, x = 100, y = 200 }, to = GOAL, seconds = 5 },
		}
	end)
	equal(Providers.Snapshot(), nil, "out-of-range uiMapID and unknown world maps are rejected")
	unregister()
end

-- Mid-iteration unregistration and re-entrancy inside a provider callback never throw or record an error.
do
	local errorsBefore = ns.core and ns.core.Errors and #ns.core.Errors() or 0
	local unregisterB
	local unregisterA = API.RegisterPortalProvider("AProvider", function()
		if unregisterB then
			unregisterB()
		end
		-- Re-entrant Snapshot call via Estimate must not recurse infinitely.
		API.Estimate(1, 0.5, 0.5, 1, 0.9, 0.5)
		return { { name = "A route", from = START, to = GOAL, seconds = 5 } }
	end)
	unregisterB = API.RegisterPortalProvider("BProvider", function()
		return { { name = "B route", from = START, to = GOAL, seconds = 6 } }
	end)
	local snapshot = assert(Providers.Snapshot())
	equal(#snapshot, 1, "unregistered later provider is skipped cleanly")
	equal(snapshot[1].name, "A route", "first provider survives re-entrant call")
	local errorsAfter = ns.core and ns.core.Errors and #ns.core.Errors() or 0
	equal(errorsAfter, errorsBefore, "neither mid-iteration unregistration nor re-entrancy logs an error")
	unregisterA()
	unregisterB()
end

-- An unbaked walk between a custom portal and another fixed place is emitted in pendingWalks so JourneySearch and
-- PlanRoute prove it instead of trusting an unverified straight-line gap.
do
	local MID_A = { map = 1, x = 0, y = -9000 }
	local MID_B = { map = 1, x = 0, y = -11000 }
	local unregister = API.RegisterPortalProvider("Companion", function()
		return {
			{ name = "First hop", from = START, to = MID_A, seconds = 5 },
			{ name = "Second hop", from = MID_B, to = GOAL, seconds = 5 },
		}
	end)
	local from = assert(ns.APIInput.Point(1, 0.5, 0.5))
	local to = assert(ns.APIInput.Point(1, 0.9, 0.5))
	local options = ns.PlanContext.Options(from, to)
	local plan = assert(ns.Planner.Plan(options))
	local foundCustomPending = false
	for _, pending in ipairs(plan.pendingWalks or {}) do
		if pending.from.custom and pending.to.custom then
			foundCustomPending = true
		end
	end
	equal(foundCustomPending, true, "unbaked walk between custom portals is flagged in pendingWalks")
	unregister()
end

-- When a followed journey relies on a companion portal that stops being offered, Replan replaces the obsolete route
-- instead of keeping the vanished shortcut.
do
	local available = true
	local unregister = API.RegisterPortalProvider("Companion", function()
		if not available then
			return nil
		end
		return { { name = "Temporary Shortcut", from = START, to = GOAL, seconds = 5 } }
	end)
	local from = assert(ns.APIInput.Point(1, 0.5, 0.5))
	local to = assert(ns.APIInput.Point(1, 0.9, 0.5))
	driver.begin(from, to)
	local initial = driver.shown()
	assert(initial and hasMode(initial, "portal"), "initial journey uses the available companion portal")
	available = false
	driver.update(5)
	local updated = driver.shown()
	assert(updated and not hasMode(updated, "portal"), "replan drops a vanished companion portal")
	ns.ClearJourney()
	unregister()
end

-- A pending walk between two fixed places is priced by the pair probe, not stored as the walk from its start to the
-- goal. A walk from a teleport landing to a companion portal's entrance used to overwrite the landing's goal cost,
-- making a slower route look quicker (#1804).
do
	local SPEED = 7
	local S = { map = 1, x = 200, y = 200 }
	local B = { map = 1, x = 1200, y = 200 }
	local A = { map = 1, x = 1200, y = 270 }
	local G = { map = 1, x = 2200, y = 200 }
	local C = { map = 1, x = 2200, y = 200 }
	local function at(a, b)
		return a.map == b.map and a.x == b.x and a.y == b.y
	end
	local function yards(a, b)
		if at(a, b) then
			return 0
		elseif at(a, S) and at(b, A) then
			return 40 * SPEED
		elseif at(a, S) and at(b, B) then
			return 60 * SPEED
		elseif at(a, S) and at(b, G) then
			return 25 * SPEED
		elseif at(a, A) and at(b, B) then
			return 10 * SPEED
		elseif at(a, A) and at(b, G) then
			return 50 * SPEED
		elseif at(a, B) and at(b, G) then
			return 100 * SPEED
		end
		return 1000 * SPEED
	end

	local unregister = API.RegisterPortalProvider("Companion", function()
		return { { name = "Companion portal", from = B, to = C, seconds = 5 } }
	end)
	ns.teleports = { { map = 1, x = A.x, y = A.y, spell = 123, cast = 1000 } }
	ns.teleportReady = { [1] = 0 }
	local walking = driver.path
	walking.auto = false
	walking.bound = function(_, a, b)
		return yards(a, b)
	end

	local route, progress = nil, { index = 1 }
	local Search = ns.JourneySearch
	local firstBatch = #walking.batches + 1
	driver.move(S)
	Search.Reset()
	Search.Start(G, nil, progress, function(planned, what)
		if what == "route" then
			route = planned
		end
	end)
	local startBatch, goalBatch = walking.batches[firstBatch], walking.batches[firstBatch + 1]
	assert(startBatch and goalBatch and not startBatch.reverse and goalBatch.reverse, "both endpoint batches start")
	startBatch.snapped, goalBatch.snapped = true, true
	local function progressBatch(batch, costOf)
		local costs = {}
		for i, target in ipairs(batch.targets) do
			costs[i] = costOf(target)
		end
		batch.costs, batch.valid, batch.revision = costs, true, (batch.revision or 0) + 1
		batch.progress(costs, nil, batch)
		walking.runAll()
	end
	-- The goal side still has no cost for the teleport landing A while it knows the portal's own places.
	progressBatch(startBatch, function(target)
		return yards(S, target)
	end)
	progressBatch(goalBatch, function(target)
		if at(target, A) then
			return nil
		end
		return yards(target, G)
	end)
	local function pump()
		for _ = 1, 20 do
			local ran = false
			walking.runAll()
			for _, probe in ipairs(walking.waiting(walking.probes)) do
				ran = true
				walking.finish(probe, yards(probe.from, probe.to))
			end
			for _, find in ipairs(walking.waiting(walking.finds)) do
				ran = true
				walking.finish(find, { find.from, find.to }, yards(find.from, find.to))
			end
			walking.runAll()
			if not ran then
				return
			end
		end
		error("the journey search did not settle")
	end
	pump()
	local goalCosts = {}
	for i, target in ipairs(goalBatch.targets) do
		goalCosts[i] = yards(target, G)
	end
	walking.finish(goalBatch, goalCosts)
	pump()

	local portalLeg, walkLeg
	for _, leg in ipairs(route and route.legs or {}) do
		if leg.mode == "portal" then
			portalLeg = leg
		elseif leg.mode == "walk" then
			walkLeg = leg
		end
	end
	equal(portalLeg ~= nil, true, "the custom portal route is the one the search keeps")
	equal(walkLeg and at(walkLeg.from, A) and at(walkLeg.to, B), true, "the pending walk is priced from A to B")
	equal(portalLeg and at(portalLeg.from, B), true, "the portal leg starts at its entrance")

	Search.Reset()
	walking.bound = nil
	walking.auto = true
	ns.teleports, ns.teleportReady = nil, nil
	unregister()
end

print(("api_portal_provider_spec: %d checks, ok"):format(checks))
