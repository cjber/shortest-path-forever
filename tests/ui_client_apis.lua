-- Continues tests/ui_client.lua: the client APIs it leaves to stubs (spells, maps, timers, settings, menus, tooltips).
-- One chunk with ui_client.lua and ui_map.lua, so the locals above are visible here.
-- Water walking: no buff is up and no spell is known.
_G.C_UnitAuras = { GetPlayerAuraBySpellID = noop }
_G.C_Spell = {
	GetSpellName = function(id)
		return ({ [546] = "Water Walking", [1706] = "Levitate" })[id]
	end,
}
_G.C_SuperTrack = {
	SetSuperTrackedUserWaypoint = function(v)
		supertracked = v
		fireEvent("SUPER_TRACKING_CHANGED")
	end,
	IsSuperTrackingUserWaypoint = function()
		return supertracked
	end,
	GetSuperTrackedQuestID = function()
		return trackedQuest
	end,
	GetHighestPrioritySuperTrackingType = function()
		return supertracked and "UserWaypoint" or trackedQuest ~= 0 and "Quest" or nil
	end,
	SetSuperTrackedQuestID = function(id)
		trackedQuest = id
		supertracked = false
		fireEvent("SUPER_TRACKING_CHANGED")
	end,
}
_G.UiMapPoint = {
	CreateFromCoordinates = function(m, x, y, z)
		return { uiMapID = m, position = CreateVector2D(x, y), z = z }
	end,
	CreateFromVector2D = function(m, v, z)
		return { uiMapID = m, position = v, z = z }
	end,
}
_G.Enum = {
	CompressionMethod = { Zlib = 1 },
	FlightPathFaction = { Neutral = 0, Horde = 1, Alliance = 2 },
	FlightPathState = { Current = 0, Reachable = 1, Unreachable = 2 },
	UIMapType = { Cosmic = 0, World = 1, Continent = 2, Zone = 3, Dungeon = 4, Micro = 5, Orphan = 6 },
	TooltipDataType = { MinimapMouseover = 21 },
}
_G.CreateVector2D = function(x, y)
	return {
		x = x,
		y = y,
		GetXY = function(self)
			return self.x, self.y
		end,
	}
end
_G.C_Map = {
	OpenWorldMap = function()
		assert(viaDelegate, "C_Map.OpenWorldMap is restricted: open the map through ForeverCore (#333)")
		mapOpens = mapOpens + 1
	end,
	GetBestMapForUnit = function()
		return playerUiMap or (posMap == 0 and 1415 or 1414)
	end,
	HasUserWaypoint = function()
		return waypoint ~= nil
	end,
	-- The player's place on `m`, from the same world point UnitPosition reports; nil until a check places them.
	GetPlayerMapPosition = function(m)
		if not (posX and posY and posMap) then
			return nil
		end
		local _, position = C_Map.GetMapPosFromWorldPos(posMap, CreateVector2D(posX, posY), m)
		return position
	end,
	GetMapPosFromWorldPos = function(cont, v, override)
		local x, y = v:GetXY()
		local m = cont == 0 and 1415 or 1414
		-- Each continent is covered by one zone, numbered 1400 below it, with the continent's own fractions.
		if override and override ~= m and override ~= m - 1400 then
			return nil
		end
		return override or m, CreateVector2D(0.5 - y / 25000, 0.5 - x / 25000)
	end,
	GetMapInfo = function(id)
		return { mapID = id, mapType = id >= 1400 and 2 or 3, parentMapID = 0, name = "Map" .. id }
	end,
	GetMapInfoAtPosition = function(id)
		return id >= 1400 and C_Map.GetMapInfo(id - 1400) or nil
	end,
	GetWorldPosFromMapPos = function(m, v)
		local x, y = v:GetXY()
		return m == 1415 and 0 or 1, CreateVector2D((0.5 - y) * 25000, (0.5 - x) * 25000)
	end,
	CanSetUserWaypointOnMap = function()
		return true
	end,
	SetUserWaypoint = function(p)
		waypointCalls = waypointCalls + 1
		waypoint = p
		fireEvent("USER_WAYPOINT_UPDATED")
		return true
	end,
	GetUserWaypoint = function()
		return waypoint
			and {
				uiMapID = waypoint.uiMapID,
				position = { x = waypoint.position.x, y = waypoint.position.y },
				z = waypoint.z,
			}
	end,
	GetUserWaypointPositionForMap = function(m)
		if not waypoint then
			return
		end
		local continent, world =
			C_Map.GetWorldPosFromMapPos(waypoint.uiMapID, CreateVector2D(waypoint.position.x, waypoint.position.y))
		if not world then
			return
		end
		local projected, position = C_Map.GetMapPosFromWorldPos(continent, world, m)
		if projected == m then
			return position
		end
	end,
	ClearUserWaypoint = function()
		waypoint = nil
		fireEvent("USER_WAYPOINT_UPDATED")
	end,
}
_G.EventUtil = {
	ContinueAfterAllEvents = function(fn)
		fn()
	end,
}
local pending = {}
_G.C_Timer = {
	After = function(s, fn)
		pending[#pending + 1] = { at = T + s, fn = fn }
	end,
	NewTicker = function(s, fn)
		local ticker = { every = s, fn = fn, next = T + s }
		function ticker:Cancel()
			self.cancelled = true
		end
		tickers[#tickers + 1] = ticker
		return ticker
	end,
}
-- The settings surface, recorded so a UI check can drive the real rows and index buttons: each option's own
-- value-changed callback, and the category each subpage button opens through the client's own settings opener.
local addonSettings, settingsRows, settingsButtons, openedCategories = {}, {}, {}, {}
_G.MinimalSliderWithSteppersMixin = { Label = { Right = 1 } }
-- The frames Escape closes (UIParent.lua); the report and Forever family windows add themselves.
_G.UISpecialFrames = _G.UISpecialFrames or {}
-- Blizzard_SharedXML/InputUtil.lua, under a mouse: core opens its right-click menus at the cursor.
_G.InputUtil = _G.InputUtil
	or {
		IsGamepadUIEnabled = function()
			return false
		end,
		AnchorRegionToCursor = function(region, point)
			region:ClearAllPoints()
			region:SetPoint(point, _G.UIParent, "BOTTOMLEFT", 0, 0)
		end,
	}
-- Blizzard_SharedXML/TableUtil.lua.
_G.tContains = _G.tContains
	or function(list, item)
		for _, value in ipairs(list) do
			if value == item then
				return true
			end
		end
		return false
	end
_G.OFF = _G.OFF or "Off"
_G.SecondsToTime = _G.SecondsToTime or function(seconds)
	return seconds .. " Sec"
end
_G.Settings = setmetatable({
	VarType = {},
	RegisterVerticalLayoutCategory = function(name)
		return {
			name = name,
			GetID = function(self)
				return self.name
			end,
		}
	end,
	RegisterCanvasLayoutSubcategory = function(parent, frame, name)
		assert(frame, "a canvas page has its frame")
		return {
			name = name,
			parent = parent,
			GetID = function(self)
				return self.name
			end,
		}
	end,
	RegisterVerticalLayoutSubcategory = function(parent, name)
		return {
			name = name,
			parent = parent,
			GetID = function(self)
				return self.name
			end,
		}
	end,
	RegisterProxySetting = function(category, variable, _, name, default, get, set)
		local st = {
			category = category,
			variable = variable,
			key = variable:match("_(%a+)$"),
			name = name,
			default = default,
			GetValue = get,
			SetValue = function(_, value)
				set(value)
			end,
		}
		addonSettings[#addonSettings + 1] = st
		return st
	end,
	RegisterAddOnSetting = function(category, variable, key, db, _, name, default)
		if db[key] == nil then
			db[key] = default
		end
		local st = { category = category, variable = variable, key = key, name = name, default = default }
		function st:SetValueChangedCallback(fn)
			st.cb = fn
		end
		function st:GetValue()
			return db[key]
		end
		function st:SetValue(v)
			assert(type(v) == type(default), "a setting value matches its registered type")
			db[key] = v
			if st.cb then
				st.cb()
			end
		end
		addonSettings[#addonSettings + 1] = st
		return st
	end,
	CreateCheckboxInitializer = function(setting, options, tooltip)
		return { kind = "checkbox", setting = setting, options = options, tooltip = tooltip }
	end,
	CreateSliderOptions = function(minimum, maximum, step)
		return {
			minValue = minimum,
			maxValue = maximum,
			step = step,
			SetLabelFormatter = function(self, _, format)
				self.format = format
			end,
		}
	end,
	CreateSliderInitializer = function(setting, options, tooltip)
		return { kind = "slider", setting = setting, options = options, tooltip = tooltip }
	end,
	RegisterInitializer = function(target, initializer)
		if initializer and initializer.kind == "button" then
			settingsButtons[#settingsButtons + 1] = { target = target, initializer = initializer }
		else
			settingsRows[#settingsRows + 1] = { target = target, initializer = initializer }
		end
	end,
	OpenToCategory = function()
		error("Blizzard's Settings.OpenToCategory is restricted: open settings through ForeverCore (#333)")
	end,
}, mt)
_G.CreateSettingsButtonInitializer = function(name, description, callback, tags, addSearchTags)
	return {
		kind = "button",
		name = name,
		description = description,
		callback = callback,
		tags = tags,
		addSearchTags = addSearchTags,
	}
end
-- The client's own restricted settings opener, reached only through ForeverCore's secure delegate.
_G.C_SettingsUtil = {
	OpenSettingsPanel = function(id)
		assert(viaDelegate, "C_SettingsUtil.OpenSettingsPanel is restricted: open settings through ForeverCore (#333)")
		openedCategories[#openedCategories + 1] = id
	end,
}
-- contextScroll: the extent the last context menu scrolls past (SetScrollMode), nil when it does not scroll.
local menus, context, contextScroll = {}, {}, nil
_G.MenuUtil = {
	CreateContextMenu = function(owner, generator)
		context, contextScroll = {}, nil
		local root = {
			SetScrollMode = function(_, extent)
				contextScroll = extent
			end,
			CreateCheckbox = function(_, text, get, set)
				context[text] = { get = get, click = set }
			end,
			CreateButton = function(_, text, click)
				context[text] = { click = click }
				return { SetEnabled = noop, SetTooltip = noop }
			end,
		}
		generator(owner, root)
		return stubframe()
	end,
}
_G.Menu = {
	ModifyMenu = function(tag, fn)
		menus[tag] = fn
	end,
}
_G.UnitFactionGroup = function()
	return "Alliance"
end
_G.UnitClass = _G.UnitClass or function()
	return "Hunter", "HUNTER"
end
_G.UnitLevel = function()
	return 60
end
_G.Lerp = function(a, b, t)
	return a + (b - a) * t
end
_G.Saturate = function(v)
	return math.max(0, math.min(1, v))
end
_G.Clamp = function(v, a, b)
	return math.max(a, math.min(b, v))
end
_G.math.atan2 = math.atan2 or function(y, x)
	return math.atan(y, x)
end
local tip, tipColors = {}, {}
local tipTitle = font()
_G.GameTooltipTextLeft1 = tipTitle
-- GlobalStrings at the pinned build: the minimap says MAP_PIN, the map's waypoint pin says MAP_PIN_SHARING.
_G.MAP_PIN = "Map Pin"
_G.MAP_PIN_SHARING = "Map Pin Sharing"
-- The client's readability test, and the values it hands back unreadable: the minimap's tooltip title is one on 1.60.1,
-- which addon code may keep but not compare (#824).
local secrets = setmetatable({}, { __mode = "k" })
_G.canaccessvalue = function(value)
	return secrets[value] == nil
end
local function secret(value)
	secrets[value] = true
	return value
end
-- TooltipDataHandler.lua: each tooltip type's post-call runs once the client's own lines are in place.
local tooltipCallbacks = {}
_G.TooltipDataProcessor = {
	AllTypes = "ALL",
	AddTooltipPostCall = function(kind, fn)
		tooltipCallbacks[kind] = tooltipCallbacks[kind] or {}
		tooltipCallbacks[kind][#tooltipCallbacks[kind] + 1] = fn
	end,
}
_G.GameTooltip_SetTitle = function(_, t)
	tip, tipColors = { "# " .. t }, { false }
	tipTitle:SetText(t)
end
_G.GameTooltip_AddColoredLine = function(_, t, color)
	tip[#tip + 1] = "  " .. t
	tipColors[#tipColors + 1] = color
end
_G.GameTooltip_AddNormalLine = function(_, t)
	tip[#tip + 1] = "  " .. t
	tipColors[#tipColors + 1] = NORMAL_FONT_COLOR
end
_G.GameTooltip_AddBlankLineToTooltip = function(_)
	tip[#tip + 1] = " "
	tipColors[#tipColors + 1] = false
end
_G.GameTooltip_AddInstructionLine = function(_, t)
	tip[#tip + 1] = "  " .. t
	tipColors[#tipColors + 1] = NORMAL_FONT_COLOR
end
_G.GameTooltip_AddColoredDoubleLine = function(_, l, r)
	tip[#tip + 1] = "  " .. l .. " | " .. r
	tipColors[#tipColors + 1] = NORMAL_FONT_COLOR
end
_G.SlashCmdList = {}
_G.CreateFromMixins = function(...)
	local t = {}
	for _, m in ipairs({ ... }) do
		for k, v in pairs(m) do
			t[k] = v
		end
	end
	return t
end
_G.Mixin = function(t, ...)
	for _, m in ipairs({ ... }) do
		for k, v in pairs(m) do
			t[k] = v
		end
	end
	return t
end
