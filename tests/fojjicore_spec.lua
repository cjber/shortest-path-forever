-- FojjiCore owns /way on WoW: Forever unless TomTom does. When its Way.Run sets a waypoint, the journey follows it;
-- a non-quiet clear of its list ends that journey, and a quiet Run (TomTom's own handoff) is left to TomTom.
local function Boot(fojjicoreOn)
	local driver = assert(loadfile("tests/journey_driver.lua"))()
	local ns, env = driver.ns, driver.env
	driver.load("UI/Looks.lua")
	driver.load("Core/APIInput.lua")
	driver.load("Core/APIStops.lua")
	driver.load("Core/API.lua")
	driver.load("Journey/Itinerary.lua")
	local API = env.ShortestPathForever.API
	local client = { driver = driver, ns = ns, env = env, API = API, calls = {}, combat = false }
	local savedTimers, frames = {}, {}
	env.C_Timer = {
		After = function(_, fn)
			savedTimers[#savedTimers + 1] = fn
		end,
	}
	local create = env.CreateFrame
	env.CreateFrame = function(...)
		local frame = create(...)
		local events = {}
		function frame.RegisterEvent(_, event)
			events[event] = true
		end
		function frame.UnregisterEvent(_, event)
			events[event] = nil
		end
		frames[frame] = events
		return frame
	end
	env.InCombatLockdown = function()
		return client.combat
	end
	env.hooksecurefunc = function(target, name, hook)
		local original = target[name]
		target[name] = function(...)
			local result = original(...)
			hook(...)
			return result
		end
	end
	local navigate = API.NavigateRoute
	function API.NavigateRoute(owner, stops, options)
		client.calls[#client.calls + 1] = owner
		return navigate(owner, stops, options)
	end

	-- FojjiCore 4.1.4's Way.Parse, Way.Run and WP as they behave: a parsed line adds and focuses a waypoint, a clear
	-- wipes the list, and a dungeon map (99 here) is refused.
	local list = {}
	local WP = {}
	function WP.List()
		return list
	end
	function WP.FindAt(map, x, y)
		for _, old in ipairs(list) do
			if old.m == map and math.abs(old.x - x) < 0.0005 and math.abs(old.y - y) < 0.0005 then
				return old
			end
		end
		return nil
	end
	function WP.Add(map, x, y, title, opts)
		opts = opts or {}
		if map == 99 then
			return nil
		end
		local waypoint = WP.FindAt(map, x, y)
		if waypoint then
			if title and not waypoint.title then
				waypoint.title = title
			end
		else
			waypoint = { m = map, x = x, y = y, title = title }
			list[#list + 1] = waypoint
		end
		if opts.focus then
			WP.focus = waypoint
		end
		return waypoint
	end
	function WP.Clear()
		for index = #list, 1, -1 do
			list[index] = nil
		end
		WP.focus = nil
	end
	local Way = {}
	function Way.Parse(message)
		message = (message or ""):gsub("(%d)[%.,] (%d)", "%1 %2"):gsub("(%d),(%d)", "%1.%2")
		local tokens = {}
		for token in message:gmatch("%S+") do
			tokens[#tokens + 1] = token
		end
		if #tokens == 0 then
			return nil, "usage"
		end
		local first = tokens[1]:lower()
		if first == "clear" or first == "reset" or first == "remove" then
			return "clear"
		end
		local at
		for index, token in ipairs(tokens) do
			if tonumber(token) then
				at = index
				break
			end
		end
		local x, y = at and tonumber(tokens[at]), at and tonumber(tokens[at + 1] or "")
		if not (x and y) or x < 0 or x > 100 or y < 0 or y > 100 then
			return nil, "usage"
		end
		local map = 1
		if at > 1 then
			local forced = table.concat(tokens, " ", 1, at - 1):match("^#(%d+)$")
			if not forced then
				return nil, "zone"
			end
			map = tonumber(forced)
		end
		local title = tokens[at + 2] and table.concat(tokens, " ", at + 2) or nil
		return map, x / 100, y / 100, title
	end
	function Way.Run(message, quiet)
		message = message or ""
		if not quiet and message:match("^%s*[Pp][Aa][Ss][Tt][Ee]%s*$") then
			return
		end
		local map, x, y, title = Way.Parse(message)
		if map == "clear" then
			WP.Clear()
			return
		end
		if not map then
			return
		end
		WP.Add(map, x, y, title, { focus = true, quiet = quiet })
	end
	env.FojjiCoreNS = { DJ = { Way = Way, WP = WP } }
	client.fojji = env.FojjiCoreNS
	ns.db.fojjicore = fojjicoreOn ~= false
	driver.load("Core/FojjiCore.lua")

	function client.fire(event, ...)
		for frame, events in pairs(frames) do
			if events[event] then
				frame:OnEvent(event, ...)
			end
		end
	end
	function client.frame()
		local due = savedTimers
		savedTimers = {}
		for _, fn in ipairs(due) do
			fn()
		end
		driver.path.settle()
	end
	client.settle = function()
		driver.path.settle()
	end
	return client
end

-- A non-quiet Way.Run that focuses a waypoint plans a journey there, under FojjiCore's owner and with its title.
do
	local c = Boot()
	c.fojji.DJ.Way.Run("42.1 65.9 Goldshire")
	c.settle()
	assert(c.API.CurrentStop("FojjiCore") == 1, "a /way point starts a journey under FojjiCore")
	assert(c.ns.JourneyInfo() == "Journey to Goldshire", "the journey uses the waypoint's title")
	assert(math.abs(c.ns.JourneyGoal().submitted.x - 0.421) < 1e-9, "the journey uses the waypoint's normalized x")
	assert(math.abs(c.ns.JourneyGoal().submitted.y - 0.659) < 1e-9, "the journey uses the waypoint's normalized y")
	assert(#c.calls == 1, "one accepted point plans one route")

	c.fojji.DJ.Way.Run("clear")
	assert(not c.ns.HasJourney(), "clearing FojjiCore's list ends its journey")
	assert(c.API.CurrentStop("FojjiCore") == nil, "and leaves no stop under FojjiCore")

	c.fojji.DJ.Way.Run("#99 50 50")
	c.settle()
	assert(not c.ns.HasJourney(), "a waypoint FojjiCore refuses plans nothing")
	assert(#c.calls == 1, "and never reaches the journey API")

	c.fojji.DJ.Way.Run("not a waypoint")
	c.settle()
	assert(not c.ns.HasJourney(), "a line FojjiCore cannot parse plans nothing")
	assert(#c.calls == 1, "and never reaches the journey API")
end

-- FojjiCore re-focuses an existing waypoint at the same spot, so the same line run again still plans a journey.
do
	local c = Boot()
	c.fojji.DJ.Way.Run("42.1 65.9 Goldshire")
	c.settle()
	assert(c.API.CurrentStop("FojjiCore") == 1, "the first run plans")
	c.API.Cancel("FojjiCore")
	assert(not c.ns.HasJourney(), "the journey is cancelled")
	c.fojji.DJ.Way.Run("42.1 65.9 Goldshire")
	c.settle()
	assert(c.API.CurrentStop("FojjiCore") == 1, "the same line plans again")
	assert(#c.calls == 2, "both accepted runs reached the journey API")
end

-- A quiet Run is TomTom's own handoff and is left alone.
do
	local c = Boot()
	c.fojji.DJ.Way.Run("42.1 65.9 Goldshire", true)
	c.settle()
	assert(not c.ns.HasJourney(), "a quiet Run plans nothing")
	assert(#c.calls == 0, "and never reaches the journey API")
end

-- The setting controls the handover, and turning it off ends a journey this adapter started.
do
	local c = Boot(false)
	c.fojji.DJ.Way.Run("42.1 65.9 Goldshire")
	c.settle()
	assert(not c.ns.HasJourney(), "the setting off plans nothing")

	c = Boot()
	c.fojji.DJ.Way.Run("42.1 65.9 Goldshire")
	c.settle()
	assert(c.API.CurrentStop("FojjiCore") == 1, "the setting on follows the point")
	c.ns.db.fojjicore = false
	c.ns.RefreshFojjiCore()
	assert(not c.ns.HasJourney(), "turning the setting off ends the journey it started")
end

-- A point set in combat waits for the fight to end, as every journey search does.
do
	local c = Boot()
	c.combat = true
	c.fojji.DJ.Way.Run("42.1 65.9 Goldshire")
	c.settle()
	assert(not c.ns.HasJourney(), "combat defers the search")
	assert(#c.calls == 0, "with no journey API call during the fight")
	c.combat = false
	c.fire("PLAYER_REGEN_ENABLED")
	c.settle()
	assert(c.API.CurrentStop("FojjiCore") == 1, "the point is followed after combat")
end

-- A point set after a clear inside a dungeon waits until you leave, unless you choose or clear again first.
for _, again in ipairs({ false, true }) do
	local c = Boot()
	local outside = c.env.GetInstanceInfo
	c.env.GetInstanceInfo = function()
		return "Dungeon", "party", nil, nil, nil, nil, nil, 36
	end
	c.driver.fire("ZONE_CHANGED_NEW_AREA")
	c.ns.PlayerClear()
	c.fojji.DJ.Way.Run("42.1 65.9 Goldshire")
	c.settle()
	assert(not c.ns.HasJourney(), "the point waits out the visit")
	if again then
		c.ns.PlayerClear()
	end
	c.env.GetInstanceInfo = outside
	c.driver.fire("ZONE_CHANGED_NEW_AREA")
	c.settle()
	assert((c.API.CurrentStop("FojjiCore") == 1) == not again, "leaving follows the last thing the player asked for")
end

-- A point set after a clear waits for a readable position on the way out. A place the player picked
-- stands.
for _, case in ipairs({ "wait", "picked" }) do
	local c = Boot()
	local outside = c.env.GetInstanceInfo
	c.env.GetInstanceInfo = function()
		return "Dungeon", "party", nil, nil, nil, nil, nil, 36
	end
	c.driver.fire("ZONE_CHANGED_NEW_AREA")
	c.ns.PlayerClear()
	if case == "picked" then
		c.ns.PlayerPicked()
		c.ns.StartJourney({ map = 1, x = 900, y = 0, label = "Picked" })
	end
	c.fojji.DJ.Way.Run("42.1 65.9 Goldshire")
	c.env.GetInstanceInfo = outside
	c.driver.move({})
	c.driver.fire("ZONE_CHANGED_NEW_AREA")
	assert(c.API.CurrentStop("FojjiCore") == nil, "nothing is asked for without a position")
	c.driver.move({ map = 1, x = 0, y = 0 })
	c.frame()
	assert((c.API.CurrentStop("FojjiCore") == 1) == (case == "wait"), case .. ": what leads on exit")
	assert(case ~= "picked" or c.ns.JourneyGoal().label == "Picked", "the player's pick stands")
end

-- FojjiCore and its Dungeon Journal load before Shortest Path, so the Guides row sees them when settings build.
do
	local toc = assert(io.open("ShortestPathForever.toc")):read("*a")
	local deps = toc:match("## OptionalDeps: ([^\n]*)")
	for _, name in ipairs({ "FojjiCore", "FojjiCore_DungeonJournal" }) do
		assert((", " .. deps .. ","):find(", " .. name .. ",", 1, true), name .. " is an OptionalDep")
	end
end

print("fojjicore: ok")
