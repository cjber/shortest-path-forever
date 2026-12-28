local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns, env = driver.ns, driver.env
driver.load("UI/Looks.lua")
driver.load("Core/APIInput.lua")
driver.load("Core/APIStops.lua")
driver.load("Core/API.lua")
driver.load("Journey/Itinerary.lua")
local API = env.ShortestPathForever.API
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
-- OpenXP publishes a step snapshot rather than a change callback (2.0.9), so the addon follows it on a ticker.
local tick, cancels = nil, 0
env.C_Timer = {
	NewTicker = function(_, callback)
		tick = callback
		return {
			Cancel = function()
				cancels = cancels + 1
				tick = nil
			end,
		}
	end,
}
ns.db.openxp = true
-- The Resume guide actions are how a follower knows another guide owns a step; load its counterpart here.
ns.ResumeRestedXP = function()
	return false
end

-- Quest names the guide does not write into its code come from the client, as Shortest Path's own stops do.
env.C_QuestLog = {
	GetTitleForQuestID = function(questID)
		return questID == 783 and "A Threat Within" or questID == 784 and "The Next Danger" or nil
	end,
}

local step = {
	map = 1,
	x = 60,
	y = 50,
	title = "OpenXP target",
	quests = { { quest = 783, action = "accept" } },
	step = 1,
	guide = "Test/Guide",
}
local hidden, hiddenCalls = false, {}
env.OpenXP = {
	API = {
		version = 1,
		GetStep = function()
			return step
		end,
		SetArrowHidden = function(value)
			hidden = value
			hiddenCalls[#hiddenCalls + 1] = value
		end,
	},
}
-- The tracker's label for the step the guide plans, captured as the journey is handed its title, quests and any action
-- line.
local label, quests, tooltip
local planned = API.NavigateRoute
API.NavigateRoute = function(owner, stops)
	if owner == "OpenXP" then
		label = stops[1].title
		quests, tooltip = stops[1].questIDs, stops[1].tooltip
	end
	return planned(owner, stops)
end
driver.load("Core/OpenXP.lua")
assert(API.CurrentStop("OpenXP") == 1, "OpenXP's current step starts a journey")
assert(label == "OpenXP target", "the step's title names the journey: " .. tostring(label))
assert(quests and quests[1] == 783, "the step's quest reaches the stop")
assert(tooltip == "A Threat Within (pick up)", "a pick-up step says what to do: " .. tostring(tooltip))
assert(hidden and #hiddenCalls == 1, "OpenXP's arrow and its clicks step aside while ours draws")
assert(tick ~= nil, "the step is followed while OpenXP is installed")

-- A step with no title of its own is named by OpenXP, never by a blank line.
step.title, step.x = "", 59
tick()
assert(API.CurrentStop("OpenXP") == 1, "a step with no title is still guided")
assert(label == "OpenXP", "a missing title falls back to the guide's name")
step.title, step.x = "OpenXP target", 60
tick()

-- The guide advances: each new target replaces the journey, and nothing else replans it.
local navigations = 0
local navigate = API.NavigateRoute
API.NavigateRoute = function(...)
	navigations = navigations + 1
	return navigate(...)
end
navigations = 0
tick()
tick()
assert(navigations == 0, "an unchanged step plans nothing twice")

step = {
	map = 1,
	x = 60.03,
	y = 50.04,
	title = "OpenXP target",
	quests = { { quest = 783, action = "accept" } },
	step = 1,
}
tick()
assert(navigations == 0, "coordinates jittered inside the tolerance plan nothing")
step.step = 2
tick()
assert(navigations == 0, "a new step index at the same position plans nothing")

local trackerVersion = ns.journeyVersion
local relabels = 0
local refreshTracker = ns.RefreshTracker
ns.RefreshTracker = function()
	relabels = relabels + 1
end
step.title = "OpenXP renamed target"
tick()
assert(navigations == 0, "a renamed step at the same position plans nothing")
assert(relabels == 1 and ns.journeyVersion == trackerVersion, "the renamed step redraws the tracker, not a journey")
ns.RefreshTracker = refreshTracker

-- A step that moves on at the same place (a turn-in at the NPC just left) updates the running stop's quests without
-- replanning the route.
step = {
	map = 1,
	x = 60,
	y = 50,
	title = "Turn in the danger",
	quests = { { quest = 784, action = "turnin" } },
	step = 3,
}
tick()
assert(navigations == 0, "the same place plans no new route")
assert(
	ns.JourneyGoal().questIDs and ns.JourneyGoal().questIDs[1] == 784,
	"the same place now stands for the next quest"
)
assert(ns.JourneyGoal().details[1] == "The Next Danger (turn in)", "with its own action line")

step = {
	map = 1,
	x = 62,
	y = 48,
	title = "Next target",
	quests = {},
	step = 4,
}
tick()
assert(navigations == 1 and API.CurrentStop("OpenXP") == 1, "a target that moves plans once")

-- Combat waits: no step is read and the current journey stays until combat ends.
step = {
	map = 1,
	x = 64,
	y = 46,
	title = "Combat target",
	quests = {},
	step = 5,
}
combat = true
tick()
assert(navigations == 1, "combat defers planning")
assert(API.CurrentStop("OpenXP") == 1, "the current journey stays through combat")
assert(hidden, "the current journey keeps the guide arrow down")
combat = false
watcher:OnEvent("PLAYER_REGEN_ENABLED")
driver.path.settle()
assert(navigations == 2 and API.CurrentStop("OpenXP") == 1, "combat end uses the latest step")
assert(hidden, "the step's journey takes the guide arrow down again")

-- A step that moves during combat is picked up once when combat ends, not read on every tick.
step = { map = 1, x = 66, y = 44, title = "Moved target", quests = {}, step = 6 }
combat = true
tick()
assert(navigations == 2 and API.CurrentStop("OpenXP") == 1, "a target change during combat waits")
step = { map = 1, x = 68, y = 42, title = "Latest target", quests = {}, step = 7 }
tick()
assert(navigations == 2, "later combat ticks plan nothing")
combat = false
watcher:OnEvent("PLAYER_REGEN_ENABLED")
driver.path.settle()
assert(navigations == 3 and API.CurrentStop("OpenXP") == 1, "ending combat plans the latest step")

-- A manual destination survives the guide advancing; *Resume guide* hands the step back.
local manual = { map = 1, x = 300, y = 200, title = "Player destination" }
ns.StartJourney(manual)
driver.path.settle()
tick()
assert(ns.JourneyGoal() == manual, "an unchanged step leaves the player's journey alone")
assert(not hidden, "the player's journey restores the guide arrow")
step = { map = 1, x = 72, y = 38, title = "Still manual", quests = {}, step = 8 }
tick()
assert(ns.JourneyGoal() == manual, "a new step never replaces a manual destination")
assert(not hidden, "the guide arrow stays available under a manual destination")
assert(ns.ResumeOpenXP(), "explicit resume returns control to the guide")
driver.path.settle()
assert(API.CurrentStop("OpenXP") == 1, "the resumed guide owns the journey")
assert(hidden, "and the guide arrow steps aside again")

-- RestedXP's step leads when both guides are installed: OpenXP neither fights it nor draws its arrow.
assert(API.NavigateRoute("RestedXP", { { map = 1, x = 0.4, y = 0.4, title = "RestedXP step" } }))
step = { map = 1, x = 80, y = 20, title = "OpenXP later", quests = {}, step = 9 }
tick()
assert(API.CurrentStop("RestedXP") == 1, "OpenXP leaves RestedXP's journey alone")
assert(hidden, "our arrow leads, so OpenXP's steps aside too")
ns.db.arrow = false
tick()
assert(not hidden and #hiddenCalls >= 1, "with our arrow off, OpenXP's arrow returns while RestedXP leads")
ns.db.arrow = true
API.Cancel("RestedXP")
tick()
assert(API.CurrentStop("OpenXP") == 1, "when RestedXP ends, OpenXP's current step takes over again")
assert(API.NavigateRoute("RestedXP", { { map = 1, x = 0.4, y = 0.4, title = "RestedXP step" } }))
tick()
assert(API.CurrentStop("RestedXP") == 1, "RestedXP leads again")
assert(ns.ResumeOpenXP(), "resume takes OpenXP back while another guide leads")
driver.path.settle()
tick()
assert(API.CurrentStop("OpenXP") == 1, "and the next tick keeps it")

-- An impossible target clears the journey and gives the guide arrow back.
step = { map = 1, x = 150, y = 50, title = "Outside the map", quests = {}, step = 10 }
tick()
assert(not API.CurrentStop("OpenXP") and not hidden, "a target outside the map clears its journey")
step = { map = 1, x = 70, y = 40, title = "Back on the map", quests = {}, step = 11 }
tick()
assert(API.CurrentStop("OpenXP") == 1 and hidden, "a valid step starts guidance again")

-- Turning the setting off cancels the journey, restores the arrow and stops the ticker.
local before = cancels
ns.db.openxp = false
assert(ns.ResumeOpenXP() == false, "resume reports when following is disabled")
ns.RefreshOpenXP()
assert(not API.CurrentStop("OpenXP") and not hidden, "disabling restores OpenXP's arrow")
assert(cancels == before + 1 and tick == nil, "disabling stops following the step")
ns.db.openxp = true
ns.RefreshOpenXP()
driver.path.settle()
assert(tick ~= nil and API.CurrentStop("OpenXP") == 1, "enabling follows the current step again")

-- Journeys off also stop the follower; turning them back on starts it again.
ns.db.journey = false
ns.RefreshOpenXP()
assert(not API.CurrentStop("OpenXP") and tick == nil, "journeys off stop following")
ns.db.journey = true
ns.RefreshOpenXP()
driver.path.settle()
assert(tick ~= nil and API.CurrentStop("OpenXP") == 1, "journeys on follow again")

-- The guide still publishes steps after a player clear. Only the latest one is submitted on leaving the dungeon.
local outside = env.GetInstanceInfo
env.GetInstanceInfo = function()
	return "Dungeon", "party", nil, nil, nil, nil, nil, 36
end
driver.fire("ZONE_CHANGED_NEW_AREA")
ns.PlayerClear()
local prior = navigations
step.x = 62
tick()
step.x = 63
tick()
tick()
assert(navigations == prior and not ns.HasJourney(), "held guide ticks make no navigation attempts")
env.GetInstanceInfo = outside
driver.fire("ZONE_CHANGED_NEW_AREA")
tick()
assert(navigations == prior + 1 and ns.JourneyGoal().submitted.x == 0.63, "exit plans the latest step once")

-- A missing or unloaded OpenXP leaves nothing behind: the journey clears and the ticker stops.
env.OpenXP = nil
tick()
assert(not API.CurrentStop("OpenXP"), "a guide with no API clears its journey")
assert(tick == nil, "an OpenXP that goes away stops its ticker")
ns.RefreshOpenXP()
assert(tick == nil, "no OpenXP means no ticker")
-- An OpenXP without the published API is not a guide to follow.
env.OpenXP = {}
ns.RefreshOpenXP()
assert(tick == nil and not API.CurrentStop("OpenXP"), "an OpenXP without an API is left alone")

-- OpenXP 2.1.1 publishes no OpenXP global at all: its files share a private namespace, and its only globals are
-- SavedVariables, named frames and slash commands. None of those carries its current step, so SPF leaves 2.1.1
-- alone: no journey, no arrow hold, no ticker, and nothing read or written in its tables and frames.
local openxpSaved, openxpFrame = { settings = { arrowShown = true } }, { shown = true }
local openxpSlash = function() end
env.OpenXPDB = openxpSaved
env.OpenXPCharDB = { currentGuide = "Test/Guide", guides = { ["Test/Guide"] = { step = 4 } } }
env.OpenXPArrow = openxpFrame
env.SLASH_OPENXP1 = "/oxp"
env.SlashCmdList.OPENXP = openxpSlash
env.OpenXP = nil
hidden, hiddenCalls = false, {}
ns.db.openxp = true
watcher:OnEvent("ADDON_LOADED", "OpenXP")
assert(tick == nil, "OpenXP 2.1.1's frames, saved variables and slash command are not an API")
assert(not API.CurrentStop("OpenXP"), "OpenXP 2.1.1 starts no journey")
assert(not hidden and #hiddenCalls == 0, "OpenXP 2.1.1's arrow is never touched")
assert(env.OpenXP == nil, "no OpenXP global is invented")
assert(
	openxpSaved.settings.arrowShown == true and openxpFrame.shown == true and env.SlashCmdList.OPENXP == openxpSlash,
	"OpenXP 2.1.1's tables, frames and slash command are untouched"
)
assert(not ns.ResumeOpenXP(), "resume reports that OpenXP 2.1.1 has no followable step")
ns.RefreshOpenXP()
assert(tick == nil and not API.CurrentStop("OpenXP"), "refreshing leaves OpenXP 2.1.1 unfollowed")

-- Neither OpenXP nor an API is present: still nothing followed and nothing claimed.
env.OpenXPDB, env.OpenXPCharDB, env.OpenXPArrow, env.SLASH_OPENXP1, env.SlashCmdList.OPENXP = nil, nil, nil, nil, nil
env.OpenXP = nil
hidden, hiddenCalls = false, {}
watcher:OnEvent("ADDON_LOADED", "OpenXP")
ns.RefreshOpenXP()
assert(tick == nil and not API.CurrentStop("OpenXP"), "neither OpenXP nor an API starts nothing")
assert(not hidden and #hiddenCalls == 0, "neither OpenXP nor an API touches an arrow")

hidden = false
env.OpenXP = {
	API = {
		version = 1,
		GetStep = function()
			return step
		end,
		SetArrowHidden = function(value)
			hidden = value
		end,
	},
}
watcher:OnEvent("ADDON_LOADED", "OpenXP")
driver.path.settle()
assert(API.CurrentStop("OpenXP") == 1, "a late-loaded OpenXP starts following")
assert(hidden, "and its arrow steps aside while ours draws")

print("openxp: ok")
