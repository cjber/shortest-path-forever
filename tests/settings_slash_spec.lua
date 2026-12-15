local h = dofile("tests/settings_spec.lua")
local env, ns, ways = h.env, h.ns, h.ways

-- /path report shows the report, its lines run through SafeCall; lines that fail still show the rest.
local shownReport
ns.core.SafeCall = function(_, fn, ...)
	return pcall(fn, ...)
end
ns.core.Report = {
	Text = function(lines)
		return table.concat(lines, "\n")
	end,
	Show = function(text)
		shownReport = text
	end,
}
ns.ReportLines = function()
	return { "Journey: none" }
end
ns.core.Report.Command = function(command)
	if command == "report" then
		local ok, lines = ns.core.SafeCall("report lines", ns.ReportLines)
		ns.core.Report.Show(ns.core.Report.Text(ok and lines or { "Report lines failed: " .. tostring(lines) }))
		return true
	end
	return false
end
env.SlashCmdList.SHORTESTPATHFOREVER("report")
assert(shownReport == "Journey: none", "/path report shows the report")
ns.ReportLines = function()
	error("broke", 0)
end
env.SlashCmdList.SHORTESTPATHFOREVER("report")
assert(shownReport == "Report lines failed: broke", "failing lines are said in their place")

-- /path way takes TomTom's /way line, whether or not /way itself is free.
env.SlashCmdList.SHORTESTPATHFOREVER("way Elwynn Forest 42.1 65.3 Goldshire")
assert(ways[1] == "Elwynn Forest 42.1 65.3 Goldshire", "/path way hands on the rest of the line")
env.SlashCmdList.SHORTESTPATHFOREVER("way")
assert(ways[2] == "", "a bare /path way still answers, with its usage")

local cleared = 0
ns.PlayerClear = function()
	cleared = cleared + 1
end
env.SlashCmdList.SHORTESTPATHFOREVER("clear")
assert(cleared == 1, "/path clear uses the player's journey clear")

local help = {}
ns.Print = function(line)
	help[#help + 1] = line
end
env.SlashCmdList.SHORTESTPATHFOREVER("help")
assert(table.concat(help, "\n"):find("/path clear - end the current journey", 1, true), "help lists /path clear")

local guides = {
	mountbound = "Mountbound",
	restedxp = "RestedXP guide",
	guidelime = "Guidelime",
	openxp = "OpenXP guide",
	dugi = "Dugi Guides",
}
local calls, hasStep = {}, true
for _, name in ipairs({ "Mountbound", "RestedXP", "Guidelime", "OpenXP", "Dugi" }) do
	ns["Resume" .. name] = function()
		calls[#calls + 1] = name:lower()
		return hasStep
	end
end
local first = #h.registered + 1
setfenv(assert(loadfile("UI/Settings.lua")), env)("ShortestPathForever", ns)
local actions = {}
for index = first, #h.registered do
	local row = h.registered[index].initializer
	if row.kind == "button" and row.description == "Resume guide" then
		actions[row.name] = row.callback
	end
end
for word, label in pairs(guides) do
	assert(actions[label], label .. " has a Resume guide button")()
	env.SlashCmdList.SHORTESTPATHFOREVER("resume " .. word)
	assert(#calls == 2 and calls[1] == word and calls[2] == word, "the macro resumes the same guide as " .. label)
	calls = {}
end
env.SlashCmdList.SHORTESTPATHFOREVER("resume unknown")
assert(#calls == 0 and help[#help]:find("/path resume", 1, true), "unknown guides print usage")

hasStep = false
env.SlashCmdList.SHORTESTPATHFOREVER("resume OpenXP")
assert(help[#help] == "That guide has no step to follow.", "a guide with no step explains the result")
env.SlashCmdList.SHORTESTPATHFOREVER("resume")
assert(help[#help]:find("/path resume", 1, true), "a bare resume lists its guide names")
help = {}
env.SlashCmdList.SHORTESTPATHFOREVER("help")
assert(table.concat(help, "\n"):find("/path resume <guide>", 1, true), "help includes the macro syntax")

print("settings slash commands: ok")
