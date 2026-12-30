-- Drive the Retail journey frame with real portal geometry and controlled plan results.
local secret = setmetatable({}, { __index = error, __sub = error, __lt = error })
local frames, combat, flying, outdoors, pin, quest = {}, false, false, true
local here, target, redraws, searches, tick, nextPlan = {}, nil, 0, 0, 0
local function value(v)
	return function()
		return v
	end
end
local env = setmetatable({
	canaccessvalue = function(v)
		return not rawequal(v, secret)
	end,
	CreateFrame = function()
		local f = { shown = true }
		function f:Hide()
			self.shown = false
		end
		function f:SetShown(shown)
			self.shown = shown
		end
		function f:RegisterEvent(event)
			self[event] = true
		end
		function f:UnregisterEvent(event)
			self[event] = nil
		end
		f.RegisterUnitEvent = f.RegisterEvent
		function f:UnregisterAllEvents()
			for k, v in pairs(self) do
				if v == true then
					self[k] = nil
				end
			end
		end
		function f:SetScript(script, fn)
			self[script] = fn
		end
		frames[#frames + 1] = f
		return f
	end,
	UnitPosition = function()
		return here.x, here.y, 0, here.map -- the client gives no height
	end,
	IsFlying = function()
		return flying
	end,
	IsOutdoors = function()
		return outdoors
	end,
	IsFlyableArea = value(true),
	IsFalling = value(false),
	UnitOnTaxi = value(false),
	UnitInVehicle = value(false),
	C_PlayerInfo = { GetGlidingInfo = value(false) },
	InCombatLockdown = function()
		return combat
	end,
	GetTime = value(3),
	C_Map = {
		GetBestMapForUnit = function()
			return here.uiMapID
		end,
		GetUserWaypoint = function()
			return pin
		end,
		GetMapInfo = value({ mapType = 3, name = "Stormwind City" }),
		GetWorldPosFromMapPos = function(_, pos)
			return 0, {
				GetXY = function()
					return -8500 - pos.y * 500, 500 + pos.x * 500
				end,
			}
		end,
	},
	Enum = { UIMapType = { Continent = 2 } },
	CreateVector2D = function(x, y)
		return { x = x, y = y }
	end,
	C_SuperTrack = {
		GetSuperTrackedQuestID = function()
			return quest
		end,
	},
	GetQuestUiMapID = value(84),
	C_QuestLog = {
		GetQuestsOnMap = value({ { questID = 12, isQuestStart = false, x = 0.3, y = 0.4 } }),
		GetTitleForQuestID = value("A quest"),
	},
}, { __index = _G })
local ns = {
	core = dofile("tests/forever_core.lua").load(env, "ForeverCore", { "Core/SafeCall.lua" }),
	db = { journey = true, arrivalDistance = 15, mapPinRoutes = true, focusedQuest = true },
	Defaults = { arrivalDistance = 15 },
	charDB = {},
	Init = function(fn)
		fn()
	end,
	Notice = function() end,
	StepRows = function() end,
	PointGuideArrow = function(points)
		target = points and points[1]
	end,
	SetJourneyRoute = function()
		assert(not combat)
	end,
	RefreshTracker = function()
		assert(not combat)
		redraws = redraws + 1
	end,
	PlanContext = {
		Options = function()
			return { flySpeed = 36 }
		end,
	},
	Planner = {},
}
local function loadModule(file)
	setfenv(assert(loadfile(file .. ".lua")), env)("ShortestPathForever", ns)
end
for _, path in ipairs({
	"Locales/enUS",
	"Data/Retail/Portals",
	"Data/Retail/FlightRegions",
	"Retail/Conditions",
	"Retail/Movement",
	"Routing/Checkpoint",
	"Retail/Input",
}) do
	loadModule(path)
end
local function event(name, ...)
	for _, f in ipairs(frames) do
		if f[name] then
			f:OnEvent(name, ...)
		end
	end
end
local function update()
	for _, f in ipairs(frames) do
		if f.shown and f.OnUpdate then
			f:OnUpdate(0.2)
		end
	end
end
local function login()
	frames = {}
	loadModule("Retail/Guide")
	ns.RetailInput(value(false))
	event("PLAYER_LOGIN")
end
ns.Path.clock = function()
	return tick
end
ns.Planner.Plan = function(options)
	searches = searches + 1
	if nextPlan then
		return nextPlan(options)
	end
end
local function spot(x, y, z, zone)
	return { map = 0, x = x, y = y, z = z, uiMapID = zone or 84, label = "Stormwind City" }
end
here = spot(-8900, 600, 90)
login()
event("PLAYER_REGEN_ENABLED")
assert(redraws == 0 and not frames[1].shown, "idle regeneration must not touch the tracker")
pin = { uiMapID = 84, position = { x = 0.5, y = 0.5 } }
event("USER_WAYPOINT_UPDATED")
update()
local goal = ns.JourneyGoal()
assert(goal and target == goal and select(2, ns.JourneyInfo())[1].text:find("direction only"), "local bearing")
ns.db.arrow = false
assert(not select(2, ns.JourneyInfo())[1].text:find("direction only"), "do not promise a disabled arrow")
ns.db.arrow = true
pin.position.x = secret
event("USER_WAYPOINT_UPDATED")
assert(ns.JourneyGoal() == goal, "a restricted pin cannot replace the last readable destination")
login()
event("PLAYER_ENTERING_WORLD")
assert(ns.JourneyGoal() == goal, "reload keeps a destination while its pin is restricted")
login()
local manual = spot(-8800, 600)
ns.StartJourney(manual)
pin.position.x = 0.5
event("PLAYER_ENTERING_WORLD")
assert(ns.JourneyGoal() == manual, "a pin becoming readable must not replace a new destination")
ns.StartJourney(goal)
pin = nil
login()
event("PLAYER_ENTERING_WORLD")
assert(not ns.HasJourney() and not ns.charDB.retailGoal, "reload kept a journey to a removed pin")
ns.StartJourney(spot(-8800, 600))
login()
event("PLAYER_ENTERING_WORLD")
assert(ns.HasJourney(), "a manual destination survives reload without a pin")
pin = { uiMapID = 84, position = { x = 0.5, y = 0.5 } }
event("USER_WAYPOINT_UPDATED")
pin = nil
event("USER_WAYPOINT_UPDATED")
assert(not ns.HasJourney(), "removing a pin stops its journey")
quest = 12
event("SUPER_TRACKING_CHANGED")
assert(ns.JourneyGoal().label == "A quest", "tracked quest POI")
ns.StartJourney(spot(-8800, 600, 90, 9999))
quest = 0
event("SUPER_TRACKING_CHANGED")
update()
assert(not target and ns.HasJourney(), "no bearing to an unconnected area, even on the same world")
local shown = here.x
here.x = secret
assert(not ns.JourneyPosition(), "restricted position")
here.x = shown

-- A stream of cooldown updates must not restart each slice of a search.
local before = searches
nextPlan = function()
	tick = tick + ns.Path.budget
	ns.Path.Checkpoint()
end
ns.StartJourney(goal)
update()
assert(not target and searches == before + 1, "a search yields at the deadline")
event("SPELL_UPDATE_COOLDOWN")
update()
assert(target == goal and searches == before + 1, "an update during the search cannot starve it")
event("PLAYER_REGEN_DISABLED")
combat = true
ns.StartJourney(spot(-8720, 690, 60))
ns.StartJourney(goal)
update()
assert(searches == before + 1 and not target, "no search or guidance in combat")
combat = false
event("PLAYER_REGEN_ENABLED")
update()
update()
assert(target == goal, "only the last queued destination survives combat")
here = spot(goal.x, goal.y, 70)
outdoors = false
update()
assert(ns.HasJourney() and not target, "an indoor floor below a map click cannot be its outdoor destination")
outdoors = true
nextPlan = nil
event("ZONE_CHANGED_INDOORS")
update()
env.C_PlayerInfo.GetGlidingInfo = value(secret)
update()
assert(ns.HasJourney(), "restricted gliding state cannot prove landing")
env.C_PlayerInfo.GetGlidingInfo = value(false)
update()
assert(not ns.HasJourney() and not ns.charDB.retailGoal, "landing clears the saved journey")

assert(not frames[1].UNIT_AURA, "idle journeys do not subscribe to unit updates")

here = spot(-8900, 600, 90)
nextPlan = function()
	tick = tick + ns.Path.budget
	ns.Path.Checkpoint()
end
ns.StartJourney(goal)
update()
here.map = 530
update()
assert(not target and select(5, ns.JourneyInfo()), "changing worlds cancels the suspended result")
update()
assert(not target and not select(5, ns.JourneyInfo()), "unsupported new world has no stale bearing")
here.map = 0
here = spot(secret, 600)
ns.StartJourney(goal)
update()
assert(select(2, ns.JourneyInfo())[1].text == "Your position is unavailable", "unreadable origin pauses planning")
here = spot(-8900, 600)

local landing = spot(-8600, 610, 50)
local cast = { mode = "teleport", teleport = { spell = 3561 }, from = here, to = landing, ready = 9000 }
local flight = { mode = "walk", travel = "fly", from = landing, to = goal, depart = 9000 }
goal.kind = "goal"
nextPlan = function()
	return { legs = { cast, flight } }
end
ns.StartJourney(goal)
update()
update()
assert(not target and cast.wait == 6000, "a cooling teleport has no flight arrow")
local arrival = nextPlan
nextPlan = function()
	tick = tick + ns.Path.budget
	ns.Path.Checkpoint()
	return arrival()
end
outdoors = false -- nothing connects to the landing
event("SPELL_UPDATE_COOLDOWN")
update()
assert(select(3, ns.JourneyInfo()), "a cooldown event keeps the teleport step up while it replans")
update()
outdoors, nextPlan = true, arrival
here = spot(landing.x + 40, landing.y)
update()
assert(select(4, ns.JourneyInfo()) == 1, "a teleport needs its actual landing")
here = landing
update()
assert(target == goal and select(4, ns.JourneyInfo()) == 2, "the landing starts the flight")

local passage
for _, edge in ipairs(ns.Portals) do
	if edge.kind == "passage" and edge.from.waypoint == 9 then
		passage = edge
	end
end
local function stand(p)
	here = spot(p.x, p.y)
end
local portal = ns.RetailPassages[1]
local function throughRoom()
	return {
		legs = {
			{ mode = "passage", from = passage.from, to = passage.to },
			{ mode = "passage", from = portal.from, to = portal.to },
			{ mode = "portal", from = portal.to, to = { map = 571, x = 1, y = 2, z = 3 } },
		},
	}
end
stand(passage.from)
nextPlan = throughRoom
ns.StartJourney(goal)
update()
stand(passage.to)
update()
assert(select(4, ns.JourneyInfo()) == 1, "outdoors above the room is not inside it")
outdoors = false
stand(passage.from)
update()
assert(select(4, ns.JourneyInfo()) == 1, "indoors at the entrance is not yet the exit")
stand(passage.to)
event("PLAYER_ENTERING_WORLD")
update()
assert(
	select(4, ns.JourneyInfo()) == 2 and target == portal.to,
	"floor transition advances once through a loading screen"
)
stand(portal.to)
update()
assert(select(4, ns.JourneyInfo()) == 3, "indoor approach")
event("PLAYER_ENTERING_WORLD")
update()
assert(select(4, ns.JourneyInfo()) == 3, "a loading screen alone is no proof of taking a portal")
nextPlan = nil
here.map = 530
update()
assert(not target and not select(3, ns.JourneyInfo()), "a different portal replans from the observed world")

-- The real planner copies places into its own nodes, so take its plan out of the portal room.
for _, path in ipairs({ "Transport/Model", "Routing/Savings", "Routing/PlanBounds", "Routing/Planner" }) do
	loadModule(path)
end
local out
for id, edge in ipairs(ns.Portals) do
	if edge.kind == "passage" and edge.from.waypoint == 8 and edge.to.waypoint == 9 then
		out = { [id] = edge }
		passage = edge
	end
end
ns.PlanContext.Options = function(from, to)
	return {
		from = from,
		to = to,
		now = 0,
		flightRegion = ns.RetailFlightRegion,
		flySpeed = 36,
		portals = out,
		taxiKnown = {},
		anchors = {},
		teleports = {},
		teleportReady = {},
		teleportState = {},
		partyPortals = {},
	}
end
local function leave()
	outdoors = false
	stand(passage.from)
	ns.StartJourney(spot(-8800, 600))
	update()
	assert(#select(3, ns.JourneyInfo()).legs == 2 and target.x == passage.to.x, "leave the room first")
	outdoors = true
end
leave()
stand(passage.to)
update()
assert(select(4, ns.JourneyInfo()) == 2 and target == ns.JourneyGoal(), "outdoors at the exit starts the flight")
leave()
stand({ x = passage.to.x + 60, y = passage.to.y })
update()
update()
assert(target == ns.JourneyGoal() and #select(3, ns.JourneyInfo()).legs == 1, "a missed exit replans from outdoors")
print("retail_journey_spec: ok")
