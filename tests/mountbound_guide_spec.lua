-- Mountbound owns its quest step; SPF owns only its journey and follow preference.
local driver = assert(loadfile("tests/journey_driver.lua"))()
local ns, env = driver.ns, driver.env
driver.load("UI/Looks.lua")
driver.load("Core/APIInput.lua")
driver.load("Core/APIStops.lua")
driver.load("Core/API.lua")
driver.load("Journey/Itinerary.lua")
env._G = env
local API = env.ShortestPathForever.API
assert(API.MountboundFollowing())
assert(ns.RefreshMountbound() == false, "No Mountbound installed")
local refreshes = 0
env.Mountbound = {
	RefreshShortestPathIntegration = function()
		refreshes = refreshes + 1
		return API.MountboundFollowing()
	end,
}
assert(ns.RefreshMountbound() and refreshes == 1)
ns.db.mountbound = false
assert(not API.MountboundFollowing())
assert(ns.RefreshMountbound() == false and refreshes == 2)
ns.db.mountbound = true
assert(ns.ResumeMountbound() and refreshes == 3)
ns.db.mountbound = false
ns.SetOption = function(key, value)
	ns.db[key] = value
	ns.RefreshMountbound()
end
ns.ResumeMountbound()
assert(API.MountboundFollowing() and refreshes == 4)
print("mountbound guide preference: passed")
