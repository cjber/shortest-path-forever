---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end
local API = ShortestPathForever.API
local L = ns.L
local OWNER = "FojjiCore"

-- FojjiCore 4.1.4 (CurseForge 899951) keeps the waypoints its /way sets in FojjiCoreNS.DJ.WP. On WoW: Forever it owns
-- /way unless TomTom does, so following it reads its published parser and hooks its own Run; no polling, and nothing
-- of its tables is written.

---@type {map: integer, x: number, y: number, title: string}?
local pending
local hooked = false
local watcher = CreateFrame("Frame")

-- The addon table FojjiCore publishes, and its Dungeon Journal module.
---@return SPFFojjiCoreDJ?
local function DJ()
	local core = FojjiCoreNS
	if type(core) ~= "table" then
		return nil
	end
	local dj = core.DJ
	return type(dj) == "table" and dj or nil
end

-- The /way module and its waypoint list, under the names FojjiCore publishes.
---@return SPFFojjiCoreWay?, SPFFojjiCoreWP?
local function Modules()
	local dj = DJ()
	if not dj then
		return nil, nil
	end
	local way, wp = dj.Way, dj.WP
	if type(way) ~= "table" or type(wp) ~= "table" then
		return nil, nil
	end
	return way, wp
end

-- Whether FojjiCore's /way is loaded here, which is when its Run exists.
---@return boolean
function ns.FojjiCoreAvailable()
	local way = Modules()
	return way ~= nil and type(way.Run) == "function"
end

-- The stop's title: the waypoint's own, else the localized name of a point FojjiCore set without one.
---@param waypoint table
---@return string
local function Title(waypoint)
	local title = waypoint.title
	return type(title) == "string" and title ~= "" and title or L["FojjiCore waypoint"]
end

-- Searches run outside combat; a point set during a fight waits until it ends, as every other journey search does.
-- One set after a clear inside an instance waits until you leave.
local function Start()
	local target = pending
	if not target or ns.JourneyClearHolds() then
		return
	end
	pending = nil
	if not (ns.db and ns.db.fojjicore and ns.db.journey) then
		return
	end
	if InCombatLockdown() then
		pending = target
		watcher:RegisterEvent("PLAYER_REGEN_ENABLED")
		return
	end
	API.NavigateRoute(OWNER, {
		{
			map = target.map,
			x = target.x,
			y = target.y,
			title = target.title,
			tooltip = L["Set with FojjiCore's /way."],
		},
	})
end

-- One Run has returned. FojjiCore's own Parse reads the line again; FindAt answers whether it accepted the point,
-- since Add refuses a dungeon map. A quiet Run is TomTom's own handoff and is left alone.
---@param message any
---@param quiet any
local function Follow(message, quiet)
	if quiet or not (ns.db and ns.db.fojjicore and ns.db.journey) then
		return
	end
	local way, wp = Modules()
	if not way or not wp or type(way.Parse) ~= "function" or type(wp.FindAt) ~= "function" then
		return
	end
	local map, x, y = way.Parse(message)
	if map == "clear" then
		pending = nil
		if API.CurrentStop(OWNER) then
			API.Cancel(OWNER)
		end
		return
	end
	if type(map) ~= "number" or type(x) ~= "number" or type(y) ~= "number" then
		return
	end
	local waypoint = wp.FindAt(map, x, y)
	if type(waypoint) ~= "table" then
		return
	end
	pending = {
		map = waypoint.m,
		x = waypoint.x,
		y = waypoint.y,
		title = Title(waypoint),
	}
	Start()
end

-- Hook FojjiCore's Run once, when it exists. The callback receives the Run's own arguments.
local function Hook()
	local way = Modules()
	if hooked or not way or type(way.Run) ~= "function" then
		return
	end
	hooked = true
	hooksecurefunc(way, "Run", Follow) -- taint-ok: FojjiCore owns this table.
end

-- The setting, FojjiCore loading and the addon's own load all call this. Turning the setting off ends only the
-- journey this adapter started; a journey from the map or another addon stays.
function ns.RefreshFojjiCore()
	Hook()
	if not (ns.db and ns.db.fojjicore and ns.db.journey) then
		pending = nil
		API.Cancel(OWNER)
	end
end

ns.OnJourneyClearReleased(Start, true)

-- A pick, stop or clear by the player is later than a point still waiting.
hooksecurefunc(ns, "PlayerRequest", function() -- taint-ok: Shortest Path owns this addon table.
	pending = nil
end)

ns.Init(function()
	watcher:RegisterEvent("ADDON_LOADED")
	watcher:RegisterEvent("PLAYER_LOGIN")
	watcher:SetScript("OnEvent", function(self, event, name)
		if event == "PLAYER_REGEN_ENABLED" then
			self:UnregisterEvent(event)
			Start()
		elseif event ~= "ADDON_LOADED" or name == "FojjiCore_DungeonJournal" then
			ns.RefreshFojjiCore()
		end
	end)
	ns.RefreshFojjiCore()
end)
