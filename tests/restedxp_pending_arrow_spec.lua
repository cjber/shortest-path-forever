-- RestedXP invalidates the waypoint its arrow still holds before it publishes the next one: UpdateGotoSteps marks a
-- reached waypoint skipped and UpdateMap() only schedules the map rebuild, whose completion replaces the arrow data
-- through UpdateArrowData. Our hook read the stale element in that window and cancelled the journey, so a route from a
-- looping step disappeared until the rebuild (#1520). The journey must hold through the window, retarget on the
-- publication, and end when a completed rebuild has nothing left to publish.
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
local frame = { texture = Region(), text = Region(), mouse = true }
function frame:IsMouseEnabled()
	return self.mouse
end
function frame:EnableMouse(value)
	self.mouse = value
end

-- A fixed looping step with the two arrow waypoints its route covers, as the pumpkin loop's step 32 has.
local step = { active = true, index = 32, title = "Pumpkin loop" }
local first = { zone = 1, x = 60, y = 50, title = "Pumpkin patch", arrow = true, step = step }
local second = { zone = 1, x = 66, y = 50, title = "Pumpkin scarecrow", arrow = true, step = step }
step.elements = { first, second }
local rxp
-- RestedXP's native step update: a waypoint the player has reached is marked skipped and the map rebuild is
-- scheduled in the same call, without publishing the next waypoint.
local reached
rxp = {
	ResetArrowPosition = function() end,
	arrowFrame = frame,
	settings = { profile = { showEnabled = true } },
	currentGuide = {},
	UpdateGotoSteps = function()
		if reached then
			reached.skip = true
			reached = nil
			rxp.UpdateMap()
		end
	end,
	-- The installed guide's map.lua: UpdateMap() without resetPins only schedules the rebuild, and the rebuild that
	-- CycleThree runs replaces the arrow data through UpdateArrowData.
	UpdateMap = function(resetPins)
		if not resetPins then
			rxp.updateMap = true
			return
		end
		rxp.updateMap = false
		for _, element in ipairs(rxp.activeWaypoints) do
			if element.step and element.step.active and element.arrow and not element.skip and not element.hidden then
				frame.element = element
				return
			end
		end
		-- Nothing is publishable: the arrow hides, still holding the waypoint it last led to.
	end,
}
env.RXP = rxp
env.RXPGuides = {}
rxp.activeWaypoints = { first, second }
frame.element = first
watcher:OnEvent("ADDON_LOADED", "RXPGuides")
driver.path.settle()
assert(API.CurrentStop("RestedXP") == 1, "the arrow's waypoint starts the journey")
local firstGoal = assert(ns.JourneyGoal(), "the journey has a goal")
assert(firstGoal.label == "Pumpkin patch", "the first waypoint is the journey target")

-- The player reaches the waypoint: RestedXP marks it skipped and only schedules the rebuild, so its arrow data still
-- holds that waypoint.
reached = first
rxp.UpdateGotoSteps()
assert(rxp.updateMap == true, "RestedXP scheduled its map rebuild")
assert(frame.element == first, "the guide still holds the replaced waypoint")
assert(API.CurrentStop("RestedXP") == 1, "the journey holds while the guide's arrow data is stale")
assert(ns.JourneyGoal() == firstGoal, "the held journey still leads to the waypoint the arrow held")

-- Another update inside the same window, such as combat ending, holds the journey as well.
ns.RefreshRestedXP()
driver.path.settle()
assert(API.CurrentStop("RestedXP") == 1, "an update inside the window keeps the journey")

-- The rebuild publishes the step's next waypoint: the journey retargets instead of stopping.
rxp.UpdateMap(true)
driver.path.settle()
assert(rxp.updateMap == false, "the rebuild completed")
assert(frame.element == second, "the arrow data leads to the next waypoint")
local secondGoal = assert(ns.JourneyGoal(), "the journey still has a goal")
assert(
	secondGoal ~= firstGoal and secondGoal.label == "Pumpkin scarecrow",
	"the held journey moved to the published waypoint"
)
assert(API.CurrentStop("RestedXP") == 1, "the journey continues on the published waypoint")

-- The last waypoint is reached too: the rebuild finds nothing to publish, so the journey ends once it has completed.
reached = second
rxp.UpdateGotoSteps()
assert(API.CurrentStop("RestedXP") == 1, "the last waypoint's window holds the journey as well")
rxp.UpdateMap(true)
driver.path.settle()
assert(frame.element == second, "the guide leaves its last waypoint in place when the arrow hides")
assert(not API.CurrentStop("RestedXP"), "the completed rebuild ends the journey whose waypoint is finished")

-- A guide that invalidates its arrow without scheduling a rebuild, as older releases do, still ends the journey at
-- once rather than holding a finished waypoint.
first.skip, second.skip = false, false
frame.element = first
rxp.UpdateGotoSteps()
driver.path.settle()
assert(API.CurrentStop("RestedXP") == 1, "the waypoint guides again")
rxp.updateMap = nil
first.skip = true
ns.RefreshRestedXP()
assert(not API.CurrentStop("RestedXP"), "an invalidation with no rebuild scheduled ends the journey at once")
print("restedxp pending arrow: ok")
