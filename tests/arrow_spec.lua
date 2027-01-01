-- A frame callback already queued by the client can run after guidance has stopped.
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns, frame = driver.ns, nil
local env = driver.env
local create = env.CreateFrame
local createFontString, createTexture
env.CreateFrame = function(...)
	frame = create(...)
	createFontString = createFontString or frame.CreateFontString
	createTexture = createTexture or frame.CreateTexture
	frame.CreateTexture = function(self, ...)
		local texture = createTexture(self, ...)
		texture.SetTexture = function(drawn, file)
			drawn.texture = file
		end
		texture.SetTexCoord = function(drawn, ...)
			drawn.coords = { ... }
		end
		texture.SetSize = function(drawn, width, height)
			drawn.width, drawn.height = width, height
		end
		texture.SetPoint = function(drawn, ...)
			drawn.point = { ... }
		end
		return texture
	end
	frame.CreateFontString = function(self, ...)
		local text = createFontString(self, ...)
		local setText = text.SetText
		text.SetText = function(fontString, value)
			fontString.text = value
			fontString.sets = (fontString.sets or 0) + 1
			return setText(fontString, value)
		end
		text.SetPoint = function(fontString, ...)
			fontString.point = { ... }
		end
		local setMaxLines = text.SetMaxLines
		text.SetMaxLines = function(fontString, count)
			fontString.maxLines = count
			return setMaxLines(fontString, count)
		end
		return text
	end
	frame.GetEffectiveScale = function(self)
		return self.scale or 1
	end
	frame.SetScale = function(self, scale)
		self.scale = scale
	end
	frame.SetPoint = function(self, ...)
		self.point = { ... }
	end
	frame.GetCenter = function(self)
		return self.centerX, self.centerY
	end
	-- As the client does: setting a mouse script or registering for drag turns the frame's mouse on.
	local setScript = frame.SetScript
	frame.SetScript = function(self, name, fn)
		setScript(self, name, fn)
		if fn and (name:find("^OnMouse") or name == "OnEnter" or name == "OnLeave" or name:find("^OnDrag")) then
			self.mouse = true
		end
	end
	frame.RegisterForDrag = function(self)
		self.mouse = true
	end
	frame.EnableMouse = function(self, enabled)
		self.mouse = enabled
	end
	frame.IsMouseEnabled = function(self)
		return self.mouse == true
	end
	frame.SetShown = function(self, shown)
		if shown then
			self:Show()
		else
			self:Hide()
		end
	end
	return frame
end
driver.load("UI/Art.lua")
driver.load("UI/Mover.lua")
frame = nil -- Mover.lua's own, which hears of Edit Mode layouts
driver.load("UI/TurnAround.lua")
driver.load("UI/CastButton.lua")
driver.load("UI/Arrow.lua")

-- Clearing or disabling guidance must also work before the lazy arrow frame exists.
ns.PointGuideArrow(nil)
assert(frame == nil, "clearing initial guidance must not create an arrow")
ns.db.arrow = false
ns.PointGuideArrow({ { map = 1, x = 200, y = 0 } })
assert(frame == nil, "initial disabled guidance must not create an arrow")
ns.db.arrow = true
-- A companion that kept the arrow off moves to a hold mid-leg: the marker poll starts with our frame hidden (#1308).
driver.load("Core/APIInput.lua")
local held = 0
env.C_Timer = {
	NewTicker = function()
		return { Cancel = function() end }
	end,
}
ns.db.arrow = false
ns.PointGuideArrow({ { map = 1, x = 0, y = 0 }, { map = 1, x = 200, y = 0 } }, function()
	held = held + 1
end)
ns.db.arrow = true
assert(ns.SetArrowShown("Queston", false))
assert(held > 0 and frame.hidden, "a hold taken before any arrow was drawn still places the marker")
ns.PointGuideArrow(nil)
assert(ns.SetArrowShown("Queston", true))
env.C_Timer = nil
local points = { { map = 1, x = 0, y = 0 }, { map = 1, x = 200, y = 0 } }
local placed = 0
local function place()
	placed = placed + 1
end
ns.PointGuideArrow(points, place)
assert(placed == 1 and not frame.hidden, "a live route updates its arrow")
local icon, orbit, label = frame.Icon, frame.Arrow.point, frame.Distance.point
-- Navigation-Tracked-Arrow is 22 by 18, and turned to one side a corner hangs lower than its tip.
local radius = math.sqrt(orbit[4] ^ 2 + orbit[5] ^ 2)
local reach = math.sqrt((radius + 9) ^ 2 + 11 ^ 2)
assert(icon.height / 2 - label[5] > reach, "the arrow pointing behind you clears the distance under it")
assert(-50 + frame.MoverHint.point[5] <= label[5] - icon.height / 2 - 12, "the placing hint sits under the distance")
local queued = frame.OnUpdate
ns.PointGuideArrow(nil)
queued(frame, 0.1)
assert(frame.hidden and placed == 1 and ns.GuideTargets() == nil, "a queued tick cannot revive cleared guidance")

ns.PointGuideArrow(points, place)
queued(frame, 10)
queued(frame, 10)
local quiet = placed
queued(frame, 0.1)
assert(placed == quiet, "a settled arrow places nothing while you stand still")
ns.RedrawGuideMarker()
assert(placed == quiet, "asking for the marker writes nothing inside the caller")
queued(frame, 0.1)
assert(placed == quiet + 1, "the next tick places the marker again")
ns.PointGuideArrow(nil)
placed = 1

ns.RefreshCompass = function()
	ns.RefreshCompass = nil
	ns.PointGuideArrow(nil)
end
ns.PointGuideArrow(points, place)
assert(frame.hidden and ns.GuideTargets() == nil, "a nested stop during compass refresh wins")
queued(frame, 0.1)

local replacement = { { map = 1, x = 400, y = 100 } }
ns.PointGuideArrow(points, function()
	ns.PointGuideArrow(replacement, place)
	return true
end)
assert(ns.GuideTargets() == replacement[1] and not frame.hidden, "replacement inside waypoint placement wins")
ns.PointGuideArrow(points, function()
	ns.PointGuideArrow(nil)
end)
assert(frame.hidden and ns.GuideTargets() == nil, "stopping inside waypoint placement leaves the arrow hidden")
queued(frame, 0.1)
ns.PointGuideArrow({}, place)
queued(frame, 0.1)
assert(frame.hidden, "empty routes leave no active arrow")
ns.PointGuideArrow(replacement, place)
assert(not frame.hidden and ns.GuideTargets() == replacement[1], "guidance can restart after cancellation")
local near = { { map = 1, x = 10, y = 0 } }
local nativeHidden
ns.PointGuideArrow(near, function(_, hidden)
	nativeHidden = hidden
	return false
end)
assert(frame.alpha == 1 and nativeHidden == false, "arrow remains visible at the destination")

-- The game's marker leads only while the client draws it: with in-game navigation off, which Camelot has no setting
-- for, the client keeps the marker at no alpha, so the arrow stays.
local cvars = { showInGameNavigation = "1" }
env.GetCVarBool = function(name)
	return cvars[name] == "1"
end
env.C_Navigation = {
	GetFrame = function()
		return {}
	end,
}
local function native()
	return true
end
ns.PointGuideArrow(replacement, native)
assert(frame.alpha == 0, "the game's marker leads while it is drawn")
cvars.showInGameNavigation = "0"
ns.PointGuideArrow(points, native)
assert(frame.alpha == 1, "with in-game navigation off, the arrow leads")
env.C_Navigation = { GetFrame = function() end }

-- It eases round to a new bearing over a few frames, by the shorter way, as the compass does.
local facing = 0
env.GetPlayerFacing = function()
	return facing
end
ns.PointGuideArrow({ { map = 1, x = 0, y = 200 } }, place)
assert(frame.angle, "an angle is drawn")
local settled = frame.angle
facing = 1
frame.OnUpdate(frame, 1 / 60)
local eased = frame.angle
assert(math.abs(eased - settled) > 0 and math.abs(eased - settled) < 1, "a turn eases, not jumps")
for _ = 1, 120 do
	frame.OnUpdate(frame, 1 / 60)
end
-- Due north of you with your back turned one radian: the bearing is a quarter turn less one.
assert(math.abs(((frame.angle - (math.pi / 2 - 1)) + math.pi) % (2 * math.pi) - math.pi) < 0.01, "and settles on it")
-- Still and settled, it stops its every-frame update and only the slow poll runs.
for _ = 1, 30 do
	if rawget(frame, "OnUpdate") then
		frame.OnUpdate(frame, 1 / 60)
	end
end
assert(rawget(frame, "OnUpdate") == nil, "a still, settled arrow has no OnUpdate")

-- Facing away: the whole arrow window dims to DestinationPin's behind alpha, with the same 120/100 hysteresis as
-- the compass, and returns when the bend is ahead again.
driver.move({ map = 1, x = 0, y = 0, z = 0 })
ns.PointGuideArrow({ { map = 1, x = 0, y = 0 }, { map = 1, x = 100, y = 0 } }, place)
local function face(degrees)
	facing = degrees * math.pi / 180
	frame.OnUpdate(frame, 1 / 60)
end
face(130)
assert(frame.alpha == 0.4, "past 120 degrees the arrow window dims")
face(110)
assert(frame.alpha == 0.4, "once dimmed it is kept at 110 degrees")
face(100.1)
assert(frame.alpha == 0.4, "and just past 100 degrees it is still kept")
face(99)
assert(frame.alpha == 1, "under 100 degrees it returns to full strength")
face(110)
assert(frame.alpha == 1, "and it does not dim until the bend is past 120 again")
face(130)
assert(frame.alpha == 0.4, "past 120 degrees it dims again")
-- Settled and still, so only the setting's own callback can redraw it.
for _ = 1, 30 do
	if rawget(frame, "OnUpdate") then
		frame.OnUpdate(frame, 1 / 60)
	end
end
ns.db.arrowDim = false
ns.ArrowDimChanged()
assert(frame.alpha == 1, "with dimming off a still arrow brightens at once")
face(170)
assert(frame.alpha == 1, "and stays bright while you turn away")
ns.db.arrowDim = true
ns.ArrowDimChanged()
assert(frame.alpha == 0.4, "turned back on, it dims again")
ns.MoveArrow(true)
face(169)
assert(frame.alpha == 1, "the arrow stays bright while it is being placed")
ns.MoveArrow(false)
assert(frame.alpha == 0.4, "and dims again once it is placed")

-- Turning directions off must also retire callbacks the client already queued (#881).
ns.PointGuideArrow(points, place)
local beforeOff, queuedOff = placed, frame.OnUpdate
ns.db.arrow = false
ns.PointGuideArrow(points, place)
queuedOff(frame, 0.1)
assert(placed == beforeOff, "a queued tick with the arrow off cannot place a native marker")
assert(frame.hidden and rawget(frame, "OnUpdate") == nil, "disabled directions stop their frame callback")
ns.db.arrow = true
ns.PointGuideArrow(points, place)
assert(placed == beforeOff + 1 and not frame.hidden, "directions resume when enabled again")

-- Move the arrow: dragged, saved in screen pixels, scaled, and reset with a right-click.
assert(not frame.mouse, "click-through until Move the arrow is on")
ns.MoveArrow(true)
assert(frame.mouse, "takes the mouse while it is being placed")
assert(ns.ArrowMoving() and not frame.hidden and frame.alpha == 1, "shown to be dragged")
frame.centerX, frame.centerY = 300, 400
frame.OnDragStop(frame)
assert(ns.db.arrowX == 300 and ns.db.arrowY == 400, "the place is saved")
assert(frame.point[1] == "CENTER" and frame.point[4] == 300 and frame.point[5] == 400)
ns.SetArrowScale(200)
assert(frame.scale == 2 and frame.point[4] == 150 and frame.point[5] == 200, "a bigger arrow keeps its place on screen")
ns.SetArrowScale(100)
frame.OnMouseUp(frame, "RightButton")
assert(ns.db.arrowX == nil and frame.point[1] == "TOP", "right-click puts it back")
ns.MoveArrow(false)
assert(not ns.ArrowMoving() and not frame.mouse, "click-through again once placed")
-- With the arrow turned off, finishing moving it hides it again even mid-journey.
ns.db.arrow = false
ns.PointGuideArrow({ { map = 1, x = 0, y = 200 } }, place)
ns.MoveArrow(true)
ns.MoveArrow(false)
assert(frame.hidden, "a turned-off arrow goes away after moving it")
ns.db.arrow = true
-- The label can show the journey's time left, or both, with the same time the tracker's header shows.
local clock = 0
env.GetTime = function()
	return clock
end
local journeyTime = "2:32"
ns.JourneyLeft = function()
	return journeyTime, "1.1k yd"
end
local function ArrowText(value)
	ns.SetArrowLabel(value)
	return frame.Distance.text
end
driver.move({ map = 1, x = 0, y = 0, z = 0 })
facing = 0
clock = 100
local labelPoints = { { map = 1, x = 0, y = 0 }, { map = 1, x = 200, y = 0 } }
ns.PointGuideArrow(labelPoints, place)
assert(frame.Distance.text == "200 yd", "the arrow's label starts with the distance")
assert(ArrowText("distance") == "200 yd", "the distance choice keeps the distance alone")
assert(ArrowText("time") == "2:32", "the time choice shows the header's time left")
assert(ArrowText("both") == "2:32 · 200 yd", "both puts the time first, then the distance")
journeyTime = nil
assert(ArrowText("time") == "200 yd" and ArrowText("both") == "200 yd", "with no time yet, the distance stands alone")
journeyTime = "2:32"
assert(ArrowText("time") == "2:32")
local sets = frame.Distance.sets
journeyTime = "2:31"
clock = 101
frame.OnUpdate(frame, 0.1)
assert(frame.Distance.text == "2:31", "the label follows the time as it counts down")
assert(frame.Distance.sets == sets + 1, "a changed label is written once")
sets = frame.Distance.sets
frame.OnUpdate(frame, 0.1)
assert(frame.Distance.sets == sets, "a label that has not changed is not written again")
-- No route: no every-frame update.
ns.PointGuideArrow(nil)
frame.OnUpdate(frame, 1 / 60)
assert(rawget(frame, "OnUpdate") == nil, "nothing to point at, nothing every frame")
-- "Mark only where steps end" thins the map marks, never the walk the arrow follows: the arrow still points at the
-- next bend while the map and compass mark the step's end (#817).
driver.move({ map = 1, x = 0, y = 0, z = 0 })
facing = 0
ns.db.guideStops = true
ns.SetArrowLabel("distance")
local marks = {}
local bends = { { map = 1, x = 0, y = 0 }, { map = 1, x = 200, y = 0 }, { map = 1, x = 200, y = 200 } }
frame.angle = nil
ns.PointGuideArrow(bends, function(point)
	marks[#marks + 1] = point
	return false
end)
assert(math.abs(frame.angle) < 1e-9, "the arrow points at the next bend, not the step's end")
assert(frame.Distance.text == "400 yd", "the distance counts the walk to the step's end, bend by bend")
assert(marks[#marks] == bends[2], "the guide marks the bend the arrow is walking to, not the step's end")
assert(select(1, ns.GuideTargets()) == bends[#bends], "the compass marks only the step's end too")
-- #904: direct bearing is independent of route progress and map marker density.
local goal = { map = 1, x = 300, y = 400 }
ns.PointGuideArrow(bends, function(point)
	marks[#marks + 1] = point
	return false
end, { number = 3 }, goal)
ns.db.arrowDirect = true
frame.angle = nil
ns.ArrowBearingChanged()
assert(frame.Distance.text == "500 yd", "direct distance goes to the final destination, not along the walk")
assert(marks[#marks] == goal, "native guidance uses the same direct destination")
assert(math.abs(frame.angle - math.atan2(400, 300)) < 1e-9, "direct bearing goes to the final destination")
local guideTarget, source, canonical = ns.GuideState()
assert(guideTarget == bends[2] and source == bends and canonical == 2, "direct arrow preserves route guidance")
ns.db.guideStops = false
ns.GuideStopsChanged()
assert(frame.Distance.text == "500 yd", "map mark density does not change direct distance")
assert(select(1, ns.GuideTargets()) == bends[2], "map marks still follow their own setting")
ns.PointGuideArrow(bends, nil, { kind = "dock" }, { map = 2, x = 300, y = 400 })
assert(frame.Distance.text == "282 yd", "a destination across maps points to the active travel step")
ns.db.arrowDirect = false
ns.ArrowBearingChanged()
assert(frame.Distance.text == "400 yd", "route mode restores remaining walking distance")
ns.db.guideStops = true

-- The arrow turns around the next step's numbered marker, the compass's own art; a target with no number wears
-- ForeverCore's ring and diamond (#817).
ns.db.guideStops = false
ns.PointGuideArrow(bends, place, { number = 3 })
assert(frame.Icon.texture == ns.NumberFile(3), "the centre wears the step's numbered marker")
assert(frame.Icon.width == 32 and frame.Icon.height == 32, "at the marker's native 64 pixels")
ns.PointGuideArrow(bends, place, { label = "A corpse" })
assert(frame.Icon.texture == env.ForeverCore.Art.Diamond(), "a target with no step number wears the ring and diamond")
assert(frame.Icon.width == 32 and frame.Icon.height == 32, "at the shared marker's own 64 pixels")
-- The setting swaps which pointer leads at once, not at the next poll.
local pointed = placed
ns.db.guideStops = true
ns.GuideStopsChanged()
assert(placed == pointed + 1, "changing the setting re-points the arrow and the guide's marker at once")
-- Exercise the native placement callback too: disabling clears the owned waypoint, and a queued tick cannot
-- write it back. The same route resumes normally when directions are enabled.
ns.db.guideStops = false
ns.JourneyGuide.Start()
local nativeGoal = { map = 1, x = 1200, y = 0 }
ns.JourneyGuide.To(nativeGoal, { nativeGoal }, nativeGoal)
assert(driver.waypoint() and select(2, driver.waypoint()), "native guidance starts tracked")
local nativeQueued = frame.OnUpdate
ns.db.arrow = false
ns.JourneyGuide.ArrowChanged()
ns.JourneyGuide.To(nativeGoal, { nativeGoal }, nativeGoal)
assert(not driver.waypoint(), "disabling takes the guide's waypoint back")
nativeQueued(frame, 0.1)
assert(not driver.waypoint(), "a queued arrow tick cannot restore the native marker while disabled")
ns.db.arrow = true
ns.JourneyGuide.ArrowChanged()
ns.JourneyGuide.To(nativeGoal, { nativeGoal }, nativeGoal)
assert(driver.waypoint() and select(2, driver.waypoint()), "enabling restores native guidance")
ns.JourneyGuide.Stop()
-- Direct mode through the real JourneyGuide callback, including ownership and map projection.
-- #940: the default stop-only map marks still allow native direct guidance.
ns.db.guideStops = true
cvars.showInGameNavigation = "1"
env.C_Navigation = {
	GetFrame = function()
		return {}
	end,
}
local saved = env.UiMapPoint.CreateFromCoordinates(1, 0.2, 0.3)
env.C_Map.SetUserWaypoint(saved)
env.C_SuperTrack.SetSuperTrackedUserWaypoint(true)
ns.db.arrowDirect = true
ns.JourneyGuide.Start()
local directGoal = { map = 1, x = 300, y = 400 }
ns.JourneyGuide.To(bends[#bends], bends, directGoal)
local directWaypoint = assert(driver.waypoint())
local directMap, directWorld = env.C_Map.GetWorldPosFromMapPos(directWaypoint.uiMapID, directWaypoint.position)
assert(
	directMap == 1 and math.abs(directWorld.x - 300) < 1e-8 and math.abs(directWorld.y - 400) < 1e-8,
	"real native placement projects the final direct destination"
)
assert(frame.hidden or frame.alpha == 0, "native direct guidance hides the addon arrow with stop-only marks")
ns.db.arrowDirect = false
ns.ArrowBearingChanged()
assert(driver.waypoint(), "route mode with stop-only marks keeps a waypoint at the step destination")
assert(not frame.hidden and frame.alpha > 0, "the route arrow leads beside the destination waypoint")
ns.db.arrowDirect = true
ns.ArrowBearingChanged()
assert(driver.waypoint(), "direct mode restores native guidance immediately with stop-only marks")
assert(frame.hidden or frame.alpha == 0, "restored native direct guidance hides the addon arrow")
ns.JourneyGuide.Stop()
local restored = assert(driver.waypoint())
assert(
	restored.uiMapID == saved.uiMapID
		and restored.position.x == saved.position.x
		and restored.position.y == saved.position.y
		and select(2, driver.waypoint()),
	"direct guidance restores the saved player waypoint"
)
ns.JourneyGuide.Start()
ns.JourneyGuide.To(bends[#bends], bends, { map = 2, x = 300, y = 400 })
local dockWaypoint = assert(driver.waypoint())
local _, dockWorld = env.C_Map.GetWorldPosFromMapPos(dockWaypoint.uiMapID, dockWaypoint.position)
assert(
	math.abs(dockWorld.x - 200) < 1e-8 and math.abs(dockWorld.y - 200) < 1e-8,
	"real native placement falls back to the active travel endpoint across maps"
)
local playerReplacement = env.UiMapPoint.CreateFromCoordinates(1, 0.7, 0.8)
env.C_Map.SetUserWaypoint(playerReplacement)
env.C_SuperTrack.SetSuperTrackedUserWaypoint(true)
ns.ArrowBearingChanged()
assert(driver.waypoint() == playerReplacement, "direct guidance yields immediately to the player's playerReplacement")
ns.JourneyGuide.Stop()
assert(driver.waypoint() == playerReplacement, "stopping direct guidance preserves the player's playerReplacement")
-- Adventure Guide focuses the quest on entering its area. Stop-only guidance owns no native waypoint.
env.C_Map.ClearUserWaypoint()
env.C_SuperTrack.SetSuperTrackedUserWaypoint(false)
env.C_SuperTrack.SetSuperTrackedQuestID(0)
ns.db.arrowDirect = false
-- The quest's area is the arrow's next bend; the step's waypoint stays on its destination beyond it (#1138).
local questBend = { map = 1, x = 1200, y = 0 }
local stepEnd = { map = 1, x = 1200, y = 300 }
ns.JourneyGuide.Start()
ns.JourneyGuide.To(questBend, { questBend }, stepEnd)
assert(frame.alpha == 1, "stop-only guidance leads the bend with the route arrow")
local validScreenPosition = true
env.Enum.NavigationState = { InRange = 2, Occluded = 1 }
env.C_Navigation.GetTargetState = function()
	return env.Enum.NavigationState.InRange
end
env.C_Navigation.HasValidScreenPosition = function()
	return validScreenPosition
end
local markerX, markerY = 0.5, 0.476
env.C_Navigation.GetNextWaypointForMap = function(map)
	assert(map == 1)
	return markerX, markerY
end
env.C_SuperTrack.SetSuperTrackedQuestID(1161)
ns.JourneyGuide.TrackingChanged("SUPER_TRACKING_CHANGED")
frame.OnUpdate(frame, 0.1)
assert(frame.alpha == 0, "the matching native quest marker replaces the route arrow")
assert(ns.ArrowLeads(), "the matching native quest marker keeps other guide arrows handed over")
assert(ns.JourneyGuide.Yielded() and not driver.waypoint(), "tracking changes still yield waypoint ownership")

-- An external addon can change the target while the native frame stays visible and the player stands still.
local poll
env.C_Timer = {
	NewTicker = function(_, callback)
		poll = callback
		return { Cancel = function() end }
	end,
}
frame.OnShow(frame)
frame.OnUpdate(frame, 0.1)
assert(not rawget(frame, "OnUpdate"), "the matching marker leaves only the slow poll")
markerX = 0.51
poll()
assert(frame.alpha == 1, "a quest marker at another location leaves the route arrow visible")
markerX = 0.5
validScreenPosition = false
ns.ArrowBearingChanged()
assert(frame.alpha == 1, "a marker without a valid screen position leaves the route arrow visible")
validScreenPosition = true
cvars.showInGameNavigation = "0"
ns.ArrowBearingChanged()
assert(frame.alpha == 1, "a hidden native quest marker leaves the route arrow visible")
frame.OnHide(frame)
ns.JourneyGuide.Stop()

local owner
ns.JourneyOwner = function()
	return owner
end
owner = "RestedXP"
ns.PointGuideArrow(points, place)
assert(frame.hidden and not ns.ArrowLeads(), "RestedXP owns the bearing during its journey")
ns.PointArrivalPin({ map = 1, x = 0, y = 0 })
assert(frame.hidden, "RestedXP owns the screen arrow at a held stop")
local corpse = ns.Corpse
ns.Corpse = {
	Active = function()
		return true
	end,
}
ns.PointGuideArrow(points, place)
assert(frame.hidden and not ns.ArrowLeads(), "RestedXP's own corpse arrow leads a corpse run on its journey")
ns.Corpse = corpse
owner = "Zygor"
ns.PointGuideArrow(points, place)
assert(not frame.hidden, "Another journey restores Shortest Path's arrow")

-- #1254: RestedXP draws its own arrow, but the native waypoint still follows our next bend.
owner = "RestedXP"
ns.db.arrow = true
local restedBends = { { map = 1, x = 0, y = 0 }, { map = 1, x = 200, y = 0 } }
local restedPlacements = {}
ns.PointGuideArrow(restedBends, function(point)
	restedPlacements[#restedPlacements + 1] = point
	return false
end)
assert(
	#restedPlacements >= 1 and restedPlacements[#restedPlacements] == restedBends[#restedBends],
	"RestedXP's journey places the native waypoint on the next bend"
)
assert(frame.hidden, "while RestedXP's own arrow stays the only one shown")
-- Directions off places no waypoint and shows no frame, even on RestedXP's journey (#881).
local restedPlaced = #restedPlacements
ns.db.arrow = false
ns.PointGuideArrow(restedBends, function(point)
	restedPlacements[#restedPlacements + 1] = point
	return false
end)
assert(#restedPlacements == restedPlaced, "with directions off no waypoint is placed")
assert(frame.hidden, "with directions off no frame is shown")

-- #1265: RestedXP's journey hides our frame, whose OnHide cancels its own ticker. A marker-only poll must keep
-- placing the native marker on every bend instead of freezing on the first one.
owner = "RestedXP"
ns.db.arrow = true
local tickers = {}
env.C_Timer = {
	NewTicker = function(_, callback)
		local ticker = { callback = callback, cancelled = false }
		function ticker:Cancel()
			self.cancelled = true
		end
		tickers[#tickers + 1] = ticker
		return ticker
	end,
}
driver.move({ map = 1, x = 0, y = 0, z = 0 })
facing = 0
local markerBends = { { map = 1, x = 0, y = 0 }, { map = 1, x = 100, y = 0 }, { map = 1, x = 200, y = 0 } }
local markerPlaces = {}
local function placeMarker(point)
	markerPlaces[#markerPlaces + 1] = point
	return false
end
ns.PointGuideArrow(markerBends, placeMarker)
assert(frame.hidden, "RestedXP's own arrow leaves our frame hidden")
assert(#markerPlaces >= 1, "the first update places the native marker")
local markerTicker = assert(tickers[#tickers], "a marker-only ticker runs while our frame is hidden")
assert(not markerTicker.cancelled, "and is still running")
local placedOnce = #markerPlaces
-- A guide that restates its step's quests reads the lines again; the hidden frame has no update loop of its own.
ns.RefreshArrowLines()
driver.move({ map = 1, x = 80, y = 0, z = 0 })
markerTicker.callback()
assert(#markerPlaces > placedOnce, "a later poll tick places the marker again as the walk reaches the next bend")
assert(markerPlaces[#markerPlaces] == markerBends[#markerBends], "at the bend the player now walks towards")

-- #881 still wins: with directions off no marker is placed, even on a tick already queued.
local kept = #markerPlaces
ns.db.arrow = false
ns.PointGuideArrow(markerBends, placeMarker)
assert(markerTicker.cancelled, "turning directions off cancels the marker poll")
markerTicker.callback()
assert(#markerPlaces == kept, "a queued tick with directions off places no marker")
ns.db.arrow = true

-- Clearing the journey cancels the marker poll, so no later tick places it.
ns.PointGuideArrow(markerBends, placeMarker)
local liveMarker = assert(tickers[#tickers], "a fresh journey starts a fresh marker poll")
assert(not liveMarker.cancelled, "and it runs")
local beforeClear = #markerPlaces
ns.PointGuideArrow(nil)
assert(liveMarker.cancelled, "clearing the journey cancels the marker poll")
liveMarker.callback()
assert(#markerPlaces == beforeClear, "and no later tick places the marker")

-- #1349: if DirectionsShown flips true while our frame is hidden and the marker poll runs (for example, an ownership
-- handover from RestedXP to another owner, or resurrection on a poll tick), Update must show our frame and notify
-- ArrowLeadChanged rather than cancelling the marker poll while leaving the frame hidden.
local leadNotices = 0
local origLeadChanged = ns.ArrowLeadChanged
ns.ArrowLeadChanged = function(...)
	leadNotices = leadNotices + 1
	return origLeadChanged(...)
end
owner = "RestedXP"
ns.db.restedxpArrow = "restedxp"
ns.PointGuideArrow(markerBends, placeMarker)
assert(frame.hidden and not ns.ArrowLeads(), "RestedXP mode starts with our frame hidden")
local handoverTicker = assert(tickers[#tickers], "marker poll runs while hidden")
assert(not handoverTicker.cancelled, "marker poll is active")
leadNotices = 0
owner = nil
handoverTicker.callback()
assert(handoverTicker.cancelled, "marker poll stops once our frame takes over")
assert(not frame.hidden, "our frame shows when directions become active on a marker poll tick")
assert(ns.ArrowLeads() and leadNotices >= 1, "and ArrowLeadChanged notifies listeners")

-- #1349: arriving at a held RestedXP stop in RestedXP arrow mode keeps our frame hidden, but remembers the arrival so
-- switching to Shortest Path's arrow while still inside the stop shows the arrival pin and takes the lead.
owner = "RestedXP"
ns.db.restedxpArrow = "restedxp"
ns.db.arrivalPin = true
ns.PointGuideArrow(nil)
local heldStop = { map = 1, x = 0, y = 0, hold = true, label = "Quest giver" }
local insideHeld = true
local origStopInside = ns.StopInside
ns.StopInside = function(stop)
	return stop == heldStop and insideHeld
end
ns.PointArrivalPin(heldStop)
assert(frame.hidden and not ns.ArrowLeads(), "RestedXP arrow mode keeps our arrival pin hidden")
leadNotices = 0
ns.db.restedxpArrow = "shortestPath"
ns.ArrowBearingChanged()
assert(not frame.hidden and frame.arrival, "switching to Shortest Path's arrow at a held stop shows the arrival pin")
assert(ns.ArrowLeads() and leadNotices >= 1, "and hands the arrow lead over so RestedXP's arrow can step aside")
ns.db.restedxpArrow = "restedxp"
ns.ArrowBearingChanged()
assert(frame.hidden and not ns.ArrowLeads(), "switching back to RestedXP's arrow hides the arrival pin again")
insideHeld = false
tickers[#tickers].callback()
assert(not ns.ArrivalStop(), "leaving the stop while RestedXP leads still clears the remembered arrival")
ns.StopInside = origStopInside
ns.ArrowLeadChanged = origLeadChanged
ns.PointGuideArrow(nil)

-- #1308: a companion with its own arrow hides our frame on any journey, the player's own included. The marker poll
-- keeps placing the native marker, and the lead stays ours, so a guide addon's arrow stays down beside the companion's.
owner = nil
ns.db.arrivalPin = true
driver.move({ map = 1, x = 0, y = 0, z = 0 })
ns.PointGuideArrow(markerBends, placeMarker)
assert(not frame.hidden and ns.ArrowLeads(), "the journey starts with our frame leading")
leadNotices = 0
ns.ArrowLeadChanged = function()
	leadNotices = leadNotices + 1
end
assert(ns.SetArrowShown("Queston", false) == true and ns.SetArrowShown("Other", false) == true, "two owners hold")
assert(frame.hidden and ns.ArrowLeads(), "the companion's arrow leads in our frame's place")
assert(leadNotices == 0, "so no guide bridge hears the lead change")
local companionTicker = tickers[#tickers]
assert(not companionTicker.cancelled, "the marker poll takes over")
local companionPlaced = #markerPlaces
driver.move({ map = 1, x = 80, y = 0, z = 0 })
companionTicker.callback()
assert(#markerPlaces > companionPlaced, "the native marker still follows the bends")
ns.PointGuideArrow(markerBends, placeMarker)
assert(frame.hidden and ns.ArrowLeads(), "a new leg stays hidden under the hold")
assert(ns.SetArrowShown("Queston", true) == true)
assert(frame.hidden, "one owner releasing leaves the other's hold")
assert(ns.SetArrowShown("Other", true) == true)
assert(not frame.hidden and tickers[#tickers].cancelled, "the last release brings our frame and its ticker back")

-- A bend on another map with no marker leading there is one no arrow here can point at, held or not.
ns.SetArrowShown("Queston", false)
ns.PointGuideArrow({ { map = 2, x = 0, y = 0 }, { map = 2, x = 100, y = 0 } }, placeMarker)
assert(not ns.ArrowLeads(), "nothing leads to a bend neither the marker nor an arrow can point at")

-- The arrival pin is part of our frame: hidden while held, shown on release.
ns.PointGuideArrow(nil)
insideHeld = true
ns.StopInside = function(stop)
	return stop == heldStop and insideHeld
end
ns.PointArrivalPin(heldStop)
assert(frame.hidden and ns.ArrowLeads(), "a held companion keeps the arrival pin hidden")
ns.SetArrowShown("Queston", true)
assert(not frame.hidden and frame.arrival, "release shows the arrival pin")
ns.PointArrivalPin(nil)
ns.StopInside = origStopInside
ns.ArrowLeadChanged = origLeadChanged

for _, case in ipairs({ { "  ", false }, { 7, false }, { "Queston" }, { "Queston", 1 } }) do
	local ok, reason = ns.SetArrowShown(case[1], case[2])
	assert(ok == nil and reason == "invalid", "a blank owner or a non-boolean switch is refused")
end
ns.PointGuideArrow(nil)

-- A mouth on the current journey shows one instruction independently of quest objectives.
owner = nil
local cave = {
	{ map = 1, x = 0, y = 0, depthCut = 0.75 },
	{ map = 1, x = 20, y = 0, depth = 25 },
	{ map = 1, x = 40, y = 0, depth = 40 },
}
ns.db.arrowObjectives = false
driver.move({ map = 1, x = 0, y = 0, z = 0 })
local caveMapType = env.Enum.UIMapType
local zoneMap, mapInfoAt = ns.ZoneMap, env.C_Map.GetMapInfoAtPosition
local zoneType, dungeonType, microType = caveMapType.Zone, caveMapType.Dungeon, caveMapType.Micro
caveMapType.Zone, caveMapType.Dungeon, caveMapType.Micro = 3, 4, 5
local caveLookups = 0
ns.ZoneMap = function(map, x, y)
	assert(map == 1 and x == 20 and y == 0, "look up the underground point, ahead of the player")
	return 37, {
		GetXY = function()
			return 0.25, 0.5
		end,
	}
end
env.C_Map.GetMapInfoAtPosition = function(map, x, y)
	assert(map == 37 and x == 0.25 and y == 0.5, "look up a local map at the cave coordinates")
	caveLookups = caveLookups + 1
	return { name = "Jasperlode Mine", mapType = caveMapType.Micro }
end
ns.PointGuideArrow(cave, place)
assert(frame.Lines.text == "Descend into Jasperlode Mine", "the named entrance has one line with objectives off")
assert(frame.Lines.maxLines == 4, "the cave cue gets a line beyond the three objective lines")
driver.move({ map = 1, x = 13, y = 0, z = 0 })
assert(not ns.AdvanceGuide(), "being near the next bend cannot pass the entrance early")
assert(ns.GuideInstruction() == "Descend into Jasperlode Mine", "the same cue stays up to the actual mouth")
assert(caveLookups == 1, "the arrow and tracker share the active entrance name")
driver.move({ map = 1, x = 16, y = 0, z = 0 })
assert(ns.AdvanceGuide(), "crossing the mouth advances guidance")
ns.RefreshArrowLines()
assert(not ns.GuideInstruction() and not frame.Lines:IsShown(), "the cue clears after crossing")
assert(frame.Lines.maxLines == 3, "ordinary travel returns to the three-line cap")
env.C_Map.GetMapInfoAtPosition = function()
	return { name = "Elwynn Forest", mapType = caveMapType.Zone }
end
ns.PointGuideArrow(nil)
driver.move({ map = 1, x = 0, y = 0, z = 0 })
ns.PointGuideArrow(cave, place)
assert(ns.GuideInstruction() == "Descend underground", "a zone name does not stand in for an unnamed cave")
ns.ZoneMap, env.C_Map.GetMapInfoAtPosition = zoneMap, mapInfoAt
caveMapType.Zone, caveMapType.Dungeon, caveMapType.Micro = zoneType, dungeonType, microType
ns.PointGuideArrow(points, place)
assert(not ns.GuideInstruction(), "rerouting to a surface path clears the cue")
local destination = points[#points]
ns.PointGuideArrow({ destination }, nil, nil, destination, true)
assert(frame.Progress.text == "Bearing only (not a route)", "the fallback arrow labels the bearing")
assert(frame:IsShown() and ns.ArrowLeads(), "the bearing is visible")
assert(not ns.GuideState() and not ns.GuideTargets(), "the bearing is private to the arrow")
ns.PointGuideArrow(points, place)
assert(frame.Progress.text == "" and ns.GuideState(), "route guidance replaces the bearing label")

-- #1856: a guide's stop has no height of its own, only the ground the walk reached. Either one lets the player's
-- place on the outgoing leg pass the bend; another floor or the way in to a switchback does not.
local floors, playerHeight = ns.Floor, 5
ns.Floor = {
	Height = function()
		return playerHeight
	end,
}
local function passes(x, y, height, last)
	playerHeight = height
	driver.move({ map = 1, x = -50, y = 0, z = 5 })
	last.map = 1
	ns.PointGuideArrow({ { map = 1, x = -50, y = 0, z = 5 }, { map = 1, x = 0, y = 0, z = 5 }, last }, place)
	driver.move({ map = 1, x = x, y = y, z = 5 })
	return ns.AdvanceGuide()
end
for _, field in ipairs({ "z", "ground" }) do
	assert(passes(0, 30, 5, { x = 0, y = 80, [field] = 5 }), "the outgoing leg passes the bend by its " .. field)
	assert(not passes(0, 30, 15, { x = 0, y = 80, [field] = 5 }), "another floor does not, by its " .. field)
	assert(not passes(-30, 0, 5, { x = -50, y = 12, [field] = 5 }), "a switchback's way in does not, by its " .. field)
end
-- Beside the outgoing leg on a hillside the walk still counts as followed, so the bend has to pass there too.
assert(passes(12, 50, 11, { x = 0, y = 80, z = 5 }), "uphill of the outgoing leg passes the bend")
assert(not passes(2, 50, 11, { x = 0, y = 80, z = 5 }), "a floor above the leg does not")
assert(not passes(-14, 13, 5, { x = -50, y = 25, z = 20 }), "the way in below a switchback's upper leg does not")
assert(not passes(3, 50, 11, { x = 0, y = 80, z = 5 }), "a bridge over the leg does not")
assert(passes(2, 20, 5, { x = 0, y = 200, ground = 8 }), "a corner taken wide onto a long last leg passes the bend")
assert(not passes(12, 14, 5, { x = 0, y = 200, ground = 8 }), "a corner cut short of the leg does not")
driver.move({ map = 1, x = -50, y = 0, z = 5 })
playerHeight = 5
ns.PointGuideArrow({
	{ map = 1, x = -50, y = 0, z = 5 },
	{ map = 1, x = 0, y = 0, z = 5, jump = true },
	{ map = 1, x = 0, y = 200, z = 8 },
}, place)
driver.move({ map = 1, x = 2, y = 20, z = 5 })
assert(not ns.AdvanceGuide(), "walking beside a drop does not pass the place to jump from")
-- A crest on the way in is a grade point, so the way in is as high as its nearest segment, not as its two ends.
playerHeight = 11
driver.move({ map = 1, x = -64, y = 0, z = 5 })
ns.PointGuideArrow({
	{ map = 1, x = -64, y = 0, z = 5 },
	{ map = 1, x = -30, y = 0, z = 11, grade = true },
	{ map = 1, x = 0, y = 0, z = 5 },
	{ map = 1, x = -64, y = 32, z = 5 },
}, place)
driver.move({ map = 1, x = -30, y = 7.3, z = 5 })
assert(not ns.AdvanceGuide(), "the crest of a switchback's way in does not")
-- #1873: flat ground beside a ramp and a hairpin's lower leg must still hold the bend without walking data;
-- height alone cannot tell them from a walkable hillside.
local function passesWalk(walk, x, y, height)
	playerHeight = height
	driver.move({ map = 1, x = walk[1].x, y = walk[1].y, z = walk[1].z or walk[1].ground or 0 })
	ns.PointGuideArrow(walk, place)
	driver.move({ map = 1, x = x, y = y, z = height })
	return ns.AdvanceGuide()
end
local function rampWalk(topZ)
	return {
		{ map = 1, x = -50, y = 0, z = 0 },
		{ map = 1, x = 0, y = 0, z = 0 },
		{ map = 1, x = 0, y = 40, z = topZ },
	}
end
local hairpin = {
	{ map = 1, x = -150, y = 0, z = 0 },
	{ map = 1, x = 0, y = 0, z = 0 },
	{ map = 1, x = -150, y = 60, z = 14 },
}
local prevTol = ns.db.offPathTolerance
ns.db.offPathTolerance = 15
assert(not passesWalk(rampWalk(10), 6, 24, 0), "flat ground 6 yd beside a 25% ramp holds the bend")
assert(not passesWalk(rampWalk(10), 9, 30, 0), "flat ground 9 yd beside a 25% ramp holds the bend")
assert(not passesWalk(rampWalk(16), 9, 22, 0), "flat ground 9 yd beside a 40% ramp holds the bend")
assert(not passesWalk(hairpin, -100, 27, 1), "hairpin lower leg 8 yd below the upper leg holds the bend")

-- With walking data, only confirmed walkable ground between the player and the outgoing leg relaxes OnSlope's guard.
local origPathGrid, origPath = ns.PathGrid, ns.Path
local sightWalkable, sightPoint = false, nil
ns.Path = {
	HasData = function(map)
		return map == 1
	end,
}
ns.PathGrid = {
	Sight = function(_, _, _, _, point)
		sightPoint = point
		return sightWalkable
	end,
}
local downhillZ = {
	{ map = 1, x = -50, y = 0, z = 20 },
	{ map = 1, x = 0, y = 0, z = 10 },
	{ map = 1, x = 0, y = 80, z = 0 },
}
local downhillGround = {
	{ map = 1, x = -50, y = 0, z = 20 },
	{ map = 1, x = 0, y = 0, z = 10 },
	{ map = 1, x = 0, y = 80, ground = 0 },
}
local uphillWalk = {
	{ map = 1, x = -50, y = 0, z = 0 },
	{ map = 1, x = 0, y = 0, z = 10 },
	{ map = 1, x = 0, y = 80, z = 20 },
}
local gentleDownhill = {
	{ map = 1, x = -50, y = 0, z = 20 },
	{ map = 1, x = 0, y = 0, z = 10 },
	{ map = 1, x = 69.28, y = 40, z = 0 },
}
sightWalkable = false
assert(not passesWalk(rampWalk(10), 6, 24, 0), "blocked sight keeps flat ground beside a ramp on the bend")
assert(not passesWalk(hairpin, -100, 27, 1), "blocked sight keeps a hairpin's lower leg on the bend")
assert(not passesWalk(downhillZ, 12, 50, 8.75), "blocked sight holds a sloped bend")
assert(sightPoint == downhillZ[3], "sight checks the nearest outgoing segment's end point")
sightWalkable = true
assert(passesWalk(downhillZ, 12, 50, 8.75), "walkable hillside uphill beside a downhill outgoing leg passes by z")
assert(
	passesWalk(downhillGround, 12, 50, 8.75),
	"walkable hillside uphill beside a downhill outgoing leg passes by ground"
)
assert(passesWalk(uphillWalk, 12, 50, 11.25), "walkable hillside downhill beside an uphill outgoing leg passes")
assert(passesWalk(gentleDownhill, 29.64, 28.66, 9), "walkable hillside beside a gentle downhill bend passes")
assert(passes(8, 50, 14, { x = 0, y = 80, z = 5 }), "walkable 48-degree hillside beside the leg passes the bend")
ns.PathGrid, ns.Path = origPathGrid, origPath
ns.db.offPathTolerance = prevTol
ns.Floor = floors

-- Each Edit Mode layout keeps its own place; one never placed in keeps the place saved before layouts were told apart.
do
	local ACCOUNT, CHARACTER = 1, 2
	env.Enum.EditModeLayoutType = { Preset = 0, Account = ACCOUNT, Character = CHARACTER }
	env.Enum.EditModePresetLayoutsMeta = { NumValues = 3 }
	-- The client lists only the layouts players made, and counts its three presets before them.
	local layouts = { layouts = { {}, { layoutName = "Desk", layoutType = ACCOUNT } }, activeLayout = 5 }
	env.C_EditMode = {
		GetLayouts = function()
			return layouts
		end,
	}
	local function drag(x, y)
		frame.centerX, frame.centerY = x, y
		frame.OnDragStop(frame)
	end
	local function use(kind, name)
		layouts.layouts[2] = { layoutName = name, layoutType = kind }
		driver.fire("EDIT_MODE_LAYOUTS_UPDATED", layouts, false)
		return (ns.Mover.GetPlace("arrow"))
	end
	local firstCharacter = ns.charDB
	ns.db.arrowX, ns.db.arrowY = 1, 2
	driver.fire("PLAYER_SPECIALIZATION_CHANGED", "player")
	assert(ns.Mover.LayoutKey() == nil, "a specialization told before the layouts says nothing of them")
	drag(100, 120)
	assert(ns.db.arrowX == 100, "before the client tells its layouts, the single place is used")
	assert(use(ACCOUNT, "Desk") == 100, "the place saved before the update still holds")
	drag(300, 400)
	assert(use(ACCOUNT, "Desk") == 300 and ns.db.arrowX == 100, "a drag saves to the layout, not over the older place")
	assert(use(ACCOUNT, "Laptop") == 100, "a layout never placed in keeps the older place")
	frame.OnMouseUp(frame, "RightButton")
	assert(
		use(ACCOUNT, "Laptop") == nil and frame.point[1] == "TOP",
		"a reset takes the stock place, not the older one"
	)
	assert(use(ACCOUNT, "Desk") == 300, "and leaves the other layout's place")
	assert(use(CHARACTER, "Desk") == 100, "a character's own layout is not the account's of the same name")
	use(CHARACTER, "Raid")
	drag(50, 60)
	ns.charDB = {}
	assert(use(CHARACTER, "Raid") == 100, "another character's own layout of that name has its own place")
	drag(70, 80)
	assert(use(CHARACTER, "Raid") == 70 and use(ACCOUNT, "Desk") == 300, "while account layouts are shared")
	ns.charDB = firstCharacter
	assert(use(CHARACTER, "Raid") == 50, "and the first character's stays where it was")
	layouts.activeLayout = 2
	driver.fire("PLAYER_SPECIALIZATION_CHANGED", "party1")
	assert(ns.Mover.GetPlace("arrow") == 50, "another player's specialization switches nothing")
	driver.fire("PLAYER_SPECIALIZATION_CHANGED", "player")
	assert(ns.Mover.GetPlace("arrow") == 100, "a specialization's layout is followed, a preset included")
	drag(10, 20)
	layouts.activeLayout = 3
	driver.fire("EDIT_MODE_LAYOUTS_UPDATED", layouts, false)
	assert(ns.Mover.GetPlace("arrow") == 100, "each preset has its own place")
	-- Every poll asks where the arrow belongs: no client read, no garbage.
	env.C_EditMode = nil
	if jit then
		jit.off() -- its traces count as allocations
	end
	collectgarbage("collect")
	collectgarbage("stop")
	local before = collectgarbage("count")
	for _ = 1, 1000 do
		ns.Mover.LayoutKey()
		ns.Mover.GetPlace("arrow")
	end
	local grown = collectgarbage("count") - before
	collectgarbage("restart")
	assert(grown == 0, "a poll allocates " .. grown .. " KB")
end
print("arrow_spec: ok")
