-- The client's native side: the global table and Lua builtins the game provides, the root frames, events,
-- timers and OnUpdate, CVars, the error handler, and ADDON_ACTION_BLOCKED / ADDON_ACTION_FORBIDDEN.
local Secret = require("veil")
local Docs = require("docs")
local Surface = require("client_surface")
local Clock = require("clock")
local Loader = require("loader")

local M = {}

local function strsplit(delimiter, text, pieces)
	text = Secret.unwrap(text)
	if text == nil then
		return nil
	end
	local out = {}
	local pattern = "([^" .. delimiter:gsub("[%^%]%-%%]", "%%%0") .. "]*)"
	local pos = 1
	local count = 0
	while true do
		count = count + 1
		if pieces and count >= pieces then
			out[#out + 1] = text:sub(pos)
			break
		end
		local s, e = text:find("[" .. delimiter:gsub("[%^%]%-%%]", "%%%0") .. "]", pos)
		if not s then
			out[#out + 1] = text:sub(pos)
			break
		end
		out[#out + 1] = text:sub(pos, s - 1)
		pos = e + 1
	end
	local _ = pattern
	return unpack(out)
end

local function strtrim(s, chars)
	s = Secret.unwrap(s)
	if not chars then
		return (s:gsub("^%s+", ""):gsub("%s+$", ""))
	end
	local set = "[" .. chars:gsub("[%^%]%-%%]", "%%%0") .. "]"
	return (s:gsub("^" .. set .. "+", ""):gsub(set .. "+$", ""))
end

local function wipe(t)
	for k in pairs(t) do
		t[k] = nil
	end
	return t
end

function M.build(sim)
	local G = {}
	sim.G = G
	for _, k in ipairs({
		"assert",
		"error",
		"getmetatable",
		"ipairs",
		"next",
		"pairs",
		"pcall",
		"print",
		"rawequal",
		"rawget",
		"rawset",
		"select",
		"setmetatable",
		"tonumber",
		"tostring",
		"type",
		"unpack",
		"xpcall",
		"getfenv",
		"setfenv",
		"loadstring",
		"collectgarbage",
		"gcinfo",
		"newproxy",
	}) do
		G[k] = _G[k]
	end
	local function copy(t)
		local out = {}
		for k, v in pairs(t) do
			out[k] = v
		end
		return out
	end
	G.string, G.table, G.math, G.coroutine = copy(string), copy(table), copy(math), copy(coroutine)
	G.bit = copy(require("bit"))
	G.os = { time = os.time, date = os.date, clock = os.clock, difftime = os.difftime }
	G.debug = { traceback = debug.traceback, getinfo = debug.getinfo }
	G.print = function(...)
		local parts = {}
		for i = 1, select("#", ...) do
			parts[i] = tostring(Secret.unwrap((select(i, ...))))
		end
		table.insert(sim.printed, table.concat(parts, " "))
	end
	G.table.wipe = wipe
	G.wipe = wipe
	G.table.removemulti = function(t, pos, count)
		for _ = 1, count or 1 do
			table.remove(t, pos)
		end
	end
	G.table.count = function(t)
		local n = 0
		for _ in pairs(t) do
			n = n + 1
		end
		return n
	end
	G.table.create = function()
		return {}
	end
	G.string.split = strsplit
	G.string.trim = strtrim
	G.string.join = function(sep, ...)
		return table.concat({ ... }, sep)
	end
	G.strsplit = strsplit
	G.strsplittable = function(delimiter, text, pieces)
		return { strsplit(delimiter, text, pieces) }
	end
	G.strtrim = strtrim
	G.strjoin = G.string.join
	G.strconcat = function(...)
		return table.concat({ ... })
	end
	G.strlenutf8 = function(s)
		local _, n = tostring(s):gsub("[^\128-\191]", "")
		return n
	end
	G.strcmputf8i = function(a, b)
		a, b = tostring(a):lower(), tostring(b):lower()
		return a < b and -1 or (a > b and 1 or 0)
	end
	G.debugstack = function()
		return debug.traceback("", 2)
	end
	G.debugprofilestop = function()
		return Clock.now(sim)
	end
	G.debugprofilestart = function()
		sim.profileBase = Clock.raw(sim)
	end
	G.GetTime = function()
		return sim.time
	end
	G.GetTimePreciseSec = G.GetTime
	G.GetServerTime = function()
		return math.floor(sim.epoch + sim.time)
	end
	G.time = function(t)
		if t then
			return os.time(t)
		end
		return math.floor(sim.epoch + sim.time)
	end
	G.date = function(fmt, t)
		return os.date(fmt, t or math.floor(sim.epoch + sim.time))
	end

	local Taint = sim.taint
	sim.env = Taint.environment(G)
	G._G = sim.env
	Secret.install(G)
	Taint.install(G, sim.env)
	-- The client's global aliases for the (secret-aware) libraries.
	local s, t, m = G.string, G.table, G.math
	local aliases = {
		strlen = s.len,
		strsub = s.sub,
		strfind = s.find,
		strmatch = s.match,
		gsub = s.gsub,
		gmatch = s.gmatch,
		format = s.format,
		strupper = s.upper,
		strlower = s.lower,
		strrep = s.rep,
		strbyte = s.byte,
		strchar = s.char,
		strrev = s.reverse,
		tinsert = t.insert,
		tremove = t.remove,
		sort = t.sort,
		floor = m.floor,
		ceil = m.ceil,
		abs = m.abs,
		max = m.max,
		min = m.min,
		mod = m.fmod,
		sqrt = m.sqrt,
		exp = m.exp,
		log = m.log,
		log10 = m.log10,
		frexp = m.frexp,
		ldexp = m.ldexp,
		random = m.random,
		fastrandom = m.random,
		deg = m.deg,
		rad = m.rad,
		sin = function(x)
			return math.sin(math.rad(x))
		end,
		cos = function(x)
			return math.cos(math.rad(x))
		end,
		tan = function(x)
			return math.tan(math.rad(x))
		end,
		asin = function(x)
			return math.deg(math.asin(x))
		end,
		acos = function(x)
			return math.deg(math.acos(x))
		end,
		atan = function(x)
			return math.deg(math.atan(x))
		end,
		atan2 = function(y, x)
			return math.deg(math.atan2(y, x))
		end,
		PI = math.pi,
	}
	for k, v in pairs(aliases) do
		G[k] = v
	end

	---------------------------------------------------------------------------
	-- Errors
	---------------------------------------------------------------------------
	sim.errors = {}
	sim.printed = {}
	local handler
	-- True while sim.reportError is dispatching the error to the installed handler. A handler that saved the
	-- default error handler and forwards to it (SafeCall, BugGrabber) runs it as addon code; that forward must not
	-- record the error a second time, with the addon's taint, because the raise site already recorded it.
	local dispatching = false
	-- What geterrorhandler() returns until an addon installs a handler. It records only when it is the first stop
	-- for an error: a handler that forwards to it during a dispatch has already had the error recorded.
	local function DefaultHandler(msg)
		if dispatching then
			return
		end
		sim.reportError(msg, debug.traceback("", 2), Taint.current)
	end
	local function Record(message, traceback, taint, origin, event)
		message = tostring(Secret.unwrap(message))
		if taint and message:find("attempt to compare %a+ with %a+") and message:find("userdata") then
			-- A secret on one side of an ordering comparison: Lua 5.1 reports the types, the client the secret.
			message = message:gsub(
				"attempt to compare %a+ with %a+",
				string.format("attempt to compare a secret value (execution tainted by '%s')", taint)
			)
		end
		local entry = {
			message = message,
			traceback = traceback or "",
			taint = taint,
			time = sim.time,
			origin = origin,
			event = event,
		}
		table.insert(sim.errors, entry)
		if sim.verbose then
			io.stderr:write("[sim error] ", message, "\n", traceback or "", "\n")
		end
		return message
	end
	function sim.reportError(message, traceback, taint, origin, event)
		message = Record(message, traceback, taint, origin, event)
		if handler then
			local wasDispatching = dispatching
			dispatching = true
			-- The handler is a callback, not part of the code that raised: an addon handler (core's SafeCall) must not
			-- leave its own taint on the rest of the raising execution, as the client's error handler does not.
			local savedTaint, savedOrigin = Taint.current, Taint.origin
			pcall(handler, message)
			Taint.set(savedTaint, savedOrigin)
			dispatching = wasDispatching
		end
	end
	Taint.onError = sim.reportError
	G.geterrorhandler = function()
		return handler or DefaultHandler
	end
	G.seterrorhandler = function(f)
		if type(f) == "function" and not Taint.current then
			-- The client's own handler (Blizzard_ScriptErrors) is where an error reaches the player. Addon code that
			-- catches an error and hands it to geterrorhandler() (SafeCall's Trace, the embedded runner's Report) ends
			-- here through each addon handler's saved previous one, so this is where such an error is recorded.
			local shown = f
			f = function(message, ...)
				if not dispatching then
					Record(message, debug.traceback("", 2), Taint.current)
				end
				return shown(message, ...)
			end
		end
		handler = f
	end
	G.CallErrorHandler = function(...)
		return G.geterrorhandler()(...)
	end

	-- Runs f as a fresh client dispatch (secure), reporting errors; returns true when it did not error.
	function sim.run(f, ...)
		local ok = Taint.dispatch(nil, f, ...)
		return ok
	end

	---------------------------------------------------------------------------
	-- Protected actions
	---------------------------------------------------------------------------
	sim.actions = {}
	local function entered(origin)
		local site = sim.taint.originSite(origin)
		if not site then
			return ""
		end
		return string.format(" (entered from %s:%s)", tostring(site.file or "?"), tostring(site.line or "?"))
	end
	local function describeOrigin(origin)
		if not origin then
			return nil
		end
		local Taint_ = sim.taint
		if origin.kind == "field" and origin.write then
			local path = Taint_.tablePath and Taint_.tablePath(origin.table) or nil
			return string.format(
				"Tainted field %s[%s] was written by %s at %s:%s%s and read by secure code at %s:%s.",
				path or "<table>",
				tostring(origin.key),
				tostring(origin.write.addon),
				tostring(origin.write.file or "?"),
				tostring(origin.write.line or "?"),
				entered(origin),
				tostring(origin.read and origin.read.file or "?"),
				tostring(origin.read and origin.read.line or "?")
			)
		elseif origin.kind == "global" and origin.write then
			return string.format(
				"Tainted global %s was written by %s at %s:%s%s.",
				tostring(origin.global),
				tostring(origin.write.addon),
				tostring(origin.write.file or "?"),
				tostring(origin.write.line or "?"),
				entered(origin)
			)
		end
		return nil
	end
	sim.describeOrigin = describeOrigin
	local function actionEvent(event, what)
		local addon = Taint.current
		local origin = Taint.origin
		local entry = { event = event, addon = addon, func = what, traceback = debug.traceback("", 3), origin = origin }
		table.insert(sim.actions, entry)
		local message =
			string.format("[%s] AddOn '%s' tried to call the protected function '%s'.", event, tostring(addon), what)
		local detail = describeOrigin(origin)
		if detail then
			message = message .. "\n" .. detail
		end
		sim.reportError(message, entry.traceback, addon, origin, event)
		if sim.events then
			sim.events.queue(event, addon, what)
		end
	end
	function sim.blocked(frame, method)
		local name = frame and frame.GetDebugName and frame:GetDebugName() or "UNKNOWN"
		actionEvent("ADDON_ACTION_BLOCKED", string.format("%s:%s()", name, method))
	end
	-- A protected function called by tainted code. The client reports ADDON_ACTION_BLOCKED for these (the
	-- message players see: "AddOn 'X' tried to call the protected function 'F()'").
	function sim.forbidden(func)
		actionEvent("ADDON_ACTION_BLOCKED", func .. "()")
	end
	-- Global functions the documentation does not mark protected (FrameXML-era API), plus the documented
	-- HasRestrictions function this client has been observed refusing to tainted code even out of combat. An
	-- issue-tagged entry is observed client behaviour with the citing issue; a new such entry needs one.
	sim.protectedGlobals = {
		"SetPreferredGamepadInteractTarget",
		"CastSpellByName",
		"CastSpellByID",
		"CastSpell",
		"UseAction",
		"UseContainerItem",
		"TargetUnit",
		"AssistUnit",
		"FocusUnit",
		"ClearTarget",
		"TargetNearestEnemy",
		"TargetLastTarget",
		"RunMacro",
		"RunMacroText",
		"SpellStopCasting",
		"PetAttack",
		"JumpOrAscendStart",
		"MoveForwardStart",
		"ToggleRun",
		"Logout",
		"Quit",
	}
	-- Observed client behaviour that overrides the wiki's class, keyed as the pin keys: a widget method by its name,
	-- a documented function by its qualified name. Each entry cites the issue that saw it.
	sim.restrictionOverrides = sim.flavor == "retail" and {}
		or {
			SetPassThroughButtons = { class = "always", issue = "cjber/adventure-guide-forever#534" },
			-- BugGrabber on the live client logged both from shipped builds (cjber/forever-core#538): OpenTradeSkill
			-- refused to tainted code at any time, and C_UI.Reload refused to tainted code outside a hardware event.
			["C_TradeSkillUI.OpenTradeSkill"] = { class = "always", issue = "cjber/forever-core#538" },
			["C_UI.Reload"] = { class = "hwevent", issue = "cjber/forever-core#538" },
			-- OpenRecipe from addon code outside a hardware event logged ADDON_ACTION_BLOCKED live (cjber/forever-core#831);
			["C_TradeSkillUI.OpenRecipe"] = { class = "hwevent", issue = "cjber/forever-core#831" },
			-- A native hardware click can craft after reading addon state. Addon execution on the call path
			-- and tainted calls without hardware input are still refused.
			["C_TradeSkillUI.CraftRecipe"] = {
				class = "always",
				issue = "cjber/skillup-forever#313",
				applies = function()
					local origin = Taint.origin
					local fromRead = origin and (origin.kind == "field" or origin.kind == "global")
					return not (sim.hardwareInput and fromRead and not Taint.addonSite())
				end,
			},
			-- A tainted bag click is refused out of combat (cjber/skillup-forever#1201). Addon code can still sell with it
			-- while a merchant is open, with no hardware event: Tweaks Forever's junk seller does.
			["C_Container.UseContainerItem"] = {
				class = "always",
				issue = "cjber/skillup-forever#1201",
				applies = function()
					local merchant = G.MerchantFrame
					return not (merchant and merchant:IsShown())
				end,
			},
		}
	-- Every class of a restriction, the observed override first, then the pin, then the pre-class combat-only rule for
	-- an untagged name. A function can carry several classes, and any one that applies refuses the call.
	function sim.restrictionClasses(name)
		local override = sim.restrictionOverrides[name]
		if override then
			return type(override.class) == "table" and override.class or { override.class }
		end
		return sim.docs.restrictionClasses(name) or { "untagged" }
	end

	---------------------------------------------------------------------------
	-- Events
	---------------------------------------------------------------------------
	local E = { registered = {}, order = {}, pending = {} }
	sim.events = E
	local regSeq = 0

	-- Waits that can never call back: a registration for a loading event the client fires once per UI session, made
	-- after it fired. An addon whose files run late (a packaged ForeverCore elected at PLAYER_LOGIN runs them then)
	-- loses such a callback with no error (cjber/forever-core#980, #984). Two kinds are recorded until they are
	-- unregistered or the event fires again: a frame the addon's own code registers, and a callback the addon's
	-- execution adds to EventRegistry (EventUtil.ContinueAfterAllEvents waits there, on a frame that may already be
	-- registered). Sim:strandedWaits reads them.
	E.once = { PLAYER_LOGIN = true, VARIABLES_LOADED = true }
	E.fired = {}
	E.late = { frame = {}, callback = {} }
	local simDirectory = debug.getinfo(1, "S").source:match("^(@.*[/\\])")
	-- The addon whose own code made the running call, with its line: the first caller outside the sim and C.
	local function callingAddon()
		local level = 3
		while true do
			local info = debug.getinfo(level, "Sl")
			if not info then
				return nil
			end
			local source = info.source
			if info.what ~= "C" and not (simDirectory and source:sub(1, #simDirectory) == simDirectory) then
				local addon = Taint.classify(source)
				return addon or nil, addon and { file = Taint.shortSource(source), line = info.currentline } or nil
			end
			level = level + 1
		end
	end
	local function noteLate(kind, event, key, addon, site)
		if addon and E.once[event] and E.fired[event] then
			E.late[kind][event] = E.late[kind][event] or {}
			E.late[kind][event][key] = { addon = addon, event = event, kind = kind, site = site }
		end
	end
	local function forgetLate(kind, event, key)
		if E.late[kind][event] then
			E.late[kind][event][key] = nil
		end
	end
	-- Wraps a CallbackRegistry (the client's EventRegistry) so a callback added late for a once-only event is recorded.
	function E.watchRegistry(registry)
		if type(registry) ~= "table" or type(registry.RegisterCallback) ~= "function" then
			return
		end
		local register, unregister = registry.RegisterCallback, registry.UnregisterCallback
		rawset(registry, "RegisterCallback", function(self, event, func, owner, ...)
			local result = register(self, event, func, owner, ...)
			if self == registry and result ~= nil then
				local addon = Taint.current
				noteLate("callback", event, result, addon, addon and Taint.addonSite(addon) or nil)
			end
			return result
		end)
		rawset(registry, "UnregisterCallback", function(self, event, owner, ...)
			if self == registry then
				forgetLate("callback", event, owner)
			end
			return unregister(self, event, owner, ...)
		end)
	end

	function E.register(frame, event)
		E.registered[event] = E.registered[event] or {}
		if not E.registered[event][frame] then
			regSeq = regSeq + 1
			E.registered[event][frame] = regSeq
			if E.once[event] and E.fired[event] then
				noteLate("frame", event, frame, callingAddon())
			end
		end
	end
	function E.unregister(frame, event)
		if E.registered[event] then
			E.registered[event][frame] = nil
		end
		forgetLate("frame", event, frame)
	end
	function E.listeners(event)
		local list = {}
		for _, set in ipairs({ E.registered[event] or {}, E.registered["*"] or {} }) do
			for frame, seq in pairs(set) do
				list[#list + 1] = { frame, seq }
			end
		end
		table.sort(list, function(a, b)
			return a[2] < b[2]
		end)
		local out = {}
		for i, item in ipairs(list) do
			out[i] = item[1]
		end
		return out
	end
	-- The work a path causes, for benches: per label, how often it ran, the event handlers it dispatched and the
	-- documented client API calls tainted code made inside it. Every event is measured under its own name; a spec wraps
	-- any other path (a tooltip, a click, a callback) in work.measure. A nested path counts in its own entry and in every
	-- enclosing one. Counts, not a clock, so a bench can assert a deterministic upper bound on one path's work.
	local work = { paths = {}, stack = {} }
	sim.work = work
	function work.reset()
		work.paths = {}
	end
	function work.count(field)
		for _, entry in ipairs(work.stack) do
			entry[field] = entry[field] + 1
		end
	end
	local function workBegin(label)
		local entry = { label = label, handlers = 0, apiCalls = 0 }
		work.stack[#work.stack + 1] = entry
		return entry
	end
	local function workEnd(entry)
		for i = #work.stack, 1, -1 do
			if work.stack[i] == entry then
				table.remove(work.stack, i)
				break
			end
		end
		local stat = work.paths[entry.label]
		if not stat then
			stat = { runs = 0, handlers = 0, apiCalls = 0, maxHandlers = 0, maxApiCalls = 0 }
			work.paths[entry.label] = stat
		end
		stat.runs = stat.runs + 1
		stat.handlers = stat.handlers + entry.handlers
		stat.apiCalls = stat.apiCalls + entry.apiCalls
		stat.maxHandlers = math.max(stat.maxHandlers, entry.handlers)
		stat.maxApiCalls = math.max(stat.maxApiCalls, entry.apiCalls)
		return stat
	end
	-- Runs f(...) as the path label and returns that run's counts, then f's results. An error in f still closes the
	-- entry and is raised again.
	function work.measure(label, f, ...)
		local entry = workBegin(label)
		local result = { pcall(f, ...) }
		workEnd(entry)
		if not result[1] then
			error(result[2], 0)
		end
		return { handlers = entry.handlers, apiCalls = entry.apiCalls }, unpack(result, 2, table.maxn(result))
	end

	-- Fires an event the way the client does: each registered frame's OnEvent in its own secure dispatch.
	function E.fire(event, ...)
		-- The waits so far get this dispatch; one registered during it does not (the listeners are read first).
		if E.once[event] then
			E.late.frame[event], E.late.callback[event] = nil, nil
			E.fired[event] = true
		end
		-- A handler's error goes to the client's error handler inside dispatch, as live, so the entry always closes.
		local entry = workBegin(event)
		E.dispatchAll(event, ...)
		workEnd(entry)
	end
	function E.dispatchAll(event, ...)
		for _, frame in ipairs(E.listeners(event)) do
			local st = sim.widgets.state[frame]
			if st and st.events and (st.events[event] or st.allEvents) then
				local unitFilter = st.unitEvents and st.unitEvents[event]
				local unit = ...
				local pass = true
				if unitFilter and #unitFilter > 0 then
					pass = false
					for _, u in ipairs(unitFilter) do
						if u == unit then
							pass = true
						end
					end
				end
				if pass then
					work.count("handlers")
					sim.widgets.dispatch(frame, "OnEvent", event, ...)
				end
			end
		end
		if sim.onEvent then
			sim.onEvent(event, ...)
		end
	end
	function E.queue(event, ...)
		table.insert(E.pending, { n = select("#", ...) + 1, event, ... })
	end
	function E.flush()
		while #E.pending > 0 do
			local item = table.remove(E.pending, 1)
			E.fire(unpack(item, 1, item.n))
		end
	end
	-- Documented events, the FrameXML-era ones, and any Blizzard's own Lua names (client code may register
	-- any of those; addon code too).
	function sim.knownEvent(event)
		return sim.api.events[event] or sim.extraEvents[event] or sim.api.blizzardEvents[event] or false
	end
	-- Events the client fires that the documentation does not list (FrameXML-era).
	sim.extraEvents = {}
	for _, e in ipairs({
		"ADDON_LOADED",
		"VARIABLES_LOADED",
		"PLAYER_LOGIN",
		"PLAYER_LOGOUT",
		"PLAYER_ENTERING_WORLD",
		"PLAYER_LEAVING_WORLD",
		"PLAYER_REGEN_DISABLED",
		"PLAYER_REGEN_ENABLED",
		"ADDON_ACTION_BLOCKED",
		"ADDON_ACTION_FORBIDDEN",
		"SPELLS_CHANGED",
		"UI_SCALE_CHANGED",
		"DISPLAY_SIZE_CHANGED",
		"CVAR_UPDATE",
		"UPDATE_BINDINGS",
	}) do
		sim.extraEvents[e] = true
	end

	---------------------------------------------------------------------------
	-- Timers and OnUpdate
	---------------------------------------------------------------------------
	sim.time = 1000
	sim.epoch = 1760000000 - 1000
	sim.timers = {}
	sim.animations = {}
	local timerSeq = 0
	local function addTimer(seconds, callback, iterations, handle)
		timerSeq = timerSeq + 1
		local timer = {
			due = sim.time + math.max(0, tonumber(Secret.unwrap(seconds)) or 0),
			interval = math.max(0, tonumber(Secret.unwrap(seconds)) or 0),
			callback = callback,
			iterations = iterations,
			seq = timerSeq,
			taint = Taint.current,
			site = Taint.current and Taint.addonSite(Taint.current) or nil,
			handle = handle,
		}
		table.insert(sim.timers, timer)
		return timer
	end
	local tickerMeta = {
		__index = {
			Cancel = function(self)
				self._cancelled = true
			end,
			IsCancelled = function(self)
				return self._cancelled == true
			end,
		},
	}
	sim.impl["C_Timer.After"] = function(seconds, callback)
		addTimer(seconds, callback, 1)
	end
	sim.impl["C_Timer.NewTimer"] = function(seconds, callback)
		local handle = setmetatable({}, tickerMeta)
		addTimer(seconds, function()
			callback(handle)
		end, 1, handle)
		return handle
	end
	sim.impl["C_Timer.NewTicker"] = function(seconds, callback, iterations)
		local handle = setmetatable({}, tickerMeta)
		addTimer(seconds, function()
			callback(handle)
		end, iterations, handle)
		return handle
	end

	-- Advances the clock by dt seconds in steps of at most `step`: timers, animations, OnUpdate.
	function sim.step(dt, step)
		step = step or 0.05
		local remaining = dt or 0
		repeat
			local d = math.min(step, remaining)
			remaining = remaining - d
			sim.time = sim.time + d
			sim.widgets.flushEditText()
			-- Timers due now, in order.
			table.sort(sim.timers, function(a, b)
				if a.due == b.due then
					return a.seq < b.seq
				end
				return a.due < b.due
			end)
			local due = {}
			local keep = {}
			for _, timer in ipairs(sim.timers) do
				if timer.due <= sim.time + 1e-9 then
					due[#due + 1] = timer
				else
					keep[#keep + 1] = timer
				end
			end
			sim.timers = keep
			for _, timer in ipairs(due) do
				if not (timer.handle and timer.handle._cancelled) then
					-- The deferred dispatch is the conservative assumption, not a measured client rule: a timer
					-- callback keeps the taint of the code that scheduled it, so it is not a secure starting point.
					-- That has not been confirmed in game, and the stricter choice is the safe one here.
					Taint.dispatchFrom(timer.taint, timer.site, timer.callback)
					if timer.iterations ~= 1 and not (timer.handle and timer.handle._cancelled) then
						timer.iterations = timer.iterations and timer.iterations - 1
						timer.due = sim.time + math.max(timer.interval, 0.001)
						table.insert(sim.timers, timer)
					end
				end
			end
			sim.widgets.tickAnimations(d)
			-- The client fires OnSizeChanged when a frame's laid-out size changes, anchors included.
			sim.widgets.sizePass()
			-- OnUpdate for every visible frame that has one.
			local S = sim.widgets.state
			for _, frame in ipairs(sim.widgets.all) do
				local st = S[frame]
				if st.scripts and (st.scripts.OnUpdate or (st.hooks and st.hooks.OnUpdate)) then
					if sim.widgets.isVisible(frame) then
						sim.widgets.dispatch(frame, "OnUpdate", d)
					end
				end
			end
			if sim.noise then
				sim.noise.frame()
			end
			E.flush()
		until remaining <= 0
	end

	---------------------------------------------------------------------------
	-- Root frames and CreateFrame
	---------------------------------------------------------------------------
	local opts = sim.opts or {}
	sim.screenWidth, sim.screenHeight = opts.screenWidth or 1366, opts.screenHeight or 768
	function sim.createRoots()
		local W = sim.widgets
		local root = W.new("Frame", "UIParent", nil, { source = "C" })
		W.state[root].width, W.state[root].height = sim.screenWidth, sim.screenHeight
		W.setRoot(root)
		local world = W.new("Frame", "WorldFrame", nil, { source = "C" })
		W.state[world].points = {}
		W.setPoint(world, "TOPLEFT", root, "TOPLEFT", 0, 0)
		W.setPoint(world, "BOTTOMRIGHT", root, "BOTTOMRIGHT", 0, 0)
		W.state[world].width, W.state[world].height = sim.screenWidth, sim.screenHeight
		Taint.globalTaint.UIParent, Taint.globalTaint.WorldFrame = nil, nil
	end
	-- The default chat frame (Blizzard_ChatFrame is not booted): AddMessage lines are kept in sim.chat.
	sim.chat = {}
	function sim.createChat()
		local chat = sim.templates.createFrame("Frame", "ChatFrame1", sim.widgets.root())
		chat.AddMessage = function(_, text)
			table.insert(sim.chat, tostring(Secret.unwrap(text)))
		end
		chat.Clear = function() end
		chat.GetNumMessages = function()
			return #sim.chat
		end
		G.DEFAULT_CHAT_FRAME = chat
		G.SELECTED_CHAT_FRAME = chat
		G.NUM_CHAT_WINDOWS = 1
		Taint.globalTaint.ChatFrame1 = nil
		-- Micro menu buttons other UI pulses (Blizzard_MicroMenu is not booted).
		for _, name in ipairs({
			"ProfessionMicroButton",
			"CharacterMicroButton",
			"SpellbookMicroButton",
			"MainMenuMicroButton",
		}) do
			if G[name] == nil then
				sim.templates.createFrame("Button", name, sim.widgets.root())
				Taint.globalTaint[name] = nil
			end
		end
	end
	G.CreateFrame = function(kind, name, parent, template, id)
		return sim.templates.createFrame(kind, name, parent, template, id)
	end
	G.CreateFont = function(name)
		return sim.templates.createFont(name)
	end
	G.GetScreenWidth = function()
		return sim.screenWidth
	end
	G.GetScreenHeight = function()
		return sim.screenHeight
	end
	G.GetPhysicalScreenSize = function()
		return 1920, 1080
	end
	G.GetCursorPosition = function()
		return sim.mouseX or 0, sim.mouseY or 0
	end
	-- Blizzard_SharedXML's cursor anchor and screen quadrant, as the client has them, for specs that load no Blizzard
	-- UI; a scenario that loads SharedXML replaces them with Blizzard's own. sim.gamepad is the gamepad interface.
	G.InputUtil = {
		IsGamepadUIEnabled = function()
			return sim.gamepad == true
		end,
		AnchorRegionToCursor = function(region, point)
			local x, y = G.GetCursorPosition()
			local scale = G.UIParent:GetEffectiveScale()
			region:ClearAllPoints()
			region:SetPoint(point, G.UIParent, "BOTTOMLEFT", x / scale, y / scale)
		end,
	}
	G.FrameUtilQuadrantEnum = { BottomLeft = 1, BottomRight = 2, TopLeft = 3, TopRight = 4 }
	G.FrameUtil = {
		GetScreenQuadrant = function(frame)
			local x, y = frame:GetCenter()
			x, y = x * frame:GetScale(), y * frame:GetScale()
			local left, bottom = x < G.UIParent:GetWidth() / 2, y < G.UIParent:GetHeight() / 2
			local quadrant = G.FrameUtilQuadrantEnum
			if bottom then
				return left and quadrant.BottomLeft or quadrant.BottomRight
			end
			return left and quadrant.TopLeft or quadrant.TopRight
		end,
	}
	G.GetMouseFoci = function()
		return { sim.mouseFocus }
	end
	G.GetMouseFocus = function()
		return sim.mouseFocus
	end
	G.EnumerateFrames = function(after)
		local list = sim.widgets.all
		local found = after == nil
		for _, obj in ipairs(list) do
			if found and sim.widgets.state[obj].isFrame then
				return obj
			end
			if obj == after then
				found = true
			end
		end
	end
	G.GetFramesRegisteredForEvent = function(event)
		return unpack(E.listeners(event))
	end
	G.InCombatLockdown = function()
		return sim.combatLockdown == true
	end
	G.GetLocale = function()
		return sim.locale
	end
	G.IsLoggedIn = function()
		return sim.loggedIn == true
	end
	G.ReloadUI = function()
		sim.reloadRequested = true
	end
	-- The client's project constants and build identity follow the selected flavor.
	local flavor = Loader.flavor(sim.flavorInfo)
	G.WOW_PROJECT_MAINLINE = 1
	G.WOW_PROJECT_CLASSIC = 2
	if flavor.key == "forever" then
		G.WOW_PROJECT_CAMELOT = 18
	elseif flavor.key == "mists" then
		G.WOW_PROJECT_BURNING_CRUSADE_CLASSIC = 5
		G.WOW_PROJECT_WRATH_CLASSIC = 11
		G.WOW_PROJECT_CATACLYSM_CLASSIC = 14
		G.WOW_PROJECT_MISTS_CLASSIC = 19
	elseif flavor.key == "anniversary" then
		G.WOW_PROJECT_BURNING_CRUSADE_CLASSIC = 5
	end
	G.WOW_PROJECT_ID = flavor.project
	G.GetBuildInfo = function()
		if flavor.key == "retail" then
			return flavor.version, flavor.build, "", flavor.interface, "", ""
		end
		return flavor.version, flavor.build or "", flavor.date or "", flavor.interface, "", "", flavor.interface
	end
	if flavor.key == "retail" then
		sim.impl.GetGameType = function()
			return flavor.game:lower()
		end
		sim.impl.GetGameFamily = function()
			return flavor.family:lower()
		end
		sim.impl["C_GameRules.IsStandard"] = function()
			return true
		end
		sim.impl["C_GameRules.GetActiveGameMode"] = function()
			return G.Enum.GameMode.Standard
		end
	end
	G.IsOnGlueScreen = function()
		return false
	end
	G.IsPublicBuild = function()
		return true
	end
	G.IsTestBuild = function()
		return false
	end
	G.IsGMClient = function()
		return false
	end
	G.IsMacClient = function()
		return false
	end
	G.IsWindowsClient = function()
		return true
	end
	G.IsLinuxClient = function()
		return false
	end

	-- CVars: every one the client defines starts at its default (client_surface.lua, generated from a ForeverProbe
	-- dump). A name the client does not define reads nil, as in the client, and RegisterCVar adds one.
	local cvarDefaults = {}
	sim.cvars = {}
	-- The client matches cvar names in any case; values are kept under the client's own spelling.
	local spelling = {}
	local foreverOnly = { serverAlert = true, telemetryWowPackage = true, telemetryWowlabsPackage = true }
	for name, value in pairs(Surface.cvars) do
		if flavor.key ~= "retail" or not foreverOnly[name] then
			cvarDefaults[name], sim.cvars[name], spelling[name:lower()] = value, value, name
		end
	end
	local function known(name)
		return type(name) == "string" and spelling[name:lower()] or nil
	end
	local function cvar(name)
		local key = known(name)
		return key and sim.cvars[key]
	end
	sim.impl["C_CVar.GetCVar"] = cvar
	-- Setting a name the client does not define changes nothing and reports false.
	sim.impl["C_CVar.SetCVar"] = function(name, value)
		local key = known(name)
		if not key then
			return false
		end
		sim.cvars[key] = value ~= nil and tostring(value) or nil
		return true
	end
	sim.impl["C_CVar.GetCVarBool"] = function(name)
		local v = cvar(name)
		return v == "1" or v == "true"
	end
	sim.impl["C_CVar.GetCVarDefault"] = function(name)
		local key = known(name)
		return key and cvarDefaults[key]
	end
	-- A registered cvar's value is also its default, as GetCVarDefault reports in the client.
	sim.impl["C_CVar.RegisterCVar"] = function(name, value)
		if not known(name) then
			spelling[name:lower()] = name
			sim.cvars[name] = value ~= nil and tostring(value) or nil
			cvarDefaults[name] = sim.cvars[name]
		end
	end
	G.GetCVar = cvar
	G.SetCVar = sim.impl["C_CVar.SetCVar"]
	G.GetCVarBool = sim.impl["C_CVar.GetCVarBool"]
	G.GetCVarDefault = sim.impl["C_CVar.GetCVarDefault"]
	G.RegisterCVar = sim.impl["C_CVar.RegisterCVar"]

	-- Bindings, sound, misc. engine calls that only need to exist.
	for _, name in ipairs({
		"PlaySound",
		"PlaySoundFile",
		"StopSound",
		"SetBinding",
		"SaveBindings",
		"LoadBindings",
		"RequestRaidInfo",
		"SetPortraitTexture",
		"SetPortraitToTexture",
		"SetRaidTargetIconTexture",
		"FlashClientIcon",
		"ResetCursor",
		"SetCursor",
		"ClearCursor",
		"CloseDropDownMenus",
		"UpdateAddOnMemoryUsage",
		"UpdateAddOnCPUUsage",
		"ResetAddOnCPUUsage",
		"Screenshot",
		"TakeScreenshot",
	}) do
		if G[name] == nil then
			G[name] = function() end
		end
	end
	G.GetBindingKey = function()
		return nil
	end
	G.GetBindingText = function(key)
		return key or ""
	end
	-- Engine-owned override bindings. Priority wins; within a priority class the latest set wins.
	-- The latter is the simulator's documented choice, not a claim about engine ordering between owners.
	local overrides, bindingSequence = {}, 0
	local function bindingRefused(name)
		if Taint.current and Docs.applies(sim.restrictionClasses(name), sim.combatLockdown, sim.hardwareInput) then
			sim.forbidden(name)
			return true
		end
		return false
	end
	G.SetOverrideBinding = function(owner, isPriority, key, action)
		if bindingRefused("SetOverrideBinding") then
			return
		end
		overrides[owner] = overrides[owner] or {}
		bindingSequence = bindingSequence + 1
		overrides[owner][key] = action
				and { priority = not not isPriority, action = action, sequence = bindingSequence }
			or nil
	end
	G.SetOverrideBindingClick = function(owner, isPriority, key, button, mouseButton)
		if bindingRefused("SetOverrideBindingClick") then
			return
		end
		G.SetOverrideBinding(owner, isPriority, key, "CLICK " .. button .. ":" .. (mouseButton or "LeftButton"))
	end
	G.ClearOverrideBindings = function(owner)
		if bindingRefused("ClearOverrideBindings") then
			return
		end
		overrides[owner] = nil
	end
	G.GetBindingAction = function(key, checkOverride)
		local winner
		if checkOverride then
			for _, bindings in pairs(overrides) do
				local binding = bindings[key]
				if
					binding
					and (
						not winner
						or (binding.priority and not winner.priority)
						or (binding.priority == winner.priority and binding.sequence > winner.sequence)
					)
				then
					winner = binding
				end
			end
		end
		return winner and winner.action or ""
	end
	-- The key-binding calls the settings pages make through legacy globals (the generated API does not
	-- document them): no modifier click by default, and a binding with no keys bound to it.
	G.GetModifiedClick = function()
		return "NONE"
	end
	G.GetBinding = function()
		return "MOVEFORWARD", "BINDING_HEADER_MOVEMENT"
	end
	G.GetCurrentBindingSet = function()
		return 1
	end
	G.GetAddOnMemoryUsage = function()
		return 0
	end
	G.GetFramerate = function()
		return 60
	end
	G.GetNetStats = function()
		return 0, 0, 20, 20
	end
	G.IsModifierKeyDown = function()
		return sim.modifiers.shift or sim.modifiers.ctrl or sim.modifiers.alt or false
	end
	G.IsShiftKeyDown = function()
		return sim.modifiers.shift or false
	end
	G.IsControlKeyDown = function()
		return sim.modifiers.ctrl or false
	end
	G.IsAltKeyDown = function()
		return sim.modifiers.alt or false
	end
	G.IsLeftShiftKeyDown, G.IsRightShiftKeyDown = G.IsShiftKeyDown, G.IsShiftKeyDown
	G.IsLeftControlKeyDown, G.IsRightControlKeyDown = G.IsControlKeyDown, G.IsControlKeyDown
	G.IsLeftAltKeyDown, G.IsRightAltKeyDown = G.IsAltKeyDown, G.IsAltKeyDown
	G.IsMouseButtonDown = function()
		return false
	end
	G.GetMouseButtonClicked = function()
		return "LeftButton"
	end
	sim.modifiers = {}
	sim.restrictions = {}
	return G
end

return M
