---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- Tells the layers on a map (UI/Canvas.lua's listeners) what changed. Opening or turning a map redraws every layer,
-- which is a long frame when they all do it at once, so they take turns: each frame starts layers until TELL_MS has
-- gone. The marks stay unseen until the last one is done, so none shows where it stood on the map before.
local MapLayers = {}
ns.MapLayers = MapLayers

local TELL_MS = 3

---@param view SPFCanvasView
---@param what string
---@param last integer
local function TellUpTo(view, what, last)
	for index = 1, last do
		ns.core.SafeCall("map canvas " .. what, view.listeners[index], view, what)
	end
end

-- The next layers' turn, once a frame while any are waiting.
---@param view SPFCanvasView
function MapLayers.Continue(view)
	local finish = debugprofilestop() + TELL_MS
	repeat
		local index = view.nextLayer
		local listener = view.listeners[index]
		if not listener then
			view.nextLayer = nil
			break
		end
		view.nextLayer = index + 1
		ns.core.SafeCall("map canvas " .. view.telling, listener, view, view.telling)
	until debugprofilestop() >= finish
	view.host:SetAlpha(view.nextLayer and 0 or 1)
end

---@param view SPFCanvasView
---@param what string
function MapLayers.Tell(view, what)
	if what == "show" or what == "map" then
		view.telling, view.nextLayer = what, 1
	elseif what == "hide" then
		view.nextLayer = nil
		view.host:SetAlpha(1)
		TellUpTo(view, what, #view.listeners)
	else
		-- A layer still waiting its turn draws with the view as it is by then.
		TellUpTo(view, what, view.nextLayer and view.nextLayer - 1 or #view.listeners)
	end
end
