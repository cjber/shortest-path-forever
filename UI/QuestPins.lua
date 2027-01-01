---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- The game's own quest pins repeat a journey's stops (#472): QuestDataProvider's QuestPinTemplate draws a dark circle
-- with "..." or "?" for each quest on the map, and a stop that marks the same quest draws its number beside it. While
-- the stop is drawn, the game's pin goes; a quest no stop marks keeps its pin; and every pin hidden here comes back
-- when its stop is passed, the journey ends, journey drawing is turned off, or the player hands the game's markers
-- back (#871). Pins are hidden one by one through
-- their own Hide: the questPOI CVar and the quest data provider stay as the player and other addons set them.
--
-- This module never hooks or calls into a data provider (WFA-38, #486): whichever provider acquired a pin, its own
-- methods stay untouched, so pins are found only through the map's read-only pin enumeration. The provider re-acquires
-- every pin on its events and on the map changing, so a refresh of ours runs at the end of the same frame, after every
-- event handler (including the provider's) and before the frame draws, to walk the pins it has just drawn.

-- The map's quest pins this module has hidden, so only those are shown again: a pin another addon hid stays hidden.
---@type table<SPFMapPin, boolean>
local hidden = setmetatable({}, { __mode = "k" })
-- The pin template the game's quest data provider draws, the exact thing its mixin defines: the same template this
-- module's own pass walks (EnumeratePinsByTemplate below).
local QUEST_PINS = "QuestPinTemplate"
-- The events QuestDataProvider refreshes its pins on (Blizzard_SharedMapDataProviders/QuestDataProvider.lua), plus
-- SUPER_TRACKING_CHANGED, the event behind the Supertracking.OnChanged callback it registers. CVAR_UPDATE comes
-- through too, but only the questPOI setting redraws the pins.
local PROVIDER_EVENTS = {
	"QUEST_LOG_UPDATE",
	"QUEST_WATCH_LIST_CHANGED",
	"QUEST_POI_UPDATE",
	"SUPER_TRACKING_CHANGED",
	"CVAR_UPDATE",
}

-- The objective quests a stop marks (#472, #859), which its map button shows too (Route.lua). Its hand-ins come after
-- them, so a stop that only hands a quest in still has one to show.
---@param point SPFPoint
---@return integer[]
function ns.StopQuests(point)
	local quests = { point.questID }
	for _, questID in ipairs(point.questIDs or {}) do
		quests[#quests + 1] = questID
	end
	return quests
end

-- The quests one map button's marks name, each once: every mark's objective quests in order, then their hand-ins, since
-- a hand-in only counts after every objective quest the button's stops name.
---@param group {quests?: integer[], handins?: integer[]}[]
---@return integer[]
function ns.GroupQuests(group)
	local quests, seen = {}, {}
	for _, field in ipairs({ "quests", "handins" }) do
		for _, mark in ipairs(group) do
			for _, questID in ipairs(mark[field] or {}) do
				if not seen[questID] then
					seen[questID] = true
					quests[#quests + 1] = questID
				end
			end
		end
	end
	return quests
end

-- The quests the drawn stops mark: the stops from the one being travelled to, as Route.lua draws them, and a lone
-- destination. A corpse run's goal marks no quest, and a player who turned the switch off keeps every marker the
-- game draws (#871).
---@return table<number, boolean>
local function Marked()
	local marked = {}
	local goal = ns.JourneyGoal()
	if
		not (
			goal
			and ns.db
			and ns.db.journey
			and ns.db.hideQuestPins ~= false
			and not ns.db.keepOriginalMapIcons
			and not ns.JourneySuspended()
			and not goal.corpse
		)
	then
		return marked
	end
	---@param point SPFPoint?
	local function Add(point)
		-- A stop that draws no pin marks nothing: the game's pin for its quest stays.
		if not point or point.corpse or (point.stop or point).unmarked then
			return
		end
		for _, questID in ipairs(ns.StopQuests(point)) do
			marked[questID] = true
		end
		-- A quest handed in at the stop has no objective area here: its pin is hidden all the same, so the game's "?"
		-- does not sit over the stop.
		for _, questID in ipairs(point.handins or {}) do
			marked[questID] = true
		end
	end
	local points = ns.JourneyStops()
	if points then
		for _, index in ipairs(ns.StopsToMark()) do
			Add(points[index])
		end
	else
		Add(goal)
	end
	return marked
end

-- One pass over the map's quest pins: hide the marked quests, bring back the pins this module hid before, and forget
-- the pins the provider has released (its pool already hid those).
function ns.RefreshQuestPins()
	local map = WorldMapFrame
	if not (map and map.EnumeratePinsByTemplate) then
		return
	end
	local marked = Marked()
	local seen = {}
	for pin in map:EnumeratePinsByTemplate(QUEST_PINS) do
		---@cast pin SPFQuestPin
		seen[pin] = true
		local questID = ns.QuestPinID(pin, map)
		if questID and marked[questID] then
			if pin:IsShown() then
				hidden[pin] = true
				pin:Hide()
			end
		elseif hidden[pin] then
			hidden[pin] = nil
			pin:Show()
		end
	end
	for pin in pairs(hidden) do
		if not seen[pin] then
			hidden[pin] = nil
		end
	end
end

-- A provider's refresh runs first in the frame and re-acquires every pin, still shown; the frame's own OnUpdate runs
-- after every event handler, so one pass there walks the new pins before the frame is drawn. Many events in one frame
-- share one pass, and the script comes off again so the addon keeps no idle OnUpdate (WFA-13).
local ticker
---@type boolean?
local refreshQueued
local function MapShown()
	local map = WorldMapFrame
	return map ~= nil and (not map.IsShown or map:IsShown())
end
local function CancelRefresh()
	if not refreshQueued then
		return
	end
	refreshQueued = nil
	if ticker then
		ticker:SetScript("OnUpdate", nil)
	end
end
local function Tick()
	if not refreshQueued then
		return
	end
	refreshQueued = nil
	ticker:SetScript("OnUpdate", nil)
	ns.RefreshQuestPins()
end
local function QueueRefresh()
	if refreshQueued or not MapShown() then
		return
	end
	refreshQueued = true
	ticker:SetScript("OnUpdate", Tick)
end

ns.Init(function()
	local map = WorldMapFrame
	if not map then
		return
	end
	ticker = CreateFrame("Frame")
	local events = CreateFrame("Frame")
	local listening = false
	local function SetListening(active)
		if listening == active then
			return
		end
		listening = active
		for _, event in ipairs(PROVIDER_EVENTS) do
			if active then
				events:RegisterEvent(event)
			else
				events:UnregisterEvent(event)
			end
		end
	end
	events:SetScript("OnEvent", function(_, event, cvar)
		if event == "CVAR_UPDATE" and cvar ~= "questPOI" then
			return
		end
		QueueRefresh()
	end)

	-- The map re-acquires its quest pins when it opens and when its map changes: its own OnShow, and the
	-- MapCanvas.MapSet callback its scroll container triggers on every map change. The provider also refreshes for a
	-- focused quest, through its map's SetFocusedQuestID and ClearFocusedQuestID callbacks. While the map is closed,
	-- quest-log churn cannot show pins on screen, so provider events stay unregistered until the map opens.
	if map.HookScript then
		map:HookScript("OnShow", function()
			SetListening(true)
			QueueRefresh()
		end)
		map:HookScript("OnHide", function()
			SetListening(false)
			CancelRefresh()
		end)
		if MapShown() then
			SetListening(true)
		end
	else
		SetListening(true)
	end
	if EventRegistry then
		EventRegistry:RegisterCallback("MapCanvas.MapSet", QueueRefresh, ns)
	end
	if map.RegisterCallback then
		map:RegisterCallback("SetFocusedQuestID", QueueRefresh, ns)
		map:RegisterCallback("ClearFocusedQuestID", QueueRefresh, ns)
	end
end)
