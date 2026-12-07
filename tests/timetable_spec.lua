-- Run from the repository root: luajit tests/timetable_spec.lua
-- The live timetable through its own interface, against a clock the spec moves: the saved sightings, what leaves a
-- dock and in what order, lanes merged per destination, freshness, the faction filter and the status wording.
local clock = { time = 0, server = 1790000000 }
local faction = "Alliance"

-- Core.lua for the real Init, clock and faction filter; then the timetable, started as at login.
local ForeverCore = dofile("tests/forever_core.lua")

local function login(saved, companions)
	local frames = {}
	local env = setmetatable({
		ShortestPathForeverDB = saved,
		SlashCmdList = {},
		C_Timer = {
			NewTicker = function()
				return { Cancel = function() end }
			end,
		},
		IsPlayerMoving = function()
			return false
		end,
		GetRealmName = function()
			return "Test"
		end,
		GetServerTime = function()
			return clock.server
		end,
		GetTime = function()
			return clock.time
		end,
		UnitFactionGroup = function()
			return faction
		end,
		geterrorhandler = function()
			return error
		end,
		CreateFrame = function()
			local frame = { RegisterEvent = function() end, RegisterUnitEvent = function() end }
			frame.UnregisterEvent = frame.RegisterEvent
			function frame:SetScript(name, fn)
				self[name] = fn
			end
			frames[#frames + 1] = frame
			return frame
		end,
	}, { __index = _G })
	if companions then
		env.VoyagerForeverAPI = companions.voyager
		env.NauticusClassic = companions.nauticus
		env.time = function()
			return clock.server + 300
		end
		env.InCombatLockdown = function()
			return false
		end
	end
	local ns = {
		Docks = { { name = "One" }, { name = "Two" }, { name = "Three" }, { name = "Four" }, { name = "Five" } },
		Routes = {
			-- Two boats sharing the lane from One to Two.
			[10] = {
				kind = "boat",
				period = 100000,
				stops = { { dock = 1, arrive = 0, depart = 20000 }, { dock = 2, arrive = 50000, depart = 70000 } },
			},
			[11] = {
				kind = "boat",
				period = 100000,
				stops = { { dock = 1, arrive = 30000, depart = 40000 }, { dock = 2, arrive = 80000, depart = 90000 } },
			},
			[12] = {
				kind = "zeppelin",
				faction = "Horde",
				period = 90000,
				stops = {
					{ dock = 1, arrive = 0, depart = 10000 },
					{ dock = 3, arrive = 30000, depart = 40000 },
					{ dock = 2, arrive = 60000, depart = 70000 },
				},
			},
			[13] = {
				kind = "tram",
				period = 60000,
				stops = { { dock = 4, arrive = 0, depart = 10000 }, { dock = 5, arrive = 30000, depart = 40000 } },
			},
		},
	}
	ForeverCore.load(env, "ForeverCore")
	local function fire(event, name)
		for _, frame in ipairs(frames) do
			if frame.OnEvent then
				frame:OnEvent(event, name)
			end
		end
	end
	fire("ADDON_LOADED", "ForeverCore")
	for _, file in ipairs({
		"Locales/enUS.lua",
		"Transport/Model.lua",
		"Core/Core.lua",
		"Transport/Timetable.lua",
	}) do
		setfenv(assert(loadfile(file)), env)("ShortestPathForever", ns)
	end
	if companions then
		setfenv(assert(loadfile("Data/Routes.lua")), env)("ShortestPathForever", ns)
		setfenv(assert(loadfile("Transport/CompanionTimetables.lua")), env)("ShortestPathForever", ns)
	end
	fire("ADDON_LOADED", "ShortestPathForever")
	return ns, ns.Timetable, function()
		clock.time, clock.server = clock.time + 1, clock.server + 1
	end
end
local function advance(seconds)
	clock.time, clock.server = clock.time + seconds, clock.server + seconds
end
local function equal(actual, expected, label)
	assert(actual == expected, ("%s: %s, expected %s"):format(label, tostring(actual), tostring(expected)))
end
local function routes(departures)
	local ids = {}
	for index, departure in ipairs(departures) do
		ids[index] = departure.route
	end
	return table.concat(ids, " ")
end
local function byRoute(departures, routeID)
	for _, departure in ipairs(departures) do
		if departure.route == routeID then
			return departure
		end
	end
end

-- The saved file: a fresh install starts empty; an older save's realm level is migrated once, keeping the newest
-- sighting of each route that is yours and dropping the retired peer sightings and sharing switch.
equal(next(login(nil).db.anchors), nil, "a new install starts with no sightings")
local saved = {
	share = true,
	anchors = {
		Test = {
			[10] = { epoch = 5000, seen = clock.server - 30, source = "you" },
			[11] = { epoch = 7000, seen = clock.server - 20, source = "player" },
			[12] = { epoch = 9000, seen = clock.server - 40, source = "you" },
		},
		Other = {
			[10] = { epoch = 11000, seen = clock.server - 10, source = "you" },
			[12] = { epoch = 13000, seen = clock.server - 50, source = "you" },
		},
		[13] = { epoch = 15000, seen = clock.server - 5, source = "player" },
		[14] = { epoch = 17000, seen = clock.server - 5, source = "you" },
	},
}
local ns, Timetable = login(saved)
assert(ns.db == saved and saved.share == nil, "the retired sharing switch is cleared")
assert(saved.anchors.Test == nil and saved.anchors.Other == nil, "the realm level is gone")
assert(
	saved.anchors[10].epoch == 11000 and saved.anchors[10].seen == clock.server - 10,
	"the newest sighting across realms"
)
assert(saved.anchors[11] == nil and saved.anchors[13] == nil, "a peer's sighting is dropped")
assert(saved.anchors[12].epoch == 9000, "the newest sighting of each route is kept")
assert(saved.anchors[14].epoch == 17000, "an account-wide sighting keeps its times")
for routeID, anchor in pairs(saved.anchors) do
	assert(type(routeID) == "number" and anchor.epoch and anchor.seen, "the saved shape")
	for key in pairs(anchor) do
		assert(key == "epoch" or key == "seen", "the saved shape gained " .. key)
	end
end
-- A sighting from days ago still predicts departures; only a newer ride of the same route replaces it.
advance(3 * 24 * 3600)
assert(Timetable.Anchor(10) == saved.anchors[10], "a sighting from days ago still counts")
assert(Timetable.Anchors()[12] == saved.anchors[12], "every account-wide sighting is read")

-- Untimed: every shown route in route order, with no times.
ns, Timetable = login({})
saved = ns.db
local changes = 0
Timetable.OnChange(function()
	changes = changes + 1
end)
equal(Timetable.Version(), 0, "version")
local departures = Timetable.Departures(1)
equal(routes(departures), "10 11", "untimed order, the other faction's zeppelin hidden")
assert(not departures[1].known and departures[1].kind == "boat" and departures[1].departIn == nil)
equal(table.concat(departures[1].to, " "), "2", "where it calls after this dock")
equal(Timetable.Status(departures[1]), "no sighting yet", "untimed status")
equal(Timetable.Destination(departures[1]), "Two", "destination")
equal(#Timetable.ByDestination(1), 1, "one line per destination")
equal(Timetable.ByDestination(1)[1].thenIn, nil, "nothing to follow an untimed boat")
equal(#Timetable.Departures(99), 0, "a dock no route calls at")
assert(Timetable.NextStop(10) == nil and Timetable.Visit(10, ns.Routes[10].stops[1], ns.NowMs()) == nil, "untimed")

-- One boat timed, docked at One with 15 s left.
local function sight(routeID, phase)
	return Timetable.Sighted(routeID, { epoch = ns.NowMs() - phase, seen = clock.server })
end
assert(sight(10, 5000), "a first sighting is kept")
assert(changes == 1 and Timetable.Version() == 1, "a kept sighting tells the listeners once")
local stored = saved.anchors[10]
assert(stored.epoch == ns.NowMs() - 5000 and stored.seen == clock.server, "saved shape")
for key in pairs(stored) do
	assert(key == "epoch" or key == "seen", "saved shape gained " .. key)
end
departures = Timetable.Departures(1)
equal(routes(departures), "10 11", "timed boats come before untimed ones")
local first = departures[1]
assert(first.known and first.docked and first.arriveIn == nil and first.departIn == 15000, "docked now")
assert(first.seen == 0, "when it was timed")
equal(Timetable.Status(first), "docked · leaves 0:15", "docked status")
equal(Timetable.ByDestination(1)[1].thenIn, nil, "the lane's other boat is untimed")
local docked, arriveIn, departIn = Timetable.Visit(10, ns.Routes[10].stops[2], ns.NowMs())
assert(docked == false and arriveIn == 45000 and departIn == 65000, "its other stop, now")
docked, arriveIn, departIn = Timetable.Visit(10, ns.Routes[10].stops[2], ns.NowMs() + 50000)
assert(docked == true and arriveIn == nil and departIn == 15000, "and as of a later time")
local nextDock, nextIn = Timetable.NextStop(10)
assert(nextDock == 2 and nextIn == 45000, "the docked stop is not the next one")

-- The lane's second boat, timed by its own ride: arrives in 10 s, leaves in 20 s.
assert(sight(11, 20000))
departures = Timetable.Departures(1)
equal(routes(departures), "10 11", "soonest to leave first")
equal(Timetable.Status(departures[2]), "arrives 0:10 · leaves 0:20", "arriving status")
local lines = Timetable.ByDestination(1)
assert(#lines == 1 and lines[1].route == 10 and lines[1].thenIn == 20000, "a shared lane reads as one line")
equal(Timetable.Status(lines[1]), "docked · leaves 0:15, then 0:20", "merged status")
equal(routes(Timetable.Departures(2)), "10 11", "the far dock, by its own departures")

-- 16 s on, the first boat has sailed and the second is in.
advance(16)
departures = Timetable.Departures(1)
equal(routes(departures), "11 10", "order follows the clock")
assert(departures[1].docked and departures[1].departIn == 4000 and departures[1].seen == 16)
assert(not departures[2].docked and departures[2].arriveIn == 79000 and departures[2].departIn == 99000)
lines = Timetable.ByDestination(1)
assert(lines[1].route == 11 and lines[1].thenIn == 99000, "the line leads with whichever leaves next")
nextDock, nextIn = Timetable.NextStop(10)
assert(nextDock == 2 and nextIn == 29000, "under way to Two")

-- Which sighting stands.
local version = Timetable.Version()
assert(not Timetable.Sighted(10, { epoch = 1, seen = clock.server - 20 }), "an older sighting")
assert(not Timetable.Sighted(10, { epoch = 1, seen = stored.seen }), "a sighting of the same moment changes nothing")
assert(Timetable.Version() == version and changes == 2, "a rejected sighting changes nothing")
assert(saved.anchors[10] == stored, "nor the saved file")
assert(Timetable.Sighted(11, { epoch = stored.epoch, seen = clock.server }), "a newer sighting")
assert(Timetable.Version() == version + 1 and changes == 3)
equal(Timetable.Departures(1)[1].departIn, 19000, "the newer sighting is the one counted down from")

-- The faction filter: the other side's zeppelin only when asked for, with every call it makes.
saved.otherFaction = true
departures = Timetable.Departures(1)
equal(routes(departures), "11 10 12", "opted in")
equal(Timetable.Destination(departures[3]), "Three, then Two", "a route with two calls onward")
equal(#Timetable.ByDestination(1), 2, "a different destination is its own line")
saved.otherFaction = false
faction = "Horde"
equal(routes(Timetable.Departures(1)), "11 10 12", "your own faction's route needs no opt-in")
faction = "Alliance"
equal(#Timetable.Visits(1), 3, "visits list every route, shown or not")

-- Each kind's word for being here.
assert(sight(13, 2000))
equal(Timetable.Status(Timetable.Departures(4)[1]), "boarding · leaves 0:08", "tram status")
departures = Timetable.Departures(5)
equal(Timetable.Status(departures[1]), "arrives 0:28 · leaves 0:38", "the far station")
ns.Routes[13].kind = "lift"
equal(Timetable.Status(Timetable.Departures(4)[1]), "here · leaves 0:08", "lift status")

-- A sighting is kept until a newer ride replaces it, however long ago it was seen.
advance(30 * 24 * 3600)
assert(Timetable.Anchor(10) == saved.anchors[10], "still timed weeks later")
local old = byRoute(Timetable.Departures(1), 10)
assert(old.known and old.seen > 30 * 24 * 3600, "the old sighting still counts down")
local newer = { epoch = ns.NowMs(), seen = clock.server }
assert(Timetable.Sighted(10, newer), "a newer sighting replaces it")
assert(saved.anchors[10].seen == newer.seen and saved.anchors[10].epoch == newer.epoch, "and is saved")
equal(byRoute(Timetable.Departures(1), 10).seen, 0, "the newer sighting is the one counted down from")

-- The companions are optional. Give each a different prediction for the same real Ratchet departure.
local routeID, dockID = 241, 1
local observed = clock.server
local voyager = { seen = observed - 40, departure = 19, timed = false }
function voyager.GetAPIVersion(_)
	return 1
end
function voyager:GetNextArrival(service, side)
	if service == "boat-bootybay-ratchet" and side == "b" then
		return 0, self.departure, self.timed, 1, "path-241", clock.server - self.seen
	end
end
local nauticus = {
	synced = observed - 7201,
	phase = 113,
	rtts = { [4] = 350.823 },
	platforms = { [4] = { [1] = { index = 20 }, [2] = { index = 35 } } },
}
function nauticus:GetLastSync(id)
	return id == 4 and self.synced + 300 or nil
end
function nauticus.GetKnownCycle(self, id)
	return id == 4 and 350.823 + self.phase or nil
end
function nauticus.GetCycleByIndex(_, id, index)
	assert(id == 4, "Nauticus Ratchet transport")
	return ({ [19] = 60, [20] = 120, [34] = 230, [35] = 290 })[index]
end

local tick
ns, Timetable, tick = login({}, {})
tick()
equal(Timetable.Anchor(routeID), nil, "no companions")

ns, Timetable, tick = login({}, { voyager = voyager, nauticus = nauticus })
local function departureIn(expected, label)
	local departure = assert(byRoute(Timetable.Departures(dockID), routeID))
	assert(departure.departIn and math.abs(departure.departIn - expected) < 0.01, label)
end
tick()
equal(Timetable.Anchor(routeID), nil, "untimed Voyager estimate and stale Nauticus sighting")

nauticus.synced = observed - 40
equal(Timetable.Anchor(routeID), nil, "timetable consumers share one snapshot per second")
tick()
departureIn(7000, "Nauticus predicts the next departure across a full cycle")
equal(Timetable.Anchors()[routeID].seen, observed - 40, "planner receives server-clock sighting time")
equal(ns.db.anchors[routeID], nil, "external timing stays out of saved variables")
local other = assert(byRoute(Timetable.Departures(2), routeID))
equal(other.arriveIn, 117000, "Nauticus supplies the arrival at the other dock")

nauticus.phase = 120.001
tick()
departureIn(350822, "the just-departed boat stays away for the full longer Nauticus cycle")
nauticus.phase = 113
tick()

voyager.timed = true
tick()
departureIn(19000, "Voyager is preferred at equal external sighting times")

voyager.departure = 0
tick()
departureIn(250, "Voyager rounds imminent departures down to zero")

voyager.departure = math.huge
tick()
departureIn(7000, "malformed Voyager countdown falls back to Nauticus")
voyager.departure = 19

local localAnchor = { epoch = ns.NowMs() - ns.Routes[routeID].stops[1].depart + 24000, seen = observed - 30 }
assert(Timetable.Sighted(routeID, localAnchor))
voyager.seen = localAnchor.seen
tick()
departureIn(23000, "the local ride wins a tie")
voyager.seen = observed
tick()
departureIn(19000, "a fresher companion timing takes precedence")
equal(ns.db.anchors[routeID].epoch, localAnchor.epoch, "companion timing preserves the local ride")

advance(7201)
tick()
equal(Timetable.Anchor(routeID), ns.db.anchors[routeID], "expired companions fall back to the saved local ride")
print("timetable_spec: ok")
