local BootArrow = assert(loadfile("tests/tomtom_arrow_driver.lua"))()

for _, installed in ipairs({ false, true }) do
	local c = BootArrow({ installed = installed, tomtomArrow = installed })
	local d, ns = c.driver, c.ns
	ns.db.guideStops = true
	for _, file in ipairs({ "NearbyGroups", "NearbyRoles", "NearbyRank", "Nearby" }) do
		d.load("UI/" .. file .. ".lua")
	end
	local first = { map = 1, x = 0.55, y = 0.55, name = "First banker" }
	local second = { map = 1, x = 0.65, y = 0.65, name = "Second banker" }
	local function selectRow(place)
		assert(ns.NearbyServices.Navigate("bank", place), "the service row starts a route")
		d.path.settle()
		assert(ns.IsJourneyGuided(), "the service route has guidance")
		assert(ns.ArrowLeads(), "the service route has a direction arrow")
		if installed then
			assert(ns.TomTomArrowActive(), "TomTom leads to the service")
		end
	end

	selectRow(first)
	selectRow(second)
	ns.ToggleJourneyGuide()
	assert(not ns.IsJourneyGuided(), "the tracker stopped guidance")
	assert(not ns.ArrowLeads(), "stopping guidance hides the arrow")
	selectRow(second)
	ns.ToggleJourneyGuide()
	local pausedGoal = ns.JourneyGoal()
	c.env.InCombatLockdown = function()
		return true
	end
	d.fire("PLAYER_REGEN_DISABLED")
	assert(ns.NearbyServices.Navigate("bank", second), "the paused service is accepted in combat")
	c.env.InCombatLockdown = function()
		return false
	end
	d.fire("PLAYER_REGEN_ENABLED")
	d.path.settle()
	d.update(0)
	assert(ns.JourneyGoal() == pausedGoal, "reselecting in combat reuses the paused journey")
	assert(ns.IsJourneyGuided(), "reselecting the service in combat restores guidance")
	assert(ns.ArrowLeads(), "the service arrow leads after combat")
	if installed then
		assert(ns.TomTomArrowActive(), "TomTom leads to the service after combat")
	end
end
