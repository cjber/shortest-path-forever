-- The client and the strip of zones tests/hazards_spec.lua tests Journey/Hazards.lua against, for a spec or a bench
-- that needs the same profile. A level or faction given as a function is read each call, so the client answers what the
-- caller last set; a value stays put.
local H = {}

function H.New(level, faction)
	local function read(value)
		return type(value) == "function" and value() or value
	end

	local strings = {}
	assert(loadfile("Locales/enUS.lua"))("ShortestPathForever", strings)
	local L = strings.L
	local created = {}
	local env = setmetatable({
		UnitLevel = function()
			return read(level)
		end,
		UnitFactionGroup = function()
			return read(faction)
		end,
		C_Map = {
			GetMapInfo = function(id)
				return { name = "Zone " .. id }
			end,
		},
		CreateFrame = function()
			local frame = {}
			frame.RegisterEvent = function() end
			function frame:SetScript(_, fn)
				self.OnEvent = fn
			end
			created[#created + 1] = frame
			return frame
		end,
	}, { __index = _G })

	-- A strip of zones along x, 2000 yards deep: 100 (levels 1-10) west of x = 0, 200 (18-30) up to x = 1000, 300
	-- (13-20) up to 2000 and a Horde capital beyond.
	local ns = {
		L = L,
		db = { avoidHighZones = true },
		charDB = {},
		Init = function(fn)
			fn()
		end,
		-- The caller replaces these when it checks a level-up; a profile alone never replans a journey.
		HasJourney = function()
			return false
		end,
		TravelPolicyChanged = function() end,
		ZoneMap = function(map, x, y)
			if map == 2 then
				return 500
			end
			if map ~= 1 or math.abs(y) > 1000 then
				return nil
			end
			return x < 0 and 100 or x < 1000 and 200 or x < 2000 and 300 or 400
		end,
	}
	ns.Zones = {
		[100] = { low = 1, high = 10, map = 1, minX = -1000, minY = -1000, maxX = 0, maxY = 1000 },
		[200] = { low = 18, high = 30, map = 1, minX = 0, minY = -1000, maxX = 1000, maxY = 1000 },
		[300] = { low = 13, high = 20, map = 1, minX = 1000, minY = -1000, maxX = 2000, maxY = 1000 },
		[400] = { city = "Horde", map = 1, minX = 2000, minY = -1000, maxX = 3000, maxY = 1000 },
	}
	-- 1 is a Horde town on its own; 2 shares its spot with 3, an Alliance flight master, like Booty Bay's two.
	ns.TaxiNodes = {
		[1] = { map = 1, x = -500, y = 500, name = "Crossroads, The Barrens", faction = "Horde" },
		[2] = { map = 1, x = -500, y = -500, name = "Booty Bay, Stranglethorn", faction = "Horde" },
		[3] = { map = 1, x = -450, y = -500, name = "Booty Bay, Stranglethorn", faction = "Alliance" },
		[4] = { map = 1, x = -800, y = 0, name = "Goldshire", faction = "Alliance" },
	}
	ns.Docks = { [1] = { map = 1, x = 5000, y = 5000, walk = { map = 1, x = 5010, y = 5000 } } }
	ns.TaxiName = function(id)
		return ns.TaxiNodes[id].name
	end
	setfenv(assert(loadfile("Journey/Hazards.lua")), env)("ShortestPathForever", ns)
	return {
		L = L,
		env = env,
		ns = ns,
		Hazards = ns.Hazards,
		created = created,
	}
end

return H
