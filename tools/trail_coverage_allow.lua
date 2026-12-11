-- Trail coverage allowances, checked by tools/check_trail_coverage.lua (issue #1628): a city may not have more failing
-- samples or more unrouted pairs than its row. Values are the counts measured on the shipped Nav when the check
-- landed, so it passes today; the baker work lowers them toward the real residual. Lower a number when a bake fixes
-- sites, and never raise one without saying which new defect it covers. The producers are tracked in #1634: Undercity's
-- two unrouted pairs (cluster 750 cells 3271 to 3272 and 3339 to 3405, adjacent layers over the player's step), the
-- sealed ground that the floor rules keep (#1604), and the part-cell sampling pass that misses Undercity trail polys
-- within 3 yd (1588.1,274.6; 1580.1,282.6; 1604,195). Seven sites no raw navmesh surface lies within 3 yd of stay
-- failing after any bake: Stormwind (-9007,871.6) z80 and (-8991,871.6) z140; Ironforge (-4804,-967.2) z502,
-- (-4843.8,-999) z492 and (-4835.8,-967.2) z465; Undercity (1588.1,250.7) z141 and (1420.9,410) z61.
return {
	Stormwind = { samples = 377, pairs = 0 },
	Ironforge = { samples = 484, pairs = 0 },
	Undercity = { samples = 922, pairs = 2 },
	Orgrimmar = { samples = 379, pairs = 0 },
	["Thunder Bluff"] = { samples = 456, pairs = 0 },
	Darnassus = { samples = 199, pairs = 0 },
}
