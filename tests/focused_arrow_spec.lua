local BootArrow = assert(loadfile("tests/tomtom_arrow_driver.lua"))()
for _, installed in ipairs({ false, true }) do
	local c = BootArrow({ installed = installed, tomtomArrow = installed })
	local d, ns, env = c.driver, c.ns, c.env
	assert(env.TomTom and (not not ns.RealTomTom()) == installed, "the expected TomTom backend is loaded")

	ns.db.guideStops = true
	ns.db.focusedQuest = true
	env.GetQuestUiMapID = function()
		return 1
	end
	env.C_QuestLog = {
		GetNextWaypoint = function()
			return 1, 0.5, 0.5
		end,
		GetQuestsOnMap = function()
			return {}
		end,
		GetTitleForQuestID = function(id)
			return "Quest " .. id
		end,
		IsComplete = function()
			return false
		end,
	}
	ns.Planner.QuestDestination = function(id)
		return { uiMapID = 1, x = id == 101 and 0.55 or 0.6, y = 0.65, label = "Quest " .. id }
	end

	env.C_SuperTrack.SetSuperTrackedQuestID(101)
	d.update(0)
	assert(ns.JourneyGoal().questID == 101, "the first focus starts a journey")
	assert(ns.JourneyToTrackedQuest(), "the tracked quest binding starts a manual journey")
	d.path.settle()
	d.update(0)
	local waypoint, tracked = d.waypoint()
	if installed then
		assert(ns.TomTomArrowActive(), "TomTom guides the manual route")
	else
		assert(waypoint and tracked, "the manual route has placed and tracked its waypoint")
	end
	local _, _, _, _, oldGoal = ns.GuideState()
	assert(oldGoal and oldGoal.questID == 101, "the arrow guides to the first quest")

	env.C_SuperTrack.SetSuperTrackedQuestID(102)
	d.update(0)
	local _, _, _, _, goal = ns.GuideState()
	assert(goal and goal.questID == 102, "the arrow guides to the newly focused quest")
	assert(ns.ArrowLeads(), "the arrow leads to the new quest")
	assert(env.C_SuperTrack.GetSuperTrackedQuestID() == 102, "the new quest remains selected")
	if installed then
		assert(ns.TomTomArrowActive(), "TomTom leads to the new quest")
	end
end
