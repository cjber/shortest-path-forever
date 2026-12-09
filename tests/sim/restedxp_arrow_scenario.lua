-- luacheck: read globals scenario ADDON
local addons = dofile("tests/sim/addons.lua")

-- A RestedXP stand-in, written from what the addon does in public: an arrow frame with a texture and a label, the
-- guide's active waypoints, and a ticker that re-runs its goto update and shows its arrow, as the addon's loop does.
local RXP_STANDIN = [[
RXP = { settings = { profile = { showEnabled = true } }, currentGuide = { name = "Elwynn" }, activeWaypoints = {} }
local af = CreateFrame("Frame", "RXPG_ARROW", UIParent)
RXP.arrowFrame = af
af:SetSize(32, 32)
af:SetPoint("TOP")
af:EnableMouse(true)
af.texture = af:CreateTexture()
af.texture:SetAllPoints()
af.text = af:CreateFontString(nil, "OVERLAY")
af.text:SetPoint("TOP", af, "BOTTOM", 0, -5)
function RXP.UpdateMap() end
function RXP.DrawArrow() end
function RXP.UpdateGotoSteps()
	if #RXP.activeWaypoints == 0 then
		RXP.hideArrow = true
		af:Hide()
		return
	end
	RXP.hideArrow = false
	af.element = RXP.activeWaypoints[1]
	af:Show()
end
function RXP.ResetArrowPosition() end
local ticker = CreateFrame("Frame")
local elapsed = 0
ticker:SetScript("OnUpdate", function(_, dt)
	elapsed = elapsed + dt
	if elapsed > 0.2 then
		elapsed = 0
		RXP.UpdateGotoSteps()
	end
end)
]]

local ELWYNN = 1429
local GOLDSHIRE = { zone = ELWYNN, x = 48, y = 60, title = "Goldshire", arrow = true, step = { active = true } }

local function Elwynn(sim)
	local player = sim.world.player
	player.faction, player.race, player.raceFile = "Alliance", "Human", "Human"
	player.map, player.x, player.y = 1429, 0.42, 0.65
	-- The simulator answers UnitPosition with worldY first: north, then west.
	player.worldY, player.worldX, player.instance = -9449, 64, 0
	sim.world.maps[947] = { name = "Azeroth", mapType = 1 }
	sim.world.maps[1415] = { name = "Eastern Kingdoms", parent = 947, mapType = 2 }
	sim.world.maps[1429] = { name = "Elwynn Forest", parent = 1415, mapType = 3 }
	-- Elwynn Forest's own bounds in world yards, so guide coordinates land on the walking maps.
	local LEFT, RIGHT, TOP, BOTTOM = 1535.42, -1935.42, -7939.58, -10254.2
	sim.impl["C_Map.GetWorldPosFromMapPos"] = function(_, position)
		local x, y = position:GetXY()
		return 0, sim.G.CreateVector2D(TOP - y * (TOP - BOTTOM), LEFT - x * (LEFT - RIGHT))
	end
	sim.impl["C_Map.GetMapPosFromWorldPos"] = function(_, world)
		local x, y = world:GetXY()
		return 1429, sim.G.CreateVector2D((LEFT - y) / (LEFT - RIGHT), (TOP - x) / (TOP - BOTTOM))
	end
	-- A player out in the world has a facing; without one the arrow has nothing to draw and leaves RestedXP's up.
	sim.impl["GetPlayerFacing"] = function()
		return 0
	end
	-- The client's own decoders, which the walking maps unpack with.
	local encoding = dofile("tools/nav_encoding.lua")
	sim.impl["C_EncodingUtil.DecodeBase64"] = encoding.DecodeBase64
	sim.impl["C_EncodingUtil.DecompressString"] = encoding.DecompressString
end

local function LoginWithRestedXP(sim)
	Elwynn(sim)
	-- The mesh tiles inflate through the client's decoder, which the sim has no implementation of.
	local encoding = dofile("tools/nav_encoding.lua")
	sim.impl["C_EncodingUtil.DecodeBase64"] = encoding.DecodeBase64
	sim.impl["C_EncodingUtil.DecompressString"] = encoding.DecompressString
	sim:login()
	local ns
	for _, entry in ipairs(sim.loader.addons) do
		if entry.name == ADDON then
			ns = entry.ns
		end
	end
	assert(ns, "full addon namespace loaded")
	-- These scenarios check which arrow leads, not the frame budget the game gives a walk: pin it, so the walk's
	-- slices and the runs' wall time do not depend on how busy the machine is (tests/mesh_budget_spec.lua and the
	-- benches hold the allowance itself).
	ns.Mesh.budget, ns.Mesh.most = 24, 24
	sim:runAs("RXPGuides", RXP_STANDIN)
	local rxp = sim.G.RXP
	local element = sim.G.CopyTable(GOLDSHIRE)
	sim:input(function()
		rxp.activeWaypoints = { element }
	end)
	local API = sim.G.ShortestPathForever.API
	return ns, rxp, API
end

-- A standalone RestedXP step keeps RestedXP's own arrow before and after the route lands: Shortest Path draws the
-- route and plans the journey but never a second arrow (#1246).
scenario("a RestedXP step keeps RestedXP's arrow while the route is searched and after it lands", {
	addons = addons,
}, function(sim)
	local dead = false
	sim.impl.UnitIsDeadOrGhost = function(unit)
		return unit == "player" and dead
	end
	local ns, rxp, API = LoginWithRestedXP(sim)
	sim:event("ADDON_LOADED", "RXPGuides")
	local function Theirs()
		return rxp.arrowFrame:IsShown() and rxp.arrowFrame.texture:IsShown()
	end
	-- RestedXP's own loop picks the step up and shows its arrow.
	sim:advance(0.5)
	local searched, landed = 0, false
	for _ = 1, 4000 do
		sim:advance(0.05)
		assert(API.CurrentStop("RestedXP") == 1, "the guide step is a journey")
		assert(Theirs(), "RestedXP's arrow stays up")
		assert(not ns.ArrowLeads(), "Shortest Path draws no second arrow")
		if ns.GuideState() then
			landed = true
			break
		end
		searched = searched + 1
	end
	assert(searched > 0, "the route took frames to search")
	assert(landed, "the route landed")
	sim:advance(1)
	assert(Theirs() and not ns.ArrowLeads(), "RestedXP's arrow still leads once the route landed")
	local function SelectArrow(mode)
		ns.db.restedxpArrow = mode
		ns.ArrowBearingChanged()
		ns.RefreshRestedXP()
		sim:advance(0.5)
	end
	SelectArrow("shortestPath")
	assert(ns.ArrowLeads() and not Theirs(), "the routed arrow takes over after the plan lands")
	-- A far walk is drawn rough between the long-range layer's entrances and refined as the player goes
	-- (Routing/MeshPath.lua): the routed arrow leads through both, and RestedXP's stays down.
	local walk
	for _, leg in ipairs(ns.JourneyPlan().legs) do
		if leg.mode == "walk" and leg.walkPoints then
			walk = leg
			break
		end
	end
	local drawn = walk.walkPoints
	local mid, tail = drawn[math.ceil(#drawn / 2)], drawn[#drawn]
	walk.walkPoints = {
		drawn[1],
		{ map = mid.map, x = mid.x, y = mid.y, z = mid.z, rough = { 1, 2 } },
		{ map = tail.map, x = tail.x, y = tail.y, z = tail.z, rough = { 2 } },
		wet = 0,
	}
	ns.JourneySearch.Walks.Refined()
	sim:advance(0.5)
	assert(ns.ArrowLeads() and not Theirs(), "the routed arrow leads along a rough walk")
	walk.walkPoints = drawn
	ns.JourneySearch.Walks.Refined()
	sim:advance(0.5)
	assert(ns.ArrowLeads() and not Theirs(), "the routed arrow leads along the refined walk")
	SelectArrow("both")
	assert(ns.ArrowLeads() and Theirs(), "both arrows are visible in both mode")
	SelectArrow("shortestPath")
	dead = true
	sim:event("PLAYER_DEAD")
	assert(not ns.ArrowLeads() and Theirs(), "death restores RestedXP before its next update")
	sim:event("PLAYER_ALIVE")
	assert(not ns.ArrowLeads() and Theirs(), "releasing to the graveyard leaves RestedXP in charge")
	for _, mode in ipairs({ "shortestPath", "both" }) do
		SelectArrow(mode)
		assert(not ns.ArrowLeads() and Theirs(), "RestedXP keeps the bearing when the player is dead")
	end
	SelectArrow("shortestPath")
	dead = false
	sim:event("PLAYER_UNGHOST")
	assert(ns.ArrowLeads() and not Theirs(), "resurrection restores the selected routed arrow")
	SelectArrow("restedxp")
	assert(not ns.ArrowLeads() and Theirs(), "switching back restores RestedXP alone")
	sim:expectNoErrors(ADDON)
end)

scenario("RestedXP walk hints stay faded on both maps while the route is searched", {
	addons = addons,
}, function(sim)
	-- The simulator does not supply a minimap radius. Use a view that contains the walk's first bend.
	sim.impl["C_Minimap.GetViewRadius"] = function()
		return 200
	end
	local ns, _, API = LoginWithRestedXP(sim)
	sim:openWorldMap(ELWYNN)
	local _, goalPosition =
		sim.impl["C_Map.GetWorldPosFromMapPos"](ELWYNN, sim.G.CreateVector2D(GOLDSHIRE.x / 100, GOLDSHIRE.y / 100))
	local goalX, goalY = goalPosition:GetXY()
	local goal, route
	local setRoute = ns.SetJourneyRoute
	ns.SetJourneyRoute = function(destination, plan)
		goal, route = destination, plan
		return setRoute(destination, plan)
	end
	local painters = ns.Strokes
	local probe = painters.New()
	local seen = {}

	local function Observe(surface)
		local draw = painters[surface]
		local state = { mostFull = 0 }
		seen[surface] = state
		painters[surface] = function(buffer, paths, view)
			local full = 0
			state.measuredFromPlayer = false
			local hereX, hereY, _, hereMap = ns.JourneyPosition()
			for index, path in ipairs(paths) do
				local first, last = path.points[1], path.points[#path.points]
				if
					path.mode == "walk"
					and first
					and last
					and first.map == hereMap
					and last.map == hereMap
					and math.abs(last.x - goalX) < 0.01
					and math.abs(last.y - goalY) < 0.01
				then
					-- Draw each matching path with its original layer priority to attribute the dots to that path.
					local pathView = setmetatable(
						{ current = index <= (view.current or 0) and 1 or 0 },
						{ __index = view }
					)
					draw(probe, { path }, pathView)
					local bright = false
					for stroke = 1, probe.n do
						bright = bright or probe.dot[stroke] and probe.alpha[stroke] == 1
					end
					full = full + (bright and 1 or 0)
					if #path.points == 2 and probe.n > 0 then
						state.brightHint = state.brightHint or bright
						state.fadedHint = state.fadedHint or not bright
					elseif bright and first.x == hereX and first.y == hereY then
						state.measuredFromPlayer = true
					end
				end
			end
			state.mostFull = math.max(state.mostFull, full)
			return draw(buffer, paths, view)
		end
	end

	Observe("Map")
	Observe("Minimap")
	sim:event("ADDON_LOADED", "RXPGuides")
	local function WaitForWalk()
		for _ = 1, 4000 do
			sim:advance(0.05)
			if seen.Map.measuredFromPlayer and seen.Minimap.measuredFromPlayer then
				return true
			end
		end
		return false
	end
	assert(WaitForWalk(), "both maps drew one measured walk from the player to Goldshire")
	assert(API.CurrentStop("RestedXP") == 1, "the guide step became a journey")

	-- Stage a walk still drawing a placeholder to the same stop alongside the real measured leg. Give it its own height
	-- key so it cannot reuse the measured leg's cached geometry. The placeholder is set by hand: this scenario checks
	-- how the maps draw an unmeasured walk, not when a journey decides to search one.
	local measured = route.legs[1]
	local pending = {
		mode = "walk",
		from = measured.from,
		to = setmetatable({ z = (measured.to.z or 0) + 1 }, { __index = measured.to }),
		yards = measured.yards,
	}
	pending.walkDeferred = true
	pending.walkPoints, pending.walkDrawn, pending.walkPlaceholder =
		ns.Planner.WalkPoints(pending.from, pending.to), false, true
	assert(pending.walkDeferred, "the second walk is still awaiting its geometry")
	local function CheckForDuplicates()
		assert(
			seen.Map.mostFull <= 1 and seen.Minimap.mostFull <= 1,
			("full-strength walks to Goldshire in one draw (world map: %d, minimap: %d)"):format(
				seen.Map.mostFull,
				seen.Minimap.mostFull
			)
		)
	end
	setRoute(goal, { legs = { measured, pending } })
	CheckForDuplicates()
	assert(seen.Map.fadedHint and seen.Minimap.fadedHint, "both maps drew a faded hint while a walk was pending")
	assert(not (seen.Map.brightHint or seen.Minimap.brightHint), "both maps reserve full strength for measured walks")
	setRoute(goal, route)

	local player = sim.world.player
	player.worldX = player.worldX + 100
	local _, position = sim.impl["C_Map.GetMapPosFromWorldPos"](0, sim.G.CreateVector2D(player.worldY, player.worldX))
	player.x, player.y = position:GetXY()
	seen.Map.measuredFromPlayer, seen.Minimap.measuredFromPlayer = false, false
	assert(WaitForWalk(), "both maps drew a measured walk from the player's new position")
	CheckForDuplicates()
	assert(not (seen.Map.brightHint or seen.Minimap.brightHint), "the replan never drew a full-strength hint")
	sim:expectNoErrors(ADDON)
end)

-- Turning a quest in moves RestedXP to its next step: the routed arrow the player chose leads that step too (#1311).
scenario("the routed arrow leads the next RestedXP step after a turn-in", {
	addons = addons,
}, function(sim)
	local inside = {}
	sim.impl["C_Minimap.IsInsideQuestBlob"] = function(questID)
		return inside[questID] == true
	end
	-- The client's one user waypoint and its super-tracking, which RestedXP writes as a step begins.
	local waypoint, trackingWaypoint, trackedQuest
	sim.impl["C_Map.GetUserWaypoint"] = function()
		return waypoint
	end
	sim.impl["C_Map.SetUserWaypoint"] = function(point)
		waypoint = point
		sim.world.waypoint = { map = point.uiMapID, x = point.position.x, y = point.position.y }
		return true
	end
	sim.impl["C_Map.ClearUserWaypoint"] = function()
		waypoint = nil
		sim.world.waypoint = nil
	end
	sim.impl["C_SuperTrack.IsSuperTrackingUserWaypoint"] = function()
		return trackingWaypoint == true
	end
	sim.impl["C_SuperTrack.SetSuperTrackedUserWaypoint"] = function(value)
		trackingWaypoint = value
		if value then
			trackedQuest = 0
		end
	end
	sim.impl["C_SuperTrack.GetSuperTrackedQuestID"] = function()
		return trackedQuest or 0
	end
	-- A quest selected on top of a tracked waypoint leaves that waypoint super-tracked (see SameTracking).
	sim.impl["C_SuperTrack.SetSuperTrackedQuestID"] = function(questID)
		trackedQuest = questID
	end
	local ns, rxp, API = LoginWithRestedXP(sim)
	ns.db.restedxpArrow = "shortestPath"
	-- The player's own pin from before the journey, which the journey's end puts back.
	sim:runAs("RXPGuides", "C_Map.SetUserWaypoint(UiMapPoint.CreateFromCoordinates(1429, 0.3, 0.3))")
	local turnin = rxp.activeWaypoints[1]
	turnin.questId, turnin.tag = 54, "turnin"
	sim:event("ADDON_LOADED", "RXPGuides")
	local function Theirs()
		return rxp.arrowFrame:IsShown() and rxp.arrowFrame.texture:IsShown()
	end
	local function WaitFor(check)
		for _ = 1, 4000 do
			sim:advance(0.05)
			if check() then
				return true
			end
		end
		return false
	end
	assert(
		WaitFor(function()
			return ns.ArrowLeads() and not Theirs()
		end),
		"the routed arrow leads the first step"
	)
	-- At the quest giver: the held stop's quest area holds the player, and the arrival pin stands.
	inside[54] = true
	assert(
		WaitFor(function()
			return ns.ArrivalStop() ~= nil
		end),
		"the arrival pin stands at the quest giver"
	)
	assert(ns.ArrowLeads() and not Theirs(), "the arrival pin leads at the quest giver")
	-- The turn-in: RestedXP finishes the step and moves its waypoint to the next one.
	local step = { active = true }
	local nextStep = {
		zone = ELWYNN,
		x = 48,
		y = 42,
		title = "Northshire",
		arrow = true,
		step = step,
		questId = 55,
		tag = "complete",
	}
	-- RestedXP's waypoint element in that step, which pins its own spot on the player's map as the step begins.
	local pin = { zone = ELWYNN, zx = 0.5, zy = 0.4, step = step }
	step.elements = { nextStep, pin }
	sim:input(function()
		inside[54] = nil
		turnin.step.active = false
		turnin.completed = true
		rxp.UpdateMap()
		rxp.activeWaypoints = { nextStep }
		rxp.RXPFrame = { activeSteps = { step } }
		rxp.UpdateGotoSteps()
	end)
	-- The route to the next step lands, and the guide marks it with its own pin.
	assert(
		WaitFor(function()
			return waypoint ~= nil and trackingWaypoint and ns.ArrowLeads() and not Theirs()
		end),
		"the routed arrow and our pin lead the next step"
	)
	-- RestedXP's waypoint element pins the step and records the pin as its own, then RestedXP focuses the step's quest.
	sim:runAs("RXPGuides", "C_Map.SetUserWaypoint(UiMapPoint.CreateFromCoordinates(1429, 0.5, 0.4))")
	sim:runAs("RXPGuides", "C_SuperTrack.SetSuperTrackedUserWaypoint(true)")
	pin.waypointSet = true
	local theirPin = waypoint
	sim:event("USER_WAYPOINT_UPDATED")
	sim:event("SUPER_TRACKING_CHANGED")
	sim:runAs("RXPGuides", "C_SuperTrack.SetSuperTrackedQuestID(55)")
	sim:event("SUPER_TRACKING_CHANGED")
	assert(
		WaitFor(function()
			return ns.GuideState() ~= nil and ns.ArrowLeads() and not Theirs()
		end),
		"the routed arrow leads the next step and RestedXP's stays hidden"
	)
	-- Guidance goes on: as the player walks, our pin replaces RestedXP's, and the journey's end puts back the
	-- player's own pin from before the journey, not RestedXP's.
	sim.world.player.worldX = sim.world.player.worldX + 8
	assert(
		WaitFor(function()
			return waypoint ~= nil and waypoint.position.x ~= theirPin.position.x and trackingWaypoint
		end),
		"the guide marks the step with its own pin again"
	)
	sim:input(function()
		API.Cancel("RestedXP")
	end)
	local mine = sim.impl["C_Map.GetUserWaypoint"]()
	assert(mine and mine.position.x == 0.3 and mine.position.y == 0.3, "the journey's end puts back the player's pin")
	sim:expectNoErrors(ADDON)
end)

local FakeTomTom = dofile("tests/tomtom_fake.lua")

local function Measure(label, action)
	local interval = 10000
	local instructions, started = 0, os.clock()
	debug.sethook(function()
		instructions = instructions + interval
		assert(instructions < 100000000, "login instruction limit exceeded in " .. label)
	end, "", interval)
	local ok, err = xpcall(action, debug.traceback)
	debug.sethook()
	print(("%s: %.1f ms, ~%d Lua instructions"):format(label, (os.clock() - started) * 1000, instructions))
	assert(ok, err)
end

local goal = { map = 0, x = -9350, y = -130, label = "Goldshire" }
local stops = {
	stops = {
		{ map = ELWYNN, x = 0.48, y = 0.60, title = "Goldshire" },
		{ map = ELWYNN, x = 0.48, y = 0.42, title = "Northshire" },
	},
}

for _, case in ipairs({
	{ name = "no kept journey" },
	{ name = "kept goal", kept = goal },
	{ name = "kept stops", kept = stops },
	{ name = "kept goal and restored TomTom", kept = goal, tomtom = true, owner = "TomTom" },
	{ name = "kept stops and RestedXP", kept = stops, restedxp = true, owner = "RestedXP" },
	{
		name = "kept stops, TomTom and RestedXP bridge",
		kept = stops,
		tomtom = true,
		restedxp = true,
		bridgeWaypoint = true,
		owner = "TomTom",
	},
	{
		name = "kept stops and a bridge publishing at world entry",
		kept = stops,
		tomtom = true,
		restedxp = true,
		liveBridge = true,
		owner = "TomTom",
	},
}) do
	scenario("login work with " .. case.name, {
		addons = addons,
		stubs = { Questie = {} },
	}, function(sim)
		Elwynn(sim)
		if case.tomtom then
			local uid = { ELWYNN, 0.48, 0.60, title = "Goldshire", source = case.bridgeWaypoint and "RXPGuides" or nil }
			local tomtom = FakeTomTom.NewInSim(sim, not case.liveBridge and { uid } or nil, nil, true)
			sim.G.TomTom = tomtom
			local frame = sim.G.CreateFrame("Frame")
			frame:RegisterEvent("PLAYER_LOGIN")
			frame:SetScript("OnEvent", function()
				tomtom:Enable()
			end)
		end
		if case.restedxp then
			sim:runAs("RXPGuides", RXP_STANDIN)
			sim.G.RXP.activeWaypoints = { sim.G.CopyTable(GOLDSHIRE) }
			sim.G.RXP.UpdateGotoSteps()
		end
		if case.liveBridge then
			FakeTomTom.Bridge(sim.G)
		end
		Measure(case.name .. " login", function()
			sim:login({
				savedVariables = {
					ShortestPathForeverDB = { tomtomFollow = case.tomtom, tomtomArrow = case.tomtom },
					ShortestPathForeverCharDB = { journey = case.kept and sim.G.CopyTable(case.kept) },
				},
			})
		end)
		Measure(case.name .. " next two seconds", function()
			sim:advance(2)
		end)
		local ns
		for _, entry in ipairs(sim.loader.addons) do
			if entry.name == ADDON then
				ns = entry.ns
			end
		end
		assert(ns.HasJourney() == (case.kept ~= nil), "the expected journey starts")
		if case.owner then
			assert(ns.JourneyOwner() == case.owner, "the expected addon owns the journey")
		end
	end)
end
