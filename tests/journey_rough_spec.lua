do
	local test = assert(loadfile("tests/journey_driver.lua"))()
	local journey, path = test.ns, test.path
	path.auto = false
	local stop = { map = 1, x = 100, y = 0, faction = "Alliance", name = "Middle" }
	journey.TaxiNodes = { stop }
	test.begin({ map = 1, x = 0, y = 0, z = 0 }, { map = 1, x = 1000, y = 0 })
	path.runAll()
	-- The proof asks for the direct walk to the goal rather than splitting it through the snapped stop.
	local start = path.batches[1]
	local asked
	for i, adding in pairs(start.adding or {}) do
		if adding and math.abs(start.targets[i].x - 1000) < 1e-6 then
			asked = start.targets[i]
		end
	end
	assert(asked, "the forward walk is measured, not split through an estimate")
end

do
	local test = assert(loadfile("tests/journey_driver.lua"))()
	local journey, path = test.ns, test.path
	path.auto = false
	test.begin({ map = 1, x = 0, y = 0, z = 0 }, { map = 1, x = 1000, y = 0 })
	local rough = test.shown()
	assert(rough and rough.rough and not select(3, journey.JourneyInfo()), "a rough route is drawn, never followed")
	for _, leg in ipairs(rough.legs) do
		assert(leg.mode ~= "walk" or leg.measured or leg.walkPlaceholder, "its unmeasured walks are drawn as hints")
	end
	test.env.UnitOnTaxi = function()
		return true
	end
	for _, batch in ipairs(path.batches) do
		path.costs(batch, false)
	end
	for _, find in ipairs(path.waiting(path.finds)) do
		path.finish(find, { find.from, find.to }, 1000)
	end
	assert(not journey.JourneyStatus(), "taxi fixture finishes the proof")
	local followed = select(3, journey.JourneyInfo())
	assert(
		not (followed and followed.rough) and not (test.shown() and test.shown().rough),
		"boarding a taxi cannot settle on a rough route"
	)
end

do
	local test = assert(loadfile("tests/journey_driver.lua"))()
	local journey, path = test.ns, test.path
	path.auto = false
	journey.TaxiNodes = { { map = 1, x = 50, y = 0, faction = "Alliance", name = "Middle" } }
	path.bound = function(_, from, to)
		return math.abs(from.x - to.x) > 75 and 25 or 0
	end
	local arrived = false
	journey.JourneyChanged = function(_, reason)
		arrived = arrived or reason == "arrived"
	end
	test.begin({ map = 1, x = 0, y = 0, z = 0 }, { map = 1, x = 100, y = 0 })
	assert(
		not arrived and journey.JourneyStatus(),
		"a rough route with no legs must wait for proof instead of arriving"
	)
	local shown = test.shown()
	assert(not shown or shown.rough, "a rough route is never followed")
	path.auto = true
	path.settle()
	assert(test.shown() and not journey.JourneyStatus(), "proof publishes the real walk")
end
