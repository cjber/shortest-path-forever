-- The guided waypoint's tooltip: the leg's destination in place of the client's generic "Map Pin", on the minimap and
-- the world map, with the journey's goal under an intermediate hop, and only while Guide owns the waypoint.
local dir = arg[0]:match("^(.*)/") or "tests"

-- The whole-client layer runs against checksum-pinned Blizzard source, which tests/ui.sh fetches.
-- Every spec runs the fetch: it checksums each pinned file and fetches any that is missing, so a spec started while
-- another is still fetching never reads a file that is not there yet.
do
	local ok = os.execute("bash tools/fetch_blizzard_ui.sh")
	assert(ok == true or ok == 0, "could not fetch the pinned Blizzard UI fixture for tests/waypoint_label_spec.lua")
end

local source = ""
for _, part in ipairs({ "ui_client.lua", "ui_client_apis.lua", "ui_map.lua" }) do
	local file = assert(io.open(dir .. "/" .. part))
	source = source .. file:read("*a")
	file:close()
end

local setup = [[
setMapShown(true)
posX, posY, posMap, facing = 0, 0, 1, 0
ns.CurrentRide = noop
-- These cases exercise the leg labels shown while the waypoint marks bends.
ns.db.guideStops = false
local mid = { map=1, x=300, y=100, label="Dock" }
ns.Planner.Plan = function(o)
 return {now=o.now, arrive=o.now+200000, legs={
  {mode="walk", from=o.from, to=mid, yards=300, depart=o.now, arrive=o.now+100000},
  {mode="walk", from=mid, to=o.to, yards=300, depart=o.now+100000, arrive=o.now+200000},
 }}
end
path.draw = function(a, b)
 return {a, {map=1,x=150,y=100}, mid, b}
end
local function start()
 posX, posY, posMap = 0, 0, 1
 mapID, cursorX, cursorY = 1414, 0.5, 0.452
 assert(clickHandlers[1](map, "LeftButton"))
 settle()
 assert(ns.IsJourneyGuided() and waypoint and supertracked)
end
]]

local fixture = source:gsub('fireEvent%("ADDON_LOADED", "ShortestPathForever"%)', function()
	return '\nwaypointProvider:RefreshAllData()\nfireEvent("ADDON_LOADED", "ShortestPathForever")'
		-- Login reads TOC metadata; the remaining checks retain the client addon-loading API.
		.. '\n_G.C_AddOns = { GetAddOnMetadata = function() return "@project-version@" end,'
		.. " IsAddOnLoaded = function() return false end, LoadAddOn = C_AddOns.LoadAddOn }"
		.. '\nfireEvent("PLAYER_LOGIN")\n_G.C_AddOns = { IsAddOnLoaded = function() return false end,'
		.. " LoadAddOn = C_AddOns.LoadAddOn }"
end, 1)

local body = [[
local guide = ns.JourneyGuide
assert(type(guide.WaypointNames) == "function", "JourneyGuide must name the waypoint it owns")
local callbacks = tooltipCallbacks[Enum.TooltipDataType.MinimapMouseover]
assert(callbacks and #callbacks > 0, "the minimap waypoint tooltip must be hooked")

start()
local title, goalTitle = guide.WaypointNames()
assert(title == "Dock", "the waypoint names the leg's destination, got " .. tostring(title))
assert(goalTitle and goalTitle:find("^Journey to "), "an intermediate hop also names the journey's goal")

GameTooltip_SetTitle(GameTooltip, MAP_PIN_SHARING)
guide.NameWaypointTooltip(GameTooltip, true)
assert(GameTooltipTextLeft1:GetText() == "Dock", "the map's waypoint title names the leg's destination")
assert(tip[#tip] == "  " .. goalTitle, "the map's waypoint adds the journey's goal under a hop")

-- The minimap's client tooltip is the real "Map Pin" (MAP_PIN), not the map pin's "Map Pin Sharing".
GameTooltip:SetOwner(UIParent, "ANCHOR_CURSOR")
GameTooltip_SetTitle(GameTooltip, MAP_PIN)
for _, post in ipairs(callbacks) do
 post(GameTooltip)
end
assert(GameTooltipTextLeft1:GetText() == "Dock", "the minimap's waypoint title names the leg's destination")
assert(tip[#tip - 1] == "  " .. goalTitle, "the minimap's waypoint adds the journey's goal under a hop")
-- The minimap's click hint (Journey/JourneyInput.lua) joins every minimap tooltip, after Guide's lines.
local clickHint = "Shift%-click to plan a journey here"
assert(tip[#tip]:find(clickHint), "then the minimap's own click hint, got " .. tostring(tip[#tip]))

-- Model the reported hook context, where canaccessvalue succeeds but the comparison throws.
-- Both operands use the same metatable so Lua 5.1 invokes __eq.
local readablePin = MAP_PIN
local secretTitle = setmetatable({}, {
	__eq = function()
		error("attempt to compare a secret string value", 0)
	end,
})
local canAccess = canaccessvalue
_G.canaccessvalue = function(value)
	return rawequal(value, secretTitle) or canAccess(value)
end
_G.issecretvalue = function(value)
	return rawequal(value, secretTitle)
end
MAP_PIN = setmetatable({}, getmetatable(secretTitle))
local tooltipLine = GameTooltipTextLeft1
local getText = tooltipLine.GetText
local titleReads = 0
tooltipLine.GetText = function(self)
	titleReads = titleReads + 1
	return getText(self)
end
GameTooltip:SetOwner(CreateFrame("Button"), "ANCHOR_CURSOR") -- Questie owns the tooltip during hover.
GameTooltip_SetTitle(GameTooltip, "Questie quest")
GameTooltipTextLeft1:SetText(secret(secretTitle))
for _, post in ipairs(callbacks) do
	post(GameTooltip)
end
assert(titleReads == 0, "the waypoint hook never reads the Questie tooltip's title")
assert(rawequal(getText(tooltipLine), secretTitle), "Questie's title survives minimap post-processing")

GameTooltip:SetOwner(UIParent, "ANCHOR_CURSOR")
GameTooltip_SetTitle(GameTooltip, "Tracked minimap object")
tooltipLine:SetText(secretTitle)
for _, post in ipairs(callbacks) do
	post(GameTooltip)
end
assert(rawequal(getText(tooltipLine), secretTitle), "the stock minimap tooltip also keeps a secret title")
tooltipLine.GetText = getText
_G.canaccessvalue = canAccess
_G.issecretvalue = nil
MAP_PIN = readablePin

-- A pin the player places is not Guide's, so the client's own title and lines stay.
ns.ClearJourney()
C_Map.SetUserWaypoint(UiMapPoint.CreateFromCoordinates(1414, 0.7, 0.8, 42))
GameTooltip_SetTitle(GameTooltip, MAP_PIN)
for _, post in ipairs(callbacks) do
 post(GameTooltip)
end
assert(GameTooltipTextLeft1:GetText() == MAP_PIN, "a player's own pin keeps the minimap's title")
assert(#tip == 2 and tip[2]:find(clickHint), "a player's own pin keeps the client's lines, then the click hint")

-- The final leg already ends where our own goal pin stands, so only the destination line is needed.
start()
local goal = ns.JourneyGoal()
guide.To(goal, nil, goal, { mode="walk", from=goal, to=goal })
local finalTitle, finalGoal = guide.WaypointNames()
assert(finalTitle and not finalGoal, "a leg ending at the goal adds no second line")
]]

local run = assert(
	loadstring(
		"_G.ShortestPathForeverDB, _G.ShortestPathForeverCharDB = nil, nil\n"
			.. fixture
			.. setup
			.. body
			.. '\nassert(#errors == 0, table.concat(errors, "\\n"))',
		"waypoint label"
	)
)
local ok, err = pcall(run)
assert(ok, err)
print("waypoint label: ok")
