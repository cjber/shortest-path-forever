return function(Row, policyChanged)
	local before = policyChanged()
	-- Class teleports have their own switch and their own minimum saving beside it.
	local teleportSaving = Row("teleportMinimumSavings")
	assert(
		teleportSaving.kind == "slider" and teleportSaving.setting.default == 0,
		"class teleports need no saving by default"
	)
	assert(
		teleportSaving.options.format(0) == "Off" and teleportSaving.options.format(90) == "90 Sec",
		"the teleport slider shows its value"
	)
	teleportSaving.setting.onChanged()
	assert(policyChanged() == before + 1, "changing the teleport saving invalidates the current travel policy")
	assert(
		teleportSaving.options.minValue == 0
			and teleportSaving.options.maxValue == 600
			and teleportSaving.options.step == 30
	)
	local teleports = Row("teleports")
	assert(teleports.kind == "checkbox" and teleports.setting.default == true, "class teleports start allowed")
	assert(teleports.tooltip:find("mage", 1, true), "the switch names the class teleports it offers")
	teleports.setting.onChanged()
	assert(policyChanged() == before + 2, "the class teleport switch replans the journey")
	local engineering = Row("engineeringTeleports")
	assert(engineering.kind == "checkbox" and engineering.setting.default == true)
	assert(engineering.setting.name == "Use engineering teleports")
	engineering.setting.onChanged()
	assert(policyChanged() == before + 3, "changing the engineering teleport switch replans the journey")
end
