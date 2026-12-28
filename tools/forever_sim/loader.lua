-- TOC loading for Blizzard's addons (from the pinned UI source) and the addons under test. An explicit client flavor
-- (Forever, Retail, Mists Classic, Anniversary or Classic Era) supplies the interface number, the game type tokens
-- TOC conditions match, the [Family]/[Game] folders and the TOC suffix search order, then loads files, dependencies,
-- saved variables and ADDON_LOADED.
local M = {}

-- The playable clients the simulator can represent. `game_types` is every token an AllowLoadGameType or
-- ExcludeLoadGameType condition matches: the client's game type, its aliases and its family. `family` and `game`
-- expand [Family] and [Game] in file paths. `toc_suffixes` is the client's TOC search order, most specific first.
M.FLAVORS = {
	forever = {
		key = "forever",
		name = "Forever",
		interface = 16001,
		project = 18,
		family = "Mainline",
		game = "Camelot",
		game_types = { camelot = true, forever = true, mainline = true },
		toc_suffixes = { "_Camelot", "_Forever", "_Mainline", "" },
		version = "1.60.1",
		build = "70425",
		date = "Oct 16 2026",
	},
	retail = {
		key = "retail",
		name = "Retail",
		interface = 120107,
		project = 1,
		family = "Mainline",
		game = "Standard",
		game_types = { standard = true, mainline = true },
		toc_suffixes = { "_Standard", "_Mainline", "" },
		version = "12.1.7",
		build = "71586",
	},
	mists = {
		key = "mists",
		name = "Mists Classic",
		interface = 50504,
		project = 19,
		family = "Classic",
		game = "Mists",
		game_types = { mists = true, classic = true },
		toc_suffixes = { "_Mists", "_Classic", "" },
		version = "5.5.4",
	},
	anniversary = {
		key = "anniversary",
		name = "Anniversary",
		interface = 20506,
		project = 5,
		family = "Classic",
		game = "TBC",
		game_types = { tbc = true, classic = true },
		toc_suffixes = { "_TBC", "_Classic", "" },
		version = "2.5.6",
	},
	classic = {
		key = "classic",
		name = "Classic Era",
		interface = 11509,
		project = 2,
		family = "Classic",
		game = "Vanilla",
		game_types = { vanilla = true, classic = true },
		toc_suffixes = { "_Vanilla", "_Classic", "" },
		version = "1.15.9",
	},
}
M.FLAVOR_ORDER = { "forever", "retail", "mists", "anniversary", "classic" }
M.DEFAULT_FLAVOR = "forever"

local ALIASES = {
	forever = "forever",
	camelot = "forever",
	retail = "retail",
	standard = "retail",
	mists = "mists",
	mists_classic = "mists",
	anniversary = "anniversary",
	tbc = "anniversary",
	classic = "classic",
	classic_era = "classic",
	vanilla = "classic",
}

-- Resolves a flavor name (or returns a flavor table unchanged) to its entry, naming every choice on an unknown name.
function M.flavor(value)
	if type(value) == "table" then
		return value
	end
	if value == nil or value == "" then
		return M.FLAVORS[M.DEFAULT_FLAVOR]
	end
	local key = tostring(value):lower():gsub("[%s%-]+", "_")
	key = ALIASES[key] or key
	local flavor = M.FLAVORS[key]
	if not flavor then
		error(string.format("unknown flavor %s; use one of %s", tostring(value), table.concat(M.FLAVOR_ORDER, ", ")), 2)
	end
	return flavor
end

-- Heavy Blizzard addons a dependency pulls in whose frames no scenario uses (action bars, chat, unit frames,
-- the shop). Skipped as dependencies, to keep a scenario's boot in seconds; a scenario can still load one
-- by name. Listed in the design note's fidelity limits.
M.SKIP_DEPS = {}
for _, name in ipairs({
	"Blizzard_FrameXML",
	"Blizzard_UIPanels_Game",
	"Blizzard_ActionBar",
	"Blizzard_ActionStatus",
	"Blizzard_UnitFrame",
	"Blizzard_ChatFrame",
	"Blizzard_ChatFrameBase",
	"Blizzard_RaidFrame",
	"Blizzard_CatalogShop",
	"Blizzard_CatalogShopRefundFlow",
	"Blizzard_CatalogShopSharedTemplates",
	"Blizzard_CatalogShopSharedUtil",
	"Blizzard_CatalogShopTopUpFlow",
	"Blizzard_StoreUI",
	"Blizzard_EnvironmentCleanup",
	"Blizzard_RestrictedAddOnEnvironment",
	"Blizzard_GuildRename",
	"Blizzard_SplashFrame",
	"Blizzard_Statistics",
	"Blizzard_ZoneAbility",
	"Blizzard_IME",
	-- The gamepad action bars pull MicroMenu, which pulls Communities and the guild panel; no gamepad surface
	-- a scenario exercises reads them, and they drag in most of the social UI.
	"Blizzard_Communities",
	"Blizzard_GuildControlUI",
	"Blizzard_TimerunningUtil",
}) do
	M.SKIP_DEPS[name] = true
end

local function readFile(path)
	local f = io.open(path, "rb")
	if not f then
		return nil
	end
	local text = f:read("*a")
	f:close()
	return text
end

local function exists(path)
	local f = io.open(path, "rb")
	if f then
		f:close()
		return true
	end
	return false
end

local function tokens(list)
	local out = {}
	for t in list:gmatch("[^,%s]+") do
		out[#out + 1] = t:lower()
	end
	return out
end

-- True when a TOC line's bracketed conditions allow the selected client flavor.
function M.allowed(conditions, value)
	local flavor = M.flavor(value)
	for kind, list in conditions:gmatch("%[(%a+)%s+([^%]]*)%]") do
		if kind == "AllowLoadGameType" then
			local ok = false
			for _, t in ipairs(tokens(list)) do
				if flavor.game_types[t] then
					ok = true
				end
			end
			if not ok then
				return false
			end
		elseif kind == "ExcludeLoadGameType" then
			for _, t in ipairs(tokens(list)) do
				if flavor.game_types[t] then
					return false
				end
			end
		elseif kind == "AllowLoad" then
			local l = list:lower()
			if l == "glue" then
				return false
			end
		elseif kind == "AllowLoadEnvironment" then
			-- Global and Restricted environments both load in the game.
			local _ = list
		end
	end
	return true
end

-- Addon metadata and file conditions use the same game and environment restrictions.
function M.eligible(metadata, value)
	local conditions = ""
	for _, kind in ipairs({ "AllowLoad", "AllowLoadGameType", "ExcludeLoadGameType" }) do
		if metadata[kind] then
			conditions = conditions .. "[" .. kind .. " " .. metadata[kind] .. "]"
		end
	end
	return M.allowed(conditions, value)
end

-- Parses a TOC: { metadata = {key = value}, files = { relative paths }, deps = {...} }.
function M.parseToc(text, value, locale)
	local flavor = M.flavor(value)
	local toc = { metadata = {}, files = {}, deps = {}, optional = {}, bootstrap = {} }
	for raw in text:gmatch("[^\r\n]+") do
		local line = raw:gsub("^%s+", ""):gsub("%s+$", "")
		local key, subvalue = line:match("^##%s*([^:]+):%s*(.-)%s*$")
		if key then
			local conditions = subvalue:match("(%[.*%])%s*$") or ""
			local plainValue = subvalue:gsub("%s*%[.*%]%s*$", "")
			if M.allowed(conditions, flavor) then
				toc.metadata[key] = toc.metadata[key] and (toc.metadata[key] .. ", " .. plainValue) or plainValue
				local k = key:lower()
				if
					k == "dependencies"
					or k == "requireddeps"
					or k == "requireddep"
					or k == "dep"
					or k:match("^dep")
				then
					for d in plainValue:gmatch("[^,%s]+") do
						toc.deps[#toc.deps + 1] = d
					end
				elseif k == "optionaldeps" or k == "optionaldependencies" then
					for d in plainValue:gmatch("[^,%s]+") do
						toc.optional[#toc.optional + 1] = d
					end
				end
			end
		elseif line ~= "" and not line:match("^#") then
			-- A path may hold spaces, so only a bracket after whitespace ends it.
			local file, conditions = line:match("^(.-)%s+(%[.*)$")
			file, conditions = file or line, conditions or ""
			if M.allowed(conditions, flavor) then
				file = file:gsub("%[Family%]", flavor.family)
					:gsub("%[Game%]", flavor.game)
					:gsub("%[RegionalTextLocale%]", locale or "enUS")
					:gsub("\\", "/")
				toc.files[#toc.files + 1] = file
				if conditions:find("[Bootstrap]", 1, true) then
					toc.bootstrap[file] = true
				end
			end
		end
	end
	return toc
end

-- Every TOC suffix the simulator knows, longest first so a compound suffix wins, plus the base-name and TOC
-- resolution helpers shared by the loader, the addon registry and the scenario runner.
local KNOWN_SUFFIXES = {}
for _, key in ipairs(M.FLAVOR_ORDER) do
	for _, suffix in ipairs(M.FLAVORS[key].toc_suffixes) do
		if suffix ~= "" then
			KNOWN_SUFFIXES[suffix] = true
		end
	end
end
local SUFFIX_ORDER = {}
for suffix in pairs(KNOWN_SUFFIXES) do
	SUFFIX_ORDER[#SUFFIX_ORDER + 1] = suffix
end
table.sort(SUFFIX_ORDER, function(a, b)
	if #a ~= #b then
		return #a > #b
	end
	return a < b
end)

local function tocFiles(dir)
	local files = {}
	local p = io.popen('ls "' .. dir .. '" 2>/dev/null')
	if p then
		for file in p:lines() do
			if file:match("%.toc$") then
				files[#files + 1] = file
			end
		end
		p:close()
	end
	table.sort(files)
	return files
end

-- A TOC filename split into its addon base name and one known flavor suffix, or "" for a plain TOC.
function M.tocName(file)
	local stem = file:gsub("%.toc$", "")
	for _, suffix in ipairs(SUFFIX_ORDER) do
		if #stem > #suffix and stem:sub(-#suffix) == suffix then
			return stem:sub(1, #stem - #suffix), suffix
		end
	end
	return stem, ""
end

-- The addon's folder-independent name from its root TOC: strip one known flavor suffix from a suffix-only root.
function M.addonBaseName(dir)
	for _, file in ipairs(tocFiles(dir)) do
		local base = M.tocName(file)
		if base ~= "" then
			return base
		end
	end
end

-- Resolve the TOC the selected client loads. Exact <name><suffix>.toc files win in flavor order; a TOC whose base
-- differs from its folder (Blizzard_BarberShopUI) is accepted only with a suffix compatible with this flavor.
function M.findToc(dir, name, value)
	local flavor = M.flavor(value)
	for _, suffix in ipairs(flavor.toc_suffixes) do
		local path = dir .. "/" .. name .. suffix .. ".toc"
		if exists(path) then
			return path
		end
	end
	local files = tocFiles(dir)
	for _, suffix in ipairs(flavor.toc_suffixes) do
		for _, file in ipairs(files) do
			local _, found = M.tocName(file)
			if found == suffix then
				return dir .. "/" .. file
			end
		end
	end
end

function M.build(sim)
	local flavor = sim.flavorInfo
	local L = { loaded = {}, partialLoaded = {}, loading = {}, addons = {}, order = {} }
	sim.loader = L
	local bootstrapped = {}

	local function blizzardDir(name)
		return sim.ui .. "/Interface/AddOns/" .. name
	end

	local function findToc(dir, name)
		return M.findToc(dir, name, flavor)
	end

	local function parseToc(text)
		return M.parseToc(text, flavor, sim.locale)
	end

	local function loadFiles(dir, folder, toc, ns)
		ns = ns or sim.taint.markTableCreation({}, false)
		for _, rel in ipairs(toc.files) do
			local path = dir .. "/" .. rel
			-- Bootstrap files run once, before the load-on-demand addon.
			if not bootstrapped[path] then
				local _, failure
				if rel:match("%.lua$") then
					_, failure = sim.templates.loadLua(path, folder .. "/" .. rel, folder, ns)
				elseif rel:match("%.xml$") then
					_, failure = sim.templates.loadXML(path, folder, rel, folder, ns)
				end
				if failure then
					return false
				end
			end
			if toc.bootstrap and toc.bootstrap[rel] then
				bootstrapped[path] = true
			end
		end
		return true
	end

	-- Bootstrap entries run at startup even when their containing addon is load-on-demand.
	function L.bootstrap()
		local listing = io.popen('ls "' .. sim.ui .. '/Interface/AddOns"')
		for name in listing:lines() do
			local dir = blizzardDir(name)
			local tocPath = findToc(dir, name)
			local text = tocPath and readFile(tocPath)
			if text then
				local toc = parseToc(text)
				if M.eligible(toc.metadata, flavor) then
					for _, rel in ipairs(toc.files) do
						if toc.bootstrap[rel] and not bootstrapped[dir .. "/" .. rel] then
							loadFiles(dir, name, { files = { rel } })
							bootstrapped[dir .. "/" .. rel] = true
						end
					end
				end
			end
		end
		listing:close()
	end

	-- Loads a Blizzard addon from the UI source with its dependencies; returns false if it cannot be found
	-- or is not for this client.
	function L.blizzard(name)
		if L.loaded[name] or L.loading[name] then
			return true
		end
		local subset, patterns = name:match("^([^:/]+):(.+)$")
		if subset then
			-- Only the TOC entries of a Blizzard addon whose path matches one of the |-separated words.
			local dir = blizzardDir(subset)
			local tocPath = findToc(dir, subset)
			local toc = tocPath and parseToc(readFile(tocPath))
			if not toc or not M.eligible(toc.metadata, flavor) then
				return false
			end
			local files = {}
			for _, rel in ipairs(toc.files) do
				for word in patterns:gmatch("[^|]+") do
					if rel:find(word, 1, true) then
						files[#files + 1] = rel
						break
					end
				end
			end
			loadFiles(dir, subset, { files = files, bootstrap = toc.bootstrap })
			L.loaded[name] = { blizzard = true, seconds = 0, partial = true }
			-- A selected TOC still completes an addon load. Its deferred setup callbacks need the base name.
			if not L.partialLoaded[subset] then
				L.partialLoaded[subset] = true
				sim.events.queue("ADDON_LOADED", subset, false)
				sim.events.flush()
			end
			return true
		end
		local addon, rel = name:match("^([^/]+)/(.+)$")
		if addon then
			-- One file of a Blizzard addon.
			local dir = blizzardDir(addon)
			local tocPath = findToc(dir, addon)
			local toc = tocPath and parseToc(readFile(tocPath))
			if not toc or not M.eligible(toc.metadata, flavor) then
				return false
			end
			loadFiles(dir, addon, { files = { rel }, bootstrap = toc and toc.bootstrap })
			L.loaded[name] = { blizzard = true, seconds = 0, partial = true }
			return true
		end
		local dir = blizzardDir(name)
		local tocPath = findToc(dir, name)
		if not tocPath then
			return false
		end
		local toc = parseToc(readFile(tocPath))
		if not M.eligible(toc.metadata, flavor) then
			return false
		end
		L.loading[name] = true
		for _, dep in ipairs(toc.deps) do
			if M.SKIP_DEPS[dep] then
				sim.gaps["skipped dependency " .. dep .. " of " .. name] = true
			else
				L.blizzard(dep)
			end
		end
		local started = os.clock()
		loadFiles(dir, name, toc)
		L.loading[name] = nil
		L.loaded[name] = { blizzard = true, seconds = os.clock() - started, toc = toc }
		table.insert(L.order, name)
		sim.events.queue("ADDON_LOADED", name, false)
		sim.events.flush()
		return true
	end

	-- The Blizzard addons the client loads at startup: every one for this client that is not load-on-demand,
	-- LoadFirst ones first, each after its dependencies.
	function L.startupList()
		local names = {}
		local p = io.popen('ls "' .. sim.ui .. '/Interface/AddOns"')
		for name in p:lines() do
			names[#names + 1] = name
		end
		p:close()
		local first, rest = {}, {}
		for _, name in ipairs(names) do
			local dir = blizzardDir(name)
			local tocPath = findToc(dir, name)
			local text = tocPath and readFile(tocPath)
			if text then
				local toc = parseToc(text)
				local md = toc.metadata
				local ok = md.LoadOnDemand ~= "1" and M.eligible(md, flavor)
				if (md.DefaultState or ""):lower() == "disabled" then
					ok = false
				end
				if name:match("^Blizzard_APIDocumentation") or name:match("Glue") or name == "Blizzard_Deprecated" then
					ok = false
				end
				if ok then
					table.insert(md.LoadFirst == "1" and first or rest, name)
				end
			end
		end
		local out = {}
		for _, n in ipairs(first) do
			out[#out + 1] = n
		end
		for _, n in ipairs(rest) do
			out[#out + 1] = n
		end
		return out
	end

	-- Registers an addon under test: `dir` holds `<Name>.toc`; its files run tainted by Name.
	function L.addon(dir, name)
		if not name then
			name = M.addonBaseName(dir)
		end
		local tocPath = findToc(dir, name)
		assert(tocPath, "no TOC for " .. tostring(name) .. " in " .. dir)
		local toc = parseToc(readFile(tocPath))
		sim.taint.registerAddon(name, name)
		local entry = {
			name = name,
			dir = dir,
			toc = toc,
			eligible = M.eligible(toc.metadata, flavor),
			ns = sim.taint.markTableCreation({}, name),
		}
		L.addons[name] = entry
		L.addons[#L.addons + 1] = entry
		return entry
	end

	-- Loads a registered addon's files (with its saved variables in place) and fires its ADDON_LOADED.
	function L.load(name)
		local entry = L.addons[name]
		if not entry or entry.loaded then
			return entry ~= nil
		end
		if entry.eligible == false then
			return false
		end
		if entry.compileFailed then
			return false
		end
		entry.loading = true
		for _, list in ipairs({ entry.toc.deps, entry.toc.optional }) do
			for _, dep in ipairs(list) do
				if L.addons[dep] and not L.addons[dep].loading then
					L.load(dep)
				end
			end
		end
		entry.loading = nil
		local started = os.clock()
		if not loadFiles(entry.dir, name, entry.toc, entry.ns) then
			entry.compileFailed = true
			return false
		end
		entry.loaded = true
		entry.seconds = os.clock() - started
		sim.events.queue("ADDON_LOADED", name, false)
		sim.events.flush()
		return true
	end

	function L.savedVariables(entry)
		local out = {}
		for _, key in ipairs({ "SavedVariables", "SavedVariablesPerCharacter" }) do
			for v in (entry.toc.metadata[key] or ""):gmatch("[^,%s]+") do
				out[#out + 1] = v
			end
		end
		return out
	end

	return L
end

return M
