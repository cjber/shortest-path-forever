-- Reported walks for tests/mesh_repros_spec.lua, from the issues and the caves and cities. World yards; a nil z is an
-- end whose height the report does not give. Each end is a point the player stands at, not an NPC's spawn: a spawn
-- can sit behind a counter or on a platform only staff reach, and a walk from it is no walk a player makes.
-- walks = { { issue, name, map, x1, y1, z1, x2, y2, z2, checks } }, checks any of:
--   back    the reverse walk exists too
--   none    no walk is an answer the report accepts (the goal may be unreachable)
--   sealed   the start is enclosed and the router must report it unreachable
--   bends   the walk is not the straight line between its ends
--   avoid   { x, y, r } or { x, y, r, z }: no step of the walk passes within r yards of the point, a wall point players
--           reported; with a z the step is measured in 3D, so a walk on a floor above or below the point's is not at it
--   via     { x, y, r }: a step of the walk passes within r yards of (x, y), the fixture row's own reach
-- stylua: ignore
return {
	walks = {
		-- The two staff points are sealed by the bank's and the auction platform's counters: the 2.0 mesh, which is
		-- built from the client's own collision and body, has no exit from either, and 1.55 only walked them because
		-- its first segment hopped the counter (the Undercity trace's is a 6.9 yd hop). They stay as rows so a walk
		-- that crosses a counter fails the spec. The counter rows walk from where the player stands.
		{ 1015, "Undercity bank to west lift", 0, 1600, 240.7, -52.1, 1596.2, 291.8, -40.8, { sealed = true } },
		{ 1015, "Undercity bank counter to west lift", 0, 1602.983, 246.05, -52.359375, 1596.2, 291.8, -40.8, {} },
		{ 1015, "Undercity Doctor Marsh to west lift", 0, 1400.7, 384.6, -66, 1596.2, 291.8, -40.8, {} },
		{ 1015, "Ironforge Thonys to gryphons", 0, -4808.6, -1190.1, 505.9, -4821.1, -1152.4, 502.3, {} },
		{ 1015, "Stormwind Mallory to gryphons", 0, -9056, 152.6, 115.1, -8835.8, 490.1, 109.7, {} },
		{ 1015, "Orgrimmar Karus to Doras", 1, 1627.3, -4376.1, 11.8, 1676.2, -4313.4, 61.7, {} },
		{ 1015, "Orgrimmar Wabang to Koma", 1, 1667.6, -4463.8, 20.1, 1632.4, -4382, 11.8, { sealed = true } },
		{ 1015, "Orgrimmar auction counter to Koma", 1, 1667.6, -4459, 18.96484375, 1632.4, -4382, 11.8, {} },
		{ 1015, "Thunder Bluff Bulrug to Torn", 1, -1269.1, 46.1, 128.6, -1257.6, 19.6, 128.3, {} },
		{ 1015, "Durotar cave Forsaken Assassin in", 1, 1774.8, -2707.9, 106.6, 1782.7, -2702.3, 102.9, {} },
		{ 1015, "Westfall cave Defias Digger in", 0, -11108.1, 1485.3, 34.1, -11131.7, 1489.3, 34.6, {} },
		{ 1015, "Dun Algaz pass up", 0, -4350.2, -2463.7, 216, -4668.7, -2694.5, 323, {} },
		{ 1015, "Wetlands to Thelsamar", 0, -3900, -2500, 108, -5378, -2973, 324,
			{ via = { -4220, -2464, 30 } } },
		{ 1108, "Teldrassil walk 1", 1, 10080.4, 1413.8, 1298, 10371.9, 1034.5, nil, { none = true } },
		{ 1283, "Barrens ridge", 1, -1771.144279, -1906.467662, 100, -1779.104478, -1898.507463, 110,
			{ back = true, bends = true } },
		{ 1283, "Gold Road to Camp Taurajo", 1, 1575, -2625, nil, -2380.67, -1882.67, 95.85, {} },
		{ 1328, "Orgrimmar Arnok to Karus", 1, 1482.7, -4159.9, 43.9, 1627.3, -4376.1, 11.8, {} },
		{ 1329, "Stormwind canal bank", 0, -8800, 601, 98, -8760.2, 601, 98, { bends = true } },
		{ 1347, "Darkshire to Stranglethorn", 0, -11006.2, -1072.4, 52, -13051, -826, nil,
			{ none = true, avoid = { -11737.66, -975.99, 1 } } },
		{ 1415, "Stranglethorn to Redridge", 0, -11630.4, -975.6, 90, -9602.2, -1903.7, nil,
			{ none = true, avoid = { -11737.66, -975.99, 1 } } },
		-- The Stockade door (Data/Portals.lua 34) at map 1453's 50.35, 66.18 is world -8762.42, 848.09, from
		-- UiMapAssignment 1453's region on map 0; its ledge is 86.5 yd where the Warden at the door stands. The
		-- report's dead end at 52.49, 69.85 is -8804.93, 810.90, a stone nook under the canal arch on the canal floor
		-- at 59.45: the client blocks north, north-west and west there, and only south and south-east are open. The
		-- street walk crosses the arch 38 yd above the nook, which the 3D check lets past.
		{ 1595, "Stockade from Trade District", 0, -8849, 647.9, 98, -8762.38, 848.01, 86.5,
			{ bends = true, avoid = { -8804.93, 810.9, 1, 59.45 } } },
	},
}
