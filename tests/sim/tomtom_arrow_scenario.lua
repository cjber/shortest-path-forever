-- luacheck: read globals scenario ADDON
local addons = dofile("tests/sim/addons.lua")
local FakeTomTom = assert(loadfile("tests/tomtom_fake.lua"))()

local function CheckTomTomArrow(sim, modern)
	local player = sim.world.player
	player.map, player.x, player.y = 1429, 0.1, 0.1
	player.worldY, player.worldX, player.instance = 100, 100, 0
	sim.world.maps[1429] = { name = "Elwynn Forest", mapType = 3 }
	sim.impl["GetPlayerFacing"] = function()
		return 0
	end
	sim.impl["C_Map.GetMapPosFromWorldPos"] = function(_, world)
		local x, y = world:GetXY()
		return 1429, sim.G.CreateVector2D(x / 1000, y / 1000)
	end
	local nativeWaypoint, superTracked = nil, false
	sim.impl["C_Map.SetUserWaypoint"] = function(point)
		nativeWaypoint = point
		return true
	end
	sim.impl["C_Map.GetUserWaypoint"] = function()
		return nativeWaypoint
	end
	sim.impl["C_Map.ClearUserWaypoint"] = function()
		nativeWaypoint = nil
	end
	sim.impl["C_SuperTrack.SetSuperTrackedUserWaypoint"] = function(value)
		superTracked = value == true
	end
	sim.impl["C_SuperTrack.IsSuperTrackingUserWaypoint"] = function()
		return superTracked
	end

	local crazy = { alpha = 0.7, mouse = true, hidden = true }
	function crazy:SetAlpha(value)
		self.alpha = value
	end
	function crazy:EnableMouse(value)
		self.mouse = value
	end
	function crazy:Show()
		self.hidden = false
	end
	function crazy:Hide()
		self.hidden = true
	end
	sim.G.TomTomCrazyArrow = crazy

	local isLoaded = sim.impl["C_AddOns.IsAddOnLoaded"]
	local exists = sim.impl["C_AddOns.DoesAddOnExist"]
	local enableState = sim.impl["C_AddOns.GetAddOnEnableState"]
	local tomtomLoaded = false
	sim.impl["C_AddOns.DoesAddOnExist"] = function(name)
		return name == "TomTom" or (exists and exists(name))
	end
	sim.impl["C_AddOns.IsAddOnLoaded"] = function(name)
		if name == "TomTom" then
			return tomtomLoaded
		end
		return isLoaded and isLoaded(name)
	end
	sim.impl["C_AddOns.GetAddOnEnableState"] = function(name, character)
		if name == "TomTom" then
			return 2
		end
		return enableState and enableState(name, character)
	end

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
	assert(ns and ns.db.tomtomArrow == false, "tomtomArrow defaults off")
	-- These scenarios check which arrow leads, not the frame budget: pin it, so the walk's slices do not depend on
	-- how busy the machine is (tests/mesh_budget_spec.lua and the benches hold the allowance itself).
	ns.Mesh.budget, ns.Mesh.most = 24, 24

	local tomtom = FakeTomTom.NewInSim(sim, nil, crazy, modern)
	function tomtom.ShowHideCrazyArrow()
		crazy:Show()
		crazy:SetAlpha(0.7)
		crazy:EnableMouse(true)
	end
	sim.G.TomTom = tomtom
	tomtomLoaded = true
	sim:event("ADDON_LOADED", "TomTom")
	tomtom:Enable()
	sim:advance(0.1)

	local foreign = tomtom:Way(1429, 90, 90, "Foreign pin")
	ns.SetOption("tomtomFollow", true)
	ns.SetOption("tomtomArrow", true)

	local start = { map = 0, x = 100, y = 100 }
	local bend = { map = 0, x = 250, y = 250 }
	local goal = { map = 0, x = 500, y = 400, routeTitle = "Goldshire" }
	ns.JourneyGuide.Start()
	ns.JourneyGuide.To(goal, { start, bend, goal }, goal)

	local first = tomtom.Arrow()
	assert(type(first) == "table" and first ~= foreign, "TomTom arrow points at our bend waypoint")
	assert(math.abs(first[2] - 0.25) < 1e-6 and math.abs(first[3] - 0.25) < 1e-6, "bend coordinates match")
	assert(nativeWaypoint == nil and not superTracked, "native navigation marker stays hidden")
	assert(crazy.alpha == 0.7, "TomTom arrow stays visible")

	player.worldY, player.worldX = bend.x, bend.y
	ns.AdvanceGuide()
	local second = tomtom.Arrow()
	assert(second ~= first and not tomtom:IsValidWaypoint(first), "advancing replaces the old bend waypoint")
	assert(math.abs(second[2] - 0.5) < 1e-6 and math.abs(second[3] - 0.4) < 1e-6, "goal coordinates match")

	-- The native context menu's Remove waypoint action calls ClearCrazyArrowPoint(true).
	assert(crazy.mouse, "TomTom can receive the right-click")
	sim:input(function()
		tomtom:ClearCrazyArrowPoint(true)
		tomtom:ArrowUpdate()
	end)
	sim:advance(0.1)
	assert(not tomtom:IsValidWaypoint(second), "the menu removes the selected waypoint")
	assert(tomtom.Arrow() == nil, "the driver does not immediately put the removed target back")

	local nextGoal = { map = 0, x = 600, y = 500, routeTitle = "Northshire" }
	ns.JourneyGuide.To(nextGoal, { bend, nextGoal }, nextGoal)
	local nextUid = tomtom.Arrow()
	assert(nextUid and nextUid ~= second, "the next target can use TomTom again")

	-- A far walk drawn rough between the long-range layer's entrances (Routing/MeshPath.lua): TomTom's arrow follows
	-- the rough line and moves to the refined walk's next turn when it lands.
	local function at(uid, x, y)
		return uid and math.abs(uid[2] - x) < 1e-6 and math.abs(uid[3] - y) < 1e-6
	end
	local turn = { map = 0, x = 400, y = 250 }
	local rough =
		{ bend, turn, { map = 0, x = 500, y = 400, rough = { 1, 2 } }, { map = 0, x = 600, y = 500, rough = { 2 } } }
	ns.JourneyGuide.Retarget()
	ns.JourneyGuide.To(nextGoal, rough, nextGoal)
	assert(at(tomtom.Arrow(), 0.4, 0.25), "TomTom leads along the walked start")
	player.worldY, player.worldX = turn.x, turn.y
	ns.AdvanceGuide()
	local onRough = tomtom.Arrow()
	assert(at(onRough, 0.5, 0.4), "TomTom leads on along the rough stretch")
	ns.JourneyGuide.Retarget()
	ns.JourneyGuide.To(nextGoal, { bend, turn, { map = 0, x = 500, y = 300 }, { map = 0, x = 600, y = 500 } }, nextGoal)
	nextUid = tomtom.Arrow()
	assert(at(nextUid, 0.5, 0.3), "TomTom takes the refined walk's next turn")
	assert(not tomtom:IsValidWaypoint(onRough), "the rough stretch's waypoint is replaced")

	ns.JourneyGuide.Stop("cleared")
	assert(not tomtom:IsValidWaypoint(nextUid), "stopping removes our driven waypoint")

	assert(tomtom:IsValidWaypoint(foreign), "stopping never removes a foreign waypoint")

	-- Follow mode leaves the actual TomTom arrow in charge when our own arrow is turned off.
	ns.SetOption("tomtomArrow", false)
	ns.SetOption("arrow", false)
	tomtom:SetCrazyArrow(foreign, 15, foreign.title)
	assert(crazy.mouse and sim.G.ShortestPathForever.API.CurrentStop("TomTom") == 1)
	sim:input(function()
		tomtom:ClearCrazyArrowPoint(true)
		tomtom:ArrowUpdate()
	end)
	sim:advance(0.1)
	assert(not tomtom:IsValidWaypoint(foreign), "TomTom removes a followed waypoint from its native menu")
	assert(not sim.G.ShortestPathForever.API.CurrentStop("TomTom"), "the removed waypoint ends its journey")
	sim:expectNoErrors(ADDON)
end

for _, modern in ipairs({ false, true }) do
	scenario("TomTom arrow option with " .. (modern and "immediate" or "deferred") .. " arrow removal", {
		addons = addons,
	}, function(sim)
		CheckTomTomArrow(sim, modern)
	end)
end
