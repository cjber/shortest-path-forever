local function setup(reason, hold)
	local d = assert(loadfile("tests/journey_driver.lua"))()
	local ns, walking = d.ns, d.path
	ns.ItineraryChanged = function() end
	local destination = { map = 1, x = 1000, y = 0, hold = hold, radius = hold and 40 or nil }
	local drawn
	ns.PointGuideArrow = function(points, _, _, _, direct)
		drawn = direct and points and points[1] or nil
	end
	local function fail()
		for _, batch in ipairs(walking.waiting(walking.batches)) do
			walking.costs(batch, false, reason)
		end
		walking.settle()
	end
	walking.auto = false
	ns.StartJourney(destination)
	fail()
	return d, ns, walking, destination, function()
		return drawn
	end, fail
end

local function move(d, x)
	d.move({ map = 1, x = x, y = 0 })
end

local cases = {
	["flying over a stop without a walking route"] = function()
		for _, held in ipairs({ false, true }) do
			local d, ns, _, goal, drawn = setup("unreachable", held)
			local flying = true
			d.env.UnitOnTaxi = function()
				return flying
			end
			move(d, goal.x)
			d.update(0.2)
			assert(drawn() == goal and not ns.JourneyGuide.Paused(), "the bearing survives a flyover")
			flying = false
			d.update(0.2)
			assert(not drawn() and ns.HasJourney() == held, "after landing the stop arrives or holds")
		end
	end,
	["a quest the player tracks keeps native navigation"] = function()
		local d, ns, paths = setup("unreachable")
		paths.auto = true
		d.update(3.2)
		assert(ns.JourneyPlan(), "a route is found")
		d.env.C_SuperTrack.SetSuperTrackedQuestID(101)
		d.update(0.2)
		assert(ns.JourneyGuide.Yielded(), "the guide yields to the quest")
		assert(ns.JourneyBearing.Failed(ns.JourneyGoal()), "the route is lost again")
		assert(ns.JourneyGuide.Yielded(), "the bearing leaves the quest tracked")
	end,
	["ordinary failures"] = function()
		for _, reason in ipairs({ "offmesh", "outside", "unreachable", "error" }) do
			local _, ns, _, goal, drawn = setup(reason)
			assert(select(3, ns.JourneyStatus()) == reason, "forced endpoint failure: " .. reason)
			assert(drawn() == (reason ~= "error" and goal or nil), "bearing eligibility: " .. reason)
		end
		local d, ns, paths, _, drawn = setup("unreachable")
		ns.JourneySearch.JobFailed()
		local before = #paths.batches
		d.update(3.1)
		assert(not drawn() and #paths.batches == before, "internal failure clears the bearing and its retry")
	end,
	["timed retry before movement"] = function()
		local d, ns, paths, goal, drawn, fail = setup("unreachable")
		assert(drawn() == goal and not ns.JourneyPlan() and not d.shown())
		local before = #paths.batches
		move(d, 20)
		d.update(0.1)
		assert(#paths.batches == before, "early movement must wait for the timed retry")
		d.update(2.8)
		assert(#paths.batches == before, "the timed retry is still pending at 2.9 seconds")
		d.update(0.11)
		assert(#paths.batches == before + 2, "both endpoints are retried after three seconds")
		fail()
		assert(drawn() == goal)
		move(d, 20 + ns.db.offPathTolerance - 1)
		d.update(0.2)
		assert(#paths.batches == before + 2, "movement within tolerance leaves the bearing alone")
		move(d, 20 + ns.db.offPathTolerance + 1)
		d.update(0.2)
		assert(#paths.batches == before + 2, "moving on waits out the retry delay since the last search")
		paths.auto = true
		d.update(3)
		assert(#paths.batches == before + 4 and ns.JourneyPlan() and not drawn(), "a later route replaces the bearing")
	end,
	["one poll refresh at expiry"] = function()
		local d, ns, paths, _, _, fail = setup("unreachable")
		d.update(2.9)
		local before = #paths.batches
		move(d, 20)
		ns.TravelPolicyChanged()
		d.update(0.2)
		assert(#paths.batches == before + 1, "only the policy refresh submits endpoint work at expiry")
		fail()
		d.update(0.2)
		assert(#paths.batches == before + 1, "the policy refresh consumed the timed attempt")
	end,
	["held stop entered in combat"] = function()
		local d, ns, _, goal, drawn = setup("unreachable", true)
		d.env.InCombatLockdown = function()
			return true
		end
		move(d, goal.x)
		d.fire("PLAYER_REGEN_DISABLED")
		d.update(0.2)
		assert(not drawn() and ns.JourneyGuide.Paused(), "combat entry pauses the held stop")
		move(d, goal.x - 60)
		d.env.InCombatLockdown = function()
			return false
		end
		d.fire("PLAYER_REGEN_ENABLED")
		d.update(0.2)
		assert(drawn() == goal and not ns.JourneyGuide.Paused(), "leaving the area restores the bearing")
		move(d, goal.x)
		d.update(0.2)
		ns.ToggleJourneyGuide()
		move(d, goal.x - 60)
		d.update(0.2)
		assert(not drawn() and not ns.JourneyGuide.Active(), "leaving an area respects guidance being disabled")
	end,
	["suspension clears bearing"] = function()
		local _, ns, _, _, drawn = setup("unreachable")
		ns.SuspendJourney()
		assert(not drawn(), "suspension clears the living goal's arrow without a corpse position")
		assert(not ns.JourneyGuide.Active(), "suspension stops guidance")
		ns.ResumeJourney()
		assert(ns.JourneyGuide.Active(), "resuming remembers that guidance was enabled")
	end,
	["combat defers timer"] = function()
		local d, _, paths = setup("unreachable")
		local before = #paths.batches
		d.env.InCombatLockdown = function()
			return true
		end
		d.fire("PLAYER_REGEN_DISABLED")
		d.update(3.1)
		assert(#paths.batches == before, "timer expiry never searches in combat")
		d.env.InCombatLockdown = function()
			return false
		end
		d.fire("PLAYER_REGEN_ENABLED")
		d.update(0.2)
		assert(#paths.batches == before + 2, "the first safe tick consumes the due retry")
	end,
	["old timers expire harmlessly"] = function()
		for _, action in ipairs({ "end", "retarget", "restart" }) do
			local d, ns, paths, goal, drawn, fail = setup("unreachable")
			d.update(1)
			if action == "end" then
				ns.ClearJourney()
			elseif action == "retarget" then
				ns.RetargetJourney({ map = 1, x = 2000, y = 0 })
			else
				ns.StartJourney(goal)
			end
			fail()
			local before = #paths.batches
			d.update(2.1)
			assert(#paths.batches == before, "the old timer must not retry after " .. action)
			d.update(1)
			assert(
				#paths.batches == before + (action == "end" and 0 or 2),
				"only the new timer can retry after " .. action
			)
			assert((drawn() ~= nil) == (action ~= "end"))
		end
	end,
}
local failures = {}
for name, run in pairs(cases) do
	local ok, message = pcall(run)
	if not ok then
		failures[#failures + 1] = name .. ": " .. tostring(message)
	end
end
assert(#failures == 0, table.concat(failures, "\n"))
print("journey_bearing_spec: fallback, retry and lifecycle cases passed")
