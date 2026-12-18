-- Prints, as JSON, the fixed places on one map where a player stands at a known height: flight masters, boat docks
-- and lift ends, portal ends and class teleport landings. gen_nav.py keeps the walking ground that holds one of them.
-- With "hops", prints the map's hops instead (ns.Hops) as [trigger x, y, z, radius, landing x, y, z].
-- With "lifts", prints one list of stop positions for each lift.
-- usage (from the repository root): luajit tools/baker/places.lua <map> [hops|lifts]
local map = assert(tonumber(arg[1]), "usage: luajit tools/baker/places.lua <map> [hops|lifts]")
local ns = {}
for _, file in ipairs({
	"Data/Routes.lua",
	"Data/Transports.lua",
	"Data/Taxi.lua",
	"Data/Portals.lua",
	"Data/Teleports.lua",
}) do
	assert(loadfile(file))("ShortestPathForever", ns)
end
local out = {}
if arg[2] == "hops" then
	for _, hop in ipairs(ns.Hops) do
		local from, to = hop.from, hop.to
		if from.map == map then
			out[#out + 1] = ("[%.17g,%.17g,%.17g,%.17g,%.17g,%.17g,%.17g]"):format(
				from.x,
				from.y,
				from.z,
				hop.radius,
				to.x,
				to.y,
				to.z
			)
		end
	end
	print("[" .. table.concat(out, ",") .. "]")
	return
end
if arg[2] == "lifts" then
	for _, route in pairs(ns.Routes) do
		local stops = {}
		for _, stop in ipairs(route.stops) do
			local dock = ns.Docks[stop.dock]
			if route.kind == "lift" and dock.map == map then
				stops[#stops + 1] = ("[%.17g,%.17g,%.17g]"):format(dock.x, dock.y, dock.z)
			end
		end
		if #stops > 0 then
			out[#out + 1] = "[" .. table.concat(stops, ",") .. "]"
		end
	end
	table.sort(out)
	print("[" .. table.concat(out, ",") .. "]")
	return
end
local function Add(point)
	-- A place without a height cannot say which of the floors at its spot it stands on.
	if point and point.map == map and point.z then
		out[#out + 1] = ("[%.17g,%.17g,%.17g]"):format(point.x, point.y, point.z)
	end
end
-- Seed a lift by its car. The native baker finds its boarding lip from that origin.
local liftDocks = {}
for _, route in pairs(ns.Routes) do
	if route.kind == "lift" then
		for _, stop in ipairs(route.stops) do
			liftDocks[stop.dock] = true
		end
	end
end
for id, dock in pairs(ns.Docks) do
	if liftDocks[id] then
		Add(dock)
	else
		Add(dock.walk or dock)
	end
end
for _, node in pairs(ns.TaxiNodes) do
	Add(node)
end
for _, portal in ipairs(ns.Portals) do
	Add(portal.from)
	Add(portal.to)
end
for _, teleport in ipairs(ns.Teleports) do
	Add(teleport.to)
end
table.sort(out)
print("[" .. table.concat(out, ",") .. "]")
