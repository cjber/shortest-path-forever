-- The shipped points a route can start or end at, for tools/baker/mesh_prune.py's reachability seeds: creature and
-- object spawns, flight masters, portal and hop ends, instance doors, docks and lift stops, teleport landings and
-- mailboxes. Run from the repository root:
--     luajit tools/baker/mesh_seeds.lua > SEEDS
-- One line per point: MAP X Y Z RP ZP, world yards, Z "nil" where the data has no height. RP is how far in plan the
-- stored point may lie from the true one and ZP how far in height: the spawn tables round to whole yards.
local ns = {}
local DATA = { "IdleSpawns", "Heights", "Taxi", "Portals", "Routes", "Transports", "Teleports", "Services" }
for _, file in ipairs(DATA) do
	assert(loadfile("Data/" .. file .. ".lua"))("ShortestPathForever", ns)
end

local WHOLE_RP, WHOLE_ZP = math.sqrt(2) * 0.5, 0.5 -- whole yards: up to half a yard off on each axis

local function point(p, rp, zp)
	if p and p.map and p.x then
		print(
			string.format(
				"%d %.17g %.17g %s %.17g %.17g",
				p.map,
				p.x,
				p.y,
				p.z and string.format("%.17g", p.z) or "nil",
				rp,
				zp
			)
		)
	end
end

for _, byMap in ipairs({ ns.IdleSpawns, ns.SpawnHeights }) do
	for map, rows in pairs(byMap) do
		for _, triples in pairs(rows) do
			local v = {}
			for n in triples:gmatch("%S+") do
				v[#v + 1] = tonumber(n)
			end
			for i = 1, #v, 3 do
				point({ map = map, x = v[i], y = v[i + 1], z = v[i + 2] }, WHOLE_RP, WHOLE_ZP)
			end
		end
	end
end
for _, list in ipairs({ ns.TaxiNodes, ns.Entrances, ns.Docks, ns.Mailboxes }) do
	for _, p in pairs(list) do
		point(p, 0, 0)
		-- a dock's ship berths on water; routes stand at its walk point (Routing/Planner.lua), the only floor near it
		point(p.walk, 0, 0)
	end
end
for _, list in ipairs({ ns.Portals, ns.Hops, ns.Teleports }) do
	for _, p in pairs(list) do
		point(p.from, 0, 0)
		point(p.to, 0, 0)
	end
end
