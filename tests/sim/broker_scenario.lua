-- luacheck: read globals scenario ADDON
-- A display bar finds the launcher only when LibStub holds LibDataBroker-1.1, and a plain click opens the same
-- settings the addon compartment opens. A client without the library stays quiet.
local ForeverCore = dofile("tests/forever_core.lua")

local function AddonNamespace(sim)
	for _, entry in ipairs(sim.loader.addons) do
		if entry.name == ADDON then
			return entry.ns
		end
	end
end

scenario("the display-bar launcher registers and opens settings", { addons = ForeverCore.addons() }, function(sim)
	local objects = {}
	local opened
	local ldb = {
		NewDataObject = function(_, name, data)
			objects[#objects + 1] = { name = name, object = data }
			return data
		end,
	}
	sim.G.LibStub = function(name, silent)
		if name == "LibDataBroker-1.1" and silent == true then
			return ldb
		end
	end
	sim.impl["C_SettingsUtil.OpenSettingsPanel"] = function(id, element)
		opened = { id = id, element = element }
		return sim.G.SettingsPanel:OpenToCategory(id, element)
	end
	sim:login()

	assert(#objects == 1, "exactly one launcher is registered")
	local launcher = objects[1]
	assert(launcher.name == "ShortestPathForever", "the launcher keeps the addon's name")
	local data = launcher.object
	assert(data.type == "launcher", "the data object is a launcher")
	assert(data.label == "Shortest Path", "the launcher has its label")
	local ns = assert(AddonNamespace(sim), "the addon namespace is loaded")
	assert(data.icon == ns.Icon, "the launcher wears the addon's icon")
	assert(type(data.OnClick) == "function" and type(data.OnTooltipShow) == "function", "the launcher answers input")

	data.OnClick(nil, "LeftButton")
	sim:advance(0.1)
	assert(opened, "a plain click opens the settings panel")
	local root
	for _, category in ipairs(sim.G.SettingsPanel:GetAllCategories()) do
		if category:GetID() == opened.id then
			root = category
		end
	end
	assert(root and root:GetName() == "Shortest Path Forever", "the Shortest Path settings category opened")

	local tooltip = sim.G.GameTooltip
	tooltip:SetOwner(sim.G.UIParent, "ANCHOR_RIGHT")
	data.OnTooltipShow(tooltip)
	local lines = {}
	for index = 1, tooltip:NumLines() do
		lines[#lines + 1] = tooltip:GetLeftLine(index):GetText()
	end
	assert(lines[1] == "Shortest Path", "the tooltip names the addon")
	local hint
	for _, text in ipairs(lines) do
		if text == "Left-click: open settings" then
			hint = text
		end
	end
	assert(hint, "the tooltip lists the left-click hint")

	sim:expectNoErrors(ADDON)
end)

scenario("the display-bar launcher stays quiet without LibStub", { addons = ForeverCore.addons() }, function(sim)
	assert(sim.G.LibStub == nil, "the simulated client has no LibStub")
	sim:login()
	sim:expectNoErrors(ADDON)
end)
