-- The scenario runner: luajit tools/forever_sim/run.lua [file or folder ...] (default tests/sim), from the
-- addon's repository root. Each *_scenario.lua file declares scenarios:
--
--   scenario("hovering a recipe shows the bar", function(sim)
--       sim.world.professions = { ... }
--       sim:login()
--       sim:openProfessions()
--       sim:hoverRecipe(1)
--   end)
--
--   scenario("with Questie's tracker", { stubs = { Questie = {} }, locale = "deDE" }, function(sim) ... end)
--   scenario("on Retail", { flavor = "retail" }, function(sim) ... end)
--
-- The client flavor defaults to --flavor=NAME, then FOREVER_SIM_FLAVOR, else Forever; a scenario's `flavor` option
-- overrides it. Every scenario gets a fresh client with the repository's addon (the TOC at the root) registered. It
-- fails on an error from its code, on any error the addon caused (one raised in its code or in execution it tainted),
-- and on any gamepad-interface taint the addon left, unless its options say `allowErrors = true` or
-- `allowGamepadTaint = true`. It also fails on any object-form hooksecurefunc whose receiver is not proved
-- addon-created (WFA-38); that check has no exemption option. After the declared scenarios, the runner runs
-- Sim:exercise() for the repository's addon, so a repository needs no scenario file for it; a declared scenario
-- that calls Sim:exercise with its own options on the default flavor replaces the automatic one. An addon whose
-- TOC depends on ForeverCore gets that checkout (from $FOREVER_CORE, else ../forever-core) loaded for the exercise,
-- so its UI builds. Exit status: 0 when every scenario passes.
local here = debug.getinfo(1, "S").source:match("^@(.*[/\\])") or "./"
local Sim = dofile(here .. "sim.lua")
local Loader = require("loader")
local Clock = require("clock")

local args = { ... }
local verbose = false
local filter
local cliFlavor
local paths = {}
for _, a in ipairs(args) do
	if a == "-v" then
		verbose = true
	elseif a:match("^%-%-only=") then
		filter = a:match("^%-%-only=(.*)$")
	elseif a:match("^%-%-flavor=") then
		cliFlavor = a:match("^%-%-flavor=(.*)$")
	else
		paths[#paths + 1] = a
	end
end
if #paths == 0 then
	paths = { "tests/sim" }
end
local defaultFlavor = Loader.flavor(cliFlavor or os.getenv("FOREVER_SIM_FLAVOR") or Loader.DEFAULT_FLAVOR)

local function listFiles(path)
	local out = {}
	local p = io.popen('find "' .. path .. '" -name "*_scenario.lua" 2>/dev/null | sort')
	for f in p:lines() do
		out[#out + 1] = f
	end
	p:close()
	if #out == 0 and path:match("%.lua$") then
		out[1] = path
	end
	return out
end

-- The extra addon the automatic exercise loads beside the repository's own: an addon whose TOC names ForeverCore in
-- its dependency headers stops at its dependency guard without it, so its UI is never built and the exercise proves
-- nothing. Consumers name it in `## OptionalDeps` and an older release in `## Dependencies`. The checkout is
-- Sim.foreverCoreDir: $FOREVER_CORE, else the sibling forever-core, and none for a package that embeds core.
local function dependencyAddons(file, flavor)
	if not file then
		return nil
	end
	local handle = io.open(file, "rb")
	local text = handle and handle:read("*a")
	if handle then
		handle:close()
	end
	local toc = text and Loader.parseToc(text, flavor)
	for _, list in ipairs({ toc and toc.deps or {}, toc and toc.optional or {} }) do
		for _, dep in ipairs(list) do
			if dep == "ForeverCore" then
				local directory = Sim.foreverCoreDir()
				return directory and { { directory, "ForeverCore" } } or nil
			end
		end
	end
end

local addonName = Loader.addonBaseName(".")
local addonToc = addonName and Loader.findToc(".", addonName, defaultFlavor)
local scenarios = {}
local function declare(name, options, fn)
	if type(options) == "function" then
		options, fn = {}, options
	end
	scenarios[#scenarios + 1] = { name = name, options = options or {}, fn = fn, file = Sim.currentFile }
end

-- A scenario's globals: the host's, except sethook. The simulator's virtual CPU clock owns the VM's one hook
-- (clock.lua), so a scenario that installs its own fails at that line with how to count work instead of stopping the
-- clock where nobody would notice. A scenario reads sim.instructions().
local scenarioDebug = setmetatable({
	sethook = function()
		error(
			"a scenario must not call debug.sethook: the simulator's virtual CPU clock owns the VM hook. "
				.. "Read sim.instructions() instead.",
			2
		)
	end,
}, { __index = debug })

for _, path in ipairs(paths) do
	for _, file in ipairs(listFiles(path)) do
		Sim.currentFile = file
		local chunk = assert(loadfile(file))
		setfenv(
			chunk,
			setmetatable({ scenario = declare, Sim = Sim, ADDON = addonName, debug = scenarioDebug }, { __index = _G })
		)
		chunk()
	end
end

local passed, failed = 0, 0
local exercised = false
local started = os.clock()

local function runScenario(sc)
	local t0 = os.clock()
	local opts = sc.options
	local sim
	local flavor = Loader.flavor(opts.flavor or defaultFlavor)
	local ok, err = xpcall(function()
		sim = Sim.new({ locale = opts.locale, cache = opts.cache, verbose = verbose, flavor = flavor.key })
		for name, stubOptions in pairs(opts.stubs or {}) do
			sim:stub(name, stubOptions)
		end
		if addonName and opts.addon ~= false then
			sim:addon(".", addonName)
		end
		for _, extra in ipairs(opts.addons or {}) do
			sim:addon(extra[1], extra[2])
		end
		sc.fn(sim)
		-- The scenario must leave the clock's hook in place: a hook it installed and then removed would have frozen
		-- debugprofilestop for the rest of the run, silently. Its own debug.sethook raises at the call, so this
		-- catches a hook installed through a module the scenario loaded.
		if not Clock.installed() then
			error(
				"the scenario replaced the simulator's instruction hook (debug.sethook); the virtual CPU clock stopped. "
					.. "Read sim.instructions() instead.",
				0
			)
		end
		if not opts.allowErrors and addonName then
			sim:expectNoErrors(addonName)
		end
		if not opts.allowGamepadTaint and addonName then
			sim:expectNoGamepadTaint(addonName)
		end
		if not opts.allowStrandedWaits and addonName then
			sim:expectNoStrandedWaits(addonName)
		end
		-- WFA-38 has no exemption, so this runs for every scenario, with no option to turn it off.
		if addonName then
			sim:expectNoDisallowedHooks(addonName)
		end
	end, debug.traceback)
	local seconds = os.clock() - t0
	if ok then
		passed = passed + 1
		print(string.format("ok   %-70s %5.1fs", sc.name, seconds))
	else
		failed = failed + 1
		print(string.format("FAIL %-70s %5.1fs  (%s)", sc.name, seconds, sc.file))
		print("     " .. tostring(err):gsub("\n", "\n     "))
		if verbose and sim then
			print("     client errors:\n     " .. Sim.describe(sim.errors):gsub("\n", "\n     "))
		end
	end
	if sim and sim.exerciseRan and sim.flavor == defaultFlavor.key then
		exercised = true
	end
end

for _, sc in ipairs(scenarios) do
	if not filter or sc.name:find(filter, 1, true) then
		runScenario(sc)
	end
end

-- Every run exercises the repository's addon on the default flavor, whether or not it declares a scenario for it. A
-- declared scenario on that flavor that called Sim:exercise with its own options (extra commands, saved variables) is
-- that exercise, so it is not repeated here. When the addon depends on ForeverCore, the exercise loads that checkout
-- so the addon's UI builds, and still walks only the repository's own widgets.
local exerciseScenario = {
	name = "exercise: every surface and the addon's own widgets",
	options = { addons = dependencyAddons(addonToc, defaultFlavor), flavor = defaultFlavor.key },
	file = "forever_sim/run.lua",
	fn = function(sim)
		sim:exercise({ addons = { addonName } })
	end,
}
if addonName and not exercised and (not filter or exerciseScenario.name:find(filter, 1, true)) then
	runScenario(exerciseScenario)
end
print(string.format("%d passed, %d failed, %.1fs", passed, failed, os.clock() - started))
os.exit(failed == 0 and 0 or 1)
