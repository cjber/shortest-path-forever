-- The client the UI checks run against: stub frames and the client globals they need. tests/ui_client_apis.lua and
-- tests/ui_map.lua follow it in one chunk, so the checks appended after all three share their locals.
local BLIZZARD_UI = (os.getenv("SPF_BLIZZARD_UI") or "tools/.cache/blizzard-ui") .. "/Interface/AddOns/"
-- Loads the addon in toc order against stubs, fires ADDON_LOADED, runs tickers and a fake ride.
local T, frames, tickers = 0, {}, {}
local TOC = dofile("tests/toc_fields.lua").read("ShortestPathForever.toc")
-- The client's zlib decoder, for the walking-map tiles.
package.path = "tests/?.lua;" .. package.path
local inflate = require("mesh_env").inflate
_G.C_EncodingUtil = {
	DecompressString = function(text)
		return inflate(text)
	end,
}
_G.C_AddOns = {
	IsAddOnLoaded = function()
		return false
	end,
	GetAddOnMetadata = function(name, field)
		return name == "ShortestPathForever" and TOC[field] or nil
	end,
	-- A walking-map block, read as the client loads a LoadOnDemand addon: in the checkout's Mesh/, or beside the
	-- addon where the package puts it (.pkgmeta).
	LoadAddOn = function(name)
		local f = loadfile("Mesh/" .. name .. "/Tiles.lua") or loadfile("../" .. name .. "/Tiles.lua")
		if f then
			f()
		end
		return f ~= nil
	end,
}
local uiScale = 1
local shiftDown, mouseFoci = true, {}
local arrowFrame
local posX, posY, posMap = -1005.6, -3841.6, 1
local posZ = 0
local errors, lineCreations, waypointCalls = {}, 0, 0
local waypoint, supertracked = nil, false
local trackedQuest, playerUiMap = 0, nil
local onTaxi, facing = false, 0
local moving, combat = false, false
local mapOpens = 0
_G.IsPlayerMoving = function()
	return moving
end
_G.InCombatLockdown = function()
	return combat
end
-- ForeverCore drives the game's tracker visibility through a state driver; only the fixed "show"/"hide" states it
-- registers are modelled.
_G.RegisterStateDriver = function(frame, attribute, state)
	if attribute == "visibility" then
		if state == "hide" then
			frame:Hide()
		elseif state == "show" then
			frame:Show()
		end
	end
end
_G.UnregisterStateDriver = function() end
-- The client's own restricted openers (C_Map.OpenWorldMap, C_SettingsUtil.OpenSettingsPanel) are run through
-- securecallfunction by ForeverCore, and map pins set their button passthrough through CreateSecureDelegate (#645).
-- The stubs below record whether a call came that way, so a call site back on the restricted function fails here.
local viaDelegate = false
local function secure(fn, ...)
	viaDelegate = true
	local result = { pcall(fn, ...) }
	viaDelegate = false
	if not result[1] then
		error(result[2], 0)
	end
	return unpack(result, 2)
end
_G.securecallfunction = secure
_G.CreateSecureDelegate = function(fn)
	return function(...)
		return secure(fn, ...)
	end
end
_G.GenerateClosure = function(fn, bound)
	return function(...)
		return fn(bound, ...)
	end
end
_G.GameTooltip_Hide = function() end
local cvars = { rotateMinimap = "0", questPOI = "1" }
local function noop() end
local mt = {
	__index = function(t, k)
		-- This optional addon hook is absent, not a native frame method. Core rejects it beside a menu contract.
		if k == "AddHeaderMenuEntries" then
			return nil
		end
		if k:match("^%u") then
			return noop
		end
	end,
}
local function animationGroup(owner)
	local group = { owner = owner, animations = {}, plays = 0 }
	function group:CreateAnimation(kind)
		-- Each setter records its value under its own name: SetDuration(0.2) sets animation.Duration.
		local animation = setmetatable({ kind = kind }, {
			__index = function(_, method)
				local key = method:match("^Set(.+)")
				return key and function(self, value)
					rawset(self, key, value)
				end
			end,
		})
		self.animations[#self.animations + 1] = animation
		return animation
	end
	function group:SetLooping(value)
		self.looping = value
	end
	function group:SetScript(name, fn)
		self[name] = fn
	end
	function group:Play()
		self.playing = true
		self.plays = self.plays + 1
	end
	function group:Restart()
		self:Play()
	end
	function group:Stop()
		self.playing = false
	end
	function group:IsPlaying()
		return self.playing == true
	end
	return group
end
local function visibilityChanged(frame, shown)
	local script = frame.scripts[shown and "OnShow" or "OnHide"]
	if script then
		script(frame)
	end
	for _, child in ipairs(frame.children or {}) do
		if child:IsShown() then
			visibilityChanged(child, shown)
		end
	end
end
local function font()
	local f = { text = "" }
	function f:EnableMouse(value)
		self.mouseEnabled = value
	end
	function f:SetText(v)
		self.text = v
	end
	function f:GetText()
		return self.text
	end
	function f:GetStringWidth()
		return #self.text * 6
	end
	function f:GetHeight()
		return 12
	end
	-- The face the client resolves: the stock 12, or the shared object's size a spec set, or a font object's own.
	f.fontSize = rawget(_G, "ObjectiveTrackerFontSize") or 12
	function f:SetFont(file, size)
		self.fontFile, self.fontSize = file, size
	end
	function f:GetFont()
		return self.fontFile, self.fontSize, ""
	end
	function f:SetFontObject(name)
		-- A spec's own font object carries its size; the stock ObjectiveTrackerFont<N> names carry theirs.
		local object = rawget(_G, name)
		self.fontSize = type(object) == "table" and object.size
			or tonumber(tostring(name):match("%d+"))
			or self.fontSize
	end
	function f:SetJustifyH(value)
		self.justifyH = value
	end
	function f:SetJustifyV(value)
		self.justifyV = value
	end
	function f:GetStringHeight()
		return self.fontSize
	end
	function f:CreateAnimationGroup()
		return animationGroup(self)
	end
	return setmetatable(f, mt)
end
local fontmt = {
	__index = function(t, k)
		if k == "SetFormattedText" then
			return function(self, fmt, ...)
				self.text = string.format(fmt, ...)
			end
		end
		if k == "SetText" then
			return function(self, v)
				self.text = v
			end
		end
		return noop
	end,
}
local function stubframe()
	local f = setmetatable({ scripts = {} }, mt)
	function f:CreateFontString()
		return setmetatable({}, fontmt)
	end
	function f:GetEffectiveScale()
		return (self.parent and self.parent.GetEffectiveScale and self.parent:GetEffectiveScale() or uiScale)
			* (self.scale or 1)
	end
	function f:SetText(value)
		self.text = value
	end
	-- ForeverCore's context menu sizes each row from its text; a stub width keeps the arithmetic a number.
	function f:GetTextWidth()
		return #tostring(self.text or "") * 6
	end
	function f:SetAlpha(v)
		self.alpha = v
	end
	function f:CreateAnimationGroup()
		return animationGroup(self)
	end
	function f:CreateTexture()
		local texture = setmetatable({ parent = self }, mt)
		function texture:SetAtlas(v)
			self.atlas, self.texture = v, nil
			if v == "Navigation-Tracked-Arrow" then
				arrowFrame = f
			end
		end
		function texture:SetTexture(v)
			self.texture, self.atlas = v, nil
		end
		function texture:CreateAnimationGroup()
			return animationGroup(self)
		end
		function texture:SetSize(w, h)
			self.width, self.height = w, h
		end
		function texture:SetAllPoints(owner)
			self.allPoints = owner or self.parent
		end
		function texture:ClearAllPoints()
			self.allPoints, self.anchor = nil, nil
		end
		function texture:SetBlendMode(value)
			self.blendMode = value
		end
		function texture:SetRotation(v)
			self.rotation = v
		end
		function texture:SetTexCoord(...)
			self.coords = { ... }
		end
		function texture:SetAlpha(v)
			self.alpha = v
		end
		function texture:SetVertexColor(...)
			self.color = { ... }
		end
		function texture:SetShown(v)
			self.hidden = not v
		end
		function texture:SetPoint(...)
			self.anchor = { ... }
		end
		function texture:AdjustPointsOffset(x, y)
			self.offsetX = (self.offsetX or 0) + x
			self.offsetY = (self.offsetY or 0) + y
		end
		function texture:Show()
			self.hidden = false
		end
		function texture:Hide()
			self.hidden = true
		end
		self.textures = self.textures or {}
		self.textures[#self.textures + 1] = texture
		return texture
	end
	function f:SetScript(n, fn)
		self.scripts[n] = fn
	end
	function f:RegisterEvent(event)
		self.events = self.events or {}
		self.events[event] = true
	end
	function f:RegisterUnitEvent(event, unit)
		self:RegisterEvent(event)
		self.units = self.units or {}
		self.units[event] = unit
	end
	function f:UnregisterEvent(event)
		if self.events then
			self.events[event] = nil
		end
	end
	function f:SetSize(w, h)
		self.width, self.height = w, h
	end
	function f:SetWidth(value)
		self.width = value
	end
	function f:SetHeight(value)
		self.height = value
	end
	function f:EnableMouse(value)
		self.mouseEnabled = value
	end
	function f:SetText(v)
		self.text = v
	end
	function f:SetAllPoints(owner)
		self.width, self.height = owner:GetWidth(), owner:GetHeight()
	end
	function f:GetWidth()
		return self.width
	end
	function f:GetHeight()
		return self.height
	end
	function f:GetParent()
		return self.parent
	end
	-- The client moves a frame under another without a script; setting a parent keeps the child's own shown
	-- state, and the child is recorded so a hidden parent hides it.
	function f:SetParent(parent)
		local old = self.parent
		if old and old.children then
			for index, child in ipairs(old.children) do
				if child == self then
					table.remove(old.children, index)
					break
				end
			end
		end
		self.parent = parent
		if parent then
			parent.children = parent.children or {}
			parent.children[#parent.children + 1] = self
		end
	end
	function f:GetTop()
		return self.top or (self.parent and self.parent.GetHeight and self.parent:GetHeight()) or 0
	end
	function f:GetBottom()
		return self:GetTop() - (self:GetHeight() or 0)
	end
	function f:SetPoint(...)
		self.anchor = { ... }
	end
	function f:AdjustPointsOffset(x, y)
		self.offsetX = (self.offsetX or 0) + x
		self.offsetY = (self.offsetY or 0) + y
	end
	function f:IsShown()
		return not self.hidden
	end
	function f:IsVisible()
		return not self.hidden and (not self.parent or not self.parent.IsVisible or self.parent:IsVisible())
	end
	function f:SetShown(value)
		if value then
			self:Show()
		else
			self:Hide()
		end
	end
	function f:Show()
		local wasVisible = self:IsVisible()
		self.hidden = false
		if not wasVisible and self:IsVisible() then
			visibilityChanged(self, true)
		end
	end
	function f:Hide()
		if self.hidden then
			return
		end
		local wasVisible = self:IsVisible()
		self.hidden = true
		if wasVisible then
			visibilityChanged(self, false)
		end
	end
	function f:CreateLine(_, layer, _, sublevel)
		lineCreations = lineCreations + 1
		local line = { parent = self, layer = layer, sublevel = sublevel or 0 }
		function line:SetColorTexture(...)
			self.textureColor = { ... }
		end
		function line:SetTexture(path)
			self.texture = path
		end
		function line:SetAlpha(v)
			self.alpha = v
		end
		function line:SetAtlas(v)
			self.atlas = v
		end
		function line:SetVertexColor(...)
			self.color = { ... }
		end
		function line:SetThickness(v)
			self.thickness = v
		end
		function line:SetStartPoint(point, owner, x, y)
			assert(point == "TOPLEFT" and x >= -0.0001 and x <= owner:GetWidth() + 0.0001)
			assert(y <= 0.0001 and y >= -owner:GetHeight() - 0.0001)
			self.start = { x, y }
		end
		function line:SetEndPoint(point, owner, x, y)
			assert(point == "TOPLEFT" and x >= -0.0001 and x <= owner:GetWidth() + 0.0001)
			assert(y <= 0.0001 and y >= -owner:GetHeight() - 0.0001)
			self.finish = { x, y }
		end
		function line:Show()
			self.shown = true
		end
		function line:Hide()
			self.shown = false
		end
		return line
	end
	f.Header = {
		SetScript = noop,
		EnableMouse = noop,
		RegisterForDrag = noop,
		HookScript = noop,
		SetWidth = noop,
	}
	frames[#frames + 1] = f
	return f
end
-- The virtual templates an XML file defines, keyed by name with its type and the template it inherits, as the client
-- registers them before that XML's scripts run. The addon's and ForeverCore's TOC loaders fill this table in.
local templates = {}
_G.Templates = templates
-- The stock templates those entries inherit. A line template resolves to the standard line's members this fixture
-- otherwise gives the tracker's pooled rows.
local STOCK = {
	ObjectiveTrackerLineTemplate = function(frame)
		frame.Text = frame:CreateFontString()
		frame.Dash = frame:CreateFontString()
	end,
}
_G.ChatFontNormal = {
	GetFont = function()
		return "", 12, ""
	end,
}
_G.CreateFont = function(name)
	local object = { size = 12 }
	function object:SetFont(_, size)
		self.size = size
	end
	_G[name] = object
	return object
end
_G.CreateFrame = function(_, name, parent, template)
	local f = stubframe()
	f.name, f.parent, f.template = name, parent, template
	if parent then
		parent.children = parent.children or {}
		parent.children[#parent.children + 1] = f
	end
	if name then
		_G[name] = f
	end
	if template == "SpinnerTemplate" then
		-- Read the client template and run its real visibility scripts, rather than assuming the artwork.
		local ui = BLIZZARD_UI .. "Blizzard_SharedXML/"
		assert(loadfile(ui .. "Spinner.lua"))()
		Mixin(f, SpinnerMixin)
		f.Shadow = false
		local file = assert(io.open(ui .. "Spinner.xml"))
		local xml = file:read("*a")
		file:close()
		for attrs in xml:gmatch("<Texture (.-)/>") do
			local key, atlas = attrs:match('parentKey="(.-)"'), attrs:match('atlas="(.-)"')
			local texture = f:CreateTexture()
			texture:SetAtlas(atlas)
			texture:SetAllPoints(f)
			texture:SetBlendMode(attrs:match('alphaMode="(.-)"') or "BLEND")
			f[key] = texture
		end
		f.Anim = f:CreateAnimationGroup()
		f.Anim:SetLooping(xml:match('<AnimationGroup.-looping="(.-)"'))
		for attrs in xml:gmatch("<Rotation (.-)>") do
			local rotation = f.Anim:CreateAnimation("Rotation")
			rotation:SetTarget(f[attrs:match('childKey="(.-)"')])
			rotation:SetDuration(tonumber(attrs:match('duration="(.-)"')))
			rotation:SetDegrees(tonumber(attrs:match('degrees="(.-)"')))
			rotation:SetOrder(tonumber(attrs:match('order="(.-)"')))
		end
		f:SetScript("OnShow", f.OnShow)
		f:SetScript("OnHide", f.OnHide)
		f:OnShow()
	end
	if template == "ScrollFrameTemplate" then
		-- The template's own scroll bar child, which ForeverCore's context menu shows when it overflows.
		f.ScrollBar = stubframe()
	end
	if template == "PortraitFrameTemplate" then
		-- The members of SharedUIPanelTemplates.xml's portrait frame that addon windows use.
		local portrait = f:CreateTexture()
		function f.GetPortrait()
			return portrait
		end
		function f:SetTitle(title)
			self.title = title
		end
	end
	if template == "ObjectiveTrackerModuleTemplate" then
		f.liveBlocks, f.layoutOrder = {}, {}
		-- The template's own contents frame, under which the module places its blocks and their item buttons.
		f.ContentsFrame = stubframe()
		-- ObjectiveTrackerModuleMixin's own header height, the room its header takes in the column.
		f.headerHeight = 25
		function f:SetContainer(container)
			self.parentContainer = container
		end
		function f:Update()
			self:MarkDirty()
		end
		function f:GetContentsHeight()
			return #self.layoutOrder > 0 and 25 + #self.layoutOrder * 40 or 0
		end
		f.Header.Text = font()
		f.Header.Text.fontSize = 14 -- the section header's stock size
		function f:SetHeader(text)
			self.Header.Text:SetText(text)
		end
		function f:GetBlock(id)
			local b = self.liveBlocks[id]
			if not b then
				b = { id = id, HeaderText = font(), lines = {}, parentModule = self, height = 0 }
				function b:SetHeader(text)
					self.HeaderText:SetText(text)
				end
				function b:SetStringText(fs, text, full, color, highlight)
					fs:SetText(text)
					fs.colorStyle = color
					return fs:GetHeight()
				end
				function b:AddObjective(key, text, template, full, dash, color)
					-- Blizzard's GetLine falls back to the module's template; the stock line comes from a pool shared by
					-- every tracker module, so a spec reads which template each SPF row actually asked for.
					template = template or self.parentModule.lineTemplate
					local line = {
						EnableMouse = function(self, value)
							self.mouseEnabled = value
						end,
						SetScript = function(self, name, callback)
							self[name] = callback
						end,
						HookScript = function(self, name, callback)
							self.hooks = self.hooks or {}
							self.hooks[name] = callback
						end,
						Text = font(),
						Dash = font(),
						template = template,
						used = true,
						GetHeight = function(self)
							return self.height
						end,
						SetHeight = function(self, height)
							self.height = height
						end,
					}
					-- The stock line keeps its dash text hidden or shown with the line; the line's text hangs after it.
					line.Dash:SetText(_G.QUEST_DASH)
					line.Text:SetText(text)
					line.Text.colorStyle = color
					-- The game sizes a new line from its text's font.
					line.height = line.Text.fontSize
					-- Blizzard's AddObjective adds the new line's height to the block's.
					self.height = self.height + line:GetHeight()
					self.lines[key] = line
					return line
				end
				function b:GetExistingLine(key)
					return self.lines[key]
				end
				self.liveBlocks[id] = b
			end
			b.used = true
			-- Each layout pass starts the block's height over, as the game's does.
			b.height = 0
			return b
		end
		function f:GetExistingBlock(id)
			return self.liveBlocks[id]
		end
		function f:IsDirty()
			return false
		end
		function f:LayoutBlock(b)
			self.layoutOrder[#self.layoutOrder + 1] = b.id
			return true
		end
		function f:MarkDirty()
			self.layoutOrder = {}
			for _, b in pairs(self.liveBlocks) do
				b.used = false
				b.lines = {}
			end
			self:LayoutContents()
		end
	end
	-- The template's chain, as the client applies it: a registered XML template reaches the stock one it inherits.
	local inherited = template
	while inherited do
		local entry = templates[inherited]
		if entry then
			inherited = entry.inherits
		else
			local stock = STOCK[inherited]
			if stock then
				stock(f)
			end
			inherited = nil
		end
	end
	return f
end
_G.GetTime = function()
	return T
end
_G.GetServerTime = function()
	return math.floor(1790000000 + T)
end
-- Translation files (Locales/<locale>.lua) ask for the client's language.
_G.GetLocale = function()
	return "enUS"
end
_G.GetRealmName = function()
	return "Test"
end
_G.GetNormalizedRealmName = function()
	return "Test"
end
_G.UnitPosition = function()
	return posX, posY, posZ, posMap
end
_G.UnitOnTaxi = function()
	return onTaxi
end
-- Routing/MeshFloor.lua: outdoors and dry unless a UI check says otherwise.
_G.IsIndoors = function()
	return false
end
_G.IsSwimming = function()
	return false
end
-- A ghost, for the corpse-run state; a UI check sets it directly when it drives dead play.
local ghost = false
_G.UnitIsGhost = function()
	return ghost
end
_G.UnitIsDeadOrGhost = _G.UnitIsGhost
_G.GetPlayerFacing = function()
	return facing
end
_G.C_Navigation = { GetFrame = noop }
_G.GetMinimapShape = noop
-- The corpse's map position while ghost is true; nil is the ordinary living case.
local corpsePosition
_G.C_DeathInfo = {
	GetCorpseMapPosition = function()
		return corpsePosition
	end,
}
_G.GetCVar = function(k)
	return cvars[k]
end
_G.GetCVarBool = function(k)
	return cvars[k] == "1"
end
_G.Minimap = stubframe()
Minimap:SetSize(200, 200)
-- The client's own answer for each quest; a check body may set one.
local insideQuestBlob = {}
_G.C_Minimap = {
	GetViewRadius = function()
		return 200
	end,
	IsInsideQuestBlob = function(questID)
		return insideQuestBlob[questID] == true
	end,
}
_G.UnitName = function()
	return "Me"
end
_G.Ambiguate = function(s)
	return (s:gsub("%-.*", ""))
end
_G.IsInGuild = function()
	return true
end
_G.IsInGroup = function()
	return false
end
_G.IsInRaid = function()
	return false
end
_G.IsInInstance = function()
	return false
end
local function color(r, g, b)
	return {
		r = r,
		g = g,
		b = b,
		GetRGB = function()
			return r, g, b
		end,
		GetRGBA = function()
			return r, g, b, 1
		end,
		WrapTextInColorCode = function(_, s)
			return s
		end,
	}
end
_G.OBJECTIVE_TRACKER_COLOR = {
	Normal = color(0.8, 0.8, 0.8),
	NormalHighlight = color(1, 1, 1),
	Header = color(1, 0.82, 0),
}
_G.QUEST_DASH = "- "
_G.CreateColor = color
_G.NORMAL_FONT_COLOR = color(1, 0.82, 0)
_G.ORANGE_FONT_COLOR = color(1, 0.5, 0)
_G.AM_PIN_SCALE_STYLE_WITH_TERRAIN = 3
_G.GRAY_FONT_COLOR = _G.NORMAL_FONT_COLOR
_G.YELLOW_FONT_COLOR = color(1, 1, 0)
_G.UIErrorsFrame = { AddMessage = noop }
_G.BreakUpLargeNumbers = tostring
_G.RED_FONT_COLOR = color(1, 0.125, 0.125)
_G.HIGHLIGHT_FONT_COLOR = color(1, 1, 1)
_G.ChatTypeInfo = { RAID_WARNING = {} }
_G.RaidWarningUtil = { AddMessage = noop }
_G.PlaySound = noop
_G.PlaySoundFile = noop
-- A character with a hearthstone and no recorded bind point: no teleport edges, as after a fresh install.
_G.GetBindLocation = function()
	return "Auberdine"
end
_G.C_SpellBook = {
	IsSpellKnown = function()
		return false
	end,
}
_G.C_Item = {
	GetItemCount = function(id)
		return id == 6948 and 1 or 0
	end,
	GetItemCooldown = function()
		return 0, 0, 1
	end,
}
_G.FlashClientIcon = noop
_G.SOUNDKIT = {}
_G.UNKNOWN = "Unknown"
_G.geterrorhandler = function()
	return function(e)
		errors[#errors + 1] = e
		print("ERROR", e)
	end
end
_G.GetUnitSpeed = function()
	return 0, 7, 7, 4.7
end
_G.IsShiftKeyDown = function()
	return shiftDown
end
_G.IsControlKeyDown = function()
	return false
end
_G.IsAltKeyDown = function()
	return false
end
-- Any modifier, for the map pin's Ends menu; separate from shift so a caller can tell the two apart.
local modifierDown = false
_G.IsModifierKeyDown = function()
	return modifierDown
end
_G.GetMouseFoci = function()
	return mouseFoci
end
_G.GetQuestUiMapID = function()
	return 0
end
_G.C_QuestLog = {
	GetNumQuestLogEntries = function()
		return 0, 0
	end,
	GetNumQuestWatches = function()
		return 0
	end,
	GetInfo = noop,
	GetLogIndexForQuestID = noop,
	GetQuestIDForQuestWatchIndex = noop,
	GetDistanceSqToQuest = noop,
	GetMapForQuestPOIs = noop,
	GetQuestsOnMap = function()
		return {}
	end,
	GetQuestObjectives = function()
		return {}
	end,
	GetNextWaypoint = noop,
	GetNextWaypointForMap = noop,
	GetNextWaypointText = noop,
	GetTitleForQuestID = noop,
	RemoveQuestWatch = noop,
	IsPushableQuest = function()
		return false
	end,
	IsQuestDisabledForSession = function()
		return false
	end,
	ReadyForTurnIn = function()
		return false
	end,
	IsFailed = function()
		return false
	end,
	IsComplete = function()
		return false
	end,
}
_G.MapCanvasMixin = { MouseAction = { Up = 1, Down = 2, Click = 3 } }
_G.POIButtonUtil = { Style = { Waypoint = 1 } }
_G.GetTaxiMapID = function()
	return nil
end
_G.C_Texture = {
	GetAtlasInfo = function()
		return { width = 36, height = 44 }
	end,
}
-- The classic flight-master list: empty here, so a scan at a flight master learns nothing (ScanFlightMaster).
_G.NumTaxiNodes = function()
	return 0
end
_G.TaxiNodeGetType = function()
	return "NONE"
end
_G.TaxiNodeName = function()
	return ""
end
_G.C_TaxiMap = {
	ShouldMapShowTaxiNodes = function()
		return false
	end,
	GetTaxiNodesForMap = function(id)
		return {}
	end,
	GetAllTaxiNodes = function()
		return {}
	end,
}
local function fireEvent(event, ...)
	for _, f in ipairs(frames) do
		if
			f.events
			and f.events[event]
			and (not f.units or not f.units[event] or f.units[event] == (...))
			and f.scripts.OnEvent
		then
			f.scripts.OnEvent(f, event, ...)
		end
	end
end
