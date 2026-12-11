-- RestedXP's "Hide waypoint arrow" option keeps its arrow frame hidden while UpdateArrowData still sets its element.
-- With the frame hidden, UpdateGotoSteps' loop reset un-skips every reached waypoint of a looping step on each update,
-- so the arrow keeps flipping back to the first waypoint and the journey changed destination with it (#1520). While
-- the frame is hidden, the journey must keep the loop's own order; a shown frame still follows the arrow's element.
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns, env = driver.ns, driver.env
driver.load("UI/Looks.lua")
driver.load("Core/APIInput.lua")
driver.load("Core/APIStops.lua")
driver.load("Core/API.lua")
driver.load("Journey/Itinerary.lua")
local API = env.ShortestPathForever.API
env.C_QuestLog = { GetTitleForQuestID = function() end }
env.hooksecurefunc = function(object, method, callback)
	local original = object[method]
	object[method] = function(...)
		original(...)
		callback(...)
	end
end
local watcher
local create = env.CreateFrame
env.CreateFrame = function(...)
	watcher = create(...)
	return watcher
end
ns.db.restedxp = true
driver.load("Core/RestedXP.lua")

local plans = 0
local navigate = API.NavigateRoute
API.NavigateRoute = function(...)
	plans = plans + 1
	return navigate(...)
end

local function Region()
	local region = { shown = true }
	function region:IsShown()
		return self.shown
	end
	function region:SetShown(value)
		self.shown = value
	end
	function region:Hide()
		self.shown = false
	end
	return region
end
-- The guide's arrow frame as "Hide waypoint arrow" leaves it: hidden, with its element still set.
local frame = { texture = Region(), text = Region(), mouse = true, shown = false }
function frame:IsShown()
	return self.shown
end
function frame:IsMouseEnabled()
	return self.mouse
end
function frame:EnableMouse(value)
	self.mouse = value
end

-- A looping step with the three arrow waypoints its route covers, as the pumpkin loop's step 32 has.
local step = { active = true, index = 32, title = "Pumpkin loop", loop = true }
local first = { zone = 1, x = 60, y = 50, title = "Pumpkin patch", arrow = true, step = step }
local second = { zone = 1, x = 66, y = 50, title = "Pumpkin scarecrow", arrow = true, step = step }
local third = { zone = 1, x = 72, y = 50, title = "Pumpkin cart", arrow = true, step = step }
step.elements = { first, second, third }
local rxp
rxp = {
	ResetArrowPosition = function() end,
	arrowFrame = frame,
	settings = { profile = { showEnabled = true } },
	currentGuide = {},
	-- The map rebuild publishes the first arrow waypoint that is not skipped, as UpdateArrowData does.
	UpdateMap = function()
		for _, element in ipairs(step.elements) do
			if element.arrow and not element.skip and not element.hidden then
				frame.element = element
				return
			end
		end
	end,
	-- With the frame hidden its loop reset un-skips every reached waypoint and the rebuild publishes the first one,
	-- then the radius check marks the waypoint the player stands in and the arrow moves to the next, so the
	-- published element flips while the player stands still.
	UpdateGotoSteps = function()
		if frame:IsShown() then
			return
		end
		for _, element in ipairs(step.elements) do
			if element.skip then
				element.skip = false
				rxp.UpdateMap()
			end
		end
		local x, y = env.UnitPosition()
		for _, element in ipairs(step.elements) do
			if element.x == x and element.y == y then
				element.skip = true
				rxp.UpdateMap()
			end
		end
	end,
}
env.RXP = rxp
env.RXPGuides = {}
rxp.activeWaypoints = { first, second, third }
frame.element = first
driver.move({ map = 1, x = 60, y = 50, z = 0 })
watcher:OnEvent("ADDON_LOADED", "RXPGuides")
driver.path.settle()
assert(plans == 1, "the arrow's first waypoint starts the journey")
assert(ns.JourneyGoal().label == "Pumpkin patch", "the journey starts at the first waypoint")

-- Standing still at A, the hidden arrow flip must not move the journey off the next waypoint or replan it.
rxp.UpdateGotoSteps()
driver.path.settle()
assert(ns.JourneyGoal().label == "Pumpkin scarecrow", "the reached waypoint hands the journey to the next one")
plans = 0
for _ = 1, 10 do
	rxp.UpdateGotoSteps()
	driver.path.settle()
	assert(ns.JourneyGoal().label == "Pumpkin scarecrow", "standing still keeps the one destination")
end
assert(plans == 0, "standing still does not replan the journey")

-- Walking to B then C advances the loop in order and restarts it once every waypoint was reached.
driver.move({ map = 1, x = 66, y = 50, z = 0 })
rxp.UpdateGotoSteps()
driver.path.settle()
assert(ns.JourneyGoal().label == "Pumpkin cart", "walking to the second waypoint advances to the third")
driver.move({ map = 1, x = 72, y = 50, z = 0 })
rxp.UpdateGotoSteps()
driver.path.settle()
assert(ns.JourneyGoal().label == "Pumpkin patch", "walking to the third waypoint restarts the loop at the first")

-- A shown frame follows the arrow's published element exactly as before.
first.skip, second.skip, third.skip = false, false, false
frame.shown = true
frame.element = second
rxp.UpdateGotoSteps()
driver.path.settle()
assert(ns.JourneyGoal().label == "Pumpkin scarecrow", "a shown arrow's element leads the journey")
frame.element = first
rxp.UpdateGotoSteps()
driver.path.settle()
assert(ns.JourneyGoal().label == "Pumpkin patch", "a shown arrow retargets with its element")

-- A finished step goes inactive before the guide's rebuild publishes the next one: the journey holds through that
-- pending rebuild, and ends only once the rebuild has completed with nothing to publish.
local finishedStep = { active = false, index = 33, title = "Finished step" }
local finished = { zone = 1, x = 80, y = 50, title = "Finished", arrow = true, step = finishedStep }
finishedStep.elements = { finished }
frame.element = finished
rxp.updateMap = true
rxp.UpdateGotoSteps()
driver.path.settle()
assert(API.CurrentStop("RestedXP") == 1, "an inactive step holds while the guide's rebuild is pending")
rxp.updateMap = false
rxp.UpdateGotoSteps()
driver.path.settle()
assert(not API.CurrentStop("RestedXP"), "an inactive step clears once no rebuild is pending")
print("restedxp hidden arrow: ok")
