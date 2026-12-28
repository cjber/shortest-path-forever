-- luacheck: read globals scenario ADDON
local ForeverCore = dofile("tests/forever_core.lua")

local function CheckIdle(sim)
	assert(sim.flavor == "retail" and select(4, sim.G.GetBuildInfo()) == 120107)
	local addon = sim.loader.addons[ADDON]
	assert(addon.loaded and addon.ns.Icon and not addon.ns.broken, "the Retail dependency check must complete")

	-- Watch actual dispatches. Blizzard and ForeverCore have their own visible frames, and an addon can
	-- also attach an OnUpdate hook to a frame it did not create.
	local widgets = sim.widgets
	local dispatch = widgets.dispatch
	widgets.dispatch = function(frame, script, ...)
		if script == "OnUpdate" then
			local state = widgets.state[frame]
			assert(state.creator ~= ADDON and state.scriptTaint.OnUpdate ~= ADDON, "idle addon OnUpdate")
			for _, hook in ipairs(state.hooks.OnUpdate or {}) do
				assert(sim.taint.classify(debug.getinfo(hook, "S").source) ~= ADDON, "idle addon OnUpdate hook")
			end
		end
		return dispatch(frame, script, ...)
	end
	sim:advance(1)
	widgets.dispatch = dispatch

	sim:expectNoErrors()
	sim:expectNoGamepadTaint(ADDON)
	local hits = sim:gamepadTaint(ADDON)
	assert(#hits == 0, sim.watch.describe(hits))
end

scenario("Retail stays idle through combat and reload", {
	flavor = "retail",
	addons = ForeverCore.addons(),
}, function(sim)
	sim:login()
	CheckIdle(sim)
	sim:enterCombat()
	CheckIdle(sim)
	sim:leaveCombat()
	CheckIdle(sim)
	CheckIdle(sim:reload())
end)
