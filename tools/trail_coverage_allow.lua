-- Trail coverage allowances, checked by tools/check_trail_coverage.lua (issue #1628): a city may not have more failing
-- samples or more unrouted pairs than its row. Lower a number when a bake fixes sites, and never raise one. The
-- producers are tracked in #1634.
return {
	Stormwind = { samples = 90, pairs = 0 },
	Ironforge = { samples = 2, pairs = 0 },
	Undercity = { samples = 55, pairs = 0 },
	Orgrimmar = { samples = 30, pairs = 0 },
	["Thunder Bluff"] = { samples = 75, pairs = 0 },
	Darnassus = { samples = 2, pairs = 0 },
}
