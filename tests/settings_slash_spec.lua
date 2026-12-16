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
assert(
	table.concat(help, "\n"):find("/path trail - switch the ground trail on or off", 1, true),
	"help lists /path trail"
)

-- /path trail switches the ground trail on and off, keeping the settings row and the trail in step.
local trailLines = {}
ns.Print = function(line)
	trailLines[#trailLines + 1] = line
end
ns.db.groundTrail = false
local beforeTrail = h.getGroundTrailRefreshed()
env.SlashCmdList.SHORTESTPATHFOREVER("trail")
assert(ns.db.groundTrail == true, "/path trail turns the ground trail on")
assert(trailLines[#trailLines] == "Ground trail on", "/path trail says it is on")
assert(h.getGroundTrailRefreshed() == beforeTrail + 1, "/path trail refreshes the trail on")
env.SlashCmdList.SHORTESTPATHFOREVER("trail")
assert(ns.db.groundTrail == false, "/path trail turns the ground trail off")
assert(trailLines[#trailLines] == "Ground trail off", "/path trail says it is off")
assert(h.getGroundTrailRefreshed() == beforeTrail + 2, "/path trail refreshes the trail off")

print("settings slash commands: ok")
