-- Exercise the real compass against allocation-free UI spies, including a stopped OnUpdate.
local source = arg[1] or "UI/Compass.lua"
local calls = { text = 0, atlas = 0, info = 0, objects = 0, points = 0, panels = 0, colors = 0 }
local ZEPPELIN = "Interface\\AddOns\\ShortestPathForever\\media\\Zeppelin"
local layoutFrame
local stripTemplate, moverFrame
local atlasSizes = {
	["Waypoint-MapPin-Tracked"] = { width = 30, height = 30 },
	flightmasterferry = { width = 32, height = 32 },
	["poi-door-arrow-up"] = { width = 13, height = 14 },
	["poi-door-arrow-down"] = { width = 13, height = 14 },
	TaxiNode_Continent_Neutral = { width = 28, height = 28 },
	taxinode_alliance = { width = 21, height = 21 },
	taxinode_horde = { width = 21, height = 21 },
	taxinode_neutral = { width = 21, height = 21 },
}
local function noop() end
local methods = {
	SetFrameStrata = noop,
	ClearAllPoints = noop,
	SetClampedToScreen = noop,
	SetMovable = noop,
	StartMoving = noop,
	StopMovingOrSizing = noop,
	SetAllPoints = noop,
}
function methods:RegisterForDrag()
	self.mouse = true
end
function methods:EnableMouse(enabled)
	self.mouse = enabled
end
function methods:GetCenter()
	return self.centerX, self.centerY
end
function methods:SetScale(value)
	self.scale = value
end
function methods:GetScale()
	return self.scale or 1
end
function methods:GetEffectiveScale()
	return self.scale or 1
end
function methods.SetColorTexture(region, ...)
	calls.colors = calls.colors + 1
	region.color = { ... }
end
function methods.SetBackdrop(region, ...)
	calls.panels = calls.panels + 1
	region.backdrop = { ... }
end
function methods.SetBackdropColor()
	calls.panels = calls.panels + 1
end
function methods.SetBackdropBorderColor()
	calls.panels = calls.panels + 1
end
local function object()
	calls.objects = calls.objects + 1
	return setmetatable({ scripts = {}, events = {} }, { __index = methods })
end
function methods:SetSize(width, height)
	self.width, self.height = width, height
end
function methods:GetWidth()
	return self.width or 0
end
function methods:GetHeight()
	return self.height or 0
end
function methods:IsVisible()
	return not self.hidden
end
-- Not laid out: the stock place has nothing of its own to measure (tests/stock_place_spec.lua covers the layout).
function methods.GetRect() end
function methods:IsMouseEnabled()
	return self.mouse
end
function methods:SetDesaturated(value)
	self.desaturated = value
end
function methods:SetAtlas(atlas)
	assert(atlasSizes[atlas], "unverified atlas: " .. atlas)
	calls.atlas = calls.atlas + 1
	self.atlas, self.texture = atlas, nil
	-- The client leaves the atlas's place on its sheet as the texture's coordinates until they are set again.
	self.atlasCrop = atlas
end
function methods:SetTexCoord()
	self.atlasCrop = nil
end
function methods:SetTexture(texture)
	-- A file over an atlas's crop draws a corner of the file: Art.Icon resets the coordinates first.
	assert(not self.atlasCrop, "SetTexture over the crop " .. tostring(self.atlasCrop) .. " left: use Art.Icon")
	self.texture, self.atlas = texture, nil
end
function methods:SetPoint(point, owner, relativePoint, x, y)
	calls.points = calls.points + 1
	self.anchorPoint, self.owner, self.relativePoint, self.x, self.y = point, owner, relativePoint, x, y
	-- The compass keeps the player's position in its own x and y.
	self.atX, self.atY = x, y
end
function methods:SetText(text)
	calls.text = calls.text + 1
	self.text = text
end
function methods:SetFormattedText(format, value)
	self:SetText(string.format(format, value))
end
function methods:SetAlpha(alpha)
	self.alpha = alpha
end
function methods:SetRotation(rotation)
	self.rotation = rotation
end
function methods:SetShown(shown)
	if shown then
		self:Show()
	else
		self:Hide()
	end
end
function methods:Show()
	local hidden = self.hidden
	self.hidden = false
	if hidden and self.scripts.OnShow then
		self.scripts.OnShow(self)
	end
end
function methods:Hide()
	if self.hidden then
		return
	end
	self.hidden = true
	if self.scripts.OnHide then
		self.scripts.OnHide(self)
	end
end
-- As the client does: setting a mouse script or registering for drag turns the frame's mouse on.
function methods:SetScript(name, fn)
	self.scripts[name] = fn
	if fn and (name:find("^OnMouse") or name == "OnEnter" or name == "OnLeave" or name:find("^OnDrag")) then
		self.mouse = true
	end
end
function methods:RegisterEvent(event)
	self.events[event] = true
end
methods.RegisterUnitEvent = methods.RegisterEvent
function methods:UnregisterAllEvents()
	for event in pairs(self.events) do
		self.events[event] = nil
	end
end
function methods.CreateTexture()
	return object()
end
function methods.CreateFontString(_, _, _, font)
	local text = object()
	text.font = font
	return text
end
local x, y, map, facing = 0, 0, 1, 0
local guided, strip = true, nil
local bend = { map = 1, x = 100, y = 0 }
local nextBend = { map = 1, x = 100, y = 100 }
local stop = { map = 1, x = 0, y = -100, kind = "taxi", id = 26 }
local goal = { map = 1, x = -100, y = 0 }
local dock = { map = 1, x = 0, y = -100, z = 10 }
local dockKind = "boat"
local gamepad = false
local arrival
local ns = {
	db = { compass = true, journey = true },
	GamepadUI = function()
		return gamepad
	end,
	TaxiNodes = { [26] = { faction = "Alliance" } },
	IsJourneyGuided = function()
		return guided
	end,
	ArrivalStop = function()
		return arrival
	end,
	GuideTargets = function()
		return bend, nextBend, stop, goal
	end,
	DockPoint = function()
		return dock
	end,
	DockKind = function()
		return dockKind
	end,
	-- Journey.lua's guarded read of UnitPosition.
	JourneyPosition = function()
		return x, y, nil, map
	end,
}
assert(loadfile("Locales/enUS.lua"))("ShortestPathForever", ns)
local env = setmetatable({
	UIParent = {
		GetEffectiveScale = function()
			return 1
		end,
		GetWidth = function()
			return 1366
		end,
		GetHeight = function()
			return 768
		end,
	},
	CreateFrame = function(_, name, _, template)
		-- Mover.lua's own frame for a fine drag is not the compass.
		if name ~= "ShortestPathForeverCompass" then
			moverFrame = object()
			return moverFrame
		end
		stripTemplate = template
		strip = object()
		return strip
	end,
	GetPlayerFacing = function()
		return facing
	end,
	canaccessvalue = function()
		return true
	end,
	UnitFactionGroup = function()
		return "Horde"
	end,
	C_Texture = {
		GetAtlasInfo = function(atlas)
			calls.info = calls.info + 1
			return assert(atlasSizes[atlas])
		end,
	},
	C_Timer = {
		NewTicker = function(interval, fn)
			return {
				interval = interval,
				fn = fn,
				Cancel = function(self)
					self.cancelled = true
				end,
			}
		end,
	},
}, { __index = _G })
-- The shared art helpers the compass draws with: ns.Art.Fit and ns.SetTransportIcon.
env.CreateFromMixins = function()
	return {}
end
-- The step markers are ForeverCore's own, so the real shared module is loaded, as the client loads it.
local ForeverCore = dofile("tests/forever_core.lua")
env.ForeverCore = { Art = ForeverCore.load(env, "ForeverCore", { "UI/Art.lua" }).Art }
-- UI/Map.lua's pins build on UI/Canvas.lua, which the compass never reaches.
ns.Canvas = { PinMixin = {} }
ns.Init = function() end
local stubs = { DockKind = ns.DockKind, DockPoint = ns.DockPoint }
for _, file in ipairs({
	"Core/Distance.lua",
	"UI/Art.lua",
	"UI/Looks.lua",
	"UI/Map.lua",
	"UI/Mover.lua",
	"UI/TurnAround.lua",
}) do
	setfenv(assert(loadfile(file)), env)("ShortestPathForever", ns)
end
layoutFrame = moverFrame -- made as Mover.lua loads, to hear of Edit Mode layouts
ns.Init, ns.DockKind, ns.DockPoint = nil, stubs.DockKind, stubs.DockPoint
setfenv(assert(loadfile(source)), env)("ShortestPathForever", ns)
local function close(actual, expected, tolerance)
	assert(math.abs(actual - expected) < (tolerance or 1e-6), tostring(actual) .. " ~= " .. tostring(expected))
end
local function step(dt)
	if strip.scripts.OnUpdate then
		strip.scripts.OnUpdate(strip, dt or 1 / 60)
	elseif strip.ticker and not strip.ticker.cancelled then
		strip.ticker.fn()
	end
end
local function settle()
	for _ = 1, 180 do
		step()
	end
	assert(not strip.scripts.OnUpdate, "settled and still compass must detach OnUpdate")
end
local function wake(event)
	assert(strip.events[event], "missing wake event")
	strip.scripts.OnEvent(strip, event)
end
ns.RefreshCompass()
close(strip.Bend.x, 0)
close(strip.Next.x, -90)
close(strip.Stop.x, 180)
assert(strip.Goal.hidden, "clamped markers at the same edge must collapse")
assert(strip.Distance.text == "100 yd")
ns.db.metres = true
ns.RefreshCompass()
assert(strip.Distance.text == "100 m", "stationary compass refreshes its distance units, with the game's own yards")
ns.db.metres = false
ns.RefreshCompass()
assert(strip.Distance.text == "100 yd")
close(strip.Bend.width, 20)
close(strip.Bend.height, 20)
close(strip.Next.width, 16)
close(strip.Next.height, 16)
close(strip.Goal.width / strip.Goal.height, 1)
assert(strip.Bend.texture == ns.NumberFile(1) and strip.Bend.atlas == nil, "the next turn wears numbered marker 1")
assert(strip.Next.texture == ns.NumberFile(2) and strip.Next.atlas == nil, "the turn after wears 2")
assert(strip.Goal.texture == ns.PIN_FILE and strip.Goal.atlas == nil, "the goal marker uses the addon's own gold pin")
assert(strip.Distance.font == "GameFontHighlightSmall")

-- No panel, no border, no backdrop template: the compass is the world's own palette on the screen.
assert(stripTemplate == nil, "the compass asks for no frame template: " .. tostring(stripTemplate))
assert(calls.panels == 0, "no background or border is ever drawn: " .. calls.panels)
assert(strip.backdrop == nil)
-- The words wear the game's own fonts: the highlight font for the yards, the gold label font for the letters.

-- Ticks are the game's parchment gold, major ones longer, and they fade out towards the ribbon's ends.
local labels, faded = 0, false
for index, tick in ipairs(strip.ticks) do
	assert(tick.color, "every tick is a colour texture")
	assert(tick.major == (index % 6 == 1), "every fourth tick is a major one")
	close(tick.width, 2)
	assert(tick.height == (tick.major and 10 or 6), "major ticks are the longer ones")
	-- Ticks inside the ribbon hang from its top; those past its ends are hidden and never placed.
	if tick.anchorPoint then
		assert(tick.anchorPoint == "TOP" and tick.atY == -6, "ticks hang from the ribbon's top")
	end
	if tick.major then
		labels = labels + 1
		-- FontStyles.xml: GameFontNormalMed3 is SystemFont_Shadow_Med3, Friz 14 in NORMAL_FONT_COLOR's gold with a
		-- (1, -1) shadow.
		assert(tick.label.font == "GameFontNormalMed3", "the game's own medium font, its gold and shadow built in")
		if tick.label.owner then
			assert(tick.label.anchorPoint == "TOP" and tick.label.owner == tick and tick.label.atY == -4)
		end
	end
	-- Facing north, the ticks run from the centre to the edge of the ribbon.
	close(tick.color[1], 0.72)
	close(tick.color[2], 0.67)
	close(tick.color[3], 0.55)
	close(tick.color[4], 0.9)
	if tick.alpha and tick.alpha < 0.05 then
		faded = true
	end
	if index == 1 then
		close(tick.alpha, 1)
	end
	if index == 5 then
		assert(tick.alpha > 0.2 and tick.alpha < 0.4, "a tick past the middle of the ribbon is already fainter")
	end
end
assert(labels == 4, "the four directions, as every compass has")
assert(faded, "the ribbon dissolves at its ends instead of stopping at a border")
-- The marker row sits below the letters the 14-unit font hangs under the taller ticks (Bend is the tallest at 20):
-- the ticks and their gap end 20 units under the frame's top and the letters at 34, so the row's 20-unit marker is
-- centred at 45, a unit below them.
assert(strip.Bend.anchorPoint == "CENTER" and strip.Bend.atY == -12.5, "markers hang clear of the letters")
-- The frame is tall enough for the distance, 2 units under the marker row's bottom edge, and its clamp to the screen.
close(strip.height, 65)
close(strip.Center.width, 2)
close(strip.Center.height, 12)
assert(strip.Center.anchorPoint == "TOP" and strip.Center.atY == -3, "the centre mark hangs just under the top")
close(strip.Center.color[1], 1)
close(strip.Center.color[2], 0.82)
close(strip.Center.color[3], 0)
close(strip.Center.color[4], 1)
-- The goal and stop at full strength, the turn after the next one dimmer still.
close(strip.Goal.alpha, 1)
close(strip.Stop.alpha, 1)
close(strip.Bend.alpha, 1)
close(strip.Next.alpha, 0.6)

-- The stop's marker is its own number when it has one and the art reaches; otherwise it is the goal pin.
stop = { map = 1, x = 0, y = -100, number = 3 }
ns.RefreshCompass()
assert(strip.Stop.texture == ns.NumberFile(3), "a known stop number wears its own marker")
stop.number = 30
ns.RefreshCompass()
assert(strip.Stop.texture == ns.PIN_FILE, "above 25 the stop falls back to the goal pin")
stop = { map = 1, x = 0, y = -100, kind = "taxi", id = 26 }
ns.RefreshCompass()

-- The old 10 Hz gate leaves this first 60 Hz frame stationary.
facing = math.pi / 4
step()
assert(strip.Bend.x > 0 and strip.Bend.x < 90, "first frame must glide, without waiting 0.1 seconds or snapping")
local first = strip.Bend.x
step()
assert(strip.Bend.x > first and strip.Bend.x < 90, "every moving frame must advance")
settle()
close(strip.Bend.x, 90)
local idlePoints, idleText, idleAtlas = calls.points, calls.text, calls.atlas
for _ = 1, 30 do
	strip.ticker.fn()
end
assert(calls.points == idlePoints and calls.text == idleText and calls.atlas == idleAtlas, "idle polls must not redraw")

-- Keyboard movement wakes immediately; the poll also catches turns and boat travel without events.
wake("PLAYER_STARTED_TURNING")
assert(strip.scripts.OnUpdate)
facing = math.pi / 3
step()
assert(strip.Bend.x > 90 and strip.Bend.x < 120)
settle()
facing = math.pi / 6
strip.ticker.fn()
assert(strip.scripts.OnUpdate)
step()
assert(strip.Bend.x < 120 and strip.Bend.x > 60)
settle()
x = 1
strip.ticker.fn()
assert(strip.scripts.OnUpdate and strip.Distance.text == "99 yd")
settle()

-- North is a seam, not a full turn, and elapsed time determines decay rather than frame count.
local function startHeading(angle)
	strip:Hide()
	facing = angle
	ns.RefreshCompass()
end
x = 0
startHeading(2 * math.pi - 0.03)
facing = 0.03
step()
assert(strip.Bend.x > -0.03 * 360 / math.pi and strip.Bend.x < 0, "north wrap must take the short arc")
settle()
close(strip.Bend.x, 0.03 * 360 / math.pi)
startHeading(0.03)
facing = 2 * math.pi - 0.03
step()
assert(strip.Bend.x > 0 and strip.Bend.x < 0.03 * 360 / math.pi)
settle()
local function sample(rate)
	startHeading(0)
	facing = math.pi / 3
	for _ = 1, rate / 10 do
		step(1 / rate)
	end
	return strip.Bend.x
end
close(sample(30), sample(60))
close(sample(60), sample(120))
step(2)
settle()
close(strip.Bend.x, 120)

-- Separately allocated endpoints still represent one destination; the yards move to its surviving icon.
goal = { map = 1, x = 100, y = 0 }
stop = { map = 1, x = 100, y = 0 }
nextBend = { map = 1, x = 100, y = 0 }
startHeading(0)
assert(not strip.Goal.hidden and strip.Stop.hidden and strip.Bend.hidden and strip.Next.hidden)
assert(strip.Distance.owner == strip.Goal and strip.Distance.text == "100 yd")
-- Close bearings collapse even when their distances differ.
stop = nil
bend = { map = 1, x = 40, y = 1 }
nextBend = { map = 1, x = 50, y = 1 }
ns.RefreshCompass()
assert(not strip.Bend.hidden and strip.Next.hidden and strip.Distance.owner == strip.Bend)
assert(strip.Distance.text == "40 yd")
bend = { map = 1, x = 0, y = 50 }
nextBend = { map = 1, x = 100, y = 100 }
ns.RefreshCompass()
assert(not strip.Bend.hidden and not strip.Next.hidden and strip.Distance.owner == strip.Bend)
-- A dock uses its map pin's coordinates and retains its more specific transport art.
stop = { kind = "dock", id = 1 }
bend, nextBend, goal = dock, nil, { map = 1, x = dock.x, y = dock.y, z = dock.z }
ns.RefreshCompass()
assert(not strip.Stop.hidden and strip.Goal.hidden and strip.Bend.hidden)
assert(strip.Distance.owner == strip.Stop and strip.Distance.text == "100 yd")
for _, kind in ipairs({ "boat", "lift", "tram", "portal", "zeppelin", "boat" }) do
	dockKind = kind
	ns.RefreshCompass()
	local ratio = (kind == "lift" or kind == "tram") and 13 / 14 or 1
	close(strip.Stop.width / strip.Stop.height, ratio)
	-- The floor arrows fill their box where the ferry has a margin, so they draw smaller, as on the map.
	close(strip.Stop.height, (kind == "lift" or kind == "tram") and 18 * 15 / 20 or 18)
	if kind == "zeppelin" then
		assert(strip.Stop.texture == ZEPPELIN and strip.Stop.atlas == nil, "the compass draws the zeppelin's own file")
	elseif kind == "boat" then
		assert(strip.Stop.atlas == "flightmasterferry" and strip.Stop.texture == nil, "a boat keeps the ferry atlas")
	elseif kind == "portal" then
		assert(
			strip.Stop.atlas == "TaxiNode_Continent_Neutral" and strip.Stop.texture == nil,
			"a portal wears the map legend's teleport atlas"
		)
	end
end
stop = { kind = "taxi", id = 26, map = 1, x = 0, y = -100 }
ns.RefreshCompass()
assert(strip.Stop.atlas == "taxinode_alliance")
stop.undiscovered = true
step()
assert(
	strip.Stop.atlas == "taxinode_alliance" and strip.Stop.desaturated,
	"an undiscovered point is its side's boot in grey, refreshed in place"
)
-- The node's own side outranks the player's, and one rule draws it on the compass and the tracker alike.
stop.undiscovered = nil
ns.TaxiNodes[26].faction = "Neutral"
ns.RefreshCompass()
assert(
	strip.Stop.atlas == "taxinode_neutral" and not strip.Stop.desaturated,
	"a neutral flight point keeps the neutral mark, in colour once discovered"
)
assert(strip.Stop.atlas == ns.Art.ModeAtlas("flight", "Neutral"), "the compass and the tracker agree on a flight point")
assert(ns.Art.ModeAtlas("flight") == "taxinode_horde", "a node with no side falls back to the player's")
ns.TaxiNodes[26].faction = "Alliance"

-- Sampling moving bearings does not allocate, recreate regions, or repeatedly set unchanged art/text.
bend, nextBend, stop, goal = { map = 1, x = 100, y = 0 }, nil, nil, nil
startHeading(0)
step()
local objects, textCount, atlasCount, infos = calls.objects, calls.text, calls.atlas, calls.info
-- Exclude JIT trace compilation from the Lua allocation measurement.
jit.off()
jit.flush()
local function turn(count)
	for i = 1, count do
		facing = i * 0.0001
		strip.scripts.OnUpdate(strip, 1 / 60)
	end
end
turn(1000)
collectgarbage("collect")
collectgarbage("stop")
local before = collectgarbage("count")
turn(10000)
local allocated = collectgarbage("count") - before
collectgarbage("restart")
assert(allocated < 1, "per-frame allocation: " .. allocated .. " KB")
assert(calls.objects == objects and calls.text == textCount and calls.atlas == atlasCount and calls.info == infos)
print(string.format("compass: 10000 moving frames, %.3f KB allocated, no text/atlas writes or new regions", allocated))

-- The goal pin stands down while a turn remains: the next point is the bend and its 1 is the only thing to aim for.
-- It returns when the bend has merged into the goal, which then carries the distance.
local goalPoint = { map = 1, x = 100, y = 0 }
local turnPoint = { map = 1, x = 50, y = 0 }
x, y = 0, 0
bend, nextBend, stop, goal = turnPoint, nil, nil, goalPoint
startHeading(0)
assert(strip.Goal.hidden and not strip.Bend.hidden, "the goal pin hides while a turn remains")
assert(strip.Distance.owner == strip.Bend and strip.Distance.text == "50 yd")
bend, nextBend, stop, goal = goalPoint, nil, nil, goalPoint
startHeading(0)
assert(not strip.Goal.hidden and strip.Bend.hidden, "the goal pin returns when the bend merges into it")
assert(strip.Distance.owner == strip.Goal and strip.Distance.text == "100 yd")

-- Facing away: past 120 degrees the markers and the distance dim to 0.4 and the turn after hides, kept until the
-- bend is within 100 degrees so turning on the spot does not flicker.
local function bendAt(degrees, nextDegrees)
	local radians = degrees * math.pi / 180
	bend = { map = 1, x = 100 * math.cos(radians), y = 100 * math.sin(radians) }
	nextBend = nextDegrees
			and {
				map = 1,
				x = 100 * math.cos(nextDegrees * math.pi / 180),
				y = 100 * math.sin(nextDegrees * math.pi / 180),
			}
		or nil
	stop, goal = nil, nil
	ns.RefreshCompass()
end
startHeading(0)
bendAt(60, 80)
assert(not strip.behind and not strip.Next.hidden, "ahead, the turn after shows")
assert(strip.Bend.alpha == 1 and strip.Next.alpha == 0.6 and strip.Distance.alpha == 1)
bendAt(130, 80)
assert(strip.behind, "past 120 degrees the compass dims")
assert(strip.Bend.alpha == 0.4 and strip.Goal.alpha == 0.4 and strip.Stop.alpha == 0.4)
assert(strip.Distance.alpha == 0.4, "the distance dims with the markers")
assert(strip.Next.hidden and not strip.Next.visible, "the turn after hides when you face away")
bendAt(110, 80)
assert(strip.behind, "once dimmed it is kept at 110 degrees")
bendAt(100.1, 80)
assert(strip.behind, "and just past 100 degrees it is still kept")
bendAt(99, 80)
assert(not strip.behind, "under 100 degrees it clears")
assert(strip.Bend.alpha == 1 and strip.Distance.alpha == 1)
assert(not strip.Next.hidden and strip.Next.alpha == 0.6)
bendAt(110, 80)
assert(not strip.behind, "and it does not come back until the bend is past 120 again")
bendAt(-130, -80)
assert(strip.behind, "the other side dims it too")
map = 0
step()
assert(strip.Bend.hidden and strip.Distance.hidden, "cross-map points cannot have a bearing")
map, x = 1, nil
step()
assert(strip.alpha == 0 and not strip.scripts.OnUpdate)
x = 0
strip.ticker.fn()
assert(strip.alpha == 1 and not strip.Bend.hidden)
wake("PLAYER_ENTERING_WORLD")
assert(strip.scripts.OnUpdate)
local timer = strip.ticker
ns.db.compass = false
ns.RefreshCompass()
assert(strip.hidden and not strip.scripts.OnUpdate and timer.cancelled and not next(strip.events))
ns.db.compass = true
ns.RefreshCompass()
assert(not strip.hidden and strip.ticker ~= timer and not strip.ticker.cancelled)
ns.db.journey = false
step()
assert(strip.hidden and not strip.scripts.OnUpdate and not strip.ticker)
ns.db.journey = true
ns.RefreshCompass()
guided = false
step()
assert(strip.hidden and not strip.scripts.OnUpdate and not strip.ticker)
print("compass: smooth frames, wrap, frame rates, deduplication, atlas aspect, sleep/wake and visibility: ok")

-- Placing it: shown without a journey, dragged anywhere, kept across sessions and put back by a right-click.
local function at(point, relativePoint, left, up)
	return strip.anchorPoint == point and strip.relativePoint == relativePoint and strip.atX == left and strip.atY == up
end
assert(at("TOP", "TOP", 0, -42) and not strip.mouse, "stock place, click-through")
ns.MoveCompass(true)
assert(not strip.hidden and strip.mouse and not strip.Mover.hidden and not strip.scripts.OnUpdate)
step()
assert(not strip.hidden, "polling keeps an unguided compass up while it is being placed")
strip.centerX, strip.centerY = 240, 300
strip.scripts.OnDragStop(strip)
assert(ns.db.compassX == 240 and ns.db.compassY == 300)
assert(at("CENTER", "BOTTOMLEFT", 240, 300))
ns.MoveCompass(false)
assert(strip.hidden and not strip.mouse and strip.Mover.hidden and not ns.CompassMoving())
guided = true
ns.RefreshCompass()
assert(not strip.hidden and at("CENTER", "BOTTOMLEFT", 240, 300), "a guided compass stays where it was put")
strip.scripts.OnMouseUp(strip, "LeftButton")
assert(ns.db.compassX == 240)
strip.scripts.OnMouseUp(strip, "RightButton")
assert(ns.db.compassX == nil and ns.db.compassY == nil and at("TOP", "TOP", 0, -42))
env.IsMouseButtonDown = function()
	return true
end
-- A Shift-drag moves it a quarter as far as the cursor, for placing it to the pixel, then saves it as a drag does.
local cursorX, cursorY, shift = 1000, 500, true
env.GetCursorPosition = function()
	return cursorX, cursorY
end
env.IsShiftKeyDown = function()
	return shift
end
strip.centerX, strip.centerY = 240, 300
strip.scripts.OnDragStart(strip)
cursorX, cursorY = 1040, 480
-- The client's centre follows where the fine drag put the frame.
local getCenter = methods.GetCenter
methods.GetCenter = function(self)
	return self.atX, self.atY
end
strip.scripts.OnDragStop(strip)
methods.GetCenter = getCenter
assert(ns.db.compassX == 250 and ns.db.compassY == 295, "a Shift-drag moves a quarter of the cursor's way")
assert(at("CENTER", "BOTTOMLEFT", 250, 295))
local started = false
local startMoving = methods.StartMoving
methods.StartMoving = function()
	started = true
end
shift = false
strip.scripts.OnDragStart(strip)
assert(started, "a plain drag follows the cursor")
methods.StartMoving = startMoving
-- A fine drag that loses its button (a loading screen, Alt-Z) ends there and is saved, rather than following on.
shift = true
strip.scripts.OnMouseUp(strip, "RightButton")
strip.centerX, strip.centerY = 240, 300
strip.scripts.OnDragStart(strip)
env.IsMouseButtonDown = function()
	return false
end
cursorX, cursorY = 1080, 500
methods.GetCenter = function(self)
	return self.atX, self.atY
end
moverFrame.scripts.OnUpdate(moverFrame, 1 / 60)
methods.GetCenter = getCenter
assert(ns.db.compassX == 250 and not moverFrame.scripts.OnUpdate, "a lost fine drag stops and saves")
strip.scripts.OnMouseUp(strip, "RightButton")
print("compass: placing, saving and resetting its position: ok")

-- Scaling: ticks, labels and offsets scale with the frame, and a dragged place is saved in screen pixels.
ns.SetCompassScale(150)
close(strip:GetScale(), 1.5)
close(strip.atY, -42 / 1.5)
strip.centerX, strip.centerY = 240, 300
strip.scripts.OnDragStop(strip)
assert(ns.db.compassX == 360 and ns.db.compassY == 450, "a scaled compass saves its place in screen pixels")
assert(at("CENTER", "BOTTOMLEFT", 240, 300), "the saved screen place round-trips back into frame units")
ns.SetCompassScale(100)
close(strip:GetScale(), 1)
strip.scripts.OnMouseUp(strip, "RightButton")
assert(ns.db.compassX == nil and at("TOP", "TOP", 0, -42), "reset still restores the stock offset at 100%")
print("compass: scaling keeps offsets and saved places consistent: ok")

-- Background: none by default; the setting darkens a band behind the marks and turns it off again.
assert(strip.Backdrop.hidden, "the compass floats with no background by default")
ns.SetCompassBackground(40)
assert(not strip.Backdrop.hidden and strip.Backdrop.color[4] == 0.4, "the background darkens at the chosen opacity")
ns.SetCompassBackground(0)
assert(strip.Backdrop.hidden, "0% removes the background")
print("compass: optional background: ok")

-- Time left: off by default; on, the time left exactly as the tracker's header gives it, beside the distance, read
-- once per second of GetTime or when the journey changes.
function methods:IsShown()
	return not self.hidden
end
local clock, reads, left = 100.2, 0, "12:34"
env.GetTime = function()
	return clock
end
ns.JourneyLeft = function()
	reads = reads + 1
	return left
end
local function tick()
	strip.scripts.OnUpdate(strip, 0)
end
ns.RefreshCompass()
assert(strip.Time.hidden and reads == 0, "no time line, and nothing read, by default")
ns.db.compassTime = true
ns.RefreshCompass()
assert(not strip.Time.hidden and strip.Time.text == "12:34", "the header's time left beside the distance")
assert(strip.Time.font == "GameFontNormalSmall", "in the map's label gold")
assert(strip.Time.anchorPoint == "LEFT" and strip.Time.owner == strip.Distance, "beside the distance, inside the band")
local readBefore = reads
left = "12:33"
clock = 100.9
tick()
assert(strip.Time.text == "12:34" and reads == readBefore, "not read again within the same second")
clock = 101.05
tick()
assert(strip.Time.text == "12:33", "read on the header's next second")
left = "0:45"
ns.RefreshCompass()
assert(strip.Time.text == "0:45", "a changed journey is read at once")
left = nil
clock = 102.1
tick()
assert(strip.Time.hidden, "no time while the plan is worked out")
left = "1:00"
guided = false
ns.RefreshCompass()
assert(strip.Time.hidden, "hidden with the compass's guidance")
guided = true
ns.RefreshCompass()
assert(strip.Time.text == "1:00", "and back at once, with no stale time")
ns.db.compassTime = false
ns.RefreshCompass()
assert(strip.Time.hidden, "turned off")
print("compass: optional time left: ok")

-- Arriving in a held stop's area: the ribbon stays up, quietly tinted towards green, with no glow and no markers.
arrival = { map = 1, x = 0, y = 0, hold = true, radius = 50 }
bend, nextBend, stop, goal = nil, nil, nil, nil
x, y = 0, 0
ns.db.compass, guided = true, true
ns.RefreshCompass()
assert(not strip.hidden, "the compass stays up while the player is in the arrived stop's area")
close(strip.ticks[1].color[1], 0.6)
close(strip.ticks[1].color[2], 0.76)
close(strip.ticks[1].color[3], 0.58)
close(strip.ticks[1].color[4], 0.9)
close(strip.Center.color[1], 0.62)
close(strip.Center.color[2], 0.9)
close(strip.Center.color[3], 0.55)
close(strip.Center.color[4], 1)
assert(strip.Bend.hidden and strip.Distance.hidden, "no direction marks are drawn on arrival")
-- Leaving the area with nothing to follow hides the compass as before.
arrival = nil
ns.RefreshCompass()
assert(strip.hidden, "leaving the area hides the compass again")
-- And a following bend returns the parchment gold.
bend = { map = 1, x = 100, y = 0 }
ns.RefreshCompass()
assert(not strip.hidden, "a bend brings the compass back")
close(strip.ticks[1].color[1], 0.72)
close(strip.ticks[1].color[2], 0.67)
close(strip.ticks[1].color[3], 0.55)
close(strip.ticks[1].color[4], 0.9)
close(strip.Center.color[1], 1)
close(strip.Center.color[4], 1)
print("compass: arrival tint and return to the arrow: ok")

-- The optional heading survives the end of guidance and needs no world position.
ns.db.compassWithoutJourney, ns.db.compassTime = true, true
ns.RefreshCompass()
assert(not strip.Bend.hidden and not strip.Time.hidden, "guided cues still show with the option on")
ns.db.journey = false
guided = false
x, y, map, facing = nil, nil, nil, 0
ns.RefreshCompass()
assert(not strip.hidden and strip.alpha == 1, "heading stays visible without a journey or coordinates")
for _, marker in ipairs(strip.markers) do
	assert(marker.hidden, "no route markers survive the end of guidance")
end
assert(strip.Distance.hidden and strip.Time.hidden, "no route readouts in heading mode")
settle()
close(strip.ticks[1].atX, 0)
facing = math.pi / 2
step()
assert(strip.scripts.OnUpdate, "the visible ticker picks up a mouse turn")
settle()
close(strip.ticks[7].atX, 0)
local headingTicker = strip.ticker
ns.db.compass = false
ns.RefreshCompass()
assert(strip.hidden and headingTicker.cancelled and not strip.scripts.OnUpdate, "the main switch stops heading updates")
ns.db.compass = true
ns.RefreshCompass()
assert(not strip.hidden, "the heading returns with the main switch")
ns.db.compassWithoutJourney = false
ns.RefreshCompass()
assert(strip.hidden and not strip.ticker, "turning off the option restores guided-only visibility")
ns.db.journey, ns.db.compassTime, guided = true, false, true
x, y, map, facing = 0, 0, 1, 0
ns.RefreshCompass()

-- With the pointer on the compass while it is being placed, the arrow keys nudge it a step (Shift: ten) and are kept
-- from the game, down and up; every other key reaches the game. Off the compass, or in combat, the keyboard is the
-- game's, and it comes back to the compass when combat ends with the pointer still on it.
local combat, nextFrame = false, {}
env.InCombatLockdown = function()
	return combat
end
env.C_Timer.After = function(_, fn)
	nextFrame[#nextFrame + 1] = fn
end
local function frameLater()
	local due = nextFrame
	nextFrame = {}
	for _, fn in ipairs(due) do
		fn()
	end
end
function methods:EnableKeyboard(on)
	self.keyboard = on
end
function methods:SetPropagateKeyboardInput(on)
	assert(not combat, "SetPropagateKeyboardInput cannot be called in combat")
	self.propagate = on
end
methods.GetCenter = function(self)
	return self.atX, self.atY
end
ns.MoveCompass(true)
strip:SetPoint("CENTER", env.UIParent, "BOTTOMLEFT", 300, 200)
strip.scripts.OnEnter(strip)
assert(strip.keyboard and strip.propagate, "hovering a compass being placed listens, passing keys on")
shift = false
strip.scripts.OnKeyDown(strip, "UP")
assert(strip.propagate == false and at("CENTER", "BOTTOMLEFT", 300, 201), "an arrow key nudges it a step")
assert(ns.db.compassX == 300 and ns.db.compassY == 201, "and the nudge is saved")
strip.scripts.OnKeyUp(strip, "UP")
assert(strip.propagate == false, "its release is kept from the game too")
frameLater()
assert(strip.propagate == true, "a frame later every key reaches the game again")
strip.scripts.OnKeyUp(strip, "W")
assert(strip.propagate == true, "a held movement key's release reaches the game after a nudge")
shift = true
strip.scripts.OnKeyDown(strip, "LEFT")
assert(at("CENTER", "BOTTOMLEFT", 290, 201), "Shift nudges ten")
strip.scripts.OnKeyDown(strip, "W")
assert(strip.propagate == true and at("CENTER", "BOTTOMLEFT", 290, 201), "other keys reach the game")
strip.scale = 2
strip.scripts.OnKeyDown(strip, "RIGHT")
assert(at("CENTER", "BOTTOMLEFT", 295, 201), "a step is the screen's, whatever the compass's scale")
strip.scale = nil
-- A drag places the frame itself; an arrow key during it is kept from the game but moves nothing.
strip.scripts.OnDragStart(strip)
strip.scripts.OnKeyDown(strip, "UP")
strip.scripts.OnDragStop(strip)
assert(ns.db.compassY == 201, "no nudge during a drag")
strip:SetPoint("CENTER", env.UIParent, "BOTTOMLEFT", 295, 201)
strip.scripts.OnLeave(strip)
assert(strip.keyboard == false, "leaving the compass gives the keyboard back")
strip.scripts.OnEnter(strip)
combat = true
moverFrame.scripts.OnEvent(moverFrame, "PLAYER_REGEN_DISABLED")
assert(strip.keyboard == false, "combat gives the keyboard back at once")
strip.scripts.OnKeyDown(strip, "UP")
assert(at("CENTER", "BOTTOMLEFT", 295, 201), "and nothing moves in combat")
combat = false
moverFrame.scripts.OnEvent(moverFrame, "PLAYER_REGEN_ENABLED")
assert(strip.keyboard == true, "after combat the compass under the pointer listens again")
-- Under the gamepad interface the compass never takes the keyboard: the game's navigation owns input (#158).
strip.scripts.OnLeave(strip)
gamepad = true
strip.scripts.OnEnter(strip)
assert(strip.keyboard == false, "no keyboard under the gamepad interface")
moverFrame.scripts.OnEvent(moverFrame, "PLAYER_REGEN_ENABLED")
assert(strip.keyboard == false, "nor after combat under it")
gamepad = false
strip.scripts.OnEnter(strip)
assert(strip.keyboard == true)
gamepad = true
strip.scripts.OnKeyDown(strip, "UP")
assert(strip.keyboard == false and strip.propagate == true, "the gamepad interface coming up gives the keyboard back")
gamepad = false
strip.scripts.OnEnter(strip)
-- Placing turned off with the pointer still on the compass: the next key gives the keyboard back.
ns.MoveCompass(false)
strip.scripts.OnKeyDown(strip, "UP")
assert(strip.keyboard == false and strip.propagate == true and at("CENTER", "BOTTOMLEFT", 295, 201))
print("compass: arrow-key nudge while placing ok")

-- A switched Edit Mode layout brings the compass to that layout's place: while shown on the next poll, whether picked
-- by hand or by a specialization change; while hidden, when it next shows.
do
	env.Enum = { EditModeLayoutType = { Preset = 0, Account = 1, Character = 2 } }
	env.Enum.EditModePresetLayoutsMeta = { NumValues = 3 }
	local active = 4
	env.C_EditMode = {
		GetLayouts = function()
			return {
				layouts = { { layoutName = "Desk", layoutType = 1 }, { layoutName = "Raid", layoutType = 1 } },
				activeLayout = active,
			}
		end,
	}
	local function switch(index, event)
		active = index
		layoutFrame.scripts.OnEvent(layoutFrame, event or "EDIT_MODE_LAYOUTS_UPDATED")
	end
	methods.GetCenter = getCenter
	ns.db.compassX, ns.db.compassY = nil, nil
	switch(4)
	strip.centerX, strip.centerY = 240, 300
	strip.scripts.OnDragStop(strip)
	switch(5)
	strip.ticker.fn()
	assert(at("TOP", "TOP", 0, -42), "a layout it was never placed in has the stock place")
	strip.centerX, strip.centerY = 500, 600
	strip.scripts.OnDragStop(strip)
	switch(4, "PLAYER_SPECIALIZATION_CHANGED")
	strip.ticker.fn()
	assert(at("CENTER", "BOTTOMLEFT", 240, 300), "the next poll follows a switched layout")
	ns.db.compass = false
	ns.RefreshCompass()
	assert(strip.hidden)
	switch(5)
	ns.db.compass = true
	ns.RefreshCompass()
	assert(not strip.hidden and at("CENTER", "BOTTOMLEFT", 500, 600), "a layout switched while hidden holds on show")
end
print("compass: a place for each Edit Mode layout: ok")
