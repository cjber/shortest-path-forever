---@class SPFNamespace
---@field RefreshServiceFilters fun() refreshes visible map filter checkboxes
---@field StopServiceRanking? fun() stops the panel's walk measure and ranking
---@type string, SPFNamespace
local _, ns = ...

if ns.broken then
	return
end
local L = ns.L
local Art = ns.Art
local Row = ns.ServicesRow

-- The quest log's own search bar and list geometry, as Adventure Guide's panel uses them. The header is the pouch
-- item's icon, the panel's title and the player's zone; below it the Vendors, Trainers and Services sections.
local TOP_BAR = 29
local PAD = 6
local HEADER_HEIGHT = Row.HEADER_HEIGHT
local HEADER_GAP = 4
local GROUP_GAP = 6
local ROW_HEIGHT = Row.ROW_HEIGHT
local ROW_GAP = 2
local ICON = Row.ICON
local BETTER_HEIGHT = Row.BETTER_HEIGHT
local BETTER_INDENT = 16
local DIVIDER_HEIGHT = Row.DIVIDER_HEIGHT
-- The tab and the title wear the client's own bank bags glyph, cut out like the quest log's other tab icons; the tab
-- draws it at 32: the bags fill their atlas edge to edge, so 32 shows them about as large as the stock quest glyph
-- and the Adventure Guide compass, which keep a margin inside theirs.
local SERVICES_ATLAS = "Banker"
local TAB_ICON = 32
local LIST_TOP = 4 + 34 + 6
-- Check movement each second. Refresh the catalogue and layout at their slower cadence.
local TICK = 1
local REFRESH_TICKS = 10

local STATUS = {
	building = L["Loading QuestieDB…"],
	missing = L["Nearby services need the QuestieDB addon."],
	failed = L["Nearby services could not read QuestieDB."],
}

---@type Frame?
local panel
-- Whether the player can see the panel, as the tab module's `shown` reports it. No script under the world map says so.
local visible = false
---@type SPFScrollFrame?
local scroll
---@type Frame?
local scrollContent
---@type Frame?
local content
---@type Frame?
local list
---@type SPFSearchBox?
local searchBox
---@type FontString?
local headerTitle
---@type FontString?
local subtitle
---@type FontString?
local emptyText
---@type SPFServicesHeader[]
local headers = {}
---@type SPFServicesRow[]
local rows = {}
---@type SPFServicesBetterRow[]
local betterRows = {}
---@type Frame[]
local dividers = {}
---@type table<string, SPFServicesRow>
local rowsByKey = {}
---@type SPFNearbySection[]
local sections = {}
-- Collapsed sections are per session, as the stock quest log's group folds are.
---@type table<string, boolean>
local collapsed = {}
-- The planner's answer per row id (the group's key, or its better trip's), from the queue below. A row with neither
-- still shows its straight-line nearest.
---@type table<string, number>
local estimates = {}
-- A foreign row whose every candidate the planner could not reach: it shows the unreachable message, never its
-- first candidate's name.
---@type table<string, boolean>
local noWay = {}
---@type table<string, SPFNearbyPlace>
local chosen = {}
-- The path job ranking the rows (Queue), and the walking measure it ranks on, while they run.
---@type SPFPathJob?
local ranking
---@type SPFPathJob?
local measuring
-- A row stayed undecided after every walk settled (a transient loading or combat answer): rank again on the next
-- refresh tick once nothing is running.
local unsettled = false
local rankedMap
---@type table?
local ticker
local query = ""
-- Defined below its builders; the search box's handler needs them.
local Refresh, Queue, Requeue

---@class SPFScrollFrame : ScrollFrame
---@field ScrollBar Slider

---@class SPFSearchBox : EditBox
---@field Instructions FontString

-- A row's "Show on map" switch. The flight master's NPCs are the flight point pins (UI/FlightPins.lua), so its row
-- switches those, as the map menu's Flight Masters choice does; every other service with a pin switches its own
-- town service pins. nil for a row with no pin of its own, such as an entrance.
---@param group SPFNearbyGroup
---@return boolean?
local function OnMap(group)
	if group.key == "flight" then
		return ns.db.mapFlightMasters and true or false
	elseif ns.TownServiceFilterable(group) then
		return ns.TownServiceOnMap(group)
	end
end

---@param group SPFNearbyGroup
---@param shown boolean
local function SetOnMap(group, shown)
	if group.key == "flight" then
		ns.SetOption("mapFlightMasters", shown)
	else
		ns.SetTownServiceGroupShown(group, shown)
	end
end
ns.ServiceOnMap, ns.SetServiceOnMap = OnMap, SetOnMap

-- A click on a row or its icon: a foreign row without an answer plans through the ranking again, and says there is
-- no way once the planner has failed for all its candidates; every other row goes to the NPC it names.
---@param row SPFServicesRow
local function Go(row)
	if row.foreign and not row.place then
		if row.unreachable then
			ns.Notice(L["No way there from here."])
			return
		end
		local world = ns.NearbyServices.PlayerWorld()
		if world then
			ns.NearbyChoice.Travel(row.key, world, row.query, nil, function()
				Queue()
			end)
		end
		return
	end
	ns.NearbyServices.Navigate(row.key, row.place)
end

---@param key string
local function ToggleSection(key)
	collapsed[key] = not collapsed[key]
	Refresh()
	Queue()
end

---@param parentFrame Frame
local function BuildTopBar(parentFrame)
	searchBox = CreateFrame("EditBox", nil, parentFrame, "SearchBoxTemplate") --[[@as SPFSearchBox]]
	searchBox.Instructions:SetText(L["Search services and goods"])
	searchBox:SetHeight(20)
	searchBox:SetPoint("TOPLEFT", 6, -2)
	searchBox:SetPoint("TOPRIGHT", -3, -2)
	searchBox:SetMaxLetters(60)
	searchBox:HookScript("OnTextChanged", function()
		local text = searchBox:GetText() or ""
		if text == query then
			return
		end
		query = text
		estimates, chosen, noWay = {}, {}, {}
		Refresh()
		if scroll then
			scroll:SetVerticalScroll(0)
		end
		Queue()
	end)
end

---@param parent Frame
local function BuildHeader(parent)
	local header = CreateFrame("Frame", nil, parent)
	header:SetPoint("TOPLEFT", 8, -4)
	header:SetPoint("TOPRIGHT", -8, -4)
	header:SetHeight(34)
	local icon = header:CreateTexture(nil, "ARTWORK")
	Art.Fit(icon, SERVICES_ATLAS, ICON, ICON)
	icon:SetPoint("LEFT", 2, 0)
	headerTitle = header:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge2")
	headerTitle:SetPoint("TOP", 0, -1)
	headerTitle:SetText(L["Nearby services"])
	subtitle = header:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	subtitle:SetPoint("TOP", headerTitle, "BOTTOM", 0, -2)
	return header
end

---@param parentFrame Frame
local function BuildContent(parentFrame)
	BuildTopBar(parentFrame)
	local body = CreateFrame("Frame", nil, parentFrame)
	body:SetPoint("TOPLEFT", 0, -TOP_BAR)
	body:SetPoint("BOTTOMRIGHT")
	CreateFrame("Frame", nil, body, "QuestLogBorderFrameTemplate")
	local viewport = CreateFrame("Frame", nil, body)
	viewport:SetPoint("TOPLEFT")
	viewport:SetPoint("BOTTOMRIGHT", 0, 0)
	scroll = CreateFrame("ScrollFrame", nil, viewport, "ScrollFrameTemplate") --[[@as SPFScrollFrame]]
	scroll:SetAllPoints()
	scroll.ScrollBar:ClearAllPoints()
	scroll.ScrollBar:SetPoint("TOPLEFT", scroll, "TOPRIGHT", 8, 2)
	scroll.ScrollBar:SetPoint("BOTTOMLEFT", scroll, "BOTTOMRIGHT", 8, -4)
	scrollContent = CreateFrame("Frame", nil, scroll)
	scroll:SetScrollChild(scrollContent)
	scroll:SetScript("OnSizeChanged", function(_, width)
		scrollContent:SetWidth(width)
	end)
	content = CreateFrame("Frame", nil, scrollContent)
	content:SetPoint("TOPLEFT")
	content:SetPoint("TOPRIGHT")
	local header = BuildHeader(content)
	list = CreateFrame("Frame", nil, content)
	-- The list's bottom follows the content, whose height Refresh sets: a frame with no height is not drawn, nor
	-- anything on it.
	list:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -6)
	list:SetPoint("BOTTOMRIGHT")
	emptyText = list:CreateFontString(nil, "ARTWORK", "GameFontDisable")
	emptyText:SetPoint("TOPLEFT", 10, -8)
	emptyText:SetPoint("TOPRIGHT", -10, -8)
	emptyText:SetJustifyH("LEFT")
end

-- The player's own zone and subzone, as the client names them: "Auberdine, Darkshore", or the zone alone.
local function Where()
	local zone = GetZoneText and GetZoneText() or ""
	local subzone = GetSubZoneText and GetSubZoneText() or ""
	if zone == "" then
		return nil
	elseif subzone ~= "" then
		return L["%s, %s"]:format(subzone, zone)
	end
	return zone
end

-- The queued estimate for one row landed: paint the row with the planner's choice and time.
---@param key string
local function UpdateRow(key)
	local row = rowsByKey[key]
	if not row or not row:IsShown() then
		return
	end
	if row.foreign then
		row.place = chosen[key]
		row.unreachable = noWay[key]
	else
		row.place = chosen[key] or row.place
	end
	row.seconds = estimates[key]
	Row.Paint(row, OnMap)
end

-- Rank each shown group's shortlist in path jobs, under the shared frame budget: an uncached estimate pauses at the
-- budget and goes on next frame. A row takes its cheapest NPC once that is decided (NearbyRank), as the walks land
-- nearest first; nothing runs once every row is decided or the panel hides (AGENTS.md).
local function StopMeasure()
	if measuring then
		ns.NearbyServices.Cancel(measuring)
		measuring = nil
	end
end

local function StopRows()
	if ranking then
		ns.NearbyServices.Cancel(ranking)
		ranking = nil
	end
end

local function StopRanking()
	unsettled = false
	StopMeasure()
	StopRows()
end
-- A journey started from Nearby needs the frame budget for its own searches.
ns.StopServiceRanking = StopRanking

-- Ranks the rows not yet decided on the walks measured so far; callback(open) with how many are still open.
local function RankRows(queue, walks, pending, map, x, y, callback)
	local this
	this = ns.Path.Run(function(job)
		local function estimate(...)
			return ns.EstimateIn(job, ...)
		end
		local open = 0
		for _, item in ipairs(queue) do
			-- Only rows whose walks have changed need another pass.
			local remaining = 0
			for _, place in ipairs(item.candidates) do
				if pending and pending[place] then
					remaining = remaining + 1
				end
			end
			if not item.decided and pending and item.remaining == remaining then
				open = open + 1
			elseif not item.decided then
				item.remaining = remaining
				local rank = ns.NearbyServices.Rank(item.candidates, estimate, map, x, y, walks, pending)
				local place, seconds, more
				repeat
					place, seconds, more = rank:Step()
				until not more
				-- A foreign row settles only on a time or every candidate answering "unreachable"; loading or combat
				-- still waits.
				item.decided = rank.exact or (remaining == 0 and (not item.foreign or rank.reason == "unreachable"))
				if item.decided or estimates[item.key] == nil then
					if item.foreign then
						-- The first abroad is no answer, and a pass still searching for one is no refusal either: only
						-- a decided pass names an NPC or says there is no way.
						if item.decided then
							chosen[item.key], estimates[item.key] = rank.best, rank.seconds
							noWay[item.key] = rank.reason == "unreachable" or nil
							UpdateRow(item.key)
						end
					else
						if place then
							chosen[item.key] = place
						end
						-- No time clears the one a row had from where you stood before.
						estimates[item.key] = seconds
						UpdateRow(item.key)
					end
				end
				if not item.decided then
					open = open + 1
				end
			end
		end
		return open
	end, function(open)
		if ranking == this then
			ranking = nil
			callback(open)
		end
	end)
	ranking = this
end

---@param moved? boolean
function Queue(moved)
	if not visible then
		return
	end
	unsettled = false
	StopRows()
	local world = ns.NearbyServices.PlayerWorld()
	local map, x, y = ns.NearbyServices.PlayerUi()
	if map and rankedMap ~= map then
		estimates, chosen, noWay = {}, {}, {}
		rankedMap = map
		Refresh()
	end
	if not (world and map and x and y and ns.EstimateIn) then
		StopRanking()
		return
	end
	local queue = {}
	for _, section in ipairs(sections) do
		if not section.collapsed then
			for _, entry in ipairs(section.rows) do
				local candidates =
					ns.NearbyServices.Shortlist(entry.group.key, world, ns.NearbyChoice.SHORTLIST, query, entry.tier)
				if #candidates > 0 then
					queue[#queue + 1] = { key = entry.id, candidates = candidates, foreign = entry.foreign }
				end
			end
		end
	end
	local kept = measuring
	if kept then
		ns.NearbyServices.Pause(kept)
	end
	if #queue == 0 then
		if moved then
			StopMeasure()
		end
		return
	end
	measuring = nil
	-- Share the direct walks across the shortlists.
	local places = {}
	for _, item in ipairs(queue) do
		for _, place in ipairs(item.candidates) do
			places[#places + 1] = place
		end
	end
	local this, latest, again, decided, walksDecided
	local function Rank()
		if ranking then
			again = true
			return
		end
		local walks, pending = latest.walks, latest.pending
		local ready = queue
		if pending and not walksDecided then
			-- Finish the rows that use the shared walk before starting independent endpoint searches.
			ready = {}
			for _, item in ipairs(queue) do
				for _, place in ipairs(item.candidates) do
					if walks[place] ~= nil or pending[place] then
						ready[#ready + 1] = item
						break
					end
				end
			end
		end
		RankRows(ready, walks, pending, map, x, y, function(open)
			if open == 0 then
				if measuring then
					ns.NearbyServices.Pause(measuring)
				end
				if #ready < #queue then
					walksDecided = true
					Rank()
					return
				end
				decided = true
				unsettled = false
				-- The dungeons and raids reorder once their travel times are decided.
				Refresh()
			elseif again then
				again = false
				Rank()
			elseif walksDecided or not pending then
				unsettled = true
			end
		end)
	end
	this = ns.NearbyServices.MeasureWalks(places, function(walks, pending)
		if decided or measuring ~= this then
			return
		end
		latest = { walks = walks, pending = pending }
		Rank()
	end, map, x, y, kept)
	if kept then
		ns.NearbyServices.Cancel(kept)
	end
	measuring = this
	-- One lower-bound planner estimate per row gives a time while grouping checks the whole shortlist. On movement,
	-- keep the last chosen NPC where it is still shortlisted and update its time from the new origin.
	if this then
		ranking = ns.Path.Run(function(job)
			for _, item in ipairs(queue) do
				-- A foreign row's answer is the ranking's: no shortcut names its first candidate.
				if not item.foreign and (moved or estimates[item.key] == nil) then
					local place = item.candidates[1]
					for _, candidate in ipairs(item.candidates) do
						if candidate == chosen[item.key] then
							place = candidate
							break
						end
					end
					local seconds = ns.EstimateIn(job, map, x, y, place.map, place.x, place.y, nil, true)
					if seconds then
						chosen[item.key], estimates[item.key] = place, seconds
						UpdateRow(item.key)
					end
				end
			end
		end, function()
			ranking = nil
			if latest then
				again = false
				Rank()
			end
		end)
	end
end

-- A fresh look at the player's place: zones change and the ticker both come through here.
function Refresh()
	if not visible then
		return
	end
	---@cast panel -?
	---@cast list -?
	---@cast emptyText -?
	---@cast content -?
	local state = ns.NearbyServices.State()
	local world = ns.NearbyServices.PlayerWorld()
	sections = world and state == "ready" and ns.NearbyServices.Sections(world, query, collapsed, estimates) or {}
	rowsByKey = {}
	local top = 0
	local rowAt, betterAt, headerAt, dividerAt = 0, 0, 0, 0
	for _, section in ipairs(sections) do
		headerAt = headerAt + 1
		local header = headers[headerAt] or Row.CreateHeader(list, ToggleSection)
		headers[headerAt] = header
		header.key = section.section
		header.Name:SetText(section.label)
		header.Count:SetText(tostring(section.count))
		header.CollapseButton:UpdateCollapsedState(section.collapsed)
		header:SetPoint("TOPLEFT", 6, -top)
		header:SetPoint("TOPRIGHT", -6, -top)
		header:Show()
		top = top + HEADER_HEIGHT + HEADER_GAP
		if not section.collapsed then
			for _, entry in ipairs(section.rows) do
				if entry.apart then
					dividerAt = dividerAt + 1
					local divider = dividers[dividerAt] or Row.CreateDivider(list)
					dividers[dividerAt] = divider
					divider:SetPoint("TOPLEFT", 6, -top)
					divider:SetPoint("TOPRIGHT", -6, -top)
					divider:Show()
					top = top + DIVIDER_HEIGHT
				end
				local row, indent, height
				if entry.tier then
					betterAt = betterAt + 1
					row = betterRows[betterAt] or Row.CreateBetterRow(list, Go)
					betterRows[betterAt] = row
					indent, height = BETTER_INDENT, BETTER_HEIGHT
				else
					rowAt = rowAt + 1
					row = rows[rowAt] or Row.CreateRow(list, SetOnMap, Go)
					rows[rowAt] = row
					indent, height = 0, ROW_HEIGHT
				end
				row.id = entry.id
				row.key = entry.group.key
				row.group = entry.group
				row.foreign = entry.foreign
				row.unreachable = noWay[entry.id]
				row.place = chosen[entry.id]
				if not entry.foreign then
					row.place = row.place or entry.npc
				end
				row.seconds = estimates[entry.id]
				row.query = query
				rowsByKey[entry.id] = row
				Row.Paint(row, OnMap)
				row:SetPoint("TOPLEFT", 6 + indent, -top)
				row:SetPoint("TOPRIGHT", -6, -top)
				row:Show()
				top = top + height + ROW_GAP
			end
		end
	end
	for at = rowAt + 1, #rows do
		rows[at]:Hide()
	end
	for at = betterAt + 1, #betterRows do
		betterRows[at]:Hide()
	end
	for at = headerAt + 1, #headers do
		headers[at]:Hide()
	end
	for at = dividerAt + 1, #dividers do
		dividers[at]:Hide()
	end
	-- An empty list says why: still loading, QuestieDB missing or broken, or here is nothing to offer.
	local status
	if state ~= "ready" then
		status = STATUS[state]
	elseif not world then
		status = L["Your position is unavailable"]
	elseif #sections == 0 then
		status = L["No services nearby."]
	end
	emptyText:SetText(status or "")
	emptyText:SetShown(status ~= nil)
	if status then
		local y = top > 0 and -top - GROUP_GAP or -8
		emptyText:SetPoint("TOPLEFT", 10, y)
		emptyText:SetPoint("TOPRIGHT", -10, y)
	end
	---@cast content -?
	content:SetHeight(LIST_TOP + top + PAD)
	if scrollContent then
		scrollContent:SetSize(panel:GetWidth(), LIST_TOP + top + PAD)
	end
	---@cast subtitle -?
	local where = Where()
	subtitle:SetShown(where ~= nil)
	subtitle:SetText(where or "")
end

-- A map-menu change updates visible row checkboxes without moving the scroll offset.
ns.RefreshServiceFilters = Refresh

---@param shown boolean
local function StartTicker(shown)
	if shown then
		if not ticker then
			local ticks = 0
			ticker = C_Timer.NewTicker(TICK, function()
				if visible then
					ticks = ticks + 1
					local refresh = ticks == REFRESH_TICKS
					if refresh then
						ticks = 0
						Refresh()
					end
					-- Keep the current measure while it answers for this spot. Journey searches have priority.
					local map = ns.NearbyServices.PlayerUi()
					local searching = ns.JourneyStatus and ns.JourneyStatus()
					local moved = map ~= rankedMap or measuring and not ns.NearbyServices.Holds(measuring)
					if not searching and (moved or refresh and (not measuring or (unsettled and not ranking))) then
						Queue(true)
					end
				end
			end)
		end
	elseif ticker then
		ticker:Cancel()
		ticker = nil
	end
end

-- Keep the visible times during a subzone change while ranking from the new spot.
function Requeue(clear)
	if clear then
		estimates, chosen, noWay = {}, {}, {}
	end
	Refresh()
	Queue()
end

-- A travel policy, profession filter or rebuilt index can make every answer wrong: clear and rank again while shown.
function ns.ServicesChanged()
	if visible then
		Requeue(true)
	end
end

-- Whether the Nearby services tab sits in the shared quest log column. Another addon may need that space, and the
-- column belongs to ForeverCore, so it is asked to take our tab out rather than the tab frame being hidden: the key
-- stays registered, so /spfnear and the tracking menu still open the panel (cjber/forever-core#583).
function ns.RefreshNearbyTab()
	ForeverCore.QuestLogTabs.SetTabShown("services", not ns.db or ns.db.nearbyTab ~= false)
end

local function Attach()
	local map = QuestMapFrame
	panel = CreateFrame("Frame", "ShortestPathForeverServicesPanel", map)
	panel:SetPoint("TOPLEFT", map.ContentsAnchor)
	panel:SetPoint("BOTTOMRIGHT", map.ContentsAnchor, -22, 0)
	panel:SetFrameLevel(map:GetFrameLevel() + 20)
	panel:EnableMouse(true)
	panel:Hide()
	local background = panel:CreateTexture(nil, "BACKGROUND")
	background:SetPoint("TOPLEFT", 0, -TOP_BAR)
	background:SetPoint("BOTTOMRIGHT")
	BuildContent(panel)
	Art.CoverFrame(panel, background, "QuestLog-main-background", 0, TOP_BAR)
	panel:RegisterEvent("ZONE_CHANGED")
	panel:RegisterEvent("ZONE_CHANGED_INDOORS")
	panel:RegisterEvent("ZONE_CHANGED_NEW_AREA")
	panel:SetScript("OnEvent", function(_, event)
		if visible then
			Requeue(event == "ZONE_CHANGED_NEW_AREA")
		end
	end)
	-- The panel sets no show or hide script because it lives under the world map (#158); the tab module reports when
	-- the player can see it through `shown`.
	local function Shown(shown)
		visible = shown
		if shown then
			ns.NearbyServices.Request()
			Requeue(true)
			StartTicker(true)
		else
			StopRanking()
			StartTicker(false)
		end
	end
	local tab = ForeverCore.QuestLogTabs.Register("services", {
		name = "ShortestPathForeverServicesTab",
		tooltip = L["Nearby services"],
		panel = panel,
		order = 20,
		shown = Shown,
		safeCall = ns.core.SafeCall,
	})
	ns.RefreshNearbyTab()
	Art.Fit(tab.Icon, SERVICES_ATLAS, TAB_ICON, TAB_ICON)
	ns.NearbyServices.OnReady(ns.ServicesChanged)
end

if EventUtil and EventUtil.ContinueOnAddOnLoaded then
	EventUtil.ContinueOnAddOnLoaded("Blizzard_WorldMap", Attach)
end

-- The saved setting arrives with the character, after this file loads: apply it once it is there, so a tab turned off
-- stays off when the map loads later.
ns.Init(ns.RefreshNearbyTab)
