---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- The client's own answer for the quests a held stop names: true inside any of their areas, false outside them
-- all, nil when the stop names none or the client has or shares no answer for any of them.
---@param point SPFPoint
---@return boolean?
local function InsideQuestArea(point)
	local insideQuestBlob = C_Minimap and C_Minimap.IsInsideQuestBlob
	if not (point.questIDs and insideQuestBlob) then
		return nil
	end
	local answer
	for _, questID in ipairs(point.questIDs) do
		local inside = insideQuestBlob(questID)
		if canaccessvalue(inside) then
			if inside == true then
				return true
			end
			answer = false
		end
	end
	return answer
end

-- Use the client's travel state: a flight or vehicle can cross the stop while its rider cannot get off there.
function ns.CanReachJourneyStop()
	return not (UnitOnTaxi("player") or IsFlying() or UnitInVehicle("player"))
end

-- Whether the player stands in a held stop's objective area. A stop that names the quests it stands for is
-- answered by the client's own blob state, which is what its minimap draws and the player sees; a client that
-- withholds or does not have it, and a stop the guide only has circles for, falls back to the shapes and radius.
---@param point SPFPoint?
---@return boolean
function ns.StopInside(point)
	if not (point and point.hold and ns.CanReachJourneyStop()) then
		return false
	end
	local inside = InsideQuestArea(point)
	if inside ~= nil then
		return inside
	end
	local x, y, _, map = ns.JourneyPosition()
	if not (x and map == point.map) then
		return false
	end
	if point.shapes then
		for _, shape in ipairs(point.shapes) do
			if shape.map == map and (x - shape.x) ^ 2 + (y - shape.y) ^ 2 <= shape.radius ^ 2 then
				return true
			end
		end
		return false
	end
	return point.radius ~= nil and (x - point.x) ^ 2 + (y - point.y) ^ 2 <= point.radius ^ 2
end
