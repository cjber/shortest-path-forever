-- Trail coverage allowances, checked by tools/check_trail_coverage.lua (issue #1628): a city may not have more failing
-- samples or more unrouted pairs than its row. Values are the counts measured on the shipped Nav when the check
-- landed, so it passes today; the baker work lowers them toward the real residual. Lower a number when a bake fixes
-- sites, and never raise one without saying which new defect it covers.
return {
	Stormwind = { samples = 377, pairs = 0 },
	Ironforge = { samples = 484, pairs = 0 },
	Undercity = { samples = 922, pairs = 2 },
	Orgrimmar = { samples = 379, pairs = 0 },
	["Thunder Bluff"] = { samples = 456, pairs = 0 },
	Darnassus = { samples = 199, pairs = 0 },
}
