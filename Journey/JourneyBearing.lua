---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

local Guide, Search = ns.JourneyGuide, ns.JourneySearch
local RETRY_DELAY = 3
local Bearing = {}
ns.JourneyBearing = Bearing

---@type {goal: SPFPoint, points: SPFWalkPoints, from: SPFPoint, due?: boolean, retriedAt?: number}?
local state

function Bearing.Active()
	return state ~= nil
end

function Bearing.Reset()
	if state then
		state = nil
		ns.PointGuideArrow(nil)
	end
end

-- Native navigation the player took over stays theirs.
local function Restart()
	local yielded = Guide.Yielded()
	Guide.Stop()
	Guide.Start(yielded)
end

-- Guide.Pause owns the arrival pin, including a held area entered in combat.
local function Show()
	if not state or not Guide.Active() then
		return
	end
	local goal = state.goal
	if ns.StopInside(goal) then
		Guide.Pause(goal)
	elseif not InCombatLockdown() then
		if Guide.Paused() then
			Restart()
		end
		if state and state.goal == goal then
			ns.PointGuideArrow(state.points, nil, nil, goal, true)
		end
	end
end

function Bearing.Show()
	if state then
		Show()
		return true
	end
	return false
end

-- All ordinary no-route answers can give a bearing on the current map.
function Bearing.Failed(goal)
	local _, _, reason = Search.Status()
	local x, y, _, map = ns.JourneyPosition()
	if not (goal and x and y and map == goal.map) or reason == "error" then
		Bearing.Reset()
		return false
	end
	if not state then
		local first = { goal = goal, points = { goal }, from = { map = map, x = x, y = y } }
		state = first
		if Guide.Active() then
			-- Release any waypoint left by the previous route, then keep the player's guide enabled.
			Restart()
			Show()
		end
		C_Timer.After(RETRY_DELAY, function()
			if state == first then
				first.due = true
			end
		end)
	end
	return true
end

-- Called only from Journey's out-of-combat progress tick. Poll has first claim on the tick.
-- A policy refresh at or after the deadline satisfies the timed retry.
function Bearing.Update(driver, x, y, map, changed, replace, near, arrive, follow, progress, policy)
	local current = state
	driver.elapsed = 0
	local refreshed = Search.Poll(changed, replace)
	if not current or state ~= current then
		return
	end
	local goal = current.goal
	local final = not (ns.NextJourneyStop and ns.NextJourneyStop(goal))
	if
		not goal.hold
		and not goal.entrance
		and ns.CanReachJourneyStop()
		and near(goal, final and ns.db.arrivalDistance or nil)
	then
		arrive()
		return
	end
	if goal.hold and (Guide.Paused() or ns.StopInside(goal)) then
		Show()
	end
	if state ~= current or not (y and map) then
		return
	end
	if refreshed then
		current.from = { map = map, x = x, y = y }
		if current.due then
			current.due, current.retriedAt = nil, GetTime()
		end
		return
	end
	-- A retry discards both endpoints' work, so moving on starts one at most every RETRY_DELAY.
	local from, now = current.from, GetTime()
	local moved = current.retriedAt
		and now - current.retriedAt >= RETRY_DELAY
		and (map ~= from.map or (x - from.x) ^ 2 + (y - from.y) ^ 2 > ns.db.offPathTolerance ^ 2)
	if (current.due or moved) and Search.Status() == 0 then
		current.from = { map = map, x = x, y = y }
		current.due, current.retriedAt = nil, now
		driver.replannedAt = now
		Search.Start(goal, nil, progress, follow, false, policy, true)
	end
end
