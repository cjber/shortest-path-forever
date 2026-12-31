-- The two bouncing arrows beside the nameplate of the NPC a Nearby services journey walks to (UI/NpcArrows.lua):
-- matching by the GUID's creature entry with the stop's title as the unreadable-GUID fallback, the target the journey
-- sets and keeps on arrival until that plate goes away, the setting, the native animation, and that the nameplate is
-- never written to.
local checks = 0
local function equal(actual, expected, label)
	checks = checks + 1
	if actual ~= expected then
		error(("%s: expected %s, got %s"):format(label, tostring(expected), tostring(actual)), 2)
	end
end
local function check(value, message)
	checks = checks + 1
	assert(value, message)
end

-- A client frame: what it was told and what it was asked.
local function widget(kind, name, parent)
	local frame = { kind = kind, name = name, parent = parent, scripts = {}, events = {}, shown = true }
	local methods = {}
	function methods:SetScript(script, callback)
		self.scripts[script] = callback
	end
	function methods:Show()
		self.shown = true
	end
	function methods:Hide()
		self.shown = false
	end
	function methods:IsShown()
		return self.shown
	end
	function methods:SetSize(width, height)
		self.width, self.height = width, height
	end
	function methods:CreateTexture()
		local texture = widget("Texture", nil, self)
		texture.SetAtlas = function(region, atlas)
			region.atlas = atlas
		end
		return texture
	end
	function methods:ClearAllPoints()
		self.point = nil
	end
	function methods:SetPoint(...)
		self.point = { ... }
	end
	function methods.CreateAnimationGroup()
		local animation = { playing = false }
		function animation.CreateAnimation(group, animationKind)
			group.kind = animationKind
			local translation = {}
			function translation:SetOffset(x, y)
				self.x, self.y = x, y
			end
			function translation:SetDuration(value)
				self.duration = value
			end
			function translation:SetSmoothing(value)
				self.smoothing = value
			end
			group.translation = translation
			return translation
		end
		function animation:SetLooping(value)
			self.looping = value
		end
		function animation:IsPlaying()
			return self.playing
		end
		function animation:Play()
			self.playing = true
		end
		function animation:Stop()
			self.playing = false
		end
		return animation
	end
	function methods:RegisterEvent(event)
		self.events[event] = true
	end
	setmetatable(frame, { __index = methods })
	return frame
end

-- A nameplate or health bar that records every call and write, so the spec can prove the addon only anchors to it.
local function guarded()
	local calls = {}
	local function record(key)
		calls[#calls + 1] = key
	end
	return calls,
		setmetatable({}, {
			__index = function(_, key)
				return function()
					record(key)
				end
			end,
			__newindex = function(target, key, value)
				record(key)
				rawset(target, key, value)
			end,
		})
end

local nameplateCalls, healthBar = guarded()
local writes = {}
local plate
do
	local frame = { UnitFrame = { healthBar = healthBar } }
	plate = setmetatable(frame, {
		__index = function(_, key)
			if key == "IsShown" then
				return function()
					return true
				end
			end
			return function()
				writes[#writes + 1] = key
			end
		end,
		__newindex = function(target, key, value)
			writes[#writes + 1] = key
			rawset(target, key, value)
		end,
	})
end

local frames = {}
local function CreateFrame(kind, name, parent)
	local frame = widget(kind, name, parent)
	frames[#frames + 1] = frame
	return frame
end

local secret = {}
local guid, unitName, plateFor = {}, {}, {}
local stop

local suspended = false
local ns = {
	db = { npcArrows = true },
	JourneyChanged = function() end,
	SuspendJourney = function() end,
	JourneySuspended = function()
		return suspended
	end,
	Init = function(fn)
		fn()
	end,
}

local env = setmetatable({
	UIParent = {},
	CreateFrame = CreateFrame,
	C_NamePlate = {
		GetNamePlateForUnit = function(unit)
			return plateFor[unit]
		end,
	},
	UnitGUID = function(unit)
		return guid[unit]
	end,
	UnitName = function(unit)
		return unitName[unit]
	end,
	canaccessvalue = function(value)
		return value ~= secret
	end,
	hooksecurefunc = function(target, key, hook)
		local original = target[key]
		target[key] = function(...)
			original(...)
			hook(...)
		end
	end,
}, { __index = _G })
env._G = env
ns.Art = {
	Fit = function(texture, atlas, width, height)
		texture.atlas = atlas
		texture.width, texture.height = width, height
		return true
	end,
}

setfenv(assert(loadfile("UI/NpcArrows.lua")), env)("ShortestPathForever", ns)
local NpcArrows = ns.NpcArrows

local function fire(event, unit)
	for _, frame in ipairs(frames) do
		if frame.events[event] and frame.scripts.OnEvent then
			frame.scripts.OnEvent(frame, event, unit)
			return
		end
	end
	error("no event frame registered " .. event)
end

local function arrow()
	for _, frame in ipairs(frames) do
		if frame.name == "ShortestPathForeverNpcArrows" then
			return frame
		end
	end
end

---@param npcID integer
local function creature(npcID)
	return "Creature-0-6864-0-6-" .. npcID .. "-930B57223C"
end

-- Observed on the live Forever client: a readable GUID matches by entry, independently of the displayed name.
guid.live, unitName.live = "Creature-0-6864-0-6-859-930B57223C", "Different title"
check(NpcArrows.Matches({ npc = 859, label = "Guard Berton" }, "live"), "the observed live GUID yields entry 859")
check(
	not NpcArrows.Matches({ npc = 858, label = "Different title" }, "live"),
	"a readable GUID cannot fall back to a matching title"
)

-- A journey to one NPC, with its plate and another NPC's plate on screen: only the matching plate is marked.
guid.npc, unitName.npc = creature(123), "Innkeeper"
guid.other, unitName.other = creature(456), "Stable master"
plateFor.npc, plateFor.other = plate, plate
stop = { npc = 123, label = "Innkeeper" }
ns.JourneyChanged(stop)
fire("NAME_PLATE_UNIT_ADDED", "other")
check(arrow() == nil, "another NPC's plate gets no arrows")
fire("NAME_PLATE_UNIT_ADDED", "npc")
local frame = arrow()
check(frame ~= nil and frame.shown, "the stop's NPC plate gets the arrows")
equal(NpcArrows.ArrowUnit(), "npc", "the matching plate unit")
equal(frame.Left.atlas, "NPE_ArrowRight", "the left arrow points in")
equal(frame.Right.atlas, "NPE_ArrowLeft", "the right arrow points in")
equal(frame.Left.width, 22, "the left arrow is 22 wide")
equal(frame.Right.height, 22, "the right arrow is 22 high")
check(frame.point[1] == "CENTER" and frame.point[2] == healthBar, "the arrows anchor to the health bar")
check(frame.Left.point[2] == healthBar and frame.Right.point[2] == healthBar, "and each arrow to the same bar")
check(frame.scripts.OnUpdate == nil, "the bob must never run Lua each frame")
equal(frame.Left.point[4], -9, "the left arrow starts at the outer end of its bob")
equal(frame.Right.point[4], 9, "the right arrow starts at the outer end of its bob")
check(frame.LeftAnimation:IsPlaying() and frame.RightAnimation:IsPlaying(), "the client animates both arrows")
equal(frame.LeftAnimation.looping, "BOUNCE", "the client reverses the bob")
equal(frame.LeftAnimation.translation.x, 6, "left bob spans six pixels")
equal(frame.RightAnimation.translation.x, -6, "right bob spans six pixels")
equal(frame.LeftAnimation.translation.duration, 0.5, "the complete bob takes one second")
equal(frame.LeftAnimation.translation.smoothing, "IN_OUT", "the bob eases at its ends")

-- Another plate of the same or another NPC does not steal the arrows from the matching one.
fire("NAME_PLATE_UNIT_ADDED", "other")
equal(NpcArrows.ArrowUnit(), "npc", "the matching plate keeps the arrows")

-- A GUID the client will not read falls back to the target's exact title.
guid.fallback, unitName.fallback = secret, "Innkeeper"
plateFor.fallback = plate
fire("NAME_PLATE_UNIT_REMOVED", "npc")
fire("NAME_PLATE_UNIT_REMOVED", "other")
check(
	arrow().shown == false and not arrow().LeftAnimation:IsPlaying() and not arrow().RightAnimation:IsPlaying(),
	"a removed plate stops both animations"
)
fire("NAME_PLATE_UNIT_ADDED", "fallback")
check(arrow().shown, "an unreadable GUID falls back to the exact name")
unitName.fallback = "Innkeeper's assistant"
NpcArrows.Refresh()
check(not arrow().shown and arrow().scripts.OnUpdate == nil, "a different exact name does not match")
unitName.fallback = "Innkeeper"
NpcArrows.Refresh()
check(arrow().shown, "the fallback matches again")

-- Arrival keeps the arrows on the plate the player reached, and that plate going away ends them.
ns.JourneyChanged(nil, "arrived")
check(arrow().shown and arrow().LeftAnimation:IsPlaying(), "arrival keeps the arrows on the matched plate")
equal(NpcArrows.ArrowUnit(), "fallback", "and on the same plate")
fire("NAME_PLATE_UNIT_REMOVED", "fallback")
check(not arrow().shown and arrow().scripts.OnUpdate == nil, "that plate going away ends the arrived arrows")
fire("NAME_PLATE_UNIT_ADDED", "fallback")
check(not arrow().shown, "a later plate for the same NPC gets none")

-- Arrival where no plate of the NPC is up clears the target at once.
fire("NAME_PLATE_UNIT_REMOVED", "fallback")
ns.JourneyChanged(stop)
check(not arrow().shown, "a journey whose NPC has no plate shows nothing")
ns.JourneyChanged(nil, "arrived")
fire("NAME_PLATE_UNIT_ADDED", "fallback")
check(not arrow().shown, "arrival with no matched plate clears at once")

-- The player clearing a journey hides them at once.
ns.JourneyChanged(stop)
check(arrow().shown, "a new journey to the NPC shows the arrows again")
ns.JourneyChanged(nil, "cleared")
check(not arrow().shown and arrow().scripts.OnUpdate == nil, "a cleared journey hides the arrows and stops the bob")

-- A new journey to another NPC moves the arrows to that NPC's plate.
ns.JourneyChanged(stop)
check(NpcArrows.ArrowUnit() == "fallback", "the matching plate gets the arrows again")
ns.JourneyChanged({ npc = 456, label = "Stable master" })
check(not arrow().shown, "the other NPC's plate is not up")
fire("NAME_PLATE_UNIT_ADDED", "other")
check(arrow().shown and NpcArrows.ArrowUnit() == "other", "a journey to another NPC moves the arrows to its plate")
ns.JourneyChanged({ map = 1, x = 0.5, y = 0.5 })
check(not arrow().shown and arrow().scripts.OnUpdate == nil, "a stop without an npc clears them")

-- The setting turns them off without a reload, and back on for the target the journey has.
ns.JourneyChanged(stop)
ns.db.npcArrows = true
ns.RefreshNpcArrows()
check(arrow().shown, "the setting on shows them")
ns.db.npcArrows = false
ns.RefreshNpcArrows()
check(not arrow().shown and arrow().scripts.OnUpdate == nil, "the setting off hides them")
ns.db.npcArrows = true
ns.RefreshNpcArrows()
check(arrow().shown and arrow().LeftAnimation:IsPlaying(), "turning it back on restores them and the bob")

-- A suspended journey hides the arrows and stops the bob; leaving the instance restores them.
suspended = true
ns.RefreshNpcArrows()
check(not arrow().shown and not arrow().LeftAnimation:IsPlaying(), "a suspended journey hides the arrows")
suspended = false
ns.RefreshNpcArrows()
check(arrow().shown and arrow().LeftAnimation:IsPlaying(), "leaving suspension restores them")

-- The nameplate and its health bar were read through a method and anchored to, never written to.
equal(#writes, 0, "no call or write reaches the nameplate")
equal(#nameplateCalls, 0, "no call or write reaches its health bar")

-- Entering a scenario via ZONE_CHANGED_NEW_AREA without nameplate removal still hides NPC arrows on SuspendJourney,
-- and leaving restores them.
do
	local instanceRig = assert(loadfile("tests/instance_rig.lua"))()
	local d, ins, _, state = instanceRig("none", 0)
	local ienv = d.env
	local iFrames = {}
	local make = ienv.CreateFrame
	ienv.CreateFrame = function(kind, name, parent)
		local f = make(kind, name, parent)
		f.name = name
		f.CreateTexture = function(self)
			return widget("Texture", nil, self)
		end
		f.CreateAnimationGroup = widget("Frame").CreateAnimationGroup
		f.ClearAllPoints = function() end
		f.SetPoint = function() end
		f.SetSize = function() end
		f.Show = function(self)
			self.hidden = false
		end
		f.Hide = function(self)
			self.hidden = true
		end
		f.IsShown = function(self)
			return not self.hidden
		end
		iFrames[#iFrames + 1] = f
		return f
	end
	ienv.C_NamePlate = {
		GetNamePlateForUnit = function(unit)
			return unit == "nameplate1" and plate or nil
		end,
	}
	ienv.UnitGUID = function(unit)
		return unit == "nameplate1" and creature(123) or nil
	end
	ienv.UnitName = function(unit)
		return unit == "nameplate1" and "Innkeeper" or nil
	end
	ins.Art = ns.Art
	ins.db.npcArrows = true
	d.load("UI/NpcArrows.lua")
	d.move({ map = 1, x = 0, y = 0, z = 0 })
	assert(ins.StartJourney({ map = 1, x = 1200, y = 0, npc = 123, label = "Innkeeper" }))
	d.path.settle()
	d.fire("NAME_PLATE_UNIT_ADDED", "nameplate1")
	local shownFrame
	for _, f in ipairs(iFrames) do
		if f.name == "ShortestPathForeverNpcArrows" then
			shownFrame = f
		end
	end
	check(shownFrame ~= nil and shownFrame:IsShown(), "NPC arrows show outside before entering scenario")
	state.kind, state.id = "scenario", 36
	d.fire("ZONE_CHANGED_NEW_AREA")
	check(not shownFrame:IsShown(), "entering a scenario via ZONE_CHANGED_NEW_AREA hides NPC arrows")
	check(not shownFrame.LeftAnimation:IsPlaying(), "scenario suspension stops the arrow bob")
	state.kind, state.id = "none", 0
	d.fire("ZONE_CHANGED_NEW_AREA")
	d.path.settle()
	check(shownFrame:IsShown(), "leaving the scenario restores NPC arrows")
end

print("npc arrows: " .. checks .. " checks: ok")
