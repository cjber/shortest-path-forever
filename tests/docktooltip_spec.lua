-- Run from the repository root: luajit tests/docktooltip_spec.lua
-- The dock tooltip must tolerate a cluster whose docks have no departures left. A pin's cluster can outlive the
-- filter that built it for a frame (a refresh queued in combat), and UI/Map.lua's shared title then indexed the first
-- departure of an empty group and raised. The smoke sweep names this crash; this pins the fix.
local dir = arg[0]:match("^(.*)/") or "tests"

-- The fixture runs against checksum-pinned Blizzard source; a lone spec run fetches it like tests/smoke_spec.lua.
-- Every spec runs the fetch: it checksums each pinned file and fetches any that is missing, so a spec started while
-- another is still fetching never reads a file that is not there yet.
do
	local ok = os.execute("bash tools/fetch_blizzard_ui.sh")
	assert(ok == true or ok == 0, "could not fetch the pinned Blizzard UI fixture for tests/docktooltip_spec.lua")
end

local source = ""
for _, part in ipairs({ "ui_client.lua", "ui_client_apis.lua", "ui_map.lua" }) do
	local file = assert(io.open(dir .. "/" .. part))
	source = source .. file:read("*a")
	file:close()
end

assert(loadstring(source .. [==[
-- Two docks no route calls at: both have no departures, so the cluster's two groups are empty.
local cluster = {
	docks = { { id = 999998, x = 0, y = 0 }, { id = 999999, x = 0, y = 0 } },
	kinds = { boat = true, lift = true },
}
assert(#ns.Timetable.Departures(999998) == 0, "the dock has no departures to draw")
ns.AddDockTooltip(cluster)
assert(#errors == 0, table.concat(errors, "\n"))

-- A sighting days old reads in the largest unit, not thousands of minutes.
local oldSecondsToTime = _G.SecondsToTime
local asked
_G.SecondsToTime = function(seconds, detailed, noSeconds, precision)
	asked = { seconds, detailed, noSeconds, precision }
	return math.floor(seconds / 86400) .. " Days"
end
local seen = GetServerTime() - 3 * 24 * 3600
ns.db.anchors[11391] = { epoch = ns.NowMs() - 1000, seen = seen }
ns.AddDockTooltip({ docks = { { id = 18 } }, kinds = { boat = true } })
assert(
	asked and asked[1] == 3 * 24 * 3600 and asked[2] == true and asked[3] == false and asked[4] == 1,
	"the tooltip asks for the largest unit only"
)
assert(tip[#tip] == "  Last seen 3 Days ago", "a three-day-old sighting reads in days")
_G.SecondsToTime = oldSecondsToTime
print("dock tooltip: clusters with no departures are safe, and old sightings read in their largest unit")
]==]))()
