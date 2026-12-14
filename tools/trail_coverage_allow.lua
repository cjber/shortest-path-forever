-- Trail coverage allowances, checked by tools/check_trail_coverage.lua (issue #1628): a city may not have more failing
-- samples or more unrouted pairs than its row. Lower a number when a bake fixes sites, and never raise one. The
-- producers are tracked in #1634.
return {
	Stormwind = { samples = 377, pairs = 0 },
	Ironforge = { samples = 484, pairs = 0 },
	Undercity = { samples = 922, pairs = 2 },
	Orgrimmar = { samples = 379, pairs = 0 },
	["Thunder Bluff"] = { samples = 456, pairs = 0 },
	Darnassus = { samples = 199, pairs = 0 },
}
