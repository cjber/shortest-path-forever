-- The simulator's virtual CPU clock: debugprofilestop as a deterministic function of the simulated frame clock and
-- the Lua work done, never of the host's speed or load.
--
-- The client's debugprofilestop is elapsed CPU milliseconds, so an addon that budgets a frame's work by it does a
-- host-dependent amount under any simulator clocked by os.clock: Shortest Path Forever stops a planner slice once a
-- few debugprofilestop milliseconds have passed, so the same commit lands a route on a different frame on a slower
-- runner, and can exceed the scenario's frame cap there. This module prices work instead:
--
--   debugprofilestop() = sim.time * 1000 + instructions * MS_PER_INSTRUCTION
--
-- sim.time is the frame clock sim:advance moves, and instructions counts Lua VM instructions since the client
-- started, read with a debug.sethook count hook. The same code and inputs execute the same instructions, so every
-- host reads the same values and adds the same work per frame.
--
-- Pricing: 100,000 VM instructions per virtual millisecond (10 ns each). It comes from a measurement of the retail
-- client's Lua rather than from this host: one million iterations of a loop that reassigns three table fields in
-- place took about 60 ms of debugprofilestop in the client on an i5-7500 (the oUF performance thread on
-- wowinterface.com), and Lua 5.1 compiles that loop to five or six VM instructions, so the client runs at roughly
-- 80-100 million instructions a second. The client's allocator and garbage collector are not priced, so this is a
-- scale, not a stopwatch; being fixed is what matters. Counted instructions include the simulator's taint helpers,
-- which addon code calls where the client executes a field access, so simulated work reads slower than retail.
local M = {}

M.INSTRUCTIONS_PER_MS = 100000
M.MS_PER_INSTRUCTION = 1 / M.INSTRUCTIONS_PER_MS
-- One count-hook event per 1,000 instructions: 0.01 ms of virtual time, and about one hook call per 10 us of
-- interpreted work, so the counter's cost stays small and its grain is far below any frame budget.
M.PERIOD = 1000

-- VM instructions executed since this process started, always a multiple of PERIOD.
M.count = 0

local getinfo, sethook, gethook = debug.getinfo, debug.sethook, debug.gethook
local jit = rawget(_G, "jit")

local callHandlers = {}
local installed = false

-- The one hook the VM has, for both the instruction count and the optional call watch: LuaJIT keeps one hook per VM,
-- not per coroutine, so each consumer registers here instead of calling debug.sethook itself.
local function dispatch(event)
	if event == "count" then
		M.count = M.count + M.PERIOD
		return
	end
	if #callHandlers == 0 then
		return
	end
	local info = getinfo(2, "f")
	local fn = info and info.func
	if fn then
		for i = 1, #callHandlers do
			callHandlers[i](fn)
		end
	end
end

-- The hook mask: call events only while something watches calls.
local function arm()
	local mask = #callHandlers > 0 and "c" or ""
	sethook(dispatch, mask, M.PERIOD)
end

-- True while this module's hook is the VM's hook. Any other hook, or another count, prices nothing.
function M.installed()
	local hook, _, period = gethook()
	return installed and hook == dispatch and period == M.PERIOD
end

-- Raises when code replaced the hook, rather than letting the clock silently stop at its last reading.
function M.check()
	if not M.installed() then
		error(
			"the simulator's virtual CPU clock lost its instruction hook: code called debug.sethook, which replaces "
				.. "the VM's one hook. Read sim.instructions() instead of hooking.",
			0
		)
	end
end

-- Installs the count hook and turns the JIT off: a count hook does not fire inside a compiled trace, so every
-- addon instruction must run in the interpreter to be counted. jit.flush() drops the traces the tooling itself
-- compiled while loading. Idempotent, and re-arms the hook after a client rebuild if something replaced it.
function M.start()
	if not installed then
		if type(jit) == "table" then
			jit.off()
			if jit.flush then
				jit.flush()
			end
		end
		installed = true
	end
	if not M.installed() then
		arm()
	end
end

-- Registers a call watcher (taint's optional FOREVER_SIM_HOOK path), receiving the function a call event names.
function M.watchCalls(fn)
	for _, existing in ipairs(callHandlers) do
		if existing == fn then
			return
		end
	end
	callHandlers[#callHandlers + 1] = fn
	M.start()
	arm()
end

function M.unwatchCalls(fn)
	for i = #callHandlers, 1, -1 do
		if callHandlers[i] == fn then
			table.remove(callHandlers, i)
		end
	end
	if installed then
		arm()
	end
end

-- Instructions executed since `base`, which Sim.new captured when the client started.
function M.instructions(base)
	M.check()
	return M.count - base
end

-- The current virtual milliseconds with no origin applied, so two raw readings subtract to the frame time and work
-- between them. debugprofilestart stores one: storing M.now would store a reading that already had the old origin
-- removed, and every reading after the second start would be off by it.
function M.raw(sim)
	M.check()
	return sim.time * 1000 + (M.count - sim.clockBase) * M.MS_PER_INSTRUCTION
end

-- The current virtual milliseconds, measured from the client's start unless debugprofilestart moved the origin.
function M.now(sim)
	return M.raw(sim) - (sim.profileBase or 0)
end

return M
