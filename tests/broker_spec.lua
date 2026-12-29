-- The display-bar launcher: one LibDataBroker data object when the library is installed, the compartment's settings
-- on a plain click, and the tracker's own RestedXP resume on Shift-click.
local checks = 0
local function check(ok, label)
	checks = checks + 1
	assert(ok, label)
end
local function noop() end

local function newClient()
	local frames = {}
	local env
	env = setmetatable({
		frames = frames,
		tooltip = {},
		CreateFrame = function()
			local frame = { events = {} }
			function frame:RegisterEvent(event)
				self.events[event] = true
			end
			function frame:UnregisterEvent(event)
				self.events[event] = nil
			end
			function frame:IsEventRegistered(event)
				return self.events[event] == true
			end
			function frame:SetScript(script, fn)
				self[script] = fn
			end
			frames[#frames + 1] = frame
			return frame
		end,
		IsShiftKeyDown = function()
			return env.shift == true
		end,
		GameTooltip_SetTitle = function(_, text)
			env.tooltip[#env.tooltip + 1] = text
		end,
		GameTooltip_AddNormalLine = function(_, text)
			env.tooltip[#env.tooltip + 1] = text
		end,
		GameTooltip_AddInstructionLine = function(_, text)
			env.tooltip[#env.tooltip + 1] = text
		end,
		hooksecurefunc = function(object, key, hook)
			local original = object[key]
			object[key] = function(...)
				local result = original(...)
				hook(...)
				return result
			end
		end,
	}, {
		__index = function(_, key)
			if key == "LibStub" then
				return nil
			end
			return _G[key]
		end,
	})
	return env
end

local function newBroker(options)
	local env = newClient()
	local calls = { settings = 0, resume = 0, prints = {} }
	local resumeResult = true
	local ns = {
		db = {},
		Icon = "Interface\\Icons\\INV_Misc_Spyglass_03",
		JourneyChanged = noop,
		OnJourneyClearReleased = noop,
		JourneyClearHolds = noop,
		ArrowLeadChanged = noop,
		OpenSettings = function()
			calls.settings = calls.settings + 1
		end,
		Print = function(message)
			calls.prints[#calls.prints + 1] = message
		end,
		JourneyInfo = function()
			return options.journey
		end,
	}
	local inits = {}
	ns.Init = function(fn)
		inits[#inits + 1] = fn
	end
	local loginFired = options.loginFired == true
	local pendingLogin = {}
	ns.AfterEvents = function(callback, ...)
		for _, event in ipairs({ ... }) do
			assert(event == "PLAYER_LOGIN", "the broker waits only for login")
		end
		if loginFired then
			callback()
		else
			pendingLogin[#pendingLogin + 1] = callback
		end
	end
	assert(loadfile("Locales/enUS.lua"))("ShortestPathForever", ns)
	env.ShortestPathForever = { API = {
		Cancel = noop,
		CurrentStop = function()
			return nil
		end,
	} }
	setfenv(assert(loadfile("Core/RestedXP.lua")), env)("ShortestPathForever", ns)
	-- The broker calls the same resume the tracker menu does; the spec records the call instead of planning a guide.
	ns.ResumeRestedXP = function()
		calls.resume = calls.resume + 1
		return resumeResult
	end
	if options.libStub then
		env.LibStub = options.libStub
	end
	if options.rxp then
		env.RXP = options.rxp
	end
	setfenv(assert(loadfile("UI/Broker.lua")), env)("ShortestPathForever", ns)
	local function login()
		loginFired = true
		for _, fn in ipairs(inits) do
			fn()
		end
		inits = {}
		local callbacks = pendingLogin
		pendingLogin = {}
		for _, fn in ipairs(callbacks) do
			fn()
		end
	end
	return {
		env = env,
		ns = ns,
		calls = calls,
		login = login,
		setResume = function(value)
			resumeResult = value
		end,
	}
end

-- Without LibStub nothing is registered and nothing errors.
local ok, err = pcall(newBroker({}).login)
check(ok, "a login without LibStub does not error: " .. tostring(err))

-- With LibStub but no LibDataBroker-1.1, the library is asked for quietly and no data object is made.
local asked = {}
local b = newBroker({
	libStub = function(name, silent)
		asked[#asked + 1] = { name = name, silent = silent }
		return nil
	end,
})
ok, err = pcall(b.login)
check(ok, "a login without the broker library does not error: " .. tostring(err))
check(
	#asked == 1 and asked[1].name == "LibDataBroker-1.1" and asked[1].silent == true,
	"the library is asked for quietly, once"
)

-- With the library, exactly one launcher is registered with the fields a display bar reads.
local objects = {}
local ldb = {
	NewDataObject = function(_, name, object)
		objects[#objects + 1] = { name = name, object = object }
		return object
	end,
}
b = newBroker({
	libStub = function(name, silent)
		assert(name == "LibDataBroker-1.1" and silent == true)
		return ldb
	end,
})
b.login()
check(#objects == 1, "one launcher is registered")
local launcher = objects[1]
local object = launcher.object
check(launcher.name == "ShortestPathForever", "the launcher keeps the addon's name")
check(object.type == "launcher" and object.label == "Shortest Path", "the launcher is labelled for the display bar")
check(object.icon == b.ns.Icon, "the launcher wears the addon's icon")
check(type(object.OnClick) == "function" and type(object.OnTooltipShow) == "function", "the launcher answers clicks")

-- The shared availability predicate is the tracker's own: RestedXP with an arrow frame can be resumed.
b.env.RXP = nil
check(b.ns.RestedXPResumable() == false, "no RestedXP, nothing to resume")
b.env.RXP = { arrowFrame = {} }
check(b.ns.RestedXPResumable() == true, "RestedXP's arrow offers the resume")
b.env.RXP = {}
check(b.ns.RestedXPResumable() == false, "RestedXP without an arrow offers nothing")
b.env.RXP = { arrowFrame = false }
check(b.ns.RestedXPResumable() == false, "a false arrow frame offers nothing")

-- A plain click opens the same settings the addon compartment opens, whatever the mouse button.
b.env.shift = false
object.OnClick(nil, "LeftButton")
check(b.calls.settings == 1 and b.calls.resume == 0, "left-click opens settings")
object.OnClick(nil, "RightButton")
check(b.calls.settings == 2 and b.calls.resume == 0, "another button opens settings too")

-- Shift-click resumes the guide through the tracker's path, and says so when there is no step.
b.env.RXP = { arrowFrame = {} }
b.env.shift = true
b.setResume(true)
object.OnClick(nil, "LeftButton")
check(b.calls.resume == 1 and b.calls.settings == 2, "shift-click resumes the RestedXP guide")
b.setResume(false)
object.OnClick(nil, "LeftButton")
check(b.calls.resume == 2, "a guide with no step is still asked to resume")
check(
	#b.calls.prints == 1 and b.calls.prints[1] == "That guide has no step to follow.",
	"and the player is told why nothing happened"
)

-- Shift-click without RestedXP falls back to the plain-click action.
b.env.RXP = nil
object.OnClick(nil, "LeftButton")
check(b.calls.settings == 3 and b.calls.resume == 2, "shift-click falls back to settings without RestedXP")

-- The tooltip names the addon, the journey when one runs, and the hints the player can use.
b.ns.JourneyInfo = function()
	return "Journey to Goldshire"
end
b.env.RXP = { arrowFrame = {} }
b.env.tooltip = {}
object.OnTooltipShow({})
local lines = b.env.tooltip
check(
	#lines == 4
		and lines[1] == "Shortest Path"
		and lines[2] == "Journey to Goldshire"
		and lines[3] == "Left-click: open settings"
		and lines[4] == "Shift-click: resume the RestedXP guide",
	"the tooltip lists the title, the journey destination and both hints"
)
b.env.RXP = nil
b.env.tooltip = {}
object.OnTooltipShow({})
lines = b.env.tooltip
check(
	#lines == 3 and lines[2] == "Journey to Goldshire" and lines[3] == "Left-click: open settings",
	"without RestedXP the tooltip keeps only the left-click hint"
)
b.ns.JourneyInfo = function()
	return nil
end
b.env.tooltip = {}
object.OnTooltipShow({})
lines = b.env.tooltip
check(
	#lines == 2 and lines[1] == "Shortest Path" and lines[2] == "Left-click: open settings",
	"without a journey the tooltip names only the addon and the click"
)

-- The packaged ForeverCore runner can run the file after login has already fired; the launcher still registers.
local earlyObjects = {}
local earlyLdb = {
	NewDataObject = function(_, name, data)
		earlyObjects[#earlyObjects + 1] = { name = name, object = data }
		return data
	end,
}
newBroker({
	libStub = function(name, silent)
		assert(name == "LibDataBroker-1.1" and silent == true)
		return earlyLdb
	end,
	loginFired = true,
})
check(#earlyObjects == 1, "the launcher registers when login already fired before the file ran")

print(("broker_spec: ok (%d checks)"):format(checks))
