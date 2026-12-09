-- Each case boots a fresh addon against Blizzard's real waypoint provider, without a game client.
local dir = arg[0]:match("^(.*)/") or "tests"
local source = ""
for _, part in ipairs({ "ui_client.lua", "ui_client_apis.lua", "ui_map.lua" }) do
	local file = assert(io.open(dir .. "/" .. part))
	source = source .. file:read("*a")
	file:close()
end
local setup = [[
setMapShown(true)
posX, posY, posMap, facing = 0, 0, 1, 0
-- These cases check the native waypoint contract, so every bend is marked and the guide writes and tracks the
-- client's marker. A separate case below checks step-end marks.
ns.db.guideStops = false
ns.CurrentRide = noop
ns.Planner.Plan = function(o)
 return {now=o.now, arrive=o.now+200000, legs={{mode="walk", from=o.from, to=o.to,
  yards=1400, depart=o.now, arrive=o.now+200000}}}
end
path.draw = function(a, b)
 return {a, {map=1,x=100,y=100}, {map=1,x=300,y=100}, b}
end
local function start()
 posX, posY, posMap = 0, 0, 1
 mapID, cursorX, cursorY = 1414, 0.5, 0.452
 assert(clickHandlers[1](map, "LeftButton"))
 settle()
 assert(ns.IsJourneyGuided() and waypoint and supertracked)
end
local function record()
 local saved = assert(ns.charDB.guideWaypoint, "Guide must persist ownership of its last write")
 assert(saved.uiMapID == waypoint.uiMapID and saved.x == waypoint.position.x and saved.y == waypoint.position.y)
end
local function nextFrame()
 local queued = pending
 pending = {}
 for _, timer in ipairs(queued) do
  if timer.at <= T then timer.fn() else pending[#pending + 1] = timer end
 end
end
local function refreshMap()
 -- MapCanvas refreshes every provider; native provider ordering must not matter. The addon's own layers redraw on
 -- the next frame of its view (UI/Canvas.lua), after the map's own show.
 for provider in pairs(WorldMapFrame.dataProviders) do provider:RefreshAllData() end
 setMapShown(false)
 setMapShown(true)
end
local function pin(shown)
 nextFrame()
 assert(waypointProvider.pin and waypointProvider.pin:IsShown() == shown, "native pin visibility")
end
local function manual()
 C_SuperTrack.SetSuperTrackedQuestID(71)
 C_Map.SetUserWaypoint(UiMapPoint.CreateFromCoordinates(1414, 0.7, 0.8, 42))
 C_SuperTrack.SetSuperTrackedUserWaypoint(true)
end
local function restored()
 assert(waypoint and waypoint.uiMapID == 1414 and waypoint.position.x == 0.7 and waypoint.position.y == 0.8)
 assert(waypoint.z == 42 and supertracked and trackedQuest == 71, "restore the player's pin and tracking")
 assert(not ns.charDB.guideWaypoint, "restored player pins must not retain Guide ownership")
 pin(true)
end
]]
local failures = {}
local function check(name, beforeLogin, body)
	local fixture = source:gsub('fireEvent%("ADDON_LOADED", "ShortestPathForever"%)', function()
		return beforeLogin
			.. '\nwaypointProvider:RefreshAllData()\nfireEvent("ADDON_LOADED", "ShortestPathForever")'
			-- Login reads TOC metadata; the remaining checks retain the client addon-loading API.
			.. '\n_G.C_AddOns = { GetAddOnMetadata = function() return "@project-version@" end,'
			.. " IsAddOnLoaded = function() return false end, LoadAddOn = C_AddOns.LoadAddOn }"
			.. '\nfireEvent("PLAYER_LOGIN")\n_G.C_AddOns = { IsAddOnLoaded = function() return false end,'
			.. " LoadAddOn = C_AddOns.LoadAddOn }"
	end, 1)
	local run = assert(
		loadstring(
			"_G.ShortestPathForeverDB, _G.ShortestPathForeverCharDB = nil, nil\n"
				.. fixture
				.. setup
				.. body
				.. '\nassert(#errors == 0, table.concat(errors, "\\n"))',
			name
		)
	)
	local ok, err = pcall(run)
	if ok then
		print("waypoint_ui: " .. name .. " ok")
	else
		failures[#failures + 1] = name .. ": " .. err
	end
end

check(
	"right-click on the native waypoint clears its journey",
	"",
	[[
-- The native pin passes RightButton to the canvas.
start()

-- A player waypoint at the journey's destination can stand in for the addon's own journey pin.
C_Map.SetUserWaypoint(UiMapPoint.CreateFromCoordinates(mapID, cursorX, cursorY))
pin(true)
waypointProvider.pin.IsMouseOver = function() return true end
local reported = false
ns.OpenMapReportMenu = function(clickedMap, uiMapID, x, y)
 reported = clickedMap == map and uiMapID == mapID and x == cursorX and y == cursorY
 return true
end
shiftDown, modifierDown = true, true
assert(clickHandlers[1](map, "RightButton") and reported, "Shift-right-click opens the map report")
assert(ns.HasJourney(), "opening the report keeps the journey")
shiftDown, modifierDown = false, false
assert(clickHandlers[1](map, "RightButton"), "consume the right click before the map zooms out")
assert(not ns.HasJourney(), "clear the journey in one click")
]]
)

local orphan = [[
ShortestPathForeverCharDB = {guideWaypoint={uiMapID=1414,x=0.4,y=0.3}}
waypoint = UiMapPoint.CreateFromCoordinates(1414, 0.4, 0.3)
supertracked = true
]]
check(
	"reload orphan cleanup",
	orphan,
	[[
assert(not waypoint and not supertracked, "login must clear Guide's persisted waypoint and tracking")
assert(not ns.charDB.guideWaypoint)
start() record() ns.ClearJourney()
assert(not waypoint and not supertracked, "a new journey must not restore the orphan")
]]
)

-- The player's earlier pin comes back at login: that is the addon giving it back, not a pin to plan to (#1336).
local borrowedOrphan = [[
ShortestPathForeverCharDB = {guideWaypoint={uiMapID=1414,x=0.4,y=0.3,
 borrowed={uiMapID=1414,position={x=0.6,y=0.6}}}}
waypoint = UiMapPoint.CreateFromCoordinates(1414, 0.4, 0.3)
supertracked = true
]]
check(
	"reload restores the player's pin without planning to it",
	borrowedOrphan,
	[[
assert(waypoint and waypoint.position.x == 0.6, "login gives the player's earlier pin back")
assert(not ns.JourneyGoal() and not ns.IsJourneyGuided(), "giving a pin back starts no journey")
]]
)

check(
	"default step-end marks: native waypoint at the destination, the arrow leads",
	"",
	[[
-- The cases above mark every bend; this one restores the default a new player gets (#817).
ns.db.guideStops = true
posX, posY, posMap = 0, 0, 1
mapID, cursorX, cursorY = 1414, 0.5, 0.452
assert(clickHandlers[1](map, "LeftButton"))
settle()
assert(ns.IsJourneyGuided() and ns.HasJourney(), "the journey is still guided")
assert(waypoint and supertracked, "the native waypoint marks the step destination")
assert(math.abs(waypoint.position.x - 0.5) < 1e-6 and math.abs(waypoint.position.y - 0.452) < 1e-6)
record()
assert(arrowFrame:IsShown(), "the screen arrow leads the walk instead")
ns.ClearJourney()
assert(not waypoint and not supertracked)
]]
)

check(
	"entering world and active journey",
	"",
	[[
ns.charDB.guideWaypoint = {uiMapID=1414,x=0.4,y=0.3}
waypoint = UiMapPoint.CreateFromCoordinates(1414, 0.4, 0.3)
supertracked = true
fireEvent("PLAYER_ENTERING_WORLD")
assert(not waypoint and not supertracked, "entering world must clear an orphan")
start()
local current = waypoint
fireEvent("PLAYER_ENTERING_WORLD")
assert(waypoint == current and ns.IsJourneyGuided(), "zone transitions must preserve an active journey")
record() ns.ClearJourney()
]]
)

check(
	"login preserves a different player pin",
	orphan .. [[
waypoint = UiMapPoint.CreateFromCoordinates(1414, 0.7, 0.8, 42)
trackedQuest = 71
]],
	[[
restored()
start() ns.ClearJourney() restored()
]]
)

check(
	"quantized read-back stays owned",
	"",
	[[
-- Turn by turn, so Guide moves along the walk's bends.
start()
waypoint = UiMapPoint.CreateFromCoordinates(1414, waypoint.position.x + 0.00001, waypoint.position.y)
fireEvent("USER_WAYPOINT_UPDATED")
assert(ns.IsJourneyGuided(), "a quarter-yard read-back change must not end Guide")
pin(false)
posX, posY = 100, 100
arrowFrame.scripts.OnUpdate(arrowFrame, 0.1)
local _, world = C_Map.GetWorldPosFromMapPos(waypoint.uiMapID, waypoint.position)
assert(math.abs(world.x - 300) < 0.001, "Guide must still move to the next bend")
record() ns.ClearJourney()
assert(not waypoint and not supertracked and not ns.charDB.guideWaypoint)
]]
)

local reproject = [[
local worldFromMap = C_Map.GetWorldPosFromMapPos
C_Map.GetWorldPosFromMapPos = function(m, v)
 if m == 777 then return worldFromMap(1414, CreateVector2D(v.x / 2, v.y / 2)) end
 return worldFromMap(m, v)
end
]]
check(
	"reprojected read-back clears on end",
	reproject,
	[[
start()
waypoint = UiMapPoint.CreateFromCoordinates(777, waypoint.position.x * 2, waypoint.position.y * 2)
fireEvent("USER_WAYPOINT_UPDATED")
assert(ns.IsJourneyGuided(), "a different map ID for the same world point is still ours")
pin(false)
ns.ClearJourney()
assert(not waypoint and not supertracked, "ending must remove the reprojected Guide point")
assert(not ns.charDB.guideWaypoint)
]]
)

check(
	"reprojected reload orphan",
	reproject .. orphan .. [[
waypoint = UiMapPoint.CreateFromCoordinates(777, 0.8, 0.6)
]],
	[[
assert(not waypoint and not supertracked and not ns.charDB.guideWaypoint)
]]
)

check(
	"yield clears Guide immediately",
	"",
	[[
start()
C_SuperTrack.SetSuperTrackedQuestID(99)
assert(not waypoint and not supertracked, "yield must remove the stale bend immediately")
assert(ns.IsJourneyGuided() and trackedQuest == 99 and not ns.charDB.guideWaypoint)
local calls = waypointCalls
posX, posY = 100, 100
arrowFrame.scripts.OnUpdate(arrowFrame, 0.1)
assert(waypointCalls == calls and arrowFrame.alpha == 1, "yield keeps the existing fallback behavior")
ns.ClearJourney()
assert(not waypoint and trackedQuest == 99)
]]
)

check(
	"yield preserves later tracking and restores a genuine pin",
	"",
	[[
manual() start()
C_SuperTrack.SetSuperTrackedQuestID(99)
assert(not waypoint and not ns.charDB.guideWaypoint)
ns.ClearJourney()
assert(waypoint and waypoint.position.x == 0.7 and waypoint.z == 42 and not supertracked and trackedQuest == 99)
pin(true)
]]
)

check(
	"end restores player pin",
	"",
	[[
manual() start() record() pin(false)
ns.ClearJourney() restored()
start() ns.ToggleJourneyGuide() restored() ns.ClearJourney()
start()
posX = 1190
ShortestPathForeverJourneyDriver.scripts.OnUpdate(ShortestPathForeverJourneyDriver, 0.1)
assert(not ns.HasJourney(), "arrival must end the journey")
restored()
]]
)

check(
	"quest turn-in restores player pin",
	"",
	[[
manual()
C_QuestLog.GetNextWaypointForMap = function() return 0.5, 0.452 end
C_QuestLog.GetTitleForQuestID = function() return "Test quest" end
local quest = {pinTemplate="QuestPinTemplate", GetMap=function() return map end,
 GetQuestID=function() return 7 end, GetStyle=function() return POIButtonUtil.Style.Waypoint end}
mouseFoci = {quest}
assert(pinHandlers[1](map, MapCanvasMixin.MouseAction.Click, "LeftButton"))
assert(ns.IsJourneyGuided() and waypoint and supertracked)
fireEvent("QUEST_TURNED_IN", 7)
assert(not ns.HasJourney())
restored()
]]
)

check(
	"native refresh, map change and reopen",
	"",
	[[
manual() start() pin(false)
refreshMap() pin(false)
mapID = 1415
waypointProvider:OnMapChanged()
assert(not waypointProvider.pin, "a map with no projection has no pin")
mapID = 1414
refreshMap() pin(false)
waypointProvider:OnHide()
waypointProvider:RefreshAllData(true)
waypointProvider:OnShow() refreshMap() pin(false)
ns.ToggleJourneyGuide() restored()
start()
waypointProvider:OnHide()
setMapShown(false)
local acquire = map.AcquirePin
map.AcquirePin = function() error("a closed map must not acquire pins") end
ns.ToggleJourneyGuide()
assert(waypoint and waypoint.position.x == 0.7 and supertracked and not ns.charDB.guideWaypoint)
map.AcquirePin = acquire
setMapShown(true)
waypointProvider:RefreshAllData(true)
waypointProvider:OnShow()
restored()
ns.ClearJourney()
]]
)

check(
	"player pin stays visible before any successful write",
	"",
	[[
manual()
C_Map.SetUserWaypoint = function() return false end
mapID, cursorX, cursorY = 1414, 0.5, 0.452
assert(clickHandlers[1](map, "LeftButton"))
waypointProvider:RefreshAllData()
pin(true)
ns.ToggleJourneyGuide()
pin(true)
assert(not ns.charDB.guideWaypoint)
]]
)

check(
	"manual replacement and removal",
	"",
	[[
manual() start()
local replacement = UiMapPoint.CreateFromCoordinates(1414, 0.2, 0.1)
C_Map.SetUserWaypoint(replacement)
-- A pin the player places is routed: the new pin is the journey's destination (#1336).
assert(ns.IsJourneyGuided() and waypoint == replacement and ns.JourneyGoal())
pin(true)
ns.ClearJourney()
assert(waypoint == replacement)
start() C_Map.ClearUserWaypoint()
assert(not ns.IsJourneyGuided() and not ns.charDB.guideWaypoint)
ns.ClearJourney()
assert(not waypoint, "manual removal must not restore an earlier pin")
]]
)

check(
	"replacement before its deferred event",
	"",
	[[
start()
local replacement = UiMapPoint.CreateFromCoordinates(1414, 0.2, 0.1)
waypoint = replacement
posX, posY = 100, 100
arrowFrame.scripts.OnUpdate(arrowFrame, 0.1)
assert(waypoint == replacement, "a bend update must not overwrite a pending manual replacement")
fireEvent("USER_WAYPOINT_UPDATED")
assert(ns.IsJourneyGuided() and ns.JourneyGoal(), "the replacement pin is routed")
pin(true)
ns.ClearJourney()
assert(waypoint == replacement)
]]
)

check(
	"yield before its deferred event",
	"",
	[[
start()
trackedQuest, supertracked = 99, false
posX, posY = 100, 100
arrowFrame.scripts.OnUpdate(arrowFrame, 0.1)
assert(not waypoint and not supertracked and trackedQuest == 99, "a bend update must honor pending quest tracking")
fireEvent("SUPER_TRACKING_CHANGED")
assert(ns.IsJourneyGuided() and not ns.charDB.guideWaypoint)
ns.ClearJourney()
assert(not waypoint and trackedQuest == 99)
]]
)

check(
	"start never captures an orphan as the player's pin",
	"",
	[[
ns.charDB.guideWaypoint = {uiMapID=1414,x=0.4,y=0.3}
waypoint = UiMapPoint.CreateFromCoordinates(1414, 0.4, 0.3)
supertracked = true
start() record() ns.ClearJourney()
assert(not waypoint and not supertracked and not ns.charDB.guideWaypoint)
]]
)

check(
	"end cleans up before a reprojected event",
	reproject,
	[[
manual() start()
waypoint = UiMapPoint.CreateFromCoordinates(777, waypoint.position.x * 2, waypoint.position.y * 2)
ns.ClearJourney()
restored()
]]
)

check(
	"projection failure releases the persisted point",
	"",
	[[
manual() start() record()
playerUiMap = 778
arrowFrame.scripts.OnUpdate(arrowFrame, 0.1)
assert(not waypoint and not supertracked and not ns.charDB.guideWaypoint)
fireEvent("USER_WAYPOINT_UPDATED")
fireEvent("SUPER_TRACKING_CHANGED")
assert(ns.IsJourneyGuided(), "Guide must recognize its own deferred clear")
playerUiMap = nil
arrowFrame.scripts.OnUpdate(arrowFrame, 0.1)
record() pin(false)
ns.ClearJourney() restored()
]]
)

check(
	"failed restoration still removes Guide",
	"",
	[[
manual() start()
C_Map.SetUserWaypoint = function() return false end
ns.ClearJourney()
assert(not waypoint and not supertracked, "a rejected restoration must not leave Guide's bend behind")
assert(trackedQuest == 71 and not ns.charDB.guideWaypoint)
]]
)

check(
	"hidden arrow releases native guidance without ending journey",
	"",
	[[
start()
ns.db.arrow = false
ns.JourneyGuide.Retarget()
ShortestPathForeverJourneyDriver.scripts.OnUpdate(ShortestPathForeverJourneyDriver, 0.1)
settle()
assert(not waypoint and not supertracked, "hidden directions must remove the native navigation marker")
assert(ns.HasJourney() and ns.IsJourneyGuided(), "hidden directions preserve the journey")
ns.db.arrow = true
ns.JourneyGuide.Retarget()
ShortestPathForeverJourneyDriver.scripts.OnUpdate(ShortestPathForeverJourneyDriver, 0.1)
settle()
assert(waypoint and supertracked, "showing directions resumes the native marker")
]]
)

-- Waypoint UI (github.com/Adaptvx/Waypoint-UI) drives the same native user waypoint. Each body below installs a fake
-- public API and C_AddOns, then starts a journey through the map click like the cases above.
local wpu = [[
_G.C_AddOns = {
 IsAddOnLoaded = function(name) return name == "WaypointUI" end,
 GetAddOnMetadata = function() return "@project-version@" end,
 LoadAddOn = C_AddOns.LoadAddOn,
}
local navTracking, navWaypoint = true, nil
local newCalls, cleared = {}, 0
local originalClear = C_Map.ClearUserWaypoint
C_Map.ClearUserWaypoint = function(...) cleared = cleared + 1; return originalClear(...) end
_G.WaypointUIAPI = { Navigation = {
 IsUserNavigationTracked = function() return navTracking end,
 GetUserNavigation = function() return navWaypoint end,
 NewUserNavigation = function(opts) newCalls[#newCalls + 1] = opts; return true end,
 ClearUserNavigation = function() return true end,
}}
local function wStart()
 posX, posY, posMap = 0, 0, 1
 mapID, cursorX, cursorY = 1414, 0.5, 0.452
 assert(clickHandlers[1](map, "LeftButton"))
 settle()
end
]]

check("waypoint UI holds the step destination as the arrow advances", "", wpu .. [[
ns.db.guideStops, navTracking = true, false
_G.WaypointUIAPI.Navigation.NewUserNavigation = function(opts)
 newCalls[#newCalls + 1] = opts
 navWaypoint, navTracking = opts, true
 C_Map.SetUserWaypoint(UiMapPoint.CreateFromCoordinates(opts.mapID, opts.x / 100, opts.y / 100))
 C_SuperTrack.SetSuperTrackedUserWaypoint(true)
 return opts
end
wStart()
assert(#newCalls == 1 and supertracked, "create a Waypoint UI marker without an existing pin")
assert(newCalls[1].suppressAudio, "guide updates do not play pin-placement sounds")
record()
posX, posY = 100, 100
arrowFrame.scripts.OnUpdate(arrowFrame, 0.1)
local _, world = C_Map.GetWorldPosFromMapPos(waypoint.uiMapID, waypoint.position)
assert(#newCalls == 1 and math.abs(world.x - 1200) < 0.001, "keep the step destination")
assert(ns.GuideState().x == 300, "the arrow advances to the next bend")
ns.ClearJourney()
assert(not waypoint and not supertracked and not ns.charDB.guideWaypoint, "clear the route's marker")
wStart()
local replacement = UiMapPoint.CreateFromCoordinates(1414, 0.2, 0.1)
C_Map.SetUserWaypoint(replacement)
ns.ClearJourney()
assert(waypoint == replacement, "keep a player pin that replaces the route's marker")
]])

check("waypoint UI with step-end marks: its marker is an extra, the arrow still leads", "", wpu .. [[
-- The client draws its marker, so a waypoint that leads would stand the screen arrow down (#1124).
C_Navigation.GetFrame = function() return {} end
Enum.NavigationState = { InRange = 2, Occluded = 1 }
C_Navigation.GetTargetState = function() return Enum.NavigationState.InRange end
C_Navigation.HasValidScreenPosition = function() return true end
C_Navigation.GetNextWaypointForMap = function()
 if waypoint and supertracked then return waypoint.position:GetXY() end
end
cvars.showInGameNavigation = "1"
ns.db.guideStops, navTracking = true, false
_G.WaypointUIAPI.Navigation.NewUserNavigation = function(opts)
 newCalls[#newCalls + 1] = opts
 navWaypoint, navTracking = opts, true
 C_Map.SetUserWaypoint(UiMapPoint.CreateFromCoordinates(opts.mapID, opts.x / 100, opts.y / 100))
 C_SuperTrack.SetSuperTrackedUserWaypoint(true)
 return opts
end
wStart()
assert(#newCalls == 1 and supertracked, "Waypoint UI gets the destination")
arrowFrame.scripts.OnUpdate(arrowFrame, 0.1)
assert(ns.ArrowLeads(), "the arrow leads, which keeps a guide addon's own arrow hidden")
assert(arrowFrame:IsShown() and arrowFrame.alpha == 1, "so it is drawn: alpha " .. tostring(arrowFrame.alpha))
-- Marking every bend lets the marker lead instead, as it does without Waypoint UI.
ns.db.guideStops = false
ns.RefreshGuideStops()
arrowFrame.scripts.OnUpdate(arrowFrame, 0.1)
assert(arrowFrame.alpha == 0, "every bend marked: the marker leads and the arrow stands down")
local _, world = C_Map.GetWorldPosFromMapPos(waypoint.uiMapID, waypoint.position)
assert(#newCalls == 2 and math.abs(world.x - 100) < 0.001, "every bend marked: publish the bend")
-- A frame with no position leaves that marker up, so it still leads and a guide addon's arrow stays away.
local wasX = posX
posX = nil
if arrowFrame.updating then arrowFrame.scripts.OnUpdate(arrowFrame, 0.1) else arrowFrame.ticker.fn() end
assert(ns.ArrowLeads(), "the marker still leads where the client gives no position")
posX = wasX
ns.ClearJourney()
]])

check(
	"nothing to point from: the arrow does not claim to lead",
	"",
	[[
ns.db.guideStops = true
posX, posY, posMap = 0, 0, 1
mapID, cursorX, cursorY = 1414, 0.5, 0.452
assert(clickHandlers[1](map, "LeftButton"))
settle()
local changes = 0
-- The frame's own update while it moves or eases, its slow poll once it has settled.
local function tick()
 if arrowFrame.updating then arrowFrame.scripts.OnUpdate(arrowFrame, 0.1) else arrowFrame.ticker.fn() end
end
local heard = ns.ArrowLeadChanged
ns.ArrowLeadChanged = function() changes = changes + 1; return heard() end
assert(ns.ArrowLeads() and arrowFrame.alpha == 1, "the arrow leads the walk")
-- The client gives no facing where it hides the player's place, so the arrow is drawn at no alpha: a guide addon
-- hears that and shows its own arrow again (#1124).
facing = nil
tick()
assert(arrowFrame.alpha == 0 and not ns.ArrowLeads() and changes == 1, "nothing drawn, so nothing leads")
facing = 0
tick()
assert(arrowFrame.alpha == 1 and ns.ArrowLeads() and changes == 2, "it leads again once it can point")
ns.ClearJourney()
]]
)

check("waypoint UI tracking: hands over, never writes the waypoint", "", wpu .. [[
-- A straight walk keeps this case about the handover: the guide hands over the bend it marks, and on a straight
-- line that bend is the destination the assertions name.
path.draw = function(a, b) return {a, b} end
wStart()
assert(waypointCalls == 0, "must not set the native waypoint Waypoint UI owns")
assert(cleared == 0, "must not clear the native waypoint Waypoint UI owns")
assert(#newCalls == 1, "hand the destination over exactly once")
local title = select(1, ns.JourneyInfo())
assert(newCalls[1].name == title, "the handover carries the guide's title: " .. tostring(newCalls[1].name))
assert(newCalls[1].mapID == 1414, "the handover carries the destination map")
assert(math.abs(newCalls[1].x - 50) < 1e-6, "the handover carries x as percent: " .. tostring(newCalls[1].x))
assert(math.abs(newCalls[1].y - 45.2) < 1e-6, "the handover carries y as percent: " .. tostring(newCalls[1].y))
assert(newCalls[1].x >= 0 and newCalls[1].x <= 100 and newCalls[1].y >= 0 and newCalls[1].y <= 100)
assert(ns.IsJourneyGuided(), "the journey is still guided")
ns.ClearJourney()
assert(waypointCalls == 0 and cleared == 0, "ending the journey must not write Waypoint UI's waypoint")
]])

check("waypoint UI replacing the waypoint mid-journey ends nothing", "", wpu .. [[
wStart()
assert(ns.IsJourneyGuided())
-- Waypoint UI moves its own waypoint and the client tells us it changed.
navWaypoint = { uiMapID = 1414, position = { x = 0.2, y = 0.1 } }
waypoint = UiMapPoint.CreateFromCoordinates(1414, 0.2, 0.1)
fireEvent("USER_WAYPOINT_UPDATED")
assert(ns.IsJourneyGuided(), "Waypoint UI's own write must not end the journey")
assert(cleared == 0, "never clear Waypoint UI's waypoint")
assert(not ns.charDB.guideWaypoint, "no ownership record left behind")
ns.ClearJourney()
]])

check(
	"waypoint UI absent: the native waypoint is still ours",
	"",
	[[
-- Earlier cases leave their fake in the shared global table; absent means both are gone.
_G.WaypointUIAPI, _G.C_AddOns = nil, { IsAddOnLoaded = function() return false end, LoadAddOn = C_AddOns.LoadAddOn }
start()
assert(waypoint and supertracked and waypointCalls > 0, "absent Waypoint UI: we write and track the waypoint")
assert(ns.IsJourneyGuided())
record() ns.ClearJourney()
assert(not waypoint and not supertracked and not ns.charDB.guideWaypoint)
]]
)

check("waypoint UI missing NewUserNavigation is ignored", "", wpu .. [[
_G.WaypointUIAPI.Navigation.NewUserNavigation = nil
wStart()
assert(waypointCalls == 0 and cleared == 0, "a missing member must not fall back to writing the waypoint")
assert(ns.IsJourneyGuided(), "guidance continues")
ns.ClearJourney()
]])

check("waypoint UI throwing NewUserNavigation is contained", "", wpu .. [[
_G.WaypointUIAPI.Navigation.NewUserNavigation = function() error("renamed member") end
wStart()
assert(ns.IsJourneyGuided(), "guidance continues when the handover fails")
assert(waypointCalls == 0 and cleared == 0, "never falls back to writing the waypoint")
-- ns.core.SafeCall reports the contained failure to the error report and the game's handler; drop that
-- one handled report
-- so this check's own bookkeeping matches the other cases.
errors = {}
ns.ClearJourney()
]])

check("a player-made waypoint change is routed with Waypoint UI loaded", "", wpu .. [[
navTracking = false
start()
assert(waypoint and waypointCalls > 0, "Waypoint UI loaded but not tracking: we own the waypoint")
local replacement = UiMapPoint.CreateFromCoordinates(1414, 0.2, 0.1)
C_Map.SetUserWaypoint(replacement)
assert(ns.JourneyGoal(), "a player-made waypoint becomes the destination")
ns.ClearJourney()
]])

assert(#failures == 0, table.concat(failures, "\n"))
