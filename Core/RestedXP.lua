---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end
local API = ShortestPathForever.API
local OWNER = "RestedXP"
---@type SPFRestedXP?
local hooked
---@type string?
local target
-- The label of the running journey's target, which a renamed step may update in place.
---@type string?
local targetTitle
-- The quests and action lines that label stands for, so a step that moved on at the same place updates the stop.
---@type string?
local targetQuests
-- The looping step this file follows while RestedXP's arrow frame is hidden, and the waypoints of it the player has
-- been seen standing in. RestedXP's loop reset clears every reached waypoint's skip on each update, so its flags
-- alone cannot hold the loop's order.
---@type {loop: boolean?, elements: SPFRestedXPElement[]?}?
local loopStep
---@type table<SPFRestedXPElement, boolean>?
local loopReached
-- Set while this file restarts guidance: RestedXP calls back into the hooks from inside that restart.
local navigating = false
local resuming = false
---@type boolean?
local textureShown
---@type boolean?
local textShown
---@type boolean?
local mouseEnabled
local watcher = CreateFrame("Frame")

local function Restore()
	if hooked and textureShown ~= nil then
		hooked.arrowFrame.texture:SetShown(textureShown)
		hooked.arrowFrame.text:SetShown(textShown == true)
		hooked.arrowFrame:EnableMouse(mouseEnabled == true)
		textureShown, textShown, mouseEnabled = nil, nil, nil
	end
end

local function Clear()
	API.Cancel(OWNER)
	target, targetTitle, targetQuests = nil, nil, nil
	Restore()
end

-- The identity of a guide target: its map and position, not its step or label. RestedXP moves element.x and element.y
-- by less than the fraction of a percent between its own updates, so the tenth of a map percent (about one yard in a
-- zone) decides whether the guide still points where our journey was planned to.
local function Key(map, x, y)
	return string.format("%d:%d:%d", map, math.floor(x * 10 + 0.5), math.floor(y * 10 + 0.5))
end

-- The element tags RestedXP parses a quest into; the two action tags replace the quest's objectives with the action.
local QUEST_TAGS = { accept = true, complete = true, turnin = true, daily = true, dailyturnin = true, collect = true }

---@param element SPFRestedXPElement
---@return number[]? quests, string[]? actions, string key
local function StepQuests(element)
	local collector = ns.StepQuests()
	local function Add(part)
		if type(part) ~= "table" then
			return
		end
		if type(part.questIds) == "table" then
			for _, questID in ipairs(part.questIds) do
				collector.add(tonumber(questID))
			end
		end
		if not QUEST_TAGS[part.tag] then
			return
		end
		local action
		if part.tag == "accept" or part.tag == "daily" then
			action = "accept"
		elseif part.tag == "turnin" or part.tag == "dailyturnin" then
			action = "turnin"
		end
		collector.add(tonumber(part.questId), action)
	end
	Add(element)
	local step = type(element.step) == "table" and element.step or nil
	for _, part in ipairs(type(step) == "table" and type(step.elements) == "table" and step.elements or {}) do
		Add(part)
	end
	return collector.finish()
end

-- The current stop's label, renamed without replanning: a guide relabels its step as quests complete at one spot.
-- RestedXP splits a step into several stops at one place; they share the step's name.
local function Rename(owner, title, map, x, y)
	local stop = API.CurrentStop(owner)
	if not stop or title == targetTitle or not API.RenameStop then
		return
	end
	targetTitle = title
	API.RenameStop(owner, stop, title, function(point)
		return point.map == map and point.x == x and point.y == y
	end)
end

local function Suppress()
	if not hooked then
		return
	end
	local frame = hooked.arrowFrame
	if textureShown == nil then
		textureShown, textShown = frame.texture:IsShown(), frame.text:IsShown()
		mouseEnabled = frame:IsMouseEnabled()
	end
	frame.texture:Hide()
	frame.text:Hide()
	frame:EnableMouse(false)
end

local function Integrated()
	local frontend = AdventureGuideForever and AdventureGuideForever.API
	return frontend ~= nil and type(frontend.RestedXPIntegrated) == "function" and frontend.RestedXPIntegrated() == true
end
ns.RestedXPIntegrated = Integrated

local function OwnsJourney()
	return ns.JourneyOwner and ns.JourneyOwner() == OWNER
end

local function HoldArrow()
	local hide
	if Integrated() then
		hide = ns.db.restedxpHideArrow ~= false
	else
		hide = ns.db.restedxpArrow == "shortestPath" and OwnsJourney() and not UnitIsDeadOrGhost("player")
	end
	if hide and ns.ArrowLeads() then
		Suppress()
	else
		Restore()
	end
end

local function ActiveSteps()
	local rxp = RXP
	return rxp and rxp.RXPFrame and rxp.RXPFrame.activeSteps
end

---@return boolean
function ns.RestedXPHasActiveSteps()
	local steps = ActiveSteps()
	return steps ~= nil and #steps > 0
end

-- Whether a quest is one of the running guide's own step quests. RestedXP selects these quests as its steps render,
-- so a super-tracked quest changing from one of them to another is the guide advancing its step, not the player
-- choosing a destination. The player's map pins and map clicks are their own choices.
---@param questID number
---@return boolean
function ns.RestedXPStepQuest(questID)
	if not (ns.db and ns.db.restedxp) then
		return false
	end
	for _, step in ipairs(ActiveSteps() or {}) do
		if step.active then
			if tonumber(step.track) == questID then
				return true
			end
			for _, element in ipairs(step.elements or {}) do
				if tonumber(element.questId) == questID then
					return true
				end
				if type(element.questIds) == "table" then
					for _, id in ipairs(element.questIds) do
						if tonumber(id) == questID then
							return true
						end
					end
				end
			end
		end
	end
	return false
end

-- Whether the current user waypoint is the pin RestedXP's own waypoint element set for a step under way. RestedXP
-- records what it wrote (waypointSet, and the position read back from the client) and clears the pin only on that
-- same match, so this is RestedXP's own record of ownership.
---@return boolean
function ns.RestedXPOwnsWaypoint()
	for _, step in ipairs(ActiveSteps() or {}) do
		for _, element in ipairs(step.elements or {}) do
			if element.waypointSet == true and element.zone then
				local position = C_Map.GetUserWaypointPositionForMap(element.zone)
				if position and position.x == element.zx and position.y == element.zy then
					return true
				end
			end
		end
	end
	return false
end

-- The waypoints RestedXP's own arrow can publish: an arrow waypoint, not hidden, not generated, and not under a
-- completed or skipped parent or a completed text element.
---@param element SPFRestedXPElement
---@return boolean
local function Eligible(element)
	return element.arrow == true
		and not element.hidden
		and not (element.generated and element.generated ~= 0)
		and not (element.parent and (element.parent.completed or element.parent.skip))
		and not (element.text and element.completed)
end

-- RestedXP's hidden arrow never shows, so its UpdateGotoSteps loop reset runs on every update: it clears every
-- reached loop waypoint's skip, the radius check re-skips only the waypoint the player stands in, and UpdateArrowData
-- publishes the first unskipped waypoint again. Follow the step's own order here instead: a waypoint seen skipped is
-- reached, so target the first eligible waypoint not reached, and restart at the first once every waypoint was
-- reached, as RestedXP restarts a shown arrow's loop when it runs out of waypoints.
---@param step {loop: boolean?, elements: SPFRestedXPElement[]?}
---@return SPFRestedXPElement?
local function LoopTarget(step)
	if loopStep ~= step then
		loopStep, loopReached = step, {}
	end
	local reached = loopReached or {}
	loopReached = reached
	local elements = type(step.elements) == "table" and step.elements or {}
	local first
	for _, candidate in ipairs(elements) do
		if Eligible(candidate) then
			first = first or candidate
			if candidate.skip then
				reached[candidate] = true
			end
		end
	end
	for _, candidate in ipairs(elements) do
		if Eligible(candidate) and not reached[candidate] then
			return candidate
		end
	end
	loopReached = {}
	return first
end

local function Sync()
	if not hooked or not ns.db then
		return
	end
	-- Adventure Guide steering the guide hands us its step itself, and our arrow points at it: RestedXP's would be a
	-- second one, so it stays hidden. Adventure Guide's native UI choice leaves the guide, arrow and all, to RestedXP.
	if Integrated() then
		API.Cancel(OWNER)
		target, targetTitle, targetQuests = nil, nil, nil
		HoldArrow()
		return
	end
	local frontend = AdventureGuideForever and AdventureGuideForever.API
	if frontend and type(frontend.RestedXPNativeUI) == "function" and frontend.RestedXPNativeUI() then
		Clear()
		return
	end
	if not ns.db.restedxp or not ns.db.journey then
		Clear()
		return
	end
	-- Our own restart runs StartJourney, which RestedXP's hooks may observe; a second restart must never start inside it.
	if navigating then
		return
	end
	-- Manual destinations have no API owner; Nearby uses this addon's owner. Native guide updates must
	-- not replace either while it is active. Resume guide is the explicit hand-back action.
	local owner = ns.JourneyOwner()
	if not resuming and ns.HasJourney() and ns.IsOwnJourney(owner) then
		Restore()
		return
	end
	local frame = hooked.arrowFrame
	local element = frame.element
	local profile = hooked.settings and hooked.settings.profile
	if
		not hooked.currentGuide
		or (hooked.hideArrow and not frame.wrongContinent)
		or not profile
		or profile.showEnabled == false
		or not element
		or not hooked.activeWaypoints
		or #hooked.activeWaypoints == 0
	then
		Clear()
		return
	end
	local step = element.step
	if not step or not step.active then
		-- A finished step goes inactive before the rebuild publishes the next step, so hold the journey through
		-- that pending rebuild exactly as a stale element does below (#1520).
		loopStep, loopReached = nil, nil
		if not hooked.updateMap then
			Clear()
		end
		return
	end
	-- RestedXP marks a loop step with a `loop` field its annotated step shape does not spell out yet.
	---@type {loop: boolean?, elements: SPFRestedXPElement[]?}
	local looping = step
	-- "Hide waypoint arrow" (RXP.settings.profile.disableArrow) leaves the arrow frame hidden while UpdateArrowData
	-- still sets its element, the same condition RestedXP's loop reset runs under.
	if looping.loop and not frame:IsShown() then
		element = LoopTarget(looping)
		if not element then
			if not hooked.updateMap then
				Clear()
			end
			return
		end
	else
		loopStep, loopReached = nil, nil
		if not Eligible(element) or element.skip then
			-- RestedXP invalidates the element its arrow still holds before it publishes the next one: UpdateGotoSteps
			-- marks a reached waypoint skipped and UpdateMap() only schedules the map rebuild, which replaces the arrow
			-- data through UpdateArrowData when it completes. Cancelling on that stale element dropped the journey until
			-- the publication, so keep it and let the rebuild's own update retarget it (#1520).
			if not hooked.updateMap then
				Clear()
			end
			return
		end
	end
	local map, x, y = element.zone, element.x, element.y
	if type(map) ~= "number" or type(x) ~= "number" or type(y) ~= "number" then
		Clear()
		return
	end
	local title = (element.title or step.arrowtext or step.title or "RestedXP"):gsub("RXP_[A-Z]+_", "")
	local quests, actions, questKey = StepQuests(element)
	local key = Key(map, x, y)
	if InCombatLockdown() then
		if key ~= target then
			Clear()
		end
		watcher:RegisterEvent("PLAYER_REGEN_ENABLED")
		return
	end
	if key ~= target then
		-- RestedXP decides when an interaction or waypoint is complete, including large arrival radii.
		navigating = true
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
		navigating = false
		if not started then
			Clear()
			return
		end
		target, targetTitle, targetQuests = key, title, questKey
	end
	-- The step's stop is ours, or TomTom's once its follower has taken the bridge's step over.
	local holder = API.CurrentStop(OWNER) and OWNER or ns.TomTomFollowsBridge and ns.TomTomFollowsBridge() and "TomTom"
	if holder then
		Rename(holder, title, map, x / 100, y / 100)
		if questKey ~= targetQuests then
			targetQuests = questKey
			local index = API.CurrentStop(holder)
			if index then
				ns.SetStopQuests(holder, index, quests, actions)
			end
		end
	end
	HoldArrow()
end

-- Forgets the step planned, so the guide plans its current one again.
function ns.ReplanRestedXP()
	target, targetTitle, targetQuests = nil, nil, nil
	Sync()
end

-- Whether RestedXP has a guide to hand control back to: the tracker menu and the display-bar launcher share it.
---@return boolean
function ns.RestedXPResumable()
	local rxp = RXP
	return type(rxp) == "table" and not not rxp.arrowFrame
end

-- Let the player hand control back after pausing a guide, without waiting for its next native update. Returns whether
-- a guide is followed now, which the public API answers with.
---@return boolean
function ns.ResumeRestedXP()
	local frontend = AdventureGuideForever and AdventureGuideForever.API
	if frontend and Integrated() and type(frontend.ResumeRestedXP) == "function" then
		return frontend.ResumeRestedXP() == true
	end
	resuming = true
	ns.ReplanRestedXP()
	resuming = false
	return API.CurrentStop(OWNER) ~= nil
end

function ns.RefreshRestedXP()
	local rxp = RXP
	if
		not hooked
		and rxp
		and rxp.arrowFrame
		and type(rxp.UpdateMap) == "function"
		and type(rxp.UpdateGotoSteps) == "function"
	then
		hooked = rxp
		watcher:RegisterEvent("PLAYER_DEAD")
		watcher:RegisterEvent("PLAYER_ALIVE")
		watcher:RegisterEvent("PLAYER_UNGHOST")
		hooksecurefunc(rxp, "UpdateMap", Sync) -- taint-ok: RestedXP owns this addon table.
		hooksecurefunc(rxp, "UpdateGotoSteps", Sync) -- taint-ok: RestedXP owns this addon table.
		if type(rxp.ResetArrowPosition) == "function" then
			hooksecurefunc(rxp, "ResetArrowPosition", Sync) -- taint-ok: RestedXP owns this addon table.
		end
	end
	Sync()
end

hooksecurefunc(ns, "JourneyChanged", function()
	if API.CurrentStop(OWNER) then
		return
	end
	if hooked and ns.db and Integrated() then
		HoldArrow()
	else
		Restore()
	end
end)

-- Our arrow began or stopped leading: a route landed, a stop was reached or left, the arrow was switched off.
hooksecurefunc(ns, "ArrowLeadChanged", function()
	if hooked and ns.db then
		HoldArrow()
	end
end)

ns.Init(function()
	watcher:RegisterEvent("ADDON_LOADED")
	watcher:RegisterEvent("PLAYER_ENTERING_WORLD")
	watcher:SetScript("OnEvent", function(self, event, name)
		if event == "PLAYER_ENTERING_WORLD" then
			self:UnregisterEvent(event)
			-- The restored guide can publish its first step before the player has a world position.
			C_Timer.After(0, Sync)
		elseif event == "PLAYER_REGEN_ENABLED" then
			self:UnregisterEvent(event)
			Sync()
		elseif event == "ADDON_LOADED" then
			if name == "RXPGuides" then
				ns.RefreshRestedXP()
			end
		elseif OwnsJourney() then
			ns.ArrowBearingChanged()
			HoldArrow()
		end
	end)
	ns.RefreshRestedXP()
end)
