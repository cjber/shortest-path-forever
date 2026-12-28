-- Generates the client's C_* namespaces, global API functions, Enum and Constants from
-- Blizzard_APIDocumentationGenerated, so every stub has the client's name, arguments, return shape and flags.
--
-- A stub answers from the scenario's implementation (sim.impl["C_Map.GetBestMapForUnit"] or sim.impl.UnitName),
-- else with the documented type's zero value. On top of either it applies the documentation's rules:
--   * secret arguments (NotAllowed, or AllowedWhenUntainted from tainted code) raise the client's error;
--   * SecretReturns, and the SecretWhen* predicates while their restriction is active, return secrets;
--   * protected functions called from tainted code are forbidden (ADDON_ACTION_FORBIDDEN);
--   * from tainted code, a missing non-nilable argument raises the client's usage error.
local Secret = require("veil")
local Docs = require("docs")

local M = {}

local NUMBER_TYPES = {
	number = true,
	luaIndex = true,
	uiUnit = true,
	size = true,
	time_t = true,
	BigUInteger = true,
	BigInteger = true,
	normalizedValue = true,
	fileID = true,
	SingleColorValue = true,
	WOWMONEY = true,
	uiMapID = true,
	DurationSeconds = true,
}
local STRING_TYPES = {
	string = true,
	cstring = true,
	WOWGUID = true,
	UnitToken = true,
	ClubId = true,
	textureAtlas = true,
	kstringClubMessage = true,
	mouseButton = true,
	FramePoint = true,
	CScriptObject = false,
}
M.NUMBER_TYPES = NUMBER_TYPES

-- Which restriction each SecretWhen* predicate follows. `unit` means: only for units other than the player.
local PREDICATES = {
	SecretWhenInCombat = { "combat" },
	SecretWhenUnitIdentityRestricted = { "unitRestricted", unit = true },
	SecretWhenUnitNameIdentityRestricted = { "unitRestricted", unit = true },
	SecretWhenUnitStatsRestricted = { "unitRestricted", unit = true },
	SecretWhenUnitAuraRestricted = { "unitRestricted", unit = true },
	SecretWhenUnitSpellCastRestricted = { "unitRestricted", unit = true },
	SecretWhenUnitPowerRestricted = { "unitRestricted", unit = true },
	SecretWhenUnitPowerMaxRestricted = { "unitRestricted", unit = true },
	SecretWhenUnitHealthMaxRestricted = { "unitRestricted", unit = true },
	SecretWhenUnitThreatStateRestricted = { "unitRestricted", unit = true },
	SecretWhenUnitThreatValuesRestricted = { "unitRestricted", unit = true },
	SecretWhenUnitPossessionRestricted = { "unitRestricted", unit = true },
	SecretWhenUnitComparisonRestricted = { "unitRestricted", unit = true },
	SecretWhenCooldownsRestricted = { "combat" },
	SecretWhenAurasRestricted = { "combat" },
	SecretWhenLossOfControlRestricted = { "always" },
	-- Retail documents it as always secret, the player's own included.
	SecretWhenLossOfControlInfoRestricted = { "combat", unit = true, retail = { "always" } },
	SecretWhenTotemSlotSecret = { "combat" },
	SecretWhenEncounterEvent = { "encounter" },
	SecretInChatMessagingLockdown = { "chatLockdown" },
	SecretOnRestrictedMaps = { "restrictedMap" },
	SecretInActivePvPMatch = { "pvp" },
}
M.PREDICATES = PREDICATES

function M.build(sim)
	local G, Taint, docs = sim.G, sim.taint, sim.docs
	local A = { functions = {}, byName = {} }
	sim.api = A
	sim.impl = sim.impl or {}

	-- Enum and Constants. The client defines more enums than it documents; client code reading an undocumented
	-- one gets a table of distinct values (recorded in sim.gaps), addon code gets nil as for any missing global.
	sim.gaps = sim.gaps or {}
	local autoValue = 100000
	local function autoEnum(name)
		return setmetatable({}, {
			__index = function(t, k)
				if Taint.current then
					return nil
				end
				autoValue = autoValue + 1
				rawset(t, k, autoValue)
				sim.gaps["Enum." .. name .. "." .. tostring(k)] = true
				return autoValue
			end,
		})
	end
	G.Enum = setmetatable(G.Enum or {}, {
		__index = function(t, k)
			if Taint.current or type(k) ~= "string" then
				return nil
			end
			local e = autoEnum(k)
			rawset(t, k, e)
			sim.gaps["Enum." .. k] = true
			return e
		end,
	})
	for name, e in pairs(docs.enums) do
		local t = {}
		for _, f in ipairs(e.Fields or {}) do
			t[f.Name] = f.EnumValue
		end
		G.Enum[name] = t
		local meta = { MinValue = e.MinValue, MaxValue = e.MaxValue, NumValues = e.NumValues }
		G.Enum[name .. "Meta"] = meta
	end
	-- Enums the client defines but the pinned build's Blizzard_APIDocumentationGenerated (1.60.1.70425) does not
	-- enumerate. Enum.GameRule is one, and Blizzard's UI reads it constantly. The values are Ketho/vscode-wow-api's
	-- Annotations/Core/Data/Enum.lua (release 0.22.3, its 12.0.1 annotation set), the only published table naming
	-- these members; this lists the ones the Blizzard UI the client loads reads.
	-- ItemSoundType is also omitted by native docs; values come from the repository annotation pin.
	G.Enum.ItemSoundType = { Pickup = 0, Drop = 1, Use = 2, Close = 3 }
	G.Enum.GameRule = {
		AchievementsPanelDisabled = 40,
		ActionButtonTypeOverlayStrategy = 165,
		ActionbarIconIntroDisabled = 60,
		BagsUIDisabled = 64,
		CharacterPanelDisabled = 37,
		ChatLinkLevelToastsDisabled = 63,
		CustomActionbarOverlayHeightOffset = 33,
		EditModeDisabled = 82,
		EjDungeonsDisabled = 149,
		EjItemSetsDisabled = 151,
		EjJourneysDisabled = 156,
		EjRaidsDisabled = 150,
		EjSuggestedContentDisabled = 148,
		EncounterJournalDisabled = 42,
		ExperienceBarDisabled = 159,
		FrontEndChat = 50,
		GuildsDisabled = 46,
		IngameCalendarDisabled = 75,
		IngameFriendsListDisabled = 79,
		IngameMailNotificationDisabled = 74,
		IngameTrackingDisabled = 76,
		IngameWhoListDisabled = 77,
		InstanceDifficultyBannerDisabled = 83,
		LandingPageFactionID = 35,
		MacrosDisabled = 80,
		MapPlunderstormCircle = 48,
		MaximizeWorldMapDisabled = 67,
		MerchantFilterDisabled = 101,
		MinimapDisabled = 146,
		NameplateCastBarDisabled = 107,
		ObjectiveTrackerDisabled = 104,
		PetBattlesDisabled = 65,
		PlayerCastBarDisabled = 105,
		PlunderstormAreaSelection = 94,
		QuestLogPanelDisabled = 71,
		TargetCastBarDisabled = 106,
		TutorialFrameDisabled = 73,
		UserAddonsDisabled = 29,
		UserScriptsDisabled = 30,
		WorldMapDisabled = 145,
		WorldMapFrameStrata = 100,
		WorldMapHelpPlateDisabled = 70,
		WorldMapTrackingOptionsDisabled = 68,
		WorldMapTrackingPinDisabled = 69,
	}
	-- GetGameRuleAsFrameStrata converts a rule to a frame strata. The only frame-strata rule is WorldMapFrameStrata,
	-- and the world map's own strata is MEDIUM: WorldMapFrame inherits MapCanvasFrameTemplate, declared
	-- frameStrata="MEDIUM" in Blizzard_MapCanvas/Blizzard_MapCanvas.xml:56, and Blizzard_WorldMap.xml:4 inherits it.
	-- A rule that is not a strata converts to the "UNKNOWN" the world map already skips (Blizzard_WorldMap.lua:389).
	sim.impl["C_GameRules.GetGameRuleAsFrameStrata"] = function(gameRule)
		if gameRule == G.Enum.GameRule.WorldMapFrameStrata then
			return "MEDIUM"
		end
		return "UNKNOWN"
	end
	G.Constants = setmetatable(G.Constants or {}, {
		__index = function(t, k)
			if Taint.current or type(k) ~= "string" then
				return nil
			end
			local c = autoEnum(k)
			rawset(t, k, c)
			sim.gaps["Constants." .. k] = true
			return c
		end,
	})
	for name, c in pairs(docs.constants) do
		local t = autoEnum(name)
		for _, v in ipairs(c.Values or {}) do
			if type(v.Value) ~= "table" then
				t[v.Name] = v.Value
			end
		end
		G.Constants[name] = t
	end
	-- Constants the documentation defines as arithmetic over other constants lose that expression when the
	-- documentation file is loaded (its Constants lookup is a forgiving placeholder), so the client's derived
	-- gamepad slot counts are computed here from the values that did survive.
	local gamepad = G.Constants.GamepadActionBarConstants
	if type(gamepad) == "table" then
		local group = gamepad.NUM_SLOTS_PER_GAMEPAD_ACTION_BAR_GROUP
		local groups = gamepad.NUM_GROUPS_PER_GAMEPAD_ACTION_BAR
		if type(group) == "number" and type(groups) == "number" then
			gamepad.NUM_SLOTS_PER_GAMEPAD_ACTION_BAR = group * groups
			if type(gamepad.NUM_PAGEABLE_BARS_IN_GAMEPAD_ACTION_BAR_PAGE_UNIT) == "number" then
				local bars = gamepad.NUM_PAGEABLE_BARS_IN_GAMEPAD_ACTION_BAR_PAGE_UNIT
				local slots = gamepad.NUM_SLOTS_PER_GAMEPAD_ACTION_BAR
				gamepad.NUM_PAGEABLE_SLOTS_PER_GAMEPAD_ACTION_BAR_PAGE_UNIT_STANDARD_PAGE = bars * slots
			end
		end
	end
	-- The client exposes the documented QuestInfoLuaConsts table as Constants.QuestConsts, read by
	-- Blizzard_FrameXMLUtil/Camelot/QuestUtilsOverrides.lua.
	G.Constants.QuestConsts = G.Constants.QuestInfoLuaConsts

	local zero
	local function zeroPlain(ret, depth)
		if ret.Nilable then
			return nil
		end
		local t = ret.Type
		if t == "bool" then
			return false
		elseif NUMBER_TYPES[t] then
			return 0
		elseif STRING_TYPES[t] then
			return ""
		elseif t == "colorRGB" then
			return { r = 0, g = 0, b = 0 }
		elseif t == "colorRGBA" then
			return { r = 0, g = 0, b = 0, a = 0 }
		elseif t == "table" then
			return {}
		elseif docs.enums[t] then
			local e = docs.enums[t]
			return e.Fields and e.Fields[1] and e.Fields[1].EnumValue or 0
		elseif docs.widgets[t .. "API"] then
			return A.scriptObject(t)
		elseif docs.structures[t] and (depth or 0) < 3 then
			local out = {}
			for _, field in ipairs(docs.structures[t].Fields or {}) do
				out[field.Name] = zero(field, (depth or 0) + 1)
			end
			return out
		end
		return nil
	end
	zero = function(ret, depth)
		local v = zeroPlain(ret, depth)
		if ret.Mixin and not ret.Nilable and type(G[ret.Mixin]) == "table" then
			v = type(v) == "table" and v or {}
			G.Mixin(v, G[ret.Mixin])
		end
		return v
	end
	A.zero = zero

	-- A documented script object (LuaDurationObject, NumericFormatter...): its documented methods, setters stored
	-- for their getters, everything else the zero value.
	local objectMetas = {}
	function A.scriptObject(t)
		local meta = objectMetas[t]
		if not meta then
			local methods = {}
			for _, sys in ipairs({ t .. "BaseAPI", t .. "API" }) do
				for _, f in ipairs(docs.widgets[sys] and docs.widgets[sys].Functions or {}) do
					local rest = f.Name:match("^Set(.+)$")
					local getRest = f.Name:match("^Get(.+)$") or f.Name:match("^Is(.+)$")
					methods[f.Name] = function(self, ...)
						if rest then
							self._props[rest] = { n = select("#", ...), ... }
							return
						end
						local stored = getRest and self._props[getRest]
						if stored then
							return unpack(stored, 1, stored.n)
						end
						local out = {}
						for i, r in ipairs(f.Returns or {}) do
							out[i] = zero(r, 3)
						end
						return unpack(out, 1, #(f.Returns or {}))
					end
				end
			end
			meta = { __index = methods }
			objectMetas[t] = meta
		end
		return setmetatable({ _props = {} }, meta)
	end

	local function unitArg(fdoc, args)
		for i, a in ipairs(fdoc.Arguments or {}) do
			if
				a.Name == "unit"
				or a.Name == "unitToken"
				or a.Name == "unitGUID"
				or (a.Type or ""):find("^UnitToken")
			then
				return args[i]
			end
		end
	end

	local function secretNow(fdoc, args)
		if fdoc.SecretReturns then
			return true
		end
		local r = sim.restrictions
		for key, rule in pairs(PREDICATES) do
			if fdoc[key] then
				rule = sim.flavor == "retail" and rule.retail or rule
				local active = rule[1] == "always" or r[rule[1]]
				if rule[1] == "combat" then
					active = sim.inCombat
				elseif rule[1] == "unitRestricted" then
					active = sim.inCombat or r.restrictedMap or r.unitRestricted
				end
				if active then
					if not rule.unit then
						return true
					end
					local unit = Secret.unwrap(unitArg(fdoc, args))
					if unit ~= "player" then
						return true
					end
				end
			end
		end
		return false
	end
	A.secretNow = secretNow

	local function usage(qualified, fdoc)
		local names = {}
		for _, a in ipairs(fdoc.Arguments or {}) do
			names[#names + 1] = a.Nilable and ("[" .. a.Name .. "]") or a.Name
		end
		return string.format("Usage: %s(%s)", qualified, table.concat(names, ", "))
	end

	local protectedNames = {}
	for _, name in ipairs(sim.protectedGlobals or {}) do
		protectedNames[name] = true
	end

	-- The wiki's classes for a restricted function, overridden by observed client behaviour. A name with no applying
	-- class keeps the pre-class combat-only rule; an override applies even where the documentation carries neither
	-- HasRestrictions nor IsProtectedFunction, since the live client refused the call.
	local function restrictedNow(name)
		local classes
		if sim.restrictionClasses then
			classes = sim.restrictionClasses(name)
		elseif sim.docs and sim.docs.restrictionClasses then
			classes = sim.docs.restrictionClasses(name)
		end
		return Docs.applies(classes or { "untagged" }, sim.combatLockdown, sim.hardwareInput)
	end

	local function stub(qualified, fdoc)
		local nargs = #(fdoc.Arguments or {})
		local protected = fdoc.IsProtectedFunction or protectedNames[qualified]
		local restricted = fdoc.HasRestrictions
		local secretArgs = fdoc.SecretArguments
		local returns = fdoc.Returns or {}
		local f = function(...)
			local args = { ... }
			local tainted = Taint.current
			if tainted and sim.work then
				sim.work.count("apiCalls")
			end
			if tainted then
				for i, a in ipairs(fdoc.Arguments or {}) do
					local v = args[i]
					if v == nil and not a.Nilable and a.Default == nil and not (a.Type or ""):match("^LuaValue") then
						error(usage(qualified, fdoc), 2)
					end
					if NUMBER_TYPES[a.Type] and v ~= nil and not Secret.is(v) and tonumber(v) == nil then
						error(usage(qualified, fdoc), 2)
					end
				end
			end
			if secretArgs == "NotAllowed" or (secretArgs == "AllowedWhenUntainted" and tainted) then
				for i = 1, math.max(nargs, (select("#", ...))) do
					local a = fdoc.Arguments and fdoc.Arguments[i] or (fdoc.Arguments and fdoc.Arguments[nargs])
					-- Type-erased value arguments (issecretvalue's) take any value, secrets included.
					local erased = a and ((a.Type or ""):match("^LuaValue") or a.Type == "any")
					if Secret.is(args[i]) and not erased then
						error(
							string.format(
								"bad argument #%d to '%s' (secret values are not allowed%s)",
								i,
								qualified,
								tainted and string.format("; execution tainted by '%s'", tainted) or ""
							),
							2
						)
					end
				end
			end
			-- Read per call so a scenario can add an override after Sim.new.
			local override = (sim.restrictionOverrides or {})[qualified]
			-- HasRestrictions alone is a combat-time restriction; a documented function this client refuses at all
			-- times is in protectedNames instead.
			if
				tainted
				and (not override or not override.applies or override.applies())
				and (protected or ((restricted or override) and restrictedNow(qualified)))
			then
				sim.forbidden(qualified)
				-- What the client still does after refusing the call, where that was recorded live.
				local onRefused = sim.refusedImpl and sim.refusedImpl[qualified]
				if onRefused then
					Taint.callSecure(onRefused, ...)
				end
				return
			end
			local impl = sim.impl[qualified]
			local out
			if impl then
				out = { n = 0 }
				-- SettingsPanel's restricted C opener enters Blizzard's panel callback through an engine-owned
				-- secure boundary. This is deliberately per-native, not a change to securecallfunction or C APIs generally.
				local call = qualified == "C_SettingsUtil.OpenSettingsPanel" and Taint.securecallIsolated
					or Taint.callSecure
				local r = { call(impl, ...) }
				out.n = table.maxn(r)
				for i = 1, out.n do
					out[i] = r[i]
				end
			else
				out = { n = 0 }
				for i, r in ipairs(fdoc.MayReturnNothing and {} or returns) do
					if r.StrideIndex then
						break
					end
					out[i] = zero(r)
					out.n = i
				end
			end
			if secretNow(fdoc, args) then
				for i = 1, out.n do
					local r = returns[i]
					if not (r and r.ConditionalSecret == false) then
						out[i] = Secret.wrap(out[i])
					end
				end
			end
			return unpack(out, 1, out.n)
		end
		A.functions[qualified] = { doc = fdoc, fn = f }
		return f
	end

	for _, system in ipairs(docs.systems) do
		local ns = system.Namespace
		local target = G
		if ns then
			G[ns] = G[ns] or {}
			target = G[ns]
		end
		for _, fdoc in ipairs(system.Functions or {}) do
			local qualified = ns and (ns .. "." .. fdoc.Name) or fdoc.Name
			-- A native the sim already provides answers the stub, which still applies the documented rules.
			local existing = rawget(target, fdoc.Name)
			if type(existing) == "function" and not sim.impl[qualified] then
				sim.impl[qualified] = existing
			end
			target[fdoc.Name] = stub(qualified, fdoc)
			A.byName[qualified] = fdoc
		end
	end

	-- Protected globals the documentation does not list still block tainted callers.
	for name in pairs(protectedNames) do
		if not A.byName[name] then
			G[name] = stub(name, { Name = name, Arguments = {}, Returns = {} })
		end
	end

	-- C_* functions Blizzard's Lua calls that the documentation leaves out (fetch.py lists them): the client has
	-- them, so they exist here and answer nothing unless a scenario implements them. Where the pinned annotations
	-- type one (undocumented_returns.lua), it answers with those returns, like a documented stub.
	local undocumentedReturns = require("undocumented_returns")
	local file = loadfile(sim.dataDir .. "/api-calls.lua")
	local scanned = file and file() or {}
	A.blizzardEvents = {}
	for _, e in ipairs(scanned.events or {}) do
		A.blizzardEvents[e] = true
	end
	for _, qualified in ipairs(scanned.calls or {}) do
		local ns, name = qualified:match("^([^.]+)%.(.+)$")
		G[ns] = G[ns] or {}
		if G[ns][name] == nil and undocumentedReturns[qualified] then
			G[ns][name] = stub(qualified, { Name = name, Arguments = {}, Returns = undocumentedReturns[qualified] })
			A.undocumented = (A.undocumented or 0) + 1
		elseif G[ns][name] == nil then
			local q = qualified
			-- Neither the documentation nor the annotations type it (about 700 of these, most never reached by a
			-- scenario), so the name is the only source: counts are numbers, predicates booleans.
			local default
			if name:match("^GetNum") or name:match("Count$") then
				default = 0
			elseif name:match("^Is") or name:match("^Has") or name:match("^Can") or name:match("^Should") then
				default = false
			end
			G[ns][name] = function(...)
				local f = sim.impl[q]
				if f then
					return Taint.callSecure(f, ...)
				end
				return default
			end
			A.undocumented = (A.undocumented or 0) + 1
		end
	end

	-- Every documented event, for RegisterEvent's check.
	A.events = {}
	for name in pairs(docs.events) do
		A.events[name] = true
	end
	return A
end

return M
