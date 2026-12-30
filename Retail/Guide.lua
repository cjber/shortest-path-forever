---@type string, SPFNamespace
local _, ns = ...
if ns.broken then
	return
end
local L, Read, Path = ns.L, ns.RetailRead, ns.Path
local region = ns.RetailFlightRegion
local driver = CreateFrame("Frame")
driver:Hide()
local goal, plan, index, job, origin, bearing, speed
local cache = {}
local guided, dirty, loading, outside = true, false, false, false
local deferred, unavailable = false, false
ns.journeyVersion = 0

-- UnitPosition's height is a placeholder 0, so nothing here may compare one.
function ns.JourneyPosition()
	local x, y, _, map = UnitPosition("player")
	if Read(x) and Read(y) and ns.RetailNumber(map) then
		return x, y, nil, map
	end
end

local function Here()
	local x, y, _, map = ns.JourneyPosition()
	local id = Read(C_Map.GetBestMapForUnit("player"))
	if x and id then
		return { x = x, y = y, map = map, uiMapID = id }
	end
end

local function Landed()
	return Read(IsFlying()) == false
		and Read(IsFalling()) == false
		and Read(C_PlayerInfo.GetGlidingInfo()) == false
		and Read(UnitOnTaxi("player")) == false
		and Read(UnitInVehicle("player")) == false
end

local function Distance(a, b)
	return a.map == b.map and math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2) or math.huge
end

local function Near(here, point)
	return Distance(here, point) <= ns.Defaults.arrivalDistance
end

-- A map click can only describe the outdoor surface of a supported region.
local function AtGoal(here)
	return Distance(here, goal) <= ns.db.arrivalDistance and Read(IsOutdoors()) == true and Landed()
end

-- A few passages lead almost straight down, so standing near one end is standing near both. Only the outdoor end
-- has a flight region, which tells them apart.
local function Through(here, leg)
	if Distance(leg.from, leg.to) > 2 * ns.Defaults.arrivalDistance then
		return Near(here, leg.to) and not Near(here, leg.from)
	end
	return Near(here, leg.to)
		and Distance(here, leg.to) < Distance(here, leg.from)
		and Read(IsOutdoors()) == (region(leg.to) ~= nil)
end

local function Connected(here, point)
	if Read(IsOutdoors()) ~= true then
		return false
	end
	local from = region(here)
	return from and from == region(point)
end

function ns.HasJourney()
	return goal ~= nil
end

function ns.JourneyGoal()
	return goal
end

function ns.JourneyMapID()
	return goal and goal.uiMapID
end

function ns.IsJourneyGuided()
	return goal ~= nil and guided
end

local function Status()
	if unavailable then
		return L["Your position is unavailable"]
	elseif loading then
		return L["Finding the fastest way…"]
	elseif bearing and guided and ns.db.arrow ~= false then
		return L["No supported route. Showing the direction only."]
	end
	return L["No supported route to this destination."]
end

function ns.JourneyInfo(formatPlace)
	if not goal then
		return
	end
	local rows = {}
	local visible = not unavailable and plan or nil
	if visible then
		ns.StepRows(rows, visible, index, formatPlace)
		rows[#rows + 1] = { key = "arrival", text = L["Arrive at %s"]:format(goal.label), grey = true }
	else
		rows[1] = { key = "status", text = Status() }
	end
	local label = formatPlace and formatPlace(goal.label) or goal.label
	return L["Journey to %s"]:format(label), rows, visible, index, loading and not unavailable
end

function ns.ReportLines()
	local title, rows = ns.JourneyInfo()
	local lines = { title or L["Journey"] }
	for _, row in ipairs(rows or {}) do
		lines[#lines + 1] = row.text
	end
	return lines
end

local function Target()
	if not guided or not goal or outside or unavailable then
		return
	end
	if bearing then
		return goal
	end
	local leg = plan and plan.legs[index]
	if leg and not leg.teleport then
		if leg.mode == "portal" then
			return leg.from
		end
		return leg.to.kind == "goal" and goal or leg.to
	end
end

function ns.RefreshRetailGuide()
	deferred = InCombatLockdown() or outside
	if deferred then
		return
	end
	local target = Target()
	ns.PointGuideArrow(target and { target }, nil, target, target, bearing)
	ns.SetJourneyRoute(goal, not unavailable and plan or nil, index)
	ns.journeyVersion = ns.journeyVersion + 1
	ns.RefreshTracker()
	if not goal then
		driver:UnregisterAllEvents()
	end
end

function ns.ToggleJourneyGuide()
	guided = not guided
	ns.RefreshRetailGuide()
end

local function Cancel()
	if job then
		job.cancelled = true
		job = nil
	end
end

local function Listen()
	for _, event in ipairs({
		"PLAYER_ENTERING_WORLD",
		"PLAYER_LEAVING_WORLD",
		"PLAYER_REGEN_ENABLED",
		"PLAYER_REGEN_DISABLED",
		"ZONE_CHANGED",
		"ZONE_CHANGED_NEW_AREA",
		"ZONE_CHANGED_INDOORS",
		"PLAYER_STOPPED_MOVING",
		"QUEST_TURNED_IN",
		"QUEST_ACCEPTED",
		"QUEST_REMOVED",
		"SPELLS_CHANGED",
		"SPELL_UPDATE_COOLDOWN",
		"PLAYER_LEVEL_UP",
		"NEW_MOUNT_ADDED",
		"HEARTHSTONE_BOUND",
		"BAG_UPDATE_DELAYED",
	}) do
		driver:RegisterEvent(event)
	end
	driver:RegisterUnitEvent("UNIT_AURA", "player")
end

local function Replace(point)
	if not point and not goal then
		return
	end
	if point and not goal then
		Listen()
	end
	Cancel()
	goal, plan, index, origin, bearing = point, nil, 1, nil, false
	unavailable = false
	ns.charDB.retailGoal = goal
	guided, dirty, loading = true, goal ~= nil, goal ~= nil
	driver:SetShown(goal ~= nil and not outside and not InCombatLockdown())
	ns.RefreshRetailGuide()
end

function ns.PlayerClear()
	Replace(nil)
end

function ns.StartJourney(point)
	Replace(point)
	if InCombatLockdown() then
		ns.Notice(L["Destination queued until combat ends."])
	end
end

function ns.TravelPolicyChanged()
	if goal then
		dirty = true
	end
end

local function Begin(here)
	dirty = false
	local work = {}
	job = work
	work.thread = coroutine.create(function()
		local options = ns.PlanContext.Options(here, goal)
		options.cache = cache
		options.hearthMinimumSavings = ns.db.hearthMinimumSavings
		options.teleportMinimumSavings = ns.db.teleportMinimumSavings
		options.grounded = Read(IsOutdoors()) ~= true
			or not (Read(IsFlyableArea()) == true or Read(IsAdvancedFlyableArea()) == true)
		local result = ns.Planner.Plan(options, work)
		return result, options.flySpeed, not result and Connected(here, goal)
	end)
	origin = here
end

local function Slice(here)
	Path.Deadline(Path.clock() + Path.budget)
	if not job then
		Begin(here)
	end
	local ok, result, rate, direct = coroutine.resume(job.thread)
	Path.Deadline(math.huge)
	if not ok then
		Cancel()
		error(result)
	end
	if coroutine.status(job.thread) ~= "dead" then
		return
	end
	job, plan, speed, index, loading, bearing = nil, result, rate, 1, false, direct
	if not plan and ns.db.journeyTracker == false then
		ns.Notice(Status())
	end
	ns.RefreshRetailGuide()
end

local function Arrive()
	ns.PlayerClear()
	ns.Notice(L["Journey complete."])
end

local function Advance(here)
	local leg = plan.legs[index]
	if leg.travel == "fly" then
		if leg.to.kind == "goal" then
			if Connected(here, goal) and AtGoal(here) then
				return Arrive()
			end
		elseif Near(here, leg.to) then
			index = index + 1
		end
		if plan.legs[index] == leg then
			if not Connected(here, leg.to) then
				dirty = true
			else
				leg.arrive = leg.depart + Distance(here, leg.to) / speed * 1000
			end
			return
		end
	elseif Through(here, leg) then
		index = index + 1
	else
		if leg.teleport and leg.ready then
			local now = GetTime()
			if ns.RetailNumber(now) then
				leg.wait = math.max(0, leg.ready - now * 1000)
			end
		end
		if not Near(here, leg.from) then
			if leg.mode == "passage" then
				local edge = ns.Portals[leg.portal] or ns.RetailPassages[(leg.portal or 0) - #ns.Portals]
				dirty = dirty
					or here.map ~= leg.from.map
					or Connected(here, leg.to)
					or (here.uiMapID ~= origin.uiMapID and here.uiMapID ~= (edge and edge.uiMapID))
			elseif leg.mode == "portal" or not Connected(here, leg.from) then
				dirty = true
			end
		end
		return
	end
	origin, dirty = here, false
	if not plan.legs[index] then
		if AtGoal(here) then
			return Arrive()
		end
		plan, dirty, loading = nil, true, true
	end
	ns.RefreshRetailGuide()
end

local function MovedRegion(here)
	return origin.map ~= here.map or origin.uiMapID ~= here.uiMapID or region(here) ~= region(origin)
end

local elapsed = 0
driver:SetScript("OnUpdate", function(_, delta)
	if not goal or InCombatLockdown() or outside then
		return
	end
	elapsed = elapsed + delta
	if (unavailable or not dirty and not job) and elapsed < 0.1 then
		return
	end
	elapsed = 0
	local here = Here()
	if not here then
		if not unavailable then
			unavailable = true
			ns.RefreshRetailGuide()
		end
		return
	end
	if unavailable then
		unavailable, deferred = false, true
	end
	if job and MovedRegion(here) then
		Cancel()
		dirty = true
	end
	if not job and plan then
		Advance(here)
	elseif not job and origin then
		if MovedRegion(here) or bearing and not Connected(here, goal) then
			dirty = true
		elseif bearing and AtGoal(here) then
			return Arrive()
		end
	end
	if dirty or job then
		-- A teleport leads somewhere unconnected by design, so its step stays up while a new plan is found.
		local leg = plan and plan.legs[index]
		if not job and (leg and not leg.teleport or bearing) and not Connected(here, leg and leg.to or goal) then
			plan, bearing, loading = nil, false, true
			ns.RefreshRetailGuide()
		end
		Slice(here)
	elseif deferred then
		ns.RefreshRetailGuide()
	elseif goal then
		ns.RefreshTracker()
	end
end)

ns.Init(function()
	driver:SetScript("OnEvent", function(_, event)
		if event == "PLAYER_LEAVING_WORLD" or event == "PLAYER_REGEN_DISABLED" then
			if event == "PLAYER_LEAVING_WORLD" then
				outside = true
			end
			if goal then
				driver:Hide()
				ns.PointGuideArrow(nil)
				deferred = true
			end
			return
		elseif event == "PLAYER_ENTERING_WORLD" then
			outside = false
		end
		if not goal then
			if deferred then
				ns.RefreshRetailGuide()
			end
			return
		end
		driver:SetShown(not outside and not InCombatLockdown())
		-- Indoor legs stay authoritative until the exit is observed. A load
		-- screen or cooldown alone says nothing about which floor we reached.
		local leg = plan and plan.legs[index]
		if not leg or leg.travel or leg.teleport then
			dirty = true
		end
	end)
	if ns.db.journey and ns.charDB.retailGoal then
		Replace(ns.charDB.retailGoal)
	end
end)
