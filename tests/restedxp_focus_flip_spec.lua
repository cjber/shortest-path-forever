-- RestedXP selects the quests of its own step as the guide advances. With route-to-focused-quest on, those selections
-- used to read as the player choosing a destination, so the journey moved between the step's quests (and away from a
-- map pin the player had placed) while the step stayed the same (#1520). A quest that is not the guide's own still
-- routes.
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns, env = driver.ns, driver.env
driver.load("UI/Looks.lua")
driver.load("Core/APIInput.lua")
driver.load("Core/APIStops.lua")
driver.load("Core/API.lua")
driver.load("Journey/Itinerary.lua")
local API = env.ShortestPathForever.API

env.GetQuestUiMapID = function()
	return 1
end
env.C_QuestLog = {
	GetTitleForQuestID = function(questID)
		return "Quest " .. questID
	end,
	GetQuestsOnMap = function()
		return {}
	end,
	GetNextWaypoint = function()
		return 1, 0.5, 0.5
	end,
	IsComplete = function()
		return false
	end,
}
-- Each quest has its own spot, so a journey to a different quest is a different destination.
ns.Planner.QuestDestination = function(questID)
	local x = questID == 777 and 0.9 or questID == 778 and 0.1 or 0.7
	return { uiMapID = 1, x = x, y = 0.5, label = "Quest " .. questID }
end

local combat = false
env.InCombatLockdown = function()
	return combat
end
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
ns.db.focusedQuest = true
ns.db.mapPinRoutes = true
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
-- One step with an arrow destination of its own and two quests, as a leveling step accepts, kills and turns in.
local step = { active = true, index = 1 }
local arrow = { zone = 1, x = 60, y = 50, title = "Step destination", arrow = true, step = step }
local firstQuest = { tag = "accept", questId = 777, step = step }
local secondQuest = { tag = "complete", questId = 778, step = step }
step.elements = { arrow, firstQuest, secondQuest }
local rxp = {
	ResetArrowPosition = function() end,
	arrowFrame = frame,
	settings = { profile = { showEnabled = true } },
	currentGuide = {},
	UpdateMap = function() end,
	UpdateGotoSteps = function() end,
}
env.RXP = rxp
env.RXPGuides = {}
frame.element = arrow
rxp.activeWaypoints = { arrow }
rxp.RXPFrame = { activeSteps = { step } }
watcher:OnEvent("ADDON_LOADED", "RXPGuides")
driver.path.settle()
assert(API.CurrentStop("RestedXP") == 1, "RestedXP's step starts a journey")

-- The player places a map pin: that is their own destination, and the guide's step focus must not replace it.
env.C_Map.SetUserWaypoint(env.UiMapPoint.CreateFromCoordinates(1, 0.3, 0.3))
driver.update(0)
local pinGoal = ns.JourneyGoal()
assert(pinGoal and ns.JourneyOwner() == nil, "the player's map pin starts their journey")
for i = 1, 6 do
	local questID = i % 2 == 1 and 777 or 778
	env.C_SuperTrack.SetSuperTrackedQuestID(questID)
	driver.update(0)
	assert(
		ns.JourneyGoal() == pinGoal,
		"RestedXP's step focus keeps the player's destination (tick " .. i .. ", quest " .. questID .. ")"
	)
	assert(ns.JourneyOwner() == nil, "and the journey stays the player's")
end

-- The same focus changes must not start a journey of their own either: RestedXP's step destination leads.
env.C_Map.ClearUserWaypoint()
ns.ClearJourney()
ns.ReplanRestedXP()
driver.update(0)
local stepGoal = ns.JourneyGoal()
assert(stepGoal and API.CurrentStop("RestedXP") == 1, "RestedXP's step leads again")
for i = 1, 4 do
	local questID = i % 2 == 1 and 777 or 778
	env.C_SuperTrack.SetSuperTrackedQuestID(questID)
	driver.update(0)
	assert(ns.JourneyGoal() == stepGoal, "the guide's own step focus leaves its journey alone")
end

-- A quest that is not one of the guide step's quests is still the player's choice and routes.
env.C_Map.SetUserWaypoint(env.UiMapPoint.CreateFromCoordinates(1, 0.3, 0.3))
driver.update(0)
assert(ns.JourneyOwner() == nil, "the player's pin starts their journey again")
env.C_SuperTrack.SetSuperTrackedQuestID(999)
driver.update(0)
local chosen = ns.JourneyGoal()
assert(chosen and chosen.label == "Quest 999", "a quest outside the guide's step is the player's destination")

-- The guide's focus passing over that journey keeps the record that focus started it, so dropping the focus later
-- still ends it instead of leaving it stuck.
env.C_SuperTrack.SetSuperTrackedQuestID(777)
driver.update(0)
assert(ns.JourneyGoal() == chosen, "the guide's step focus keeps the chosen quest's journey")
env.C_SuperTrack.SetSuperTrackedQuestID(999)
driver.update(0)
assert(ns.JourneyGoal() == chosen, "focusing the same quest again keeps its journey")
env.C_SuperTrack.SetSuperTrackedQuestID(0)
driver.update(0)
assert(ns.JourneyGoal() == nil, "dropping the focus ends the journey it started")

print("restedxp focus flip: ok")
