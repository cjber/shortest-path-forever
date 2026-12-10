-- Settings layout beyond the rows: the Guidance headings in order, and the same pages from a ForeverCore without
-- section headings or a client without secure delegates. Runs on the settings_spec harness.
local h = dofile("tests/settings_spec.lua")
local env, ns = h.env, h.ns
local rows, buttons, settings, registered = h.rows, h.buttons, h.settings, h.registered
local function clear(...)
	for _, t in ipairs({ ... }) do
		for k in pairs(t) do
			t[k] = nil
		end
	end
end

-- Check every Guidance initializer, including the resume buttons, between the native headings.
local expected = {
	"#Tracker",
	"journeyTracker",
	"tracker",
	"trackerAttached",
	"trackerLocked",
	"trackerScale",
	"trackerHeight",
	"#Planning",
	"journey",
	"journeyKey",
	"journeyHint",
	"minimapHint",
	"focusedQuest",
	"mapPinRoutes",
	"#Destination",
	"destinationPin",
	"destinationPinSize",
	"arrivalPin",
	"arrivalDistance",
	"offPathTolerance",
	"npcArrows",
	"#Guides",
	"tomtom",
	"tomtomFollow",
	"tomtomArrow",
	"restedxp",
	"restedxpArrow",
	"restedxpHideArrow",
	"guidelime",
	"openxp",
	"dugi",
	"zygor",
	"mountbound",
	"@Mountbound",
	"@RestedXP guide",
	"@Guidelime",
	"@OpenXP guide",
	"@Dugi Guides",
	"#Route choices",
	"avoidHighZones",
	"followRoads",
	"roadDetour",
	"flightAllowance",
	"useWaterWalking",
	"@Avoided transport",
	"useHearthstone",
	"hearthMinimumSavings",
	"teleports",
	"teleportMinimumSavings",
	"engineeringTeleports",
	"#Map",
	"guideStops",
	"taxiRoute",
	"autoTaxi",
	"corpse",
}
local actual = {}
for _, entry in ipairs(registered) do
	if entry.target.name == "Guidance" then
		local row = entry.initializer
		actual[#actual + 1] = row.kind == "section" and "#" .. row.name
			or row.kind == "button" and "@" .. row.name
			or row.setting.key
	end
end
assert(table.concat(actual, ",") == table.concat(expected, ","), "Guidance headings and controls stay in order")

-- Driving TomTom's arrow is opt-in and sits right after Follow TomTom's arrow under Guidance.
local tomtomArrowRefreshed = 0
ns.RefreshTomTomArrow = function()
	tomtomArrowRefreshed = tomtomArrowRefreshed + 1
end
local tomtomArrowRow
for _, entry in ipairs(rows) do
	if entry.initializer.setting.key == "tomtomArrow" then
		tomtomArrowRow = entry.initializer
		break
	end
end
assert(tomtomArrowRow and tomtomArrowRow.setting.default == false, "driving TomTom's arrow is off by default")
assert(tomtomArrowRow.setting.name == "Use TomTom's arrow", "the row is labelled Use TomTom's arrow")
assert(tomtomArrowRow.tooltip:find("TomTom", 1, true), "the row names TomTom")
tomtomArrowRow.setting.onChanged()
assert(tomtomArrowRefreshed == 1, "the TomTom arrow setting calls its refresh")

-- Rebuild with an older core: all controls still register and retain their declarations, except the shared attach
-- row, which only a core with RegisterTrackerAttach provides.
local previousRows = {}
for _, entry in ipairs(rows) do
	if entry.initializer.setting.key ~= "trackerAttached" then
		previousRows[#previousRows + 1] = entry
	end
end
-- ForeverCore 1.15.3 has SettingsSections but no RegisterTrackerAttach (added in 1.15.4), and the loader adopts an
-- installed standalone as it is: the page loads with every other control.
local olderSections = {}
for name, member in pairs(env.ForeverCore.SettingsSections) do
	olderSections[name] = member
end
olderSections.RegisterTrackerAttach = nil
clear(rows, settings, buttons, registered)
env.ForeverCore.SettingsSections = olderSections
setfenv(assert(loadfile("UI/Settings.lua")), env)("ShortestPathForever", ns)
assert(#rows == #previousRows, "a core without RegisterTrackerAttach keeps every other control")
for index, entry in ipairs(rows) do
	assert(
		entry.initializer.setting.key == previousRows[index].initializer.setting.key,
		"the controls keep their order"
	)
end
clear(rows, settings, buttons, registered)
env.ForeverCore.SettingsSections = nil
setfenv(assert(loadfile("UI/Settings.lua")), env)("ShortestPathForever", ns)
assert(#rows == #previousRows, "an older core keeps every control")
for index, entry in ipairs(rows) do
	local before, after = previousRows[index].initializer, entry.initializer
	assert(after.setting.key == before.setting.key and after.setting.default == before.setting.default)
	assert(after.kind == before.kind and after.tooltip == before.tooltip)
end
for _, entry in ipairs(registered) do
	assert(entry.initializer.kind ~= "section", "an older core omits headings")
end
print("settings sections: ok")
-- The probe client omits CreateSecureDelegate and must still register every settings page.
local expectedRows, expectedButtons = #rows, #buttons
local expectedPages = {}
for _, button in ipairs(buttons) do
	expectedPages[button.initializer.name] = true
end
env.CreateSecureDelegate = nil
clear(rows, buttons, settings)
setfenv(assert(loadfile("UI/Settings.lua")), env)("ShortestPathForever", ns)
assert(#rows == expectedRows, "every settings row registers without secure delegates")
assert(#buttons == expectedButtons, "every settings page registers without secure delegates")
for _, button in ipairs(buttons) do
	assert(expectedPages[button.initializer.name], "the same settings pages register without secure delegates")
	expectedPages[button.initializer.name] = nil
end
assert(next(expectedPages) == nil, "no settings page is missing without secure delegates")
local nearbyButton
for _, entry in ipairs(rows) do
	if entry.initializer.setting.key == "nearbyMapButton" then
		nearbyButton = entry.initializer
	end
end
assert(nearbyButton and nearbyButton.kind == "checkbox" and nearbyButton.setting.default == true)
assert(nearbyButton.setting.variable == "ShortestPathForever_nearbyMapButton")
assert(nearbyButton.setting.name == "Show the Nearby services map button")
assert(nearbyButton.tooltip:find("Left-click", 1, true) and nearbyButton.tooltip:find("right-click", 1, true))
assert(nearbyButton.setting.onChanged == ns.RefreshMapButton)
print("settings layout: ok")

-- OpenXP before 2.0.10 has no companion API: its guide row and Resume button stay off the page rather than offering a
-- switch that cannot do anything.
env.OpenXP = nil
clear(rows, buttons, settings, registered)
setfenv(assert(loadfile("UI/Settings.lua")), env)("ShortestPathForever", ns)
for _, entry in ipairs(registered) do
	local row = entry.initializer
	assert(not (row.setting and row.setting.key == "openxp"), "no Follow OpenXP guides row without the API")
	assert(not (row.kind == "button" and row.name == "OpenXP guide"), "no OpenXP Resume guide button without the API")
end
print("settings OpenXP guard: ok")
