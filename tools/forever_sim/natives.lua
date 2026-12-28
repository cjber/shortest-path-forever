-- Functions the client implements natively that Blizzard's Lua relies on from the first file it loads: mixins,
-- secure call helpers, secret helpers, curves, and the generic script objects documented APIs hand back.
local Secret = require("veil")

local M = {}

function M.build(sim)
	local G, Taint = sim.G, sim.taint
	local next_ = next

	local function mixin(object, ...)
		for i = 1, select("#", ...) do
			local m = select(i, ...)
			if type(m) == "table" then
				for k, v in next_, m do
					object[k] = v
				end
			end
		end
		return object
	end
	sim.impl.Mixin = mixin
	sim.impl.CreateFromMixins = function(...)
		return mixin({}, ...)
	end
	G.Mixin = mixin
	G.CreateFromMixins = sim.impl.CreateFromMixins
	G.GetCurrentEnvironment = function()
		return sim.env
	end
	G.SwapToGlobalEnvironment = function() end
	G.RegisterStaticConstants = function() end
	sim.impl.securecallmethod = function(object, method, ...)
		local f = rawget(object, method)
		if f == nil then
			local mt = getmetatable(object)
			local index = type(mt) == "table" and mt.__index
			f = type(index) == "table" and index[method] or nil
		end
		if type(f) ~= "function" then
			return
		end
		return Taint.securecall(f, object, ...)
	end
	local function deepcopy(v, seen)
		if type(v) ~= "table" then
			return v
		end
		seen = seen or {}
		if seen[v] then
			return seen[v]
		end
		local out = {}
		seen[v] = out
		for k, x in next_, v do
			out[deepcopy(k, seen)] = deepcopy(x, seen)
		end
		return out
	end
	sim.impl.securecopy = function(v)
		return deepcopy(v)
	end
	sim.impl.hasanysecretvalues = function(...)
		for i = 1, select("#", ...) do
			if Secret.is((select(i, ...))) then
				return true
			end
		end
		return false
	end
	sim.impl.secretunwrap = function(...)
		local out = { ... }
		for i = 1, select("#", ...) do
			out[i] = Secret.unwrap(out[i])
		end
		return unpack(out, 1, (select("#", ...)))
	end
	sim.impl.dropsecretaccess = function()
		if not Taint.current then
			Taint.set("*** dropsecretaccess ***")
		end
	end
	sim.impl.settablesecurity = function() end
	sim.impl.GetCallstackHeight = function()
		local level = 1
		while debug.getinfo(level + 1, "l") do
			level = level + 1
		end
		return level
	end
	sim.impl.GetSourceLocation = function()
		return nil
	end
	sim.impl.GetCurrentEventID = function()
		return sim.currentEventID or 0
	end
	sim.impl.GetEventTime = function()
		return 0, 0, 0
	end
	-- RegisterEventCallback: a frameless event listener.
	local callbackFrames = {}
	sim.impl.RegisterEventCallback = function(event, callback)
		local f = callbackFrames[callback]
		if not f then
			f = sim.templates.createFrame("Frame")
			callbackFrames[callback] = f
			f:SetScript("OnEvent", function(_, ...)
				callback(...)
			end)
		end
		f:RegisterEvent(event)
		return true
	end
	sim.impl.RegisterUnitEventCallback = function(event, callback)
		sim.impl.RegisterEventCallback(event, callback)
		return true
	end
	sim.impl.UnregisterEventCallback = function(event, callback)
		local f = callbackFrames[callback]
		if f then
			f:UnregisterEvent(event)
		end
	end
	sim.impl.UnregisterUnitEventCallback = sim.impl.UnregisterEventCallback
	sim.impl.CreateFrameWithOptions = function(options)
		options = options or {}
		return sim.templates.createFrame(
			options.frameType or "Frame",
			options.name,
			options.parent,
			options.template,
			options.id
		)
	end

	-- The widget metatables (GetFrameMetatable and friends), for code that calls the native method directly.
	for _, kind in ipairs({ "Frame", "Button", "EditBox", "FontString", "Texture", "CheckButton", "StatusBar" }) do
		G["Get" .. kind .. "Metatable"] = function()
			return sim.widgets.metas[kind]
		end
	end
	sim.impl["C_EventUtils.IsEventValid"] = function(event)
		return sim.knownEvent(event) and true or false
	end
	-- import(".Module") is local to the addon. import("Addon.Module") names the exporting addon.
	sim.modules = {}
	G.import = function(name)
		local source = debug.getinfo(2, "S").source
		local folder, dir = source:match("^@([^/]+)/(.*/)[^/]*$")
		folder = folder or source:match("^@([^/]+)/")
		local owner, module = name:match("^([^.]+)%.(.+)$")
		if owner then
			folder, dir = owner, nil
		else
			module = name:gsub("^%.", "")
		end
		local loaded = sim.modules[folder or ""] or {}
		local value = loaded[module]
		if value == nil and dir and dir ~= "" then
			value = loaded[dir:gsub("/", ".") .. module]
		end
		if value == nil then
			error(string.format("import(): module '%s' not found in %s", name, folder or ""), 2)
		end
		return value
	end

	-- Chat's slash command tables (native in the client) and gamepad cursor natives.
	G.SlashCmdList = G.SlashCmdList or {}
	G.hash_SlashCmdList = G.hash_SlashCmdList or {}
	G.hash_ChatTypeInfoList = G.hash_ChatTypeInfoList or {}
	G.CanAutoSetGamePadCursorControl = function()
		return false
	end
	G.SetGamePadCursorControl = function() end
	G.IsGamePadCursorControlEnabled = function()
		return false
	end
	G.IsGamePadFreelookEnabled = function()
		return false
	end
	G.SetGamePadFreeLook = function() end
	G.GetChannelList = function() end
	-- Kiosk (event demo) mode: off. A native table the UI checks everywhere.
	G.Kiosk = G.Kiosk
		or setmetatable({}, {
			__index = function()
				return function()
					return false
				end
			end,
		})
	-- Legacy action-bar natives the gamepad action bars' OnLoad reads; the sim has no spells or actions.
	for _, entry in ipairs({
		{
			"GetActionInfo",
			function()
				return nil
			end,
		},
		{
			"GetActionTexture",
			function()
				return nil
			end,
		},
		{
			"GetActionText",
			function()
				return nil
			end,
		},
		{
			"GetActionCooldown",
			function()
				return 0, 0
			end,
		},
		{
			"GetActionCharges",
			function()
				return 0, 0
			end,
		},
		{
			"GetActionCount",
			function()
				return 0
			end,
		},
		{
			"IsActionInRange",
			function()
				return 1
			end,
		},
		{
			"IsUsableAction",
			function()
				return 1
			end,
		},
		{
			"HasAction",
			function()
				return false
			end,
		},
		{
			"ActionHasRange",
			function()
				return false
			end,
		},
		{
			"GetActionBarPage",
			function()
				return 1
			end,
		},
		{
			"GetBonusBarOffset",
			function()
				return 0
			end,
		},
		{
			"GetNumActionBars",
			function()
				return 1
			end,
		},
		{
			"GetActionLossOfControlCooldown",
			function()
				return 0, 0
			end,
		},
		{
			"GetPetActionInfo",
			function()
				return nil
			end,
		},
		{
			"GetPetActionCooldown",
			function()
				return 0, 0, 0
			end,
		},
		{
			"GetPetActionSlotUsable",
			function()
				return false
			end,
		},
		{
			"GetNumPetActionSlots",
			function()
				return 0
			end,
		},
		{
			"HasPetUI",
			function()
				return false, false
			end,
		},
		{
			"GetPetActionsEnabled",
			function()
				return false
			end,
		},
		{
			"GetFlyoutInfo",
			function()
				return nil
			end,
		},
		{
			"GetFlyoutSlotInfo",
			function()
				return nil
			end,
		},
		{
			"GetNumFlyouts",
			function()
				return 0
			end,
		},
		{
			"GetNumBindings",
			function()
				return 0
			end,
		},
		{
			"IsModifiedClick",
			function()
				return false
			end,
		},
		{
			"GetMerchantNumItems",
			function()
				return 0
			end,
		},
		-- The buyback half of the merchant: no item was sold, so the tab has none. MerchantFrame_UpdateBuybackInfo
		-- reads both even then, and MerchantFrame_UpdateMerchantInfo calls GetBuybackItemInfo(0) for its "sell" slot.
		{
			"GetNumBuybackItems",
			function()
				return 0
			end,
		},
		{
			"GetBuybackItemInfo",
			function()
				return nil
			end,
		},
		{
			"GetBuybackItemLink",
			function()
				return nil
			end,
		},
		{
			"GetNumSpecializations",
			function()
				return 0
			end,
		},
		{
			"GetTrainerServiceStepIndex",
			function()
				return 0
			end,
		},
		{
			"InRepairMode",
			function()
				return false
			end,
		},
		{
			"GetPlayerTradeMoney",
			function()
				return 0
			end,
		},
		{
			"GetTargetTradeMoney",
			function()
				return 0
			end,
		},
		{
			"GetNumQuestLogEntries",
			function()
				return 0
			end,
		},
		{
			"CanAffordMerchantItem",
			function()
				return true
			end,
		},
		-- The merchant's repair buttons: the sim's player needs no repair, so no repair cost and no repair all.
		{
			"GetRepairAllCost",
			function()
				return 0, false
			end,
		},
		{
			"CanMerchantRepair",
			function()
				return false
			end,
		},
		{
			"CanGuildBankRepair",
			function()
				return false
			end,
		},
		{
			"RepairAllItems",
			function() end,
		},
		{
			"GetMerchantFilter",
			function()
				return nil
			end,
		},
		-- The merchant's item filter: the sim's merchant carries no items, so the filter is whatever and resets to all.
		{
			"SetMerchantFilter",
			function() end,
		},
		{
			"ResetSetMerchantFilter",
			function() end,
		},
		{
			"CloseMerchant",
			function() end,
		},
		{
			"GetNumTrainerServices",
			function()
				return 0
			end,
		},
		{
			"GetTrainerServiceInfo",
			function()
				return nil
			end,
		},
		{
			"GetTrainerServiceCost",
			function()
				return nil
			end,
		},
		{
			"GetTrainerServiceSkillReq",
			function()
				return nil
			end,
		},
		{
			"GetTrainerServiceDescription",
			function()
				return nil
			end,
		},
		{
			"GetTrainerServiceTypeFilter",
			function()
				return false
			end,
		},
		{
			"GetTrainerServiceNumAbilityReq",
			function()
				return 0
			end,
		},
		{
			"GetTrainerServiceAbilityReq",
			function()
				return nil
			end,
		},
		{
			"SetTrainerServiceTypeFilter",
			function() end,
		},
		{
			"ExpandTrainerSkillLine",
			function() end,
		},
		{
			"GetTrainerTradeskillRankValues",
			function()
				return 0, 0, 0
			end,
		},
		{
			"IsTradeskillTrainer",
			function()
				return false
			end,
		},
		{
			"GetTrainerSkillLineFilter",
			function()
				return false
			end,
		},
		{
			"SetTrainerSkillLineFilter",
			function() end,
		},
		{
			"GetTrainerServiceIcon",
			function()
				return nil
			end,
		},
		{
			"CloseTrainer",
			function() end,
		},
		{
			"BuyTrainerService",
			function() end,
		},
		{
			"ActionBarController_UpdateAllSpellHighlights",
			function() end,
		},
		{
			"SecureButton_GetEffectiveButton",
			function()
				return "LeftButton"
			end,
		},
		{
			"SecureButton_GetModifiedUnit",
			function()
				return nil
			end,
		},
		{
			"SecureButton_GetModifierPrefix",
			function()
				return nil
			end,
		},
		{
			"SecureButton_GetButtonSuffix",
			function()
				return nil
			end,
		},
		{
			"SecureButton_GetAttribute",
			function()
				return nil
			end,
		},
		{
			"SecureButton_GetModifiedAttribute",
			function()
				return nil
			end,
		},
		{
			"SecureButton_GetUnit",
			function()
				return nil
			end,
		},
		{
			"SecureButton_GetAction",
			function()
				return nil
			end,
		},
		{
			"SecureButton_GetSpell",
			function()
				return nil
			end,
		},
		{
			"SecureButton_GetItem",
			function()
				return nil
			end,
		},
		{
			"SecureButton_GetTarget",
			function()
				return nil
			end,
		},
		{
			"SecureButton_GetMacro",
			function()
				return nil
			end,
		},
		{
			"SecureCmdOptionParse",
			function(options)
				-- Unconditional macro options need no world state. Conditional clauses remain unmodelled.
				if not options:find("[", 1, true) then
					return options:match("^%s*(.-)%s*$")
				end
				return nil
			end,
		},
		{
			"StoreFrame_IsShown",
			function()
				return false
			end,
		},
		{
			"GetGuildLogoInfo",
			function()
				return nil
			end,
		},
		{
			"GetGuildLogoTexture",
			function()
				return nil
			end,
		},
		{
			"GetGuildInfo",
			function()
				return nil
			end,
		},
		{
			"GetGuildRosterMOTD",
			function()
				return nil
			end,
		},
		{
			"GetGuildRosterInfo",
			function()
				return nil
			end,
		},
		{
			"HasCompletedAnyAchievement",
			function()
				return false
			end,
		},
		{
			"HasCompletedAnyAchievementForAccount",
			function()
				return false
			end,
		},
		{
			"IsAchievementEligible",
			function()
				return false
			end,
		},
		{
			"GetNumGuildMembers",
			function()
				return 0
			end,
		},
		{
			"GetGuildRosterShowOffline",
			function()
				return false
			end,
		},
		{
			"IsCommunitiesUIDisabledByTrialAccount",
			function()
				return false
			end,
		},
	}) do
		if G[entry[1]] == nil then
			G[entry[1]] = entry[2]
		end
	end
	G.LE_UNIT_STAT_STRENGTH, G.LE_UNIT_STAT_AGILITY, G.LE_UNIT_STAT_STAMINA = 1, 2, 3
	G.LE_UNIT_STAT_INTELLECT, G.LE_UNIT_STAT_SPIRIT = 4, 5
	G.addframetext = function() end
	-- FrameXML's movie frames are not booted; Blizzard_Gamepad's cinematic setup assigns handler methods to them.
	G.MovieFrame = G.MovieFrame or {}
	G.CinematicFrame = G.CinematicFrame or {}
	-- Unit frames are not booted; the character panel's OnHide clears a flag on these bars.
	G.PlayerFrameHealthBar = G.PlayerFrameHealthBar or {}
	G.PlayerFrameManaBar = G.PlayerFrameManaBar or {}
	G.PlayerFrameAlternatePowerBar = G.PlayerFrameAlternatePowerBar or {}
	G.PetFrameHealthBar = G.PetFrameHealthBar or {}
	G.PetFrameManaBar = G.PetFrameManaBar or {}
	G.PlayerFrame_GetHealthBar = function()
		return G.PlayerFrameHealthBar
	end
	G.PlayerFrame_GetManaBar = function()
		return G.PlayerFrameManaBar
	end
	G.PlayerFrame_GetAlternatePowerBar = function()
		return G.PlayerFrameAlternatePowerBar
	end
	-- FunctionUtil's next-frame helper: callbacks run after the current frame, as C_Timer.After(0) does.
	G.RunNextFrame = function(callback)
		sim.impl["C_Timer.After"](0, callback)
	end
	G.RunOnNextFrame = G.RunNextFrame
	-- Empty quest fixtures still use the native quest-map refresh and sorting entry points.
	G.SortQuestSortTypes = function() end
	G.SortQuests = function() end
	G.QuestMapUpdateAllQuests = function()
		return 0
	end
	G.QuestPOIUpdateIcons = function() end
	-- The quest log's header collapse/expand, which the quest map calls while it refreshes its filters.
	G.ExpandQuestHeader = function() end
	G.CollapseQuestHeader = function() end
	-- The FrameXML-era quest-log natives the client implements in C: Blizzard's tracker and quest map read them, and
	-- the documentation does not list them. A scenario answers through sim.impl when it has objectives to show.
	local function questNative(name, default)
		G[name] = function(...)
			local f = sim.impl[name]
			if f then
				return f(...)
			end
			return default
		end
	end
	-- QuestInfo's legacy reward reads and QuestUtil's sharing action, confirmed by the client probe.
	questNative("GetNumQuestLogRewards", 0)
	questNative("GetNumQuestLogChoices", 0)
	questNative("GetQuestLogRewardInfo", nil)
	questNative("GetQuestLogChoiceInfo", nil)
	questNative("GetQuestLogRewardMoney", 0)
	questNative("GetQuestLogRewardXP", 0)
	questNative("GetQuestLogChoiceInfoLootType", 0)
	questNative("QuestLogPushQuest", nil)
	questNative("GetQuestLogRewardSkillPoints", nil)
	questNative("GetQuestLogRewardArtifactXP", 0)
	questNative("GetQuestLogRewardHonor", 0)
	questNative("GetQuestLogRewardTitle", nil)
	questNative("GetQuestLogItemLink", nil)
	questNative("GetNumQuestLeaderBoards", 0)
	questNative("GetQuestLogLeaderBoard", nil)
	questNative("GetQuestLogCompletionText", nil)
	questNative("GetQuestLink", nil)
	-- Whether the client holds data for the quest, which the quest map asks before it pins or draws a quest. Present
	-- in the committed client probe; a scenario with quests answers through sim.impl, and the default is no data.
	questNative("HaveQuestData", false)
	questNative("IsCurrentQuestFailed", false)
	questNative("IsQuestSequenced", false)
	-- The quest's special item, if any. Blizzard's tracker asks before it makes the item button; no item means none.
	questNative("GetQuestLogSpecialItemInfo", nil)
	-- The item button's cooldown and range checks; the client answers no cooldown and out of range.
	questNative("GetQuestLogSpecialItemCooldown", nil)
	questNative("IsQuestLogSpecialItemInRange", 0)
	-- Legacy task/objective C natives, also present in the committed client probe.
	G.GetTasksTable = function(...)
		local tasks = sim.impl.GetTasksTable
		if tasks then
			return tasks(...)
		end
		return {}
	end
	questNative("GetTaskInfo", nil)
	questNative("GetQuestObjectiveInfo", nil)
	questNative("GetQuestProgressBarPercent", 0)
	-- Achievement UI reads these legacy C natives while its Lua file initializes.
	for _, name in ipairs({ "GetGuildCategoryList", "GetStatisticsCategoryList" }) do
		G[name] = function(...)
			local categories = sim.impl[name]
			if categories then
				return categories(...)
			end
			return {}
		end
	end
	-- Legacy Challenges search state and results belong to explicit fixture callbacks; the default has no results.
	G.SetAchievementSearchString = function(text)
		local search = sim.impl.SetAchievementSearchString
		if search then
			search(text)
		end
	end
	questNative("GetPreviousAchievement", nil)
	questNative("GetNextAchievement", nil)
	questNative("GetAchievementGuildRep", nil)
	G.SetFocusedAchievement = function(id)
		local focus = sim.impl.SetFocusedAchievement
		if focus then
			focus(id)
		end
	end
	questNative("GetNumFilteredAchievements", 0)
	questNative("GetFilteredAchievementID", nil)
	-- Auto quest pop-ups: none.
	questNative("GetNumAutoQuestPopUps", 0)
	-- No scenario: no stages. The tracker compares the count GetInfo returns.
	G.C_Scenario = G.C_Scenario or {}
	G.C_Scenario.GetInfo = function(...)
		local info = sim.impl["C_Scenario.GetInfo"]
		if info then
			return info(...)
		end
		return nil, nil, 0
	end
	G.SpellCanTargetQuest = function()
		return false
	end
	G.SpellIsTargeting = function()
		return false
	end
	-- Undocumented legacy native the client's bag frames read: the sim's player carries no profession bags.
	G.IsInventoryItemProfessionBag = function()
		return false
	end
	G.SpellCanTargetItem = function()
		return false
	end
	-- The SecureActionButtonTemplate click tests both when it targets an item after a spell; the sim targets no item.
	G.SpellCanTargetItemID = function()
		return false
	end
	-- The macro UI's slot counts: the sim holds no macros, so neither tab has one.
	G.GetNumMacros = function()
		return 0, 0
	end
	G.SpellStopTargeting = function() end
	G.debuglocals = function()
		return ""
	end
	G.GetNumBattlefieldFlagPositions = function()
		return 0
	end
	G.GetNumBattlefieldVehicles = function()
		return 0
	end
	G.GetNumDisplayChannels = function()
		return 0
	end
	-- The battleground ids PVP and group-finder code walks: no battleground in the sim.
	G.GetMaxBattlefieldID = function()
		return 0
	end
	-- The tutorial flags: the sim's player has seen no tutorial prompt.
	G.IsTutorialFlagged = function()
		return false
	end
	-- The scenario tracker's world-state timers: no timer is running, so it is called with no ids.
	G.GetWorldElapsedTimers = function() end
	-- The trainer's service list: no service, so a click on one teaches nothing.
	G.SelectTrainerService = function() end

	-- Functions from Blizzard addons the sim does not boot (sim.SKIP_DEPS) that booted UI calls while loading;
	-- each is recorded in sim.gaps when called.
	for _, name in ipairs({
		"PaperDollItemSlotButton_OnLoad",
		"PaperDollItemSlotButton_Update",
		"PaperDollItemSlotButton_SetAutoEquipSlotIDs",
		"PaperDollItemSlotButton_OnShow",
		"PaperDollItemSlotButton_OnHide",
		"PaperDollItemSlotButton_OnEvent",
		"PaperDollItemSlotButton_OnEnter",
		"PaperDollItemSlotButton_OnClick",
		"MicroButtonPulseStop",
		"MultiActionBar_ShowAllGrids",
		"MultiActionBar_HideAllGrids",
		"UpdateMicroButtons",
		"MainMenuMicroButton_HideAlert",
		"MainMenuMicroButton_ShowAlert",
		"MicroButtonPulse",
	}) do
		if G[name] == nil then
			G[name] = function()
				sim.gaps["shim " .. name] = true
			end
		end
	end

	-- The client's extensions to math, string and table (documented; implemented here).
	local I = sim.impl
	local function round(x)
		if x < 0 then
			return math.ceil(x - 0.5)
		end
		return math.floor(x + 0.5)
	end
	-- ColorUtilDocumentation: text markup uses opaque ARGB, independent of ColorMixin alpha.
	I["C_ColorUtil.GenerateTextColorCode"] = function(color)
		return string.format("ff%02x%02x%02x", round(color.r * 255), round(color.g * 255), round(color.b * 255))
	end
	I["C_ColorUtil.WrapTextInColorCode"] = function(text, code)
		return "|c" .. code .. text .. "|r"
	end
	I["C_ColorUtil.WrapTextInColor"] = function(text, color)
		return I["C_ColorUtil.WrapTextInColorCode"](text, I["C_ColorUtil.GenerateTextColorCode"](color))
	end
	local function clamp(v, lo, hi)
		return math.min(math.max(v, lo), hi)
	end
	local mathExt = {
		round = round,
		clamp = clamp,
		saturate = function(v)
			return clamp(v, 0, 1)
		end,
		isnan = function(v)
			return v ~= v
		end,
		isinf = function(v)
			return v == math.huge or v == -math.huge
		end,
		isfinite = function(v)
			return v == v and v ~= math.huge and v ~= -math.huge
		end,
		lerp = function(a, b, t)
			return a + (b - a) * t
		end,
		normalize = function(v, lo, hi)
			if hi == lo then
				return 0
			end
			return (v - lo) / (hi - lo)
		end,
		remap = function(v, a, b, c, d)
			if b == a then
				return c
			end
			return c + (v - a) / (b - a) * (d - c)
		end,
		sign = function(v)
			return v > 0 and 1 or (v < 0 and -1 or 0)
		end,
		wrap = function(v, lo, hi)
			if hi == lo then
				return lo
			end
			return lo + (v - lo) % (hi - lo)
		end,
	}
	for k, f in pairs(mathExt) do
		I["math." .. k] = Secret.lift(f)
		G.math[k] = I["math." .. k]
	end
	local function trimSet(chars)
		return chars and ("[" .. chars:gsub("[%^%]%-%%]", "%%%0") .. "]") or "%s"
	end
	local stringExt = {
		ltrim = function(s, chars)
			return (s:gsub("^" .. trimSet(chars) .. "+", ""))
		end,
		rtrim = function(s, chars)
			return (s:gsub(trimSet(chars) .. "+$", ""))
		end,
		trim = function(s, chars)
			local set = trimSet(chars)
			return (s:gsub("^" .. set .. "+", ""):gsub(set .. "+$", ""))
		end,
		contains = function(s, sub)
			return s:find(sub, 1, true) ~= nil
		end,
		startswith = function(s, prefix)
			return s:sub(1, #prefix) == prefix
		end,
		endswith = function(s, suffix)
			return suffix == "" or s:sub(-#suffix) == suffix
		end,
	}
	for k, f in pairs(stringExt) do
		I["string." .. k] = Secret.lift(f)
		G.string[k] = I["string." .. k]
	end
	local tableExt = {
		contains = function(t, v)
			for _, x in next_, t do
				if x == v then
					return true
				end
			end
			return false
		end,
		count = function(t)
			local n = 0
			for _ in next_, t do
				n = n + 1
			end
			return n
		end,
		create = function()
			return {}
		end,
		indexof = function(t, v)
			for i, x in ipairs(t) do
				if x == v then
					return i
				end
			end
		end,
		freeze = function(t)
			return t
		end,
		isfrozen = function()
			return false
		end,
		keys = function(t)
			local out = {}
			for k in next_, t do
				out[#out + 1] = k
			end
			return out
		end,
		values = function(t)
			local out = {}
			for _, v in next_, t do
				out[#out + 1] = v
			end
			return out
		end,
		isempty = function(t)
			return next_(t) == nil
		end,
		getcountinfo = function(t)
			local n, ints, maxInt = 0, 0, 0
			for k in next_, t do
				n = n + 1
				if type(k) == "number" and k > 0 and k % 1 == 0 then
					ints = ints + 1
					maxInt = math.max(maxInt, k)
				end
			end
			return n, ints, maxInt
		end,
		removeunordered = function(t, i)
			local n = #t
			i = i or n
			if i < 1 or i > n then
				return nil
			end
			local v = t[i]
			t[i] = t[n]
			t[n] = nil
			return v
		end,
		removevalue = function(t, v)
			local removed = 0
			for i = #t, 1, -1 do
				if t[i] == v then
					table.remove(t, i)
					removed = removed + 1
				end
			end
			return removed
		end,
	}
	for k, f in pairs(tableExt) do
		I["table." .. k] = f
		G.table[k] = f
	end

	-- Curves (C_CurveUtil): piecewise linear, enough for Blizzard's percentage curves.
	local curveMethods = {}
	curveMethods.__index = curveMethods
	function curveMethods:AddPoint(x, y)
		table.insert(self.points, { x, y })
		table.sort(self.points, function(a, b)
			return a[1] < b[1]
		end)
	end
	function curveMethods:ClearPoints()
		self.points = {}
	end
	function curveMethods:SetType(t)
		self.type = t
	end
	function curveMethods:GetType()
		return self.type or 0
	end
	function curveMethods:GetPointCount()
		return #self.points
	end
	function curveMethods:GetPoint(i)
		local p = self.points[i]
		if p then
			return p[1], p[2]
		end
	end
	function curveMethods:Copy()
		local c = setmetatable({ points = {}, type = self.type }, curveMethods)
		for _, p in ipairs(self.points) do
			c.points[#c.points + 1] = { p[1], p[2] }
		end
		return c
	end
	function curveMethods:Evaluate(x)
		local secret = Secret.is(x)
		x = Secret.unwrap(x)
		local pts = self.points
		local y = 0
		if #pts == 1 then
			y = pts[1][2]
		elseif #pts > 1 then
			if x <= pts[1][1] then
				y = pts[1][2]
			elseif x >= pts[#pts][1] then
				y = pts[#pts][2]
			else
				for i = 2, #pts do
					local a, b = pts[i - 1], pts[i]
					if x <= b[1] then
						y = a[2] + (b[2] - a[2]) * (x - a[1]) / (b[1] - a[1])
						break
					end
				end
			end
		end
		return secret and Secret.wrap(y) or y
	end
	function curveMethods:GetPoints()
		return self.points
	end
	sim.impl["C_CurveUtil.CreateCurve"] = function()
		return setmetatable({ points = {} }, curveMethods)
	end
	sim.impl["C_CurveUtil.CreateColorCurve"] = function()
		return setmetatable({ points = {} }, curveMethods)
	end
end

return M
