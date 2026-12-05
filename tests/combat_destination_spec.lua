-- A map click in combat queues the latest destination and says so on screen; the path pump waits for regen.
if not os.getenv("SPF_BLIZZARD_UI") then
	local ok = os.execute("bash tools/fetch_blizzard_ui.sh")
	assert(ok == true or ok == 0, "could not fetch the pinned Blizzard UI fixture")
end

local function read(path)
	local file = assert(io.open(path))
	local source = file:read("*a")
	file:close()
	return source
end

assert(loadstring(read("tests/ui_client.lua") .. read("tests/ui_client_apis.lua") .. read("tests/ui_map.lua") .. [[
package.path = "tests/?.lua;" .. package.path
local meshEnv = require("mesh_env")
local build = require("mesh_build")
-- Level ground over the first 530 yards of map 1 each way: rows and columns 124 to 127.
local tiles = {}
for row = 124, 127 do
	for col = 124, 127 do
		local tile = build.tile(row, col)
		build.grid(tile, { x0 = 16, y0 = 16, n = 10, m = 10, s = 200 })
		tiles[row * build.ROW + col] = tile
	end
end
build.gates(tiles)
build.install(meshEnv, 1, tiles)
ns.MeshTile.inflate = meshEnv.inflate
ns.Path = actualPath
local frames = {}
actualPath.after = function(fn, seconds)
	if not seconds then
		frames[#frames + 1] = fn
	end
end
ns.Mesh.after = actualPath.after
local function pump()
	for _ = 1, 100 do
		if #frames == 0 then
			return
		end
		table.remove(frames, 1)()
	end
	error("path pump did not settle")
end

local notices = {}
UIErrorsFrame = {
	AddMessage = function(_, message)
		notices[#notices + 1] = message
	end,
}

local function confirmations()
	local count = 0
	for _, message in ipairs(notices) do
		if message == "Destination queued until combat ends." then
			count = count + 1
		end
	end
	return count
end

ns.Print = function() error("the queued destination used chat") end
posX, posY, posZ, posMap = 84, 84, 0, 1
zoom = 1
setMapShown(true)
fireEvent("PLAYER_REGEN_DISABLED")
combat = true
cursorX, cursorY = 0.48768, 0.48768
assert(clickHandlers[1](map, "LeftButton"))
local first = assert(ns.JourneyGoal(), "the first click is accepted in combat")
cursorX, cursorY = 0.48352, 0.48352
assert(clickHandlers[1](map, "LeftButton"))
local latest = assert(ns.JourneyGoal(), "the second click is accepted in combat")
assert(latest.x > first.x and latest.y > first.y, "the latest click replaces the first destination")
pump()
assert(not ns.JourneyPlan() and actualPath.work.frames == 0, "the path pump sleeps during lockdown")
assert(confirmations() == 2, "each pick mid-fight is confirmed on screen")
-- A guide moving its own objective is not a pick: it queues silently, and leaves a Nearby choice still running.
local requests = ns.PlayerRequests()
ns.RetargetJourney({ map = latest.map, x = latest.x, y = latest.y, label = latest.label })
assert(confirmations() == 2, "a retarget in combat says nothing")
ns.ClearJourney()
assert(ns.PlayerRequests() == requests, "the addon's own changes are not the player's requests")
ns.PlayerClear()
assert(ns.PlayerRequests() == requests + 1 and confirmations() == 2, "the player's clear counts, silently")
-- A single Nearby place: the public calls refuse mid-fight, the player's pick is taken.
local at = assert(ns.Locate(latest))
local stop = { map = at.uiMap, x = at.x + 0.002, y = at.y, title = "Innkeeper", kind = "innkeeper" }
assert(ShortestPathForever.API.Navigate("Some Guide", stop.map, stop.x, stop.y) == false, "refused to addons")
assert(ns.PickInCombat(stop) == true, "the Nearby pick is accepted in combat")
assert(ns.PlayerRequests() == requests + 2, "a pick counts")
latest = assert(ns.JourneyGoal())
assert(latest.label == "Innkeeper" and confirmations() == 3, "the Nearby pick is queued and confirmed")

combat = false
fireEvent("PLAYER_REGEN_ENABLED")
pump()
-- The floor was not followed in combat: the journey waits for the first sample's decode, then plans from a later
-- frame of its own driver (#1518).
for _ = 1, 150 do
	if ns.JourneyPlan() then
		break
	end
	T = T + 0.016
	runOnUpdate()
	pump()
end
local plan = assert(ns.JourneyPlan(), "ending combat plots the queued journey")
local endpoint = plan.legs[#plan.legs].to
assert(endpoint.x == latest.x and endpoint.y == latest.y, "the plan reaches the latest destination")
local route = active.ShortestPathForeverRoutePinTemplate[1]
assert(route and route:IsVisible() and route.used > 0, "the route is painted when the search resumes")
cursorX, cursorY = 0.48768, 0.48768
assert(clickHandlers[1](map, "LeftButton"))
assert(confirmations() == 3, "a pick out of combat is not queued")
-- A pick mid-fight replacing a plotted one drops the old line: the new search only settles after the fight.
local function pick(offset)
	local to = { map = stop.map, x = stop.x + offset, y = stop.y, title = "Vendor", kind = "vendor" }
	assert(ns.PickInCombat(to) == true)
end
fireEvent("PLAYER_REGEN_DISABLED")
combat = true
pick(0)
combat = false
fireEvent("PLAYER_REGEN_ENABLED")
pump()
assert(ns.JourneyPlan(), "the pick is plotted before the fight")
fireEvent("PLAYER_REGEN_DISABLED")
combat = true
local kept = ns.JourneyGoal()
pick(0)
mapTick()
assert(ns.JourneyGoal() == kept and ns.JourneyPlan() and route.used > 0, "the same place picked again is left alone")
pick(0.002)
mapTick()
assert(not ns.JourneyPlan(), "the replaced destination's plan is dropped")
assert(not (route:IsVisible() and route.used > 0), "and so is its line")
combat = false
fireEvent("PLAYER_REGEN_ENABLED")
pump()
local goal = ns.JourneyGoal()
local replaced = assert(ns.JourneyPlan(), "the new destination is plotted after the fight")
endpoint = replaced.legs[#replaced.legs].to
mapTick()
assert(endpoint.x == goal.x and endpoint.y == goal.y, "the new plan reaches the new destination")
assert(route:IsVisible() and route.used > 0, "and its line is drawn")
assert(#errors == 0, table.concat(errors, "\n"))
print("combat_destination_spec: destination accepted, confirmed and plotted after combat")
]], "@combat_destination_spec"))()
