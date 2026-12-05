-- Continues tests/ui_client.lua: the world map, Blizzard's own map providers, and the addon loaded in TOC order.
local zoom, mapID, visible = 0, 1414, false
cursorX, cursorY = 0.5, 0.5
local providers = {}
-- The colour dropdown UI/Settings.lua registers for the walking route line; the fixture keeps its shape, not its data.
function Settings.CreateControlTextContainer()
	return {
		Add = noop,
		GetData = function()
			return {}
		end,
	}
end
function Settings.CreateDropdownInitializer(setting)
	return { kind = "dropdown", setting = setting }
end
-- What the addon's map frames (UI/Canvas.lua) ask of a frame beyond the shared stub.
local function frameExtras(f)
	function f:GetScript(n)
		return self.scripts[n]
	end
	-- The client moves a frame under another without a script; a hidden parent hides it with no OnHide of its own.
	function f:SetParent(parent)
		for index, child in ipairs(self.parent and self.parent.children or {}) do
			if child == self then
				table.remove(self.parent.children, index)
				break
			end
		end
		self.parent = parent
		if parent then
			parent.children = parent.children or {}
			parent.children[#parent.children + 1] = self
		end
	end
	function f:SetScale(value)
		self.scale = value
	end
	function f:GetScale()
		return self.scale or 1
	end
	function f:ClearAllPoints()
		self.anchor = nil
	end
	return f
end
-- The flight point a map click super-tracks (SuperTrackablePinMixin), as its type and node.
local trackedPinType, trackedPinID
function C_SuperTrack.GetSuperTrackedMapPin()
	return trackedPinType, trackedPinID
end
function C_SuperTrack.SetSuperTrackedMapPin(kind, id)
	trackedPinType, trackedPinID = kind, id
	fireEvent("SUPER_TRACKING_CHANGED")
end
function C_SuperTrack.ClearAllSuperTracked()
	trackedPinType, trackedPinID, trackedQuest, supertracked = nil, nil, 0, false
	fireEvent("SUPER_TRACKING_CHANGED")
end
Enum.SuperTrackingMapPinType = { TaxiNode = 2 }
-- The map's canvas, a frame the addon's own pins sit on (UI/Canvas.lua).
local canvas = frameExtras(stubframe())
canvas.width, canvas.height = 1000, 700
function canvas:GetSize()
	return self.width, self.height
end
-- The canvas shows and hides with the map; the client runs OnUpdate only on a visible frame.
function canvas.IsShown()
	return visible
end
function canvas.IsVisible()
	return visible
end
-- The scroll container scales the canvas by the zoom (MapCanvasScrollControllerMixin:SetCanvasScale).
function canvas.GetScale()
	return 0.5 + zoom * 1.5
end
function canvas.GetEffectiveScale()
	return uiScale * canvas:GetScale()
end
-- The canvas is the map's rectangle, its left edge at the screen's; the cursor is where its map fractions place it.
function canvas:GetRect()
	return 0, self:GetBottom(), self.width, self.height
end
function GetCursorPosition()
	local scale = canvas:GetEffectiveScale()
	return cursorX * canvas.width * scale, (canvas:GetBottom() + (1 - cursorY) * canvas.height) * scale
end
-- What of the map the view shows, in map fractions: the whole map until a check drags the view.
local viewRect = { left = 0, right = 1, top = 0, bottom = 1 }
local map = setmetatable({
	GetMapID = function()
		return mapID
	end,
	ScrollContainer = {
		GetScrollChild = function()
			return canvas
		end,
		GetSize = function()
			local scale = canvas:GetScale()
			return (viewRect.right - viewRect.left) * canvas.width * scale,
				(viewRect.bottom - viewRect.top) * canvas.height * scale
		end,
		GetHorizontalScroll = function()
			return viewRect.left * canvas.width
		end,
		GetVerticalScroll = function()
			return viewRect.top * canvas.height
		end,
	},
	IsVisible = function()
		return visible
	end,
	GetCanvas = function()
		return canvas
	end,
	GetCanvasZoomPercent = function()
		assert(visible, "zoomLevels nil")
		return zoom
	end,
	GetGlobalPinScale = function()
		return 1.4
	end,
	GetCanvasScale = function()
		assert(visible, "zoomLevels nil")
		return canvas:GetScale()
	end,
	GetNormalizedCursorPosition = function()
		return cursorX, cursorY
	end,
	-- MapCanvas_PinFrameLevelsManager.lua: a read of the level a pin type is given.
	GetPinFrameLevelsManager = function()
		return {
			GetValidFrameLevel = function(_, levelType, index)
				return 2000 + #levelType + (index or 1)
			end,
		}
	end,
}, mt)
-- The addon's pin templates (UI/Map.xml), each with the art its XML gives it.
local createFrame = CreateFrame
_G.CreateFrame = function(frameType, name, parent, template)
	local pin = frameExtras(createFrame(frameType, name, parent, template))
	if type(template) == "string" and template:match("^ShortestPathForever.*PinTemplate$") then
		pin.Icon = pin:CreateTexture()
		pin.Texture, pin.HighlightTexture = pin:CreateTexture(), pin:CreateTexture()
		pin.SuperTrackMarker = pin:CreateTexture()
		pin.Disc, pin.Button = pin:CreateTexture(), pin:CreateTexture()
		pin.Arrow = pin:CreateTexture()
	end
	return pin
end
-- Blizzard's own pins, for its own providers: the addon's pins build on none of these.
_G.MapCanvasPinMixin = {
	OnReleased = noop,
	-- MapCanvas_DataProviderBase.lua:233/284: clicks reach OnMouseClickAction; right clicks pass through to zoom out.
	OnClick = function(self, button)
		if self:ShouldMouseButtonBePassthrough(button) then
			return
		end
		if self.OnMouseClickAction then
			self:OnMouseClickAction(button)
		end
	end,
	ShouldMouseButtonBePassthrough = function(_, button)
		return button == "RightButton"
	end,
	UseFrameLevelType = function(self, level)
		self.frameLevelType = level
	end,
	GetMap = function()
		return map
	end,
	GetEffectiveScale = function(self)
		return uiScale * map:GetCanvasScale() * (self.scale or 1)
	end,
	SetScalingLimits = function(self, factor, start, finish)
		self.scaleFactor, self.startScale, self.endScale = factor, start, finish
	end,
	SetIgnoreGlobalPinScale = function(self, v)
		self.ignoreGlobalPinScale = v
	end,
	SetScaleStyle = function(self, style)
		assert(style == 3)
		self.scale = self.ignoreGlobalPinScale and 1 or map:GetGlobalPinScale()
	end,
	SetPosition = function(self, x, y)
		self.x, self.y = x, y
		local scale = rawget(self, "scale") or 1
		self:SetPoint("CENTER", canvas, "TOPLEFT", canvas:GetWidth() * x / scale, -canvas:GetHeight() * y / scale)
	end,
}
_G.MapCanvasDataProviderMixin = {
	GetMap = function()
		return map
	end,
}
_G.BaseMapPoiPinMixin = {
	CreateSubPin = function(_, level)
		return CreateFromMixins(MapCanvasPinMixin, {
			OnLoad = function(self)
				self:UseFrameLevelType(level)
			end,
			SetTexture = function(self, info)
				self.Texture:SetAtlas((info.textureKit and info.textureKit .. "-" or "") .. info.atlasName)
			end,
		})
	end,
}
BaseMapPoiPinMixin.SetTexture = function(self, info)
	self.Texture:SetAtlas((info.textureKit and info.textureKit .. "-" or "") .. info.atlasName)
end
_G.SuperTrackablePoiPinMixin = {
	OnAcquired = function(self, info)
		self.poiInfo = info
		self:SetTexture(info)
		self:SetPosition(info.position:GetXY())
	end,
}
_G.MapPinTags = { FlightPoint = 1 }
assert(loadfile(BLIZZARD_UI .. "Blizzard_SharedMapDataProviders/FlightPointDataProvider.lua"))()
local clickHandlers, pinHandlers = {}, {}
-- Blizzard's own pins, which its own providers acquire (the flight points and the user waypoint). The addon draws on
-- frames of its own (UI/Canvas.lua) and never acquires one: a template of its own here fails the check.
local nativePools, nativeActive = {}, {}
-- Once the addon has loaded, adding or removing a data provider fails the check (#158); a spec may add one as the
-- client can, by setting testAddsProvider while it does.
local addonLoaded, testAddsProvider = false, false
-- The scripts the addon hooks on the map (QuestPins.lua hooks OnShow), run as the client runs them.
local mapScripts = {}
_G.WorldMapFrame = setmetatable({
	dataProviders = {},
	HookScript = function(_, name, fn)
		mapScripts[name] = mapScripts[name] or {}
		table.insert(mapScripts[name], fn)
	end,
	shown = true,
	IsShown = function(self)
		return self.shown
	end,
	EnumeratePinsByTemplate = function(_, template)
		local i, list = 0, nativeActive[template] or {}
		return function()
			i = i + 1
			return list[i]
		end
	end,
	RemoveAllPinsByTemplate = function(_, template)
		assert(not template:match("^ShortestPathForever"), "the addon released a map pin of its own: " .. template)
		nativePools[template] = nativePools[template] or {}
		for _, pin in ipairs(nativeActive[template] or {}) do
			pin:Hide()
			pin:OnReleased()
			nativePools[template][#nativePools[template] + 1] = pin
		end
		nativeActive[template] = {}
	end,
	AcquirePin = function(_, template, ...)
		assert(not template:match("^ShortestPathForever"), "the addon acquired a map pin: " .. template)
		nativePools[template], nativeActive[template] = nativePools[template] or {}, nativeActive[template] or {}
		local pin = table.remove(nativePools[template])
		if not pin then
			pin = stubframe()
			pin.Texture, pin.Icon = pin:CreateTexture(), pin:CreateTexture()
			function pin.Texture:SetAtlas(atlas)
				self.atlas = atlas
			end
			local mixin = _G[template:gsub("Template$", "Mixin")]
			for k, v in pairs(mixin or {}) do
				pin[k] = v
			end
			pin.pinTemplate = template
			if pin.OnLoad then
				pin:OnLoad()
			end
		end
		nativeActive[template][#nativeActive[template] + 1] = pin
		pin:Show()
		if pin.OnAcquired then
			pin:OnAcquired(...)
		end
		return pin
	end,
	AddDataProvider = function(self, provider)
		assert(testAddsProvider or not addonLoaded, "the addon added a data provider to the world map")
		providers[#providers + 1] = provider
		self.dataProviders[provider] = true
		provider:RefreshAllData()
	end,
	RemoveDataProvider = function()
		error("the addon removed a data provider from the world map")
	end,
	AddCanvasClickHandler = function(_, fn)
		clickHandlers[#clickHandlers + 1] = fn
	end,
	AddGlobalPinMouseActionHandler = function(_, fn)
		pinHandlers[#pinHandlers + 1] = fn
	end,
}, mt)
-- One map: the canvas reads above are the world map's own.
for key, value in pairs(map) do
	rawset(WorldMapFrame, key, value)
end
map = WorldMapFrame
_G.ObjectiveTrackerManager = setmetatable({}, {
	__index = function(_, key)
		error("addon entered native tracker manager: " .. key)
	end,
})
_G.UIParent = CreateFrame("Frame")
_G.UIParent:SetSize(1920, 1080)
_G.ObjectiveTrackerFrame = CreateFrame("Frame", nil, UIParent)
_G.ObjectiveTrackerFrame:SetSize(250, 600)
-- The shared stub gives every frame a bare Header table; the real tracker header is a frame, and the host asks
-- whether it is shown before it moves it. A hidden header keeps the smoke run off the native layout path.
_G.ObjectiveTrackerFrame.Header.IsShown = function()
	return false
end
-- Core 1.15.3 reads whether the tracker is collapsed and, while it lists quests, the bottom of its NineSlice border.
_G.ObjectiveTrackerFrame.IsCollapsed = function()
	return false
end
_G.ObjectiveTrackerFrame.NineSlice = CreateFrame("Frame", nil, _G.ObjectiveTrackerFrame)
_G.CreateFramePoolCollection = function()
	return {
		GetOrCreatePool = function()
			error("native pooling is exercised by ForeverCore's own specs")
		end,
	}
end
_G.hooksecurefunc = function(t, name, f)
	if type(t) ~= "table" then
		return
	end
	local original = t[name]
	t[name] = function(...)
		local r = original(...)
		f(...)
		return r
	end
end
_G.GameTooltip = setmetatable({
	SetOwner = function(self, owner)
		self.owner = owner
		-- The client clears the lines when a tooltip takes a new owner.
		tip, tipColors = {}, {}
	end,
	IsOwned = function(self, owner)
		return self.owner == owner
	end,
	IsShown = function(self)
		return self.shown
	end,
	Show = function(self)
		self.shown = true
	end,
	Hide = function(self)
		self.shown = false
		self.owner = nil
	end,
}, mt)
local nativeProvider = CreateFromMixins(FlightPointDataProviderMixin)
WorldMapFrame:AddDataProvider(nativeProvider)
-- Use Blizzard's acquisition and event paths so pin visibility tests also cover pooled frames.
_G.SlashCommandUtil = { CheckAddSlashCommand = noop }
_G.SLASH_COMMAND, _G.SLASH_COMMAND_CATEGORY = { MAPPIN = 1 }, { MAP = 1 }
-- EventRegistry's callbacks, recorded so a check can trigger one as the client does (QuestPins.lua listens for
-- MapCanvas.MapSet; the callback receives its owner first, as CallbackRegistryMixin:TriggerEvent calls it).
local registryCallbacks = {}
_G.EventRegistry = {
	RegisterCallback = function(_, name, fn, owner)
		local list = registryCallbacks[name] or {}
		registryCallbacks[name] = list
		list[#list + 1] = { fn = fn, owner = owner }
	end,
	UnregisterCallback = function(_, name, owner)
		for index, callback in ipairs(registryCallbacks[name] or {}) do
			if callback.owner == owner then
				table.remove(registryCallbacks[name], index)
				break
			end
		end
	end,
}
local function triggerEvent(name, ...)
	for _, callback in ipairs(registryCallbacks[name] or {}) do
		callback.fn(callback.owner, ...)
	end
end
-- The panel manager fires its hide events through the registry, as the client does.
_G.EventRegistry.TriggerEvent = function(_, name, ...)
	triggerEvent(name, ...)
end
assert(loadfile(BLIZZARD_UI .. "Blizzard_SharedMapDataProviders/WaypointLocationDataProvider.lua"))()
local waypointProvider = CreateFromMixins(WaypointLocationDataProviderMixin)
do
	local events = stubframe()
	events:SetScript("OnEvent", function(_, event)
		waypointProvider:OnEvent(event)
	end)
	function waypointProvider:RegisterEvent(event)
		events:RegisterEvent(event)
	end
	function waypointProvider:UnregisterEvent(event)
		events:UnregisterEvent(event)
	end
	function waypointProvider:OnMapChanged()
		self:RefreshAllData()
	end
end
waypointProvider:OnShow()
WorldMapFrame:AddDataProvider(waypointProvider)
-- The walking search answers with the straight line when a check calls settle().
local path = assert(loadfile("tests/path_fake.lua"))()()
local settle = path.settle
-- ForeverCore loads first, as the client loads a dependency: its TOC's files, then its own ADDON_LOADED.
local ForeverCore = dofile("tests/forever_core.lua")
ForeverCore.load(_G, "ForeverCore")
fireEvent("ADDON_LOADED", "ForeverCore")
-- ForeverCore's frames and tickers are not the addon's own; the UI checks count only what starts after this line.
local coreFrames, coreTickers = #frames, #tickers
-- Core draws its menu in its own frames; the checks read the generator through this fixture's MenuUtil instead.
_G.ForeverCore.ContextMenu = function(owner, generator)
	return MenuUtil.CreateContextMenu(owner, generator)
end
local ns = {}
for line in io.lines("ShortestPathForever.toc") do
	-- The packager writes CRLF; tools/check_package.py runs this on its output.
	line = line:gsub("\r$", "")
	-- A packaged TOC also lists the embedded ForeverCore copy and the files that defer the addon's own until a core is
	-- ready. The standalone ForeverCore is loaded above, and beside it each wrapped file runs at once in TOC order, so
	-- those files are skipped here; the embedded copy's own boot is tests/embedded_scenario.lua.
	if line:match("%.lua$") and not line:find("^Libs\\ForeverCore\\") and not line:find("^ForeverCore%u%l+%.lua$") then
		assert(loadfile((line:gsub("\\", "/"))))("ShortestPathForever", ns)
	end
end
local actualPath = ns.Path
ns.Path = path.Path
fireEvent("ADDON_LOADED", "ShortestPathForever")
fireEvent("PLAYER_ENTERING_WORLD")
assert(#errors == 0, table.concat(errors, "\n"))
addonLoaded = true
-- The addon's pins on the world map, by pool (its template name): the active ones and the free ones.
-- The addon's pools are listed by key, so a check can walk them; Blizzard's own pins are looked up by template.
local active = setmetatable({}, {
	__index = function(_, key)
		return nativeActive[key]
	end,
})
for key, pool in pairs(ns.Canvas.Pools(WorldMapFrame)) do
	active[key] = pool.active
end
local pools = setmetatable({}, {
	__index = function(_, key)
		local pool = ns.Canvas.Pools(WorldMapFrame)[key]
		return pool and pool.free
	end,
})
-- One frame of the map's view (UI/Canvas.lua), as the client runs its OnUpdate while the map is shown.
local function mapTick()
	ns.Canvas.Update(WorldMapFrame)
end
-- The map's own scripts the addon hooked, as the client runs them around a show or hide.
local function runMapScripts(name)
	for _, fn in ipairs(mapScripts[name] or {}) do
		fn(WorldMapFrame)
	end
end
-- The world map opened or closed. Closing hides the canvas, and with it the view's frame; the panel manager then
-- tells its callbacks the panel is hidden, as the client's HideUIPanel does, and the addon's view hears the close
-- there. Opening runs the view's first frame, as the client would.
local function setMapShown(shown)
	local was = visible
	visible, WorldMapFrame.shown = shown, shown
	if was and not shown then
		for _, child in ipairs(canvas.children or {}) do
			if child.scripts and child.scripts.OnHide then
				child.scripts.OnHide(child)
			end
		end
		runMapScripts("OnHide")
		EventRegistry:TriggerEvent("UIParentPanelManager.HideUIPanel", WorldMapFrame)
	elseif shown then
		mapTick()
		runMapScripts("OnShow")
	end
end
-- The client's C_Timer.After(0) callbacks that are due, run in the order they were scheduled.
local function runPending()
	while true do
		local due
		for index, timer in ipairs(pending) do
			if T >= timer.at then
				due = index
				break
			end
		end
		if not due then
			return
		end
		local timer = table.remove(pending, due)
		timer.fn()
	end
end
-- The addon's frame scripts the client runs at the end of a frame, after its events: one OnUpdate pass each, so a
-- check can tell one-shot frame work from a C_Timer callback. The client's cached GetTime moves on with the frame,
-- which the API hub's subscribers wait for before they hear a burst.
local function runOnUpdate()
	T = T + 0.016
	for index = coreFrames + 1, #frames do
		local f = frames[index]
		local fn = f.scripts and f.scripts.OnUpdate
		if fn then
			fn(f, 0.016)
		end
	end
end
-- Settling also runs the client's seconds until the floor a journey waits on is known: the tile decodes queued on
-- C_Timer.After(0), the travel tick that samples the floor again, and the journey's frame that resumes it.
do
	local answer = settle
	settle = function() -- luacheck: ignore 311 (the specs this file prefixes call it)
		answer()
		for _ = 1, 20 do
			if not ns.JourneySearch.Waiting() then
				break
			end
			T = T + 1
			runPending()
			for index = coreTickers + 1, #tickers do
				local ticker = tickers[index]
				if not ticker.cancelled then
					ticker.fn(ticker)
				end
			end
			runOnUpdate()
			answer()
		end
	end
end
-- The map closed and opened again: the addon's layers redraw as they do on the map's show, and Blizzard's own
-- providers refresh as MapCanvasMixin:OnShow has them.
local function refreshMap()
	if visible then
		setMapShown(false)
		setMapShown(true)
	end
	for _, provider in ipairs(providers) do
		provider:RefreshAllData()
	end
end
-- The canvas zoomed (or its pin scale changed): the view tells the layers on its next frame.
local function canvasScaled()
	ns.Canvas.Watch(WorldMapFrame).scale = nil
	mapTick()
end
-- A click on one of the addon's pins, as the press and release of a mouse button over it make one.
local function clickPin(pin, button)
	ns.Canvas.Click(pin, button)
end
