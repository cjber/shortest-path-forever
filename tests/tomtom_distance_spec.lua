-- While Shortest Path drives TomTom's arrow, its distance line shows the remaining walk across bends (#1802).
local BootArrow = assert(loadfile("tests/tomtom_arrow_driver.lua"))()
local checks = 0

local function equal(actual, expected, label)
	checks = checks + 1
	assert(actual == expected, label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
end

local function distance(a, b)
	return math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2)
end

local function tailDistances(route)
	local tail = { [#route] = 0 }
	for i = #route - 1, 1, -1 do
		tail[i] = tail[i + 1] + distance(route[i], route[i + 1])
	end
	return tail
end

local function shownYards(text)
	return tonumber(tostring(text):match("^(%d+) yards away$"))
end

do
	local c = BootArrow({ tomtomArrow = true })
	local route = {
		{ map = 1, x = 100, y = 100 },
		{ map = 1, x = 600, y = 100 },
		{ map = 1, x = 600, y = 700 },
		{ map = 1, x = 200, y = 700 },
		{ map = 1, x = 200, y = 1200 },
	}
	local tail = tailDistances(route)
	c.driver.move(route[1])
	c.ns.db.arrowDirect = false
	-- UI/Tracker.lua owns this and the driver does not load it.
	c.ns.JourneyLeft = function() end
	c.ns.PointGuideArrow(route, function()
		return false
	end)
	equal(c.ns.TomTomArrowActive(), true, "TomTom's arrow is driven along the route")

	local seenWaypoints = {}
	local lastWaypoint, lastYards
	local function runArrow(elapsed)
		c.crazy:OnUpdate(elapsed)
		local target, _, index = c.ns.GuideState()
		assert(target and index, "the guide still has an active bend")
		local x, y, _, map = c.env.UnitPosition("player")
		assert(map == target.map, "the player and the bend share a map")
		local expected = math.floor(math.sqrt((target.x - x) ^ 2 + (target.y - y) ^ 2) + tail[index])
		local shown = shownYards(c.crazy.status.text)
		assert(shown, "TomTom's status line shows yards away: " .. tostring(c.crazy.status.text))
		equal(shown, expected, "the status line shows the remaining walk")
		if lastYards then
			assert(shown <= lastYards, "the shown yards never rise: " .. shown .. " after " .. lastYards)
		end
		lastYards = shown
		local waypoint = c.tomtom.Arrow()
		assert(type(waypoint) == "table", "TomTom's arrow holds a waypoint")
		if waypoint ~= lastWaypoint then
			seenWaypoints[waypoint] = true
			lastWaypoint = waypoint
		end
	end

	runArrow(0)
	for segment = 1, #route - 1 do
		local a, b = route[segment], route[segment + 1]
		local steps = math.floor(distance(a, b) / 10)
		for step = 1, steps do
			local t = step / steps
			c.driver.move({ map = a.map, x = a.x + (b.x - a.x) * t, y = a.y + (b.y - a.y) * t })
			runArrow(1 / 60)
		end
	end
	local seenCount = 0
	for _ in pairs(seenWaypoints) do
		seenCount = seenCount + 1
	end
	equal(seenCount, #route - 1, "the arrow's waypoint changes at each bend")

	-- A new second: the time left is worked out once in each.
	local clock = c.env.GetTime
	local later = 1
	c.env.GetTime = function()
		return clock() + later
	end
	local asked = 0
	c.ns.JourneyLeft = function()
		asked = asked + 1
		return "2:32"
	end
	c.crazy:OnUpdate(1.1)
	equal(c.crazy.tta.text, "2:32", "the arrival estimate shows the journey time left")
	for _ = 1, 60 do
		c.crazy:OnUpdate(0)
	end
	equal(asked, 1, "a second of frames works the time left out once")

	c.tomtom:HijackCrazyArrow(function() end)
	c.tomtom:ReleaseCrazyArrow()
	c.runTimers()
	c.crazy:OnUpdate(1.1)
	equal(c.ns.TomTomArrowActive(), true, "the arrow is driven again after another addon gives it back")
	equal(shownYards(c.crazy.status.text), lastYards, "and shows the remaining walk")
	equal(c.crazy.tta.text, "2:32", "with the journey time left")

	later = 2
	c.crazy.tta:SetText("TomTom estimate")
	c.ns.JourneyLeft = function()
		return nil
	end
	c.crazy:OnUpdate(0)
	equal(c.crazy.tta.text, "TomTom estimate", "without journey time left TomTom's estimate stays")

	local manual = c.tomtom:Way(1, 20, 20, "Player waypoint")
	c.crazy:OnUpdate(0)
	equal(c.tomtom.Arrow(), manual, "TomTom's arrow points at the player's waypoint")
	local manualDistance = c.tomtom:GetFormattedDistance(c.tomtom:GetDistanceToWaypoint(manual))
	equal(c.crazy.status.text, manualDistance, "a manual waypoint keeps TomTom's own distance")
end

do
	local c = BootArrow({ tomtomArrow = false })
	local route = {
		{ map = 1, x = 100, y = 100 },
		{ map = 1, x = 600, y = 100 },
		{ map = 1, x = 600, y = 700 },
	}
	c.driver.move(route[1])
	c.ns.PointGuideArrow(route, function()
		return false
	end)
	equal(c.ns.TomTomArrowActive(), false, "the driven arrow stays off")
	equal(c.tomtom.Arrow(), nil, "no waypoint is driven with the setting off")
	local manual = c.tomtom:Way(1, 20, 20, "Player waypoint")
	local manualDistance = c.tomtom:GetFormattedDistance(c.tomtom:GetDistanceToWaypoint(manual))
	c.crazy:OnUpdate(0)
	equal(c.tomtom.Arrow(), manual, "TomTom's arrow stays on the player's waypoint")
	equal(c.crazy.status.text, manualDistance, "with the setting off TomTom's own distance is untouched")
	c.ns.JourneyLeft = function()
		return "2:32"
	end
	c.crazy:OnUpdate(1.1)
	c.ns.JourneyLeft = nil
	equal(c.crazy.status.text, manualDistance, "and stays untouched every frame")
	assert(c.crazy.tta.text ~= "2:32", "with the setting off the arrival estimate is TomTom's")
end

-- Another addon borrows the arrow before Shortest Path loads: its text stays until it gives the arrow back.
do
	local c = BootArrow({ tomtomArrow = true, deferLogin = true })
	c.tomtom:HijackCrazyArrow(function() end)
	c.login()
	c.world()
	c.runTimers()
	c.ns.JourneyLeft = function()
		return "2:32"
	end
	local route = { { map = 1, x = 100, y = 100 }, { map = 1, x = 600, y = 100 }, { map = 1, x = 600, y = 700 } }
	c.driver.move(route[1])
	c.ns.PointGuideArrow(route, function()
		return false
	end)
	c.crazy:OnUpdate(0)
	assert(c.crazy.tta.text ~= "2:32", "a borrowed arrow keeps the borrower's text")
	c.tomtom:ReleaseCrazyArrow()
	c.runTimers()
	c.crazy:OnUpdate(0)
	equal(c.crazy.tta.text, "2:32", "a returned arrow shows the journey time left")
end

print("tomtom distance: ok, " .. checks .. " checks")
