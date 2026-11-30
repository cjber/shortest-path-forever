-- Reported walks for tests/mesh_repros_spec.lua, from the issues and the fixtures they cite
-- (tests/fixtures/caves_cities.lua rows, tests/barrens_ridge_spec.lua, the in-game wall pair of the route truth
-- harness). World yards; a nil z is an end whose height the report does not give.
-- walls[name] = { x1, y1, z1, x2, y2, z2, source }: two points players found a wall between in game.
-- walks = { { issue, name, map, x1, y1, z1, x2, y2, z2, checks } }, checks any of:
--   ref     the raw navmesh's walk in yards (tools/nav_reference.py); the mesh walk may be at most 5% longer, the
--           route quality bound of the 2.0 checklist
--   back    the reverse walk exists too
--   none    no walk is an answer the report accepts (the goal may be unreachable)
--   bends   the walk is not the straight line between its ends
--   wall    the name of a wall the walk must not cross
--   via     { x, y, r }: the walk passes within r yards of (x, y), the fixture row's own reach
-- stylua: ignore
return {
	walls = {
		stv = { -11737.3, -975.1, 80, -11737.3, -983.1, 80, "#1347 #1415" },
	},
	walks = {
		{ 1015, "Undercity bank to west lift", 0, 1600, 240.7, -52.1, 1596.2, 291.8, -40.8, { ref = 143.8 } },
		{ 1015, "Undercity Doctor Marsh to west lift", 0, 1400.7, 384.6, -66, 1596.2, 291.8, -40.8, { ref = 443 } },
		{ 1015, "Ironforge Thonys to gryphons", 0, -4808.6, -1190.1, 505.9, -4821.1, -1152.4, 502.3, { ref = 47.1 } },
		{ 1015, "Stormwind Mallory to gryphons", 0, -9056, 152.6, 115.1, -8835.8, 490.1, 109.7, { ref = 853.9 } },
		{ 1015, "Orgrimmar Karus to Doras", 1, 1627.3, -4376.1, 11.8, 1676.2, -4313.4, 61.7, { ref = 189.1 } },
		{ 1015, "Thunder Bluff Bulrug to Torn", 1, -1269.1, 46.1, 128.6, -1257.6, 19.6, 128.3, { ref = 30.9 } },
		{ 1015, "Orgrimmar Wabang to Koma", 1, 1667.6, -4463.8, 20.1, 1632.4, -4382, 11.8, { ref = 112.2 } },
		{ 1015, "Durotar cave Forsaken Assassin in", 1, 1774.8, -2707.9, 106.6, 1782.7, -2702.3, 102.9, { ref = 10.6 } },
		{ 1015, "Westfall cave Defias Digger in", 0, -11108.1, 1485.3, 34.1, -11131.7, 1489.3, 34.6, { ref = 26.9 } },
		{ 1015, "Dun Algaz pass up", 0, -4350.2, -2463.7, 216, -4668.7, -2694.5, 323, { ref = 486.3 } },
		{ 1015, "Wetlands to Thelsamar", 0, -3900, -2500, 108, -5378, -2973, 324,
			{ ref = 2025.8, via = { -4220, -2464, 30 } } },
		{ 1108, "Teldrassil walk 1", 1, 10080.4, 1413.8, 1298, 10371.9, 1034.5, nil, { none = true } },
		{ 1283, "Barrens ridge", 1, -1771.144279, -1906.467662, 100, -1779.104478, -1898.507463, 110,
			{ back = true, bends = true } },
		{ 1283, "Gold Road to Camp Taurajo", 1, 1575, -2625, nil, -2380.67, -1882.67, 95.85, {} },
		{ 1328, "Orgrimmar Arnok to Karus", 1, 1482.7, -4159.9, 43.9, 1627.3, -4376.1, 11.8, { ref = 318 } },
		{ 1329, "Stormwind canal bank", 0, -8800, 601, 98, -8760.2, 601, 98, { ref = 41.3, bends = true } },
		{ 1347, "Darkshire to Stranglethorn", 0, -11006.2, -1072.4, 52, -13051, -826, nil, { none = true, wall = "stv" } },
		{ 1415, "Stranglethorn to Redridge", 0, -11630.4, -975.6, 90, -9602.2, -1903.7, nil, { none = true, wall = "stv" } },
		{ 1415, "Stranglethorn to the wall", 0, -11630.4, -975.6, 90, -11737.3, -975.1, 80, { ref = 106.97, wall = "stv" } },
	},
}
