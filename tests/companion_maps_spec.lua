local now, loaded, stitched = 0, {}, false
local pinScale = 1
C_AddOns = {
	IsAddOnLoaded = function(name)
		return loaded[name] == true
	end,
}
GetTime = function()
	return now
end
local plan
local ns = {
	JourneyPlan = function()
		return plan, 1
	end,
	OpenMapAddon = {
		Stitched = function()
			return stitched
		end,
	},
}
assert(loadfile("UI/CompanionMaps.lua"))("ShortestPathForever", ns)
local children = {}
local siblingPins = {}
local scroll = {
	GetChildren = function()
		return unpack(siblingPins)
	end,
}
local canvas = {
	GetParent = function()
		return scroll
	end,
	GetWidth = function()
		return 1000
	end,
	GetHeight = function()
		return 1000
	end,
	GetEffectiveScale = function()
		return 1
	end,
	GetLeft = function()
		return 0
	end,
	GetTop = function()
		return 1000
	end,
	GetChildren = function()
		return unpack(children)
	end,
}
local map = {
	GetCanvas = function()
		return canvas
	end,
}
local function scan()
	now = now + 1
	return ns.CompanionMaps.Scan(map)
end
local pin = {
	isLeaMapsPin = true,
	data = { "FlightA" },
	shown = true,
	IsVisible = function(self)
		return self.shown
	end,
	GetEffectiveScale = function()
		return pinScale
	end,
	GetCenter = function()
		return 500 / pinScale, 500 / pinScale
	end,
	GetChildren = function() end,
}
children[1] = pin
scan()
assert(not ns.CompanionMaps.Suppresses("flight", 0.5, 0.5), "unloaded addons do not suppress")
loaded.Leatrix_Maps = true
local signature = scan()
assert(ns.CompanionMaps.Suppresses("flight", 0.5, 0.5))
assert(not ns.CompanionMaps.Suppresses("flight", 0.7, 0.5), "uncovered destinations remain")
assert(not ns.CompanionMaps.Suppresses("portal", 0.5, 0.5), "categories do not overlap")
pinScale = 0.7
scan()
assert(ns.CompanionMaps.Suppresses("flight", 0.5, 0.5), "pin scale is converted into canvas units")
local previous = scan()
plan = { legs = { { from = { kind = "taxi", id = 9 }, to = { kind = "goal" } } } }
assert(not ns.CompanionMaps.Suppresses("flight", 0.5, 0.5, "taxi", 9), "journey transport stop keeps SPF interaction")
assert(scan() ~= previous, "journey changes invalidate layers while map stays open")
plan = nil
pin.shown = false
assert(scan() ~= signature and not ns.CompanionMaps.Suppresses("flight", 0.5, 0.5), "hidden companion restores SPF")
pin.shown, pin.data = true, { "TravelN" }
scan()
assert(ns.CompanionMaps.Suppresses("tram", 0.5, 0.5))
assert(not ns.CompanionMaps.Suppresses("lift", 0.5, 0.5))
loaded.Leatrix_Maps, loaded.OpenMap = false, true
pin.isLeaMapsPin, pin.u, pin.v, pin.look, pin.node = false, 0.5, 0.5, {}, 1
scan()
assert(not ns.CompanionMaps.Suppresses("flight", 0.5, 0.5), "OpenMap requires stitched art")
stitched = true
children[1] = nil
siblingPins[1] = pin
scan()
assert(ns.CompanionMaps.Suppresses("flight", 0.5, 0.5))
pin.shown = false
scan()
assert(not ns.CompanionMaps.Suppresses("flight", 0.5, 0.5), "zoom-hidden OpenMap pins do not suppress")

-- UI/Canvas.lua reads Scan on every frame the map is shown. While the pin set, the journey and the setting stay put,
-- that read returns the key it already built, without joining a new string for the journey each frame (#784).
now = now + 0.3
local steady = ns.CompanionMaps.Scan(map)
local built = 0
local toString = rawget(_G, "tostring")
rawset(_G, "tostring", function(value)
	built = built + 1
	return toString(value)
end)
for _ = 1, 100 do
	assert(ns.CompanionMaps.Scan(map) == steady, "an unchanged scan key stays equal")
end
rawset(_G, "tostring", toString)
assert(built == 0, "an unchanged companion scan builds no key string")

-- Include scans whose quarter-second poll is due, with a visible external pin. A steady
-- map cannot allocate child arrays, visitor closures, descriptor tables or formatted keys.
pin.shown = true
local stable = scan()
jit.off()
collectgarbage("collect")
collectgarbage("stop")
local memory = collectgarbage("count")
for _ = 1, 1000 do
	assert(scan() == stable, "unchanged external pins keep the scan signature")
end
local growth = collectgarbage("count") - memory
collectgarbage("restart")
print(string.format("companion scans: %.3f KB over 1000 due scans", growth))
assert(growth == 0, "unchanged external pins must allocate zero bytes")

-- OpenMap's canvas holds hundreds of frames beside Questie's and the map's: one walk per child, no select-indexing
-- of the vararg list, and no descent into a button's own children (#1716).
do
	local buttons, descended = {}, 0
	local leaf = {
		IsVisible = function()
			return true
		end,
		GetChildren = function() end,
	}
	for index = 1, 400 do
		buttons[index] = {
			IsVisible = function()
				return true
			end,
			IsObjectType = function(_, objectType)
				return objectType == "Button"
			end,
			GetChildren = function()
				descended = descended + 1
				return leaf
			end,
		}
	end
	loaded.Leatrix_Maps, loaded.OpenMap, stitched = false, true, true
	siblingPins = buttons
	now = now + 2
	local originalSelect, selects = _G.select, 0
	rawset(_G, "select", function(...)
		selects = selects + 1
		return originalSelect(...)
	end)
	ns.CompanionMaps.Scan(map, true)
	rawset(_G, "select", originalSelect)
	assert(selects == 0, "walking a canvas's children never indexes the vararg list: " .. selects)
	assert(descended == 0, "a button's own children are not walked: " .. descended)

	-- A resting view is read once a second; one that is moving keeps the quarter-second poll.
	local scrollChildren, reads = scroll.GetChildren, 0
	scroll.GetChildren = function()
		reads = reads + 1
		return scrollChildren()
	end
	now = now + 2
	ns.CompanionMaps.Scan(map, true)
	local moving = reads
	now = now + 0.2
	ns.CompanionMaps.Scan(map, false)
	assert(reads == moving, "a resting view does not read its children at the moving rate")
	now = now + 0.9
	ns.CompanionMaps.Scan(map, false)
	assert(reads == moving + 1, "an idle poll reads them once a second")
	scroll.GetChildren = scrollChildren
end

print(
	"companion_maps_spec: visible coverage, categories, unload, zoom, a free unchanged scan, a wide canvas and the"
		.. " idle poll passed"
)
