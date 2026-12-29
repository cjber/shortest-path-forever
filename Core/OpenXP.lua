---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end
local API = ShortestPathForever.API
local OWNER = "OpenXP"

-- OpenXP 2.0 publishes OpenXP.API (Core/API.lua there): the step its arrow leads to, the step's live quest goals, and
-- a hold that keeps OpenXP's own arrow down. That API has no change callback, so a slow ticker is the only way to
-- notice a new step, including one set before the ticker starts after login. Nothing of OpenXP's tables is written;
-- the arrow hold is its published call.
-- OpenXP 2.1.1 has no Core/API.lua and defines no OpenXP global: its files share a private namespace
-- (`local ADDON, OXP = ...`), and its only globals are saved variables, named frames and slash commands. None of
-- those is a step API, so a 2.1.1 install is not followed (no journey, no arrow hold, no ticker) rather than read
-- through its private state. Following returns when OpenXP publishes OpenXP.API again.
local TICK = 0.5

-- A guide owner is one with a Resume action of its own; Adventure Guide is the integrated frontend without one. This
-- follows the same list as the Resume guide actions, so a new guide does not need an edit here.
---@param owner string?
---@return boolean
local function Leads(owner)
	if type(owner) ~= "string" or owner == OWNER then
		return false
	end
	return owner == "AdventureGuideForever" or type(ns["Resume" .. owner]) == "function"
end

-- The last target's rounded map and position, so jitter inside the tolerance plans nothing again.
---@type integer?
local targetMap, targetX, targetY
-- The label of the running journey's target, which a renamed step may update in place.
---@type string?
local targetTitle
-- The quests and action lines that label stands for, so a step that moved on at the same place updates the stop.
---@type string?
local targetQuests
-- Set while a manual destination owns the journey, so a guide update never takes it over.
local resuming = false
-- Whether our arrow currently holds OpenXP's own down.
---@type boolean?
local held
---@type {Cancel: fun()}?
local ticker
local watcher = CreateFrame("Frame")

local function ForgetTarget()
	targetMap, targetX, targetY, targetTitle, targetQuests = nil, nil, nil, nil, nil
end

local function RestoreArrow()
	if held then
		held = false
		local api = OpenXP and OpenXP.API
		if type(api) == "table" and type(api.SetArrowHidden) == "function" then
			api.SetArrowHidden(false)
		end
	end
end

local function HoldArrow()
	if not ns.ArrowLeads() then
		RestoreArrow()
		return
	end
	if held then
		return
	end
	local api = OpenXP and OpenXP.API
	if type(api) == "table" and type(api.SetArrowHidden) == "function" then
		held = true
		api.SetArrowHidden(true)
	end
end

local function Clear()
	API.Cancel(OWNER)
	ForgetTarget()
	RestoreArrow()
end

---@param value any
---@return boolean
local function Number(value)
	return type(value) == "number" and value == value and math.abs(value) < math.huge
end

-- The identity of a guide target: its map and position, not its step or label. OpenXP hands over map percentages, so
-- the tenth of a map percent (about one yard in a zone) decides whether the guide still points where our journey was
-- planned to.
---@param value number
---@return integer
local function Tenth(value)
	return math.floor(value * 10 + 0.5)
end

-- The step text carries the guide's colour and icon markup; the tracker wants the words alone.
---@param text any
---@return string
local function Title(text)
	if type(text) ~= "string" then
		return "OpenXP"
	end
	text = text:gsub("|cOXP_%u+_", ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
	text = text:gsub("|T.-|t", ""):gsub("|A.-|a", ""):gsub("[\r\n]+", " ")
	text = text:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
	return text ~= "" and text or "OpenXP"
end

-- The quests and action lines a step's goals stand for, in the order OpenXP gives them.
---@param step SPFOpenXPStep
---@return number[]? quests, string[]? actions, string key
local function StepQuests(step)
	local collector = ns.StepQuests()
	for _, goal in ipairs(type(step.quests) == "table" and step.quests or {}) do
		if type(goal) == "table" then
			local action = goal.action
			collector.add(goal.quest, action == "accept" and "accept" or action == "turnin" and "turnin" or nil)
		end
	end
	return collector.finish()
end

-- The current stop's label, renamed without replanning: a guide relabels its step as quests complete at one spot.
---@param title string
local function Rename(title)
	local stop = API.CurrentStop(OWNER)
	if not stop or title == targetTitle then
		return
	end
	targetTitle = title
	API.RenameStop(OWNER, stop, title)
end

local function Available()
	local api = OpenXP and OpenXP.API
	return type(api) == "table" and type(api.GetStep) == "function"
end

local function Stop()
	if ticker then
		ticker:Cancel()
		ticker = nil
	end
end

-- Searches wait until combat ends; a guide step read during combat would only replan what the current route already
-- covers. Register the event once, then the ticker does nothing until PLAYER_REGEN_ENABLED runs Sync.
local function WaitForCombat()
	if not InCombatLockdown() then
		return false
	end
	if not watcher:IsEventRegistered("PLAYER_REGEN_ENABLED") then
		watcher:RegisterEvent("PLAYER_REGEN_ENABLED")
	end
	return true
end

local function Sync()
	if ns.JourneyClearHolds() then
		return
	end
	if not (ns.db and ns.db.openxp and ns.db.journey) or not Available() then
		Clear()
		Stop()
		return
	end
	if WaitForCombat() then
		return
	end
	-- Another guide's step leads when one is running: following a second guide back and forth would replan the same
	-- route on every step. *Resume guide* takes OpenXP back at any time.
	local owner = ns.JourneyOwner()
	if not resuming and owner and Leads(owner) then
		ForgetTarget()
		HoldArrow()
		return
	end
	-- Manual destinations have priority; a guide update never replaces one. Resume guide is the explicit hand-back.
	if not resuming and ns.HasJourney() and ns.IsOwnJourney(owner) then
		RestoreArrow()
		return
	end
	local step = OpenXP.API.GetStep()
	if type(step) ~= "table" then
		Clear()
		return
	end
	local map, x, y = step.map, step.x, step.y
	if
		not Number(map)
		or map <= 0
		or map % 1 ~= 0
		or not Number(x)
		or not Number(y)
		or x < 0
		or x > 100
		or y < 0
		or y > 100
		or (C_Map and type(C_Map.GetMapInfo) == "function" and not C_Map.GetMapInfo(map))
	then
		Clear()
		return
	end
	local kMap, kX, kY = map, Tenth(x), Tenth(y)
	local samePlace = kMap == targetMap and kX == targetX and kY == targetY
	local title = Title(step.title)
	local quests, actions, questKey = StepQuests(step)
	if not samePlace then
		-- OpenXP decides when a step is complete, including its own arrival radius: the journey holds the stop until
		-- the guide moves on to the next one.
		local started = API.NavigateRoute(OWNER, {
			{
				map = map,
				x = x / 100,
				y = y / 100,
				title = title,
				hold = true,
				questIDs = quests,
				tooltip = actions and table.concat(actions, "\n") or nil,
			},
		})
		if not started then
			Clear()
			return
		end
		targetMap, targetX, targetY, targetTitle, targetQuests = kMap, kX, kY, title, questKey
	else
		if questKey ~= targetQuests then
			-- The step moved on at the same place (a turn-in at the NPC just left): only its quests changed, so the
			-- stop gets the new live objectives without the route being planned again.
			targetQuests = questKey
			local index = API.CurrentStop(OWNER)
			if index then
				ns.SetStopQuests(OWNER, index, quests, actions)
			end
		end
		Rename(title)
	end
	if API.CurrentStop(OWNER) then
		HoldArrow()
	else
		RestoreArrow()
	end
end

local function Tick()
	if InCombatLockdown() then
		WaitForCombat()
	else
		Sync()
	end
end

local function Start()
	if ticker or not (C_Timer and type(C_Timer.NewTicker) == "function") then
		return
	end
	ticker = C_Timer.NewTicker(TICK, Tick)
end

-- Let the player hand control back after pausing a guide, without waiting for its next step.
---@return boolean
function ns.ResumeOpenXP()
	resuming = true
	ForgetTarget()
	Sync()
	resuming = false
	return API.CurrentStop(OWNER) ~= nil
end

-- The setting, OpenXP loading and the addon's own load all call this.
function ns.RefreshOpenXP()
	if Available() and ns.db and ns.db.openxp and ns.db.journey then
		Start()
	else
		Stop()
	end
	Sync()
end

hooksecurefunc(ns, "JourneyChanged", function()
	if API.CurrentStop(OWNER) then
		return
	end
	RestoreArrow()
end)

-- Our arrow began or stopped leading: a route landed, a stop was reached or left, the arrow was switched off.
hooksecurefunc(ns, "ArrowLeadChanged", function()
	if not (ns.db and ns.db.openxp and ns.db.journey) then
		return
	end
	local owner = ns.JourneyOwner()
	if owner == OWNER or (owner and Leads(owner)) then
		HoldArrow()
	else
		RestoreArrow()
	end
end)

ns.OnJourneyClearReleased(function()
	ForgetTarget()
	Sync()
end)

ns.Init(function()
	watcher:RegisterEvent("ADDON_LOADED")
	watcher:RegisterEvent("PLAYER_LOGIN")
	watcher:SetScript("OnEvent", function(self, event, name)
		if event == "PLAYER_REGEN_ENABLED" then
			self:UnregisterEvent(event)
			Sync()
		elseif event == "PLAYER_LOGIN" then
			ns.RefreshOpenXP()
		elseif event == "ADDON_LOADED" and name == "OpenXP" then
			ns.RefreshOpenXP()
		end
	end)
	ns.RefreshOpenXP()
end)
