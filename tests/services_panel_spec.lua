-- UI/ServicesPanel.lua against a stub quest log and client: the tab registers once with its order, selecting the tab
-- shows the panel, a refresh keeps the ScrollFrame's offset and only a new search query scrolls back to the top.
local frame, region, created, fontStrings = assert(loadfile("tests/services_panel_frames.lua"))()
local tickers = {}
local panel

local function byTemplate(template)
	for _, f in ipairs(created) do
		if f.template == template then
			return f
		end
	end
end

-- The path queue: a job runs on a later frame, never in the frame that asked; pump() is that frame.
local runs = {}
local function pump()
	while #runs > 0 do
		local job = table.remove(runs, 1)
		if not job.cancelled then
			local a, b = job.fn(job)
			job.done = true
			if job.callback then
				job.callback(a, b, job)
			end
		end
	end
end
local function ranking()
	for _, job in ipairs(runs) do
		if not job.cancelled then
			return true
		end
	end
	return false
end
local ns = {
	Path = {
		Run = function(fn, callback)
			local job = { fn = fn, callback = callback }
			runs[#runs + 1] = job
			return job
		end,
		Cancel = function(job)
			job.cancelled = true
		end,
	},
	EstimateIn = function()
		return 10
	end,
	Init = function() end,
	NearbyChoice = {
		SHORTLIST = 5,
		Travel = function() end,
	},
	db = { nearbyTab = true, townServices = "off" },
	L = setmetatable({}, {
		__index = function(_, key)
			return key
		end,
	}),
}
ns.TownServiceFilterable = function(group)
	return group.section ~= "entrances" and group.key ~= "flight"
end
ns.TownServiceGroupShown = function()
	return true
end
ns.TownServiceOnMap = function()
	return true
end
ns.FormatCountdown = function(ms)
	local seconds = math.ceil(ms / 1000)
	return string.format("%d:%02d", math.floor(seconds / 60), seconds % 60)
end
local groups = {
	{ section = "vendors", key = "arrows", label = "Arrows", icon = 2512 },
	{ section = "vendors", key = "bank", label = "Bank", icon = 4496 },
	{ section = "trainers", key = "class", label = "Class trainer", icon = "Class", iconFile = 136249 },
	{
		section = "services",
		key = "cooking",
		label = "Cooking fire",
		art = "CookingFire",
		tip = "A permanent fire for cooking recipes that need one.",
	},
	{ section = "entrances", key = "entrance:36", label = "The Deadmines", icon = "questlog-questtypeicon-dungeon" },
}
local places = {
	arrows = { { id = 1, name = "Dalmond", title = "General Goods", map = 100, x = 0.1, y = 0.1 } },
	bank = { { id = 2, name = "Karus", title = "Banker", map = 100, x = 0.2, y = 0.2 } },
	class = { { id = 3, name = "Mage trainer", title = "Mage Trainer", map = 100, x = 0.3, y = 0.3 } },
	cooking = { { id = 5, name = "Campfire", map = 100, x = 0.4, y = 0.4 } },
	["entrance:36"] = {
		{ id = 36, name = "The Deadmines", title = "Westfall", map = 100, x = 0.9, y = 0.9, entrance = 36 },
	},
}
-- The better trip under Arrows: Jagged Arrow from a vendor farther off, with a time of its own.
local far = { id = 4, name = "Jin'sora", title = "Bow Merchant", map = 1454, x = 0.5, y = 0.5 }
local shortlisted = {}
local navigated
-- The item tooltip a row's icon shows, and Shift-click's link.
local shift, linked = false, nil
local tooltip = { shown = false }
function tooltip:SetOwner(owner)
	self.owner = owner
end
function tooltip:SetText(text)
	self.text = text
end
function tooltip:SetItemByID(itemID)
	self.itemID = itemID
end
function tooltip:SetBetter(itemID, place)
	self.better = { itemID = itemID, place = place }
end
function tooltip:Show()
	self.shown = true
end
function tooltip:Hide()
	self.shown, self.owner = false, nil
end
function tooltip:IsOwned(owner)
	return self.owner == owner
end
ns.Art = {
	Icon = function(texture, file)
		texture.icon = file
	end,
	Fit = function(texture, atlas, width, height)
		texture.fit = { atlas = atlas, width = width, height = height }
	end,
	GroupArt = function(texture, group)
		texture.icon = "art:" .. group.art
	end,
	RowArt = function() end,
	Band = function() end,
	CoverFrame = function() end,
}
local onReady
local catalogueState, demandCalls, catalogueReads = "idle", 0, 0
local sectionReads = 0
ns.NearbyServices = {
	Request = function()
		demandCalls = demandCalls + 1
		if catalogueState == "idle" then
			catalogueReads = catalogueReads + 1
			catalogueState = "ready"
		end
	end,
	State = function()
		return catalogueState
	end,
	PlayerWorld = function()
		return { map = 1, x = 0, y = 0 }
	end,
	PlayerUi = function()
		return 100, 0.1, 0.1
	end,
	Sections = function(_, query)
		sectionReads = sectionReads + 1
		local list = {}
		for _, section in ipairs({ "vendors", "trainers", "services", "entrances" }) do
			local rows = {}
			for _, group in ipairs(groups) do
				local place = places[group.key][1]
				local match = query == "" or group.label:lower():find(query:lower(), 1, true) ~= nil
				if group.section == section and match then
					rows[#rows + 1] = { id = group.key, group = group, npc = place }
					if group.key == "arrows" and query == "" then
						rows[#rows + 1] = { id = "better:arrows", group = group, npc = far, tier = 40 }
					end
				end
			end
			if #rows > 0 then
				list[#list + 1] = { section = section, label = section, count = 0, collapsed = false, rows = rows }
			end
		end
		return list
	end,
	Shortlist = function(key, _, _, _, tier)
		shortlisted[#shortlisted + 1] = { key = key, tier = tier }
		return { (tier and far) or places[key][1] }
	end,
	MeasureWalks = function(_, callback)
		callback({})
	end,
	Pause = function() end,
	Holds = function()
		return false
	end,
	Cancel = function(job)
		ns.Path.Cancel(job)
	end,
	Rank = function(candidates)
		return {
			Step = function()
				return candidates[1], candidates[1] == far and 372 or 31, false
			end,
		}
	end,
	Detail = function(_, place)
		return place.entrance and place.title or place.name
	end,
	-- The arrow row names Razor Arrow, as a level 25 hunter's would; the others name no goods.
	Goods = function(key, place)
		return key == "arrows" and { place == far and 11285 or 3030 } or nil
	end,
	ItemName = function(itemID)
		return itemID == 11285 and "Jagged Arrow" or "Razor Arrow"
	end,
	Zone = function(place)
		return place == far and "Orgrimmar" or nil
	end,
	BetterTooltip = function(tip, itemID, place)
		tip:SetBetter(itemID, place)
	end,
	Navigate = function(key, place)
		navigated = { key = key, place = place }
	end,
	OnReady = function(fn)
		onReady = fn
	end,
}
ns.core = { SafeCall = function() end }
local QuestLogTabs = {
	Register = function(key, spec)
		ns.registered = { key = key, spec = spec }
		ns.tab = { Icon = region() }
		return ns.tab
	end,
	-- ForeverCore's shared column takes a registered tab out or puts it back (UI/QuestLogTabs.lua: SetTabShown). The
	-- panel keeps its state, so Select still opens a hidden tab's panel, as /spfnear and the tracking menu do.
	SetTabShown = function(key, shown)
		if not (ns.registered and ns.registered.key == key) then
			return false
		end
		ns.tabHidden = shown == false
		ns.tabShownCalls[#ns.tabShownCalls + 1] = { key = key, shown = shown }
		return true
	end,
	Select = function(key)
		if ns.registered and ns.registered.key == key then
			ns.registered.spec.panel:Show()
			if ns.registered.spec.shown then
				ns.registered.spec.shown(true)
			end
		end
	end,
}
ns.tabShownCalls = {}
local map = frame("Frame", "QuestMapFrame")
map.ContentsAnchor = frame("Frame", "ContentsAnchor", map)
map.sized, map.ContentsAnchor.sized = true, true
local loaded
local env = setmetatable({
	QuestMapFrame = map,
	CreateFrame = frame,
	C_Item = {
		GetItemIconByID = function(itemID)
			return "icon:" .. itemID
		end,
		GetItemInfo = function(itemID)
			return "Razor Arrow", "|Hitem:" .. itemID .. "|h[Razor Arrow]|h"
		end,
		GetItemQualityByID = function()
			return 1
		end,
		GetItemQualityColor = function(quality)
			assert(quality == 1)
			return 1, 1, 1, "ffffffff"
		end,
	},
	GameTooltip = tooltip,
	HandleModifiedItemClick = function(link)
		if shift then
			linked = link
			return true
		end
		return false
	end,
	C_Timer = {
		NewTicker = function(seconds, callback)
			local ticker = { seconds = seconds, callback = callback, cancelled = false }
			function ticker:Cancel()
				self.cancelled = true
			end
			tickers[#tickers + 1] = ticker
			return ticker
		end,
		After = function() end,
	},
	EventUtil = {
		ContinueOnAddOnLoaded = function(name, callback)
			assert(name == "Blizzard_WorldMap", name)
			loaded = callback
		end,
	},
	GetZoneText = function()
		return "Darkshore"
	end,
	GetSubZoneText = function()
		return "Auberdine"
	end,
	NORMAL_FONT_COLOR = { r = 1, g = 0.82, b = 0 },
	ShortestPathForever = {
		API = {
			Estimate = function()
				return 10
			end,
			Navigate = function() end,
		},
	},
	InCombatLockdown = function()
		return false
	end,
}, { __index = _G })
env._G = env
env.ForeverCore = { QuestLogTabs = QuestLogTabs }
setfenv(assert(loadfile("UI/ServicesRow.lua")), env)("ShortestPathForever", ns)
setfenv(assert(loadfile("UI/ServicesPanel.lua")), env)("ShortestPathForever", ns)
-- ServicesChanged before Blizzard_WorldMap loads must be a safe no-op.
ns.ServicesChanged()
assert(loaded, "the panel waits for Blizzard_WorldMap")
loaded()
panel = ns.registered and ns.registered.spec.panel
assert(ns.registered.key == "services", "registered under its own key")
assert(ns.registered.spec.order == 20, "its tab order")
assert(ns.registered.spec.name == "ShortestPathForeverServicesTab", "its tab name")
local fit = ns.tab.Icon.fit
assert(fit and fit.atlas == "Banker" and fit.width == 32 and fit.height == 32, "the tab shows the bank bags at 32")
assert(ns.registered.spec.tooltip == "Nearby services", "its tooltip")
assert(panel and not panel:IsShown(), "the panel starts hidden")
-- The tab belongs to ForeverCore's shared column, so the setting asks core to take it out or put it back. The key
-- stays registered either way, so /spfnear and the tracking menu still open the services with the tab off.
assert(ns.RefreshNearbyTab, "the setting has a way to apply itself")
assert(
	ns.tabShownCalls[1] and ns.tabShownCalls[1].key == "services" and ns.tabShownCalls[1].shown == true,
	"the tab shows at load, as it does by default"
)
ns.db.nearbyTab = false
ns.RefreshNearbyTab()
assert(
	ns.tabShownCalls[#ns.tabShownCalls].key == "services" and ns.tabShownCalls[#ns.tabShownCalls].shown == false,
	"turning the setting off asks core to hide the tab"
)
assert(ns.tabHidden, "the tab is out of the column")
ns.db.nearbyTab = true
ns.RefreshNearbyTab()
assert(
	ns.tabShownCalls[#ns.tabShownCalls].shown == true and not ns.tabHidden,
	"turning the setting back on restores the tab"
)

local search = assert(byTemplate("SearchBoxTemplate"), "a search box")
local scroll = assert(byTemplate("ScrollFrameTemplate"), "a scroll frame")
assert(search.Instructions.text == "Search services and goods", "the search placeholder")
ns.registered.spec.shown(false)
panel.scripts.OnEvent(panel, "ZONE_CHANGED")
assert(demandCalls == 0 and catalogueReads == 0, "closed panel and unrelated events never demand")
local state = ns.NearbyServices.State
ns.NearbyServices.State = function()
	assert(demandCalls > 0, "direct tab requests before Requeue reads state")
	return state()
end
env.ForeverCore.QuestLogTabs.Select("services")
assert(demandCalls == 1 and catalogueReads == 1, "direct tab is the first demand with town services off")
assert(panel:IsShown(), "selecting the tab shows the panel")
assert(#created > 4, "the panel built its frames")

-- The client draws a frame, and everything on it, only once it can work out its height: from SetHeight, SetSize or
-- SetAllPoints, or from anchors on two different rows (a top corner and a bottom corner, say). A frame stretched by
-- its two top corners alone has none, so the list and its rows vanished in game.
local ROWS = { TOPLEFT = "top", TOP = "top", TOPRIGHT = "top", LEFT = "middle", CENTER = "middle", RIGHT = "middle" }
for _, f in ipairs(created) do
	if not f.sized and f.frameType ~= "ScrollFrame" and f.frameType ~= "Slider" then
		local rows, count = {}, 0
		for _, point in ipairs(f.points) do
			local row = ROWS[point[1]] or "bottom"
			if not rows[row] then
				rows[row], count = true, count + 1
			end
		end
		assert(count >= 2, "a panel frame has a height: " .. tostring(f.name or f.frameType))
	end
end
assert(#tickers == 1 and tickers[1].seconds == 1, "a one second movement ticker starts while shown")
assert(ranking() and not panel.scripts.OnUpdate, "ranking starts while shown, as a path job")

-- A refresh while open, from a zone change, leaves the player's scroll offset alone.
scroll:SetVerticalScroll(42)
assert(panel.scripts.OnEvent, "zone changes are registered")
panel.scripts.OnEvent(panel, "ZONE_CHANGED")
assert(scroll:GetVerticalScroll() == 42, "a refresh keeps the scroll offset")

-- Only a change of the search query scrolls back to the top.
search:SetText("bank")
assert(scroll:GetVerticalScroll() == 0, "a new query scrolls back to the top")
assert(panel:IsShown(), "searching keeps the panel open")
assert(tickers[1].cancelled == false, "the ticker still runs while shown")
assert(ranking(), "searching requeues the ranking")

-- A row's icon is the goods it names: over it, the item's own tooltip with the row still lit; Shift-click links the
-- item, a plain click goes there. A row that names no goods keeps its group's icon and shows no tooltip.
search:SetText("")
local arrowRow, bankRow
for _, f in ipairs(created) do
	if f.key == "arrows" and f.Item and not f.Badge then
		arrowRow = f
	elseif f.key == "bank" and f.Item then
		bankRow = f
	end
end
local trainerRow
for _, f in ipairs(created) do
	if f.group and f.group.key == "class" then
		trainerRow = f
	end
end
assert(trainerRow and trainerRow.Icon.icon == 136249, "a service row draws its content file without an item lookup")
assert(arrowRow and arrowRow.itemID == 3030 and arrowRow.Icon.icon == "icon:3030", "the arrow row shows Razor Arrow")
arrowRow.Item.scripts.OnEnter(arrowRow.Item)
assert(tooltip.shown and tooltip.itemID == 3030 and tooltip:IsOwned(arrowRow.Item), "its icon shows the item tooltip")
assert(arrowRow.highlightLocked, "and keeps the row lit")
arrowRow.Item.scripts.OnLeave(arrowRow.Item)
assert(not tooltip.shown and not arrowRow.highlightLocked, "leaving hides both")
shift = true
arrowRow.Item.scripts.OnClick(arrowRow.Item)
assert(linked and linked:find("Hitem:3030", 1, true) and not navigated, "Shift-click links the item")
shift = false
arrowRow.Item.scripts.OnClick(arrowRow.Item)
assert(navigated and navigated.key == "arrows", "a plain click on the icon goes there")
navigated = nil
assert(bankRow and bankRow.itemID == nil, "the bank row names no goods")
bankRow.Item.scripts.OnEnter(bankRow.Item)
assert(not tooltip.shown and bankRow.highlightLocked, "and its icon shows no tooltip, only the row's light")
bankRow.Item.scripts.OnLeave(bankRow.Item)

-- A dungeon or raid row names the instance, its zone under it, and wears the client's dungeon mark at its own size.
local raidRow
for _, f in ipairs(created) do
	if f.key == "entrance:36" and f.Item then
		raidRow = f
	end
end
assert(raidRow and raidRow.Label.text == "The Deadmines", "a dungeon row names the instance")
assert(
	raidRow.Icon.fit and raidRow.Icon.fit.atlas == "questlog-questtypeicon-dungeon",
	"with the client's dungeon mark, at its own size"
)
assert(raidRow.Detail.text == "Westfall", "and the zone under the instance")

-- A permanent cooking fire row wears the addon's own art and one line saying what it is for.
local cookingRow
for _, f in ipairs(created) do
	if f.key == "cooking" and f.Item then
		cookingRow = f
	end
end
assert(cookingRow and cookingRow.Label.text == "Cooking fire", "a cooking fire row names the service")
assert(cookingRow.Icon.icon == "art:CookingFire", "and wears the addon's own campfire, not another service's mark")
assert(cookingRow.Detail.text == "Campfire", "with the station's own name under it")
cookingRow.scripts.OnEnter(cookingRow)
assert(
	tooltip.shown and tooltip.text == "A permanent fire for cooking recipes that need one.",
	"and a one-line tooltip over the row"
)
cookingRow.scripts.OnLeave(cookingRow)
assert(not tooltip.shown, "leaving hides the cooking fire's tooltip")

-- Better goods farther away: a one-line row right under Arrows, its item icon wearing the client's upgrade arrow, its
-- goods and their zone, and a time of its own from its own ranking.
local betterRow
for _, f in ipairs(created) do
	if f.Badge and f:IsShown() then
		betterRow = f
	end
end
assert(betterRow and betterRow.id == "better:arrows" and betterRow.key == "arrows", "a better trip's row")
assert(betterRow.height == 28 and betterRow.Icon.icon == "icon:11285", "one line, with Jagged Arrow's icon")
local badge = betterRow.Badge.fit
assert(badge and badge.atlas == "bags-greenarrow" and badge.width == 11, "and the upgrade arrow on it")
assert(betterRow.Label.text == "|cffffffffJagged Arrow|r · Orgrimmar", "the goods in their colour, and the zone")
local under = betterRow.points[1]
assert(under[1] == "TOPLEFT" and under[2] == 22 and under[3] == -(22 + 4 + 44 + 2), "indented under Arrows")
pump()
local tiers = {}
for _, call in ipairs(shortlisted) do
	tiers[call.key .. ":" .. tostring(call.tier)] = true
end
assert(tiers["arrows:40"] and tiers["arrows:nil"], "the trip is ranked at its tier, apart from the row above")
assert(arrowRow.Time.text == "0:31" and betterRow.Time.text == "6:12", "each shows its own time")
betterRow.scripts.OnEnter(betterRow)
assert(tooltip.shown and tooltip.better.itemID == 11285 and tooltip.better.place == far, "it says why, and where")
betterRow.scripts.OnLeave(betterRow)
assert(not tooltip.shown, "leaving hides it")
betterRow.Item.scripts.OnEnter(betterRow.Item)
assert(tooltip.itemID == 11285 and betterRow.highlightLocked, "its icon shows the item's own tooltip")
betterRow.Item.scripts.OnLeave(betterRow.Item)
betterRow.scripts.OnClick(betterRow)
assert(navigated and navigated.key == "arrows" and navigated.place == far, "a click goes to the farther vendor")
navigated = nil
search:SetText("bank")
assert(not betterRow:IsShown(), "a search with no trip hides the row")
search:SetText("")

-- A decided list keeps its paused measure for reuse on the next search.
do
	local services = ns.NearbyServices
	local measure, rank, holds, pause = services.MeasureWalks, services.Rank, services.Holds, services.Pause
	local measured, publish, job, reused = 0, nil, nil, nil
	local bank = places.bank[1]
	local rides = 0
	services.MeasureWalks = function(_, callback, _, _, _, kept)
		reused = kept
		measured, publish, job = measured + 1, callback, { walking = {} }
		return job
	end
	services.Rank = function(candidates, _, _, _, _, _, pending)
		local place = candidates[1]
		if place ~= bank then
			rides = rides + 1
		end
		return {
			exact = place == bank and not (pending and pending[bank]),
			Step = function()
				return place, place == bank and 31 or nil, false
			end,
		}
	end
	services.Holds = function()
		return true
	end
	services.Pause = function(handle)
		handle.paused = true
	end
	search:SetText("bank")
	search:SetText("")
	assert(measured == 2 and publish, "a requeue measures")
	local walks, pending = {}, { [bank] = 5 }
	publish(walks, pending)
	pump()
	assert(rides == 0 and not job.paused, "the shared walks decide before independent rides")
	pending[bank], walks[bank] = nil, 217
	publish(walks)
	pump()
	assert(
		rides > 0 and job.paused and not job.cancelled and not ranking(),
		"a decided list pauses its measure for reuse"
	)
	local reads = sectionReads
	for _ = 1, 9 do
		tickers[1].callback()
	end
	assert(measured == 2 and sectionReads == reads, "movement checks keep the current measure and layout")
	tickers[1].callback()
	assert(measured == 2 and sectionReads == reads + 1, "the ten second layout refresh keeps the measure")
	local paused = job
	search:SetText("bank")
	assert(measured == 3 and reused == paused and reused.paused, "a query hands off the paused measure")
	ns.StopServiceRanking()
	services.MeasureWalks, services.Rank, services.Holds, services.Pause = measure, rank, holds, pause
	search:SetText("bank")
	search:SetText("")
end

-- The tab module reports the panel hidden when another tab, Quests or the map takes it away.
assert(ranking(), "a search ranks again")
ns.registered.spec.shown(false)
assert(tickers[1].cancelled, "shown(false) cancels the ticker")
assert(not ranking(), "shown(false) drops the ranking")
assert(#tickers == 1, "shown(false) starts no ticker")

-- A zone event follows the reported visibility, not the panel frame's own shown flag.
scroll:SetVerticalScroll(42)
panel.scripts.OnEvent(panel, "ZONE_CHANGED")
assert(not ranking() and scroll:GetVerticalScroll() == 42, "a zone change while hidden does nothing")

-- Nothing under the world map may carry a show or hide script (#158), and a resize must not refresh the panel.
for _, event in ipairs({ "OnShow", "OnHide", "OnSizeChanged" }) do
	assert(panel.setScriptCalls[event] == nil, "the panel set a " .. event .. " script")
	assert(panel.hookScriptCalls[event] == nil, "the panel hooked " .. event)
end
-- The loading line sits under the title: every edge the header, list and line stretch by is a top edge, since a bare
-- RIGHT anchor also pins a frame's vertical middle and pulled the header over the line while the list was short.
env.ForeverCore.QuestLogTabs.Select("services")
ns.NearbyServices.State = function()
	return "building"
end
panel.scripts.OnEvent(panel, "ZONE_CHANGED")
local loading
for _, text in ipairs(fontStrings) do
	if text.text == "Loading QuestieDB…" then
		loading = text
	end
end
assert(loading and loading.shown ~= false, "the loading line shows while QuestieDB loads")
local edges = {}
for _, point in ipairs(loading.points) do
	edges[point[1]] = point
	assert(point[1] ~= "RIGHT", "the loading line stretches by its top edge")
end
assert(edges.TOPLEFT and edges.TOPRIGHT, "the loading line spans the list by its top corners")
assert(edges.TOPLEFT[3] == edges.TOPRIGHT[3], "both corners sit on one line")
assert(ns.registered.spec.panel == panel, "the tab keeps the one panel")
assert(not navigated, "a build never navigates by itself")

-- With the tab out of the column, /spfnear and the tracking menu still reach the services: both select the key, and
-- ForeverCore opens a hidden tab's panel rather than dropping the selection.
ns.db.nearbyTab = false
ns.RefreshNearbyTab()
assert(ns.tabHidden, "the tab is out of the column")
env.ForeverCore.QuestLogTabs.Select("services")
assert(panel:IsShown(), "the services stay reachable through /spfnear and the tracking menu")
ns.db.nearbyTab = true
ns.RefreshNearbyTab()
print("services_panel: tab registration, shown, scroll preservation and query reset: ok")

assert(catalogueReads == 1, "repeated direct selections keep the first catalogue read")

-- A first direct selection must discover unavailable catalogues too, before painting its status.
for outcome, message in pairs({
	missing = "Nearby services need the QuestieDB addon.",
	failed = "Nearby services could not read QuestieDB.",
}) do
	ns.registered.spec.shown(false)
	local calls, reads, current = 0, 0, "idle"
	ns.NearbyServices.Request = function()
		calls = calls + 1
		if current == "idle" then
			reads = reads + 1
			current = outcome
		end
	end
	ns.NearbyServices.State = function()
		assert(calls > 0, "first direct tab demand precedes the status read")
		return current
	end
	panel.scripts.OnEvent(panel, "ZONE_CHANGED")
	assert(calls == 0 and reads == 0, "a closed panel does not discover " .. outcome)
	env.ForeverCore.QuestLogTabs.Select("services")
	assert(calls == 1 and reads == 1, "first direct tab discovers " .. outcome)
	local status
	for _, text in ipairs(fontStrings) do
		if text.text == message and text.shown ~= false then
			status = text
		end
	end
	assert(status, "direct tab explains " .. outcome)
	ns.registered.spec.shown(false)
	env.ForeverCore.QuestLogTabs.Select("services")
	assert(calls == 2 and reads == 1, "reopening does not retry " .. outcome)
end
print("services_panel: direct tab demand, ordering and unavailable status: ok")

-- A group whose providers all stand on another continent: before the planner has priced any of them the row names
-- the group and its pending state, never the first candidate's name; a click then plans, and once the planner has
-- failed for every candidate the row says there is no way and starts nothing.
ns.NearbyServices.State = function()
	return "ready"
end
ns.NearbyServices.Request = function() end
ns.registered.spec.shown(true)
local farPlace = { id = 9, name = "Far alchemist", title = "Alchemy Trainer", map = 200, x = 0.5, y = 0.5 }
local farGroup = { section = "trainers", key = "profession:171", label = "Alchemy", icon = "Profession" }
local services = ns.NearbyServices
local origSections, origShortlist, origMeasureWalks, origRank =
	services.Sections, services.Shortlist, services.MeasureWalks, services.Rank
local rankAnswer, rankReason
local travelled, noticed
ns.Notice = function(text)
	noticed = text
end
ns.NearbyChoice = {
	SHORTLIST = 5,
	Travel = function(key, world, query)
		travelled = { key = key, world = world, query = query }
	end,
}
services.Sections = function()
	return {
		{
			section = "trainers",
			label = "Trainers",
			count = 1,
			collapsed = false,
			rows = { { id = "profession:171", group = farGroup, npc = farPlace, foreign = true } },
		},
	}
end
services.Shortlist = function()
	return { farPlace }
end
services.MeasureWalks = function(_, callback)
	callback({})
end
services.Rank = function()
	return {
		best = rankAnswer and farPlace,
		seconds = rankAnswer,
		reason = rankReason,
		exact = rankAnswer ~= nil,
		Step = function()
			return rankAnswer and farPlace, rankAnswer, false
		end,
	}
end
services.Navigate = function(key, place)
	navigated = { key = key, place = place }
end
local function farRow()
	for _, f in ipairs(created) do
		if f.key == "profession:171" and f.Item then
			return f
		end
	end
end
search:SetText("alchemy")
local row = assert(farRow(), "the far group's row is built")
assert(row.Label.text == "Alchemy" and row.Detail.text == "Finding the fastest way…", "the row waits on the planner")
assert(row.place == nil and row.Time.text == "", "and names no NPC or time before the planner answers")
row.scripts.OnClick(row)
assert(travelled and travelled.key == "profession:171", "a click while waiting plans through the ranking")
assert(not navigated, "and starts no journey to the first candidate")
-- A pass still waiting on its walks is not a refusal, even with no estimate yet.
services.MeasureWalks = function(_, callback)
	callback({}, { [farPlace] = 5 })
end
rankAnswer = nil
search:SetText("alche")
pump()
row = assert(farRow())
assert(row.Detail.text == "Finding the fastest way…" and not row.unreachable, "an undecided pass keeps waiting")
travelled = nil
row.scripts.OnClick(row)
assert(travelled, "and a click still plans through the ranking")
services.MeasureWalks = function(_, callback)
	callback({})
end
rankAnswer, rankReason = nil, "unreachable"
search:SetText("alchemy")
pump()
assert(row.Detail.text == "No way there from here.", "no way to any candidate says so on the row")
assert(row.unreachable and row.place == nil, "and names no NPC")
travelled, navigated, noticed = nil, nil, nil
row.scripts.OnClick(row)
assert(
	noticed == "No way there from here." and not navigated and not travelled,
	"a click then says so and does nothing"
)
rankAnswer = 60
search:SetText("alchem")
pump()
row = assert(farRow())
assert(row.place == farPlace and row.Time.text == "1:00", "a found way names the planner's NPC and time")
assert(row.Detail.text == "Far alchemist", "with that NPC's name")
navigated = nil
row.scripts.OnClick(row)
assert(navigated and navigated.key == "profession:171" and navigated.place == farPlace, "and a click goes there")
print("services_panel: a row abroad waits, says when there is no way, then names the planner's choice: ok")

-- A transient answer (loading or combat) leaves a foreign row undecided; the refresh tick ranks it again once
-- nothing is running even though the finished walk measure still Holds.
local origHolds = services.Holds
services.Holds = function()
	return true
end
services.MeasureWalks = function(_, callback)
	return ns.Path.Run(function()
		callback({})
	end)
end
rankAnswer, rankReason = nil, nil
search:SetText("alchemist")
pump()
row = assert(farRow())
assert(row.Detail.text == "Finding the fastest way…" and not row.unreachable, "transient answer stays pending")
rankAnswer = 45
for _ = 1, 10 do
	tickers[#tickers].callback()
end
pump()
row = assert(farRow())
assert(
	row.place == farPlace and row.Time.text == "0:45",
	"refresh tick re-ranks an undecided foreign row once nothing is running"
)
services.Holds = origHolds

-- ServicesChanged clears and ranks again when the panel is visible (policy changes, rebuilt index, profession filter).
rankAnswer, rankReason = nil, "unreachable"
search:SetText("alchemists")
pump()
row = assert(farRow())
assert(row.Detail.text == "No way there from here.", "the row is settled with no way")
ns.ServicesChanged()
row = assert(farRow())
assert(
	row.Detail.text == "Finding the fastest way…" and not row.unreachable,
	"ServicesChanged clears the answer and ranks again"
)

-- A rebuilt index (a level-up outgrowing a trainer) clears the chosen NPC.
rankAnswer, rankReason = 60, nil
search:SetText("alchemis")
pump()
assert(assert(farRow()).place == farPlace, "the row has its NPC")
assert(onReady, "the panel registered for index rebuilds")
onReady()
row = assert(farRow())
assert(row.place == nil and row.Detail.text == "Finding the fastest way…", "a rebuilt index clears the row")
pump()

-- Turning on "Only my professions" in SettingsMapMarks clears and ranks again; RefreshServiceFilters (map checkboxes)
-- only refreshes and keeps the chosen NPC.
rankAnswer, rankReason = 60, nil
search:SetText("alchemi")
pump()
assert(assert(farRow()).place == farPlace, "the row has its NPC")
ns.RefreshMap = function() end
setfenv(assert(loadfile("UI/SettingsMapMarks.lua")), env)("ShortestPathForever", ns)
local onlyProfCallback
ns.SettingsMapMarks.Register({
	Page = function() end,
	Section = function() end,
	Scale = function() end,
	Dropdown = function() end,
	Checkbox = function(key, _, _, onChanged)
		if key == "onlyMyProfessions" then
			onlyProfCallback = onChanged
		end
	end,
})
assert(onlyProfCallback, "SettingsMapMarks registers onlyMyProfessions")
ns.db.onlyMyProfessions = true
ns.RefreshServiceFilters()
assert(assert(farRow()).place == farPlace, "RefreshServiceFilters keeps the chosen NPC")
onlyProfCallback()
row = assert(farRow())
assert(row.place == nil and row.Detail.text == "Finding the fastest way…", "the profession setting clears the row")
pump()
ns.RefreshServiceFilters()
assert(assert(farRow()).place == farPlace, "the map checkboxes keep the answer")
services.Sections, services.Shortlist, services.MeasureWalks, services.Rank =
	origSections, origShortlist, origMeasureWalks, origRank
ns.db.onlyMyProfessions = false
