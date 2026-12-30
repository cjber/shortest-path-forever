-- Route truth: start and goal pairs on the shipped walking map, judged against the raw navmesh it was baked from
-- (tests/fixtures/route_truth.lua, from tools/route_truth.py over a local bake's crop). Each pair is routed live and
-- held to tests/caves_cities_spec.lua's lower bound. A route where the navmesh has no walk (nonav), or one shorter
-- than the navmesh's walk by more than its ends' offsets from their cells (shorter), is a false connection; one drawn
-- longer than the octile bound is a missing shortcut (drawn, not cost, which carries water and other penalties). The
-- navmesh walk is an upper bound of its shortest, so ratios read low and missing shortcuts are undercounted. The
-- fixture also records, for the route the generator checked, how many drawn segments the navmesh does not join, and
-- how many it joins only by a walk longer than the step's cells explain (long bends, tools/route_truth.py BEND_SLACK):
-- any makes a false connection too (segonly when the bounds pass). A live route with another cost makes those counts
-- stale, and the bounds alone judge it.
--
-- A segment whose own search passed the generator's limit is unjudged (too-large). A pair with one and no finding is
-- not proven clean, so it may stay in the known list; MAX_UNJUDGED bounds how many segments may go unjudged.
--
-- A wall is two points a player could not walk between in game. Its walk must go round: a cost no more than the
-- straight line plus the ends' offsets is the straight line through the wall, and the spec names the step it takes.
local format = string.format
local ns = {}
for _, file in ipairs({
	"Data/RoadCells.lua",
	"Data/RoadEdges.lua",
	"Routing/PathGrid.lua",
	"Routing/Path.lua",
	"Routing/PathJobs.lua",
}) do
	assert(loadfile(file))("ShortestPathForever", ns)
end
local fixture = assert(loadfile("tests/fixtures/route_truth.lua"))()
local map = fixture.map
local header = assert(io.open(format("Nav/Nav%d.lua", map))):read(600)
local shippedBuild, shippedRecipe = header:match("local wowf ([%d%.]+)"), header:match("recipe (%x+)")
-- The fixture's verdicts are the raw navmesh's walks of the bake it names. A rebake makes them describe another map,
-- so the spec stops instead of judging live routes against stale references.
assert(
	fixture.build == shippedBuild and fixture.recipe == shippedRecipe,
	format(
		"tests/fixtures/route_truth.lua is stale: it references build %s recipe %s, but Nav/Nav%d.lua ships build %s "
			.. "recipe %s. A route truth fixture records the raw navmesh its bounds are judged against, so a rebake "
			.. "invalidates it: regenerate tests/fixtures/route_truth.lua with tools/route_truth.py on the shipped bake.",
		fixture.build,
		fixture.recipe,
		map,
		tostring(shippedBuild),
		tostring(shippedRecipe)
	)
)
assert(loadfile("tools/load_nav.lua"))(map)
local Path = ns.Path
Path.cacheKB = math.huge
local truth = assert(loadfile("tools/route_truth.lua"))(ns)
local OCTILE = truth.follow.OCTILE
local sqrt = math.sqrt
-- Unjudged segments the fixture may hold. A ratchet: it only goes down, or false connections could hide as unjudged.
local MAX_UNJUDGED = 37

local function inCrop(p)
	local c = fixture.crop
	return p.x >= c[1] and p.x < c[2] and p.y >= c[3] and p.y < c[4]
end

-- The pair's verdict by the bounds alone: "no-navmesh-walk" and "shorter" are false connections.
local function verdict(r, reference)
	if not r.points then
		return reference == false and "both-none" or "no-route"
	end
	if r.standsA == false or r.standsB == false then
		return "end-off-map"
	end
	for _, p in ipairs(r.points) do
		if not inCrop(p) then
			return "unreferenced"
		end
	end
	if reference == nil then
		return "unreferenced"
	end
	if reference == false then
		return "no-navmesh-walk"
	end
	if r.cost + r.credit < reference - r.slack then
		return "shorter"
	end
	if r.drawn > reference * OCTILE + r.slack then
		return "missing-shortcut"
	end
	return "ok"
end

local COLUMNS = {
	{ "ok", "ok" },
	{ "false", "false-connection" },
	{ "nonav", "no-navmesh-walk" },
	{ "shorter", "shorter" },
	{ "segonly", "segments-only" },
	{ "shortcut", "missing-shortcut" },
	{ "noroute", "no-route" },
	{ "bothnone", "both-none" },
	{ "endoff", "end-off-map" },
	{ "unjudged", "unreferenced" },
}
local function newRow(kind)
	return { kind = kind, pairs = 0, counts = {}, ratios = {}, segs = { 0, 0, 0, 0, 0, 0, 0, 0 } }
end
local function add(row, key)
	row.counts[key] = (row.counts[key] or 0) + 1
end

local SEGS = { "on-mesh", "drop", "bend", "no-walk", "off-mesh", "outside", "long-bend", "too-large" }
local kinds, rows, problems, stale = {}, {}, {}, 0
local found = {} -- finding name -> its class, judged against tests/fixtures/route_truth_known.lua
local unproven = {} -- pairs with an unjudged segment on the live route: no finding there is not a fix
local unjudgedPairs, unjudgedSegs = 0, 0 -- over the fixture as written, stale routes included
local all = newRow("all")
for _, w in ipairs(fixture.pairs) do
	local name, kind, reference, cost, segs = w[1], w[2], w[9], w[10], w[11]
	local r = truth.route(map, { w[3], w[4], w[5] }, { w[6], w[7], w[8] })
	local byLength = verdict(r, reference)
	local fresh = format("%.2f", r.cost or -1) == format("%.2f", cost or -1)
	if not fresh then
		stale = stale + 1
	end
	if segs[8] > 0 then
		unjudgedPairs, unjudgedSegs = unjudgedPairs + 1, unjudgedSegs + segs[8]
		unproven[name] = fresh
	end
	local v = byLength
	if v == "no-navmesh-walk" or v == "shorter" then
		v = "false-connection"
	elseif fresh and segs[4] + segs[7] > 0 and (v == "ok" or v == "missing-shortcut" or v == "unreferenced") then
		v = "false-connection"
	end
	if not rows[kind] then
		rows[kind], kinds[#kinds + 1] = newRow(kind), kind
	end
	for _, row in ipairs({ rows[kind], all }) do
		row.pairs = row.pairs + 1
		add(row, v)
		if v == "false-connection" then
			add(
				row,
				byLength == "no-navmesh-walk" and byLength or byLength == "shorter" and byLength or "segments-only"
			)
		end
		if reference and r.drawn and v ~= "end-off-map" and v ~= "unreferenced" then
			row.ratios[#row.ratios + 1] = r.drawn / reference
		end
		if fresh then
			for i = 1, #SEGS do
				row.segs[i] = row.segs[i] + segs[i]
			end
		end
	end
	if v == "false-connection" then
		found[name] = byLength == "no-navmesh-walk" and "nonav" or byLength == "shorter" and "shorter" or "segonly"
		problems[#problems + 1] = format(
			"false connection %s: (%.1f, %.1f, %s) -> (%.1f, %.1f, %s), cost %s, drawn %s, navmesh %s, "
				.. "no-walk segments %d, long bends %d",
			name,
			w[3],
			w[4],
			tostring(w[5]),
			w[6],
			w[7],
			tostring(w[8]),
			r.cost and format("%.1f", r.cost) or "none",
			r.drawn and format("%.1f", r.drawn) or "none",
			reference and format("%.1f", reference) or reference == false and "none" or "not judged",
			segs[4],
			segs[7]
		)
	end
end

local function line(row)
	table.sort(row.ratios)
	local n = #row.ratios
	local cells = { format("%-11s", row.kind), format("%5d", row.pairs) }
	for _, c in ipairs(COLUMNS) do
		cells[#cells + 1] = format("%8d", row.counts[c[2]] or 0)
	end
	cells[#cells + 1] = format(
		"%8s %8s %8s",
		n > 0 and format("%.3f", (row.ratios[math.floor((n + 1) / 2)] + row.ratios[math.ceil((n + 1) / 2)]) / 2) or "-",
		n > 0 and format("%.3f", row.ratios[math.ceil(0.9 * n)]) or "-",
		n > 0 and format("%.3f", row.ratios[n]) or "-"
	)
	cells[#cells + 1] = format(
		"%7d %7d %8d %7d %7d %8d",
		row.segs[1] + row.segs[2],
		row.segs[3],
		row.segs[7],
		row.segs[4],
		row.segs[5],
		row.segs[8]
	)
	return table.concat(cells, " ")
end
local head = { format("%-11s", "kind"), format("%5s", "pairs") }
for _, c in ipairs(COLUMNS) do
	head[#head + 1] = format("%8s", c[1])
end
head[#head + 1] = format(
	"%8s %8s %8s %7s %7s %8s %7s %7s %8s",
	"ratio50",
	"ratio90",
	"ratiomax",
	"onmesh",
	"bend",
	"longbend",
	"nowalk",
	"offmesh",
	"toolarge"
)
print(table.concat(head, " "))
for _, kind in ipairs(kinds) do
	print(line(rows[kind]))
end
print(line(all))
if stale > 0 then
	print(
		format(
			"%d routes changed since the fixture: their no-walk segments and long bends are not counted, so only the"
				.. " bounds judge them; rerun tools/route_truth.py",
			stale
		)
	)
end

for _, wall in ipairs(fixture.walls) do
	local a, b = { x = wall[2], y = wall[3], z = wall[4] }, { x = wall[5], y = wall[6], z = wall[7] }
	for _, ends in ipairs({ { a, b }, { b, a } }) do
		local p, q = ends[1], ends[2]
		local r = truth.route(map, { p.x, p.y, p.z }, { q.x, q.y, q.z })
		local chord = sqrt((q.x - p.x) ^ 2 + (q.y - p.y) ^ 2)
		if r.points and r.cost <= chord + r.slack then
			found[format("wall %s %s", wall[1], p == a and "forward" or "back")] = "wall"
			local steps = {}
			for i = 2, #r.points do
				local s, t = r.points[i - 1], r.points[i]
				if s.x ~= t.x or s.y ~= t.y then
					local j = truth.joint(map, s, t)
					if j.gx ~= j.tx or j.gy ~= j.ty then
						steps[#steps + 1] = truth.describe(j)
					end
				end
			end
			table.insert(
				problems,
				1,
				format(
					"wall %s (%s): the walk (%.1f, %.1f) -> (%.1f, %.1f) costs %.2f, the straight line %.2f plus %.2f; "
						.. "it steps through by %s",
					wall[1],
					wall[8],
					p.x,
					p.y,
					q.x,
					q.y,
					r.cost,
					chord,
					r.slack,
					table.concat(steps, "; ")
				)
			)
		end
	end
end
-- The known set is a ratchet: it may only shrink. A finding outside it, or one in a worse class, fails the spec; so
-- does a known finding that no longer occurs, until its line is deleted from the file, unless an unjudged segment
-- leaves the pair unproven.
local known = assert(loadfile("tests/fixtures/route_truth_known.lua"))()
local RANK = { segonly = 1, shorter = 2, nonav = 3, wall = 3 }
local failures = {}
for name, class in pairs(found) do
	local was = known[name]
	if not was or RANK[class] > RANK[was] then
		failures[#failures + 1] = format("%s: %s, known as %s", name, class, tostring(was))
	end
end
for name, class in pairs(known) do
	if not found[name] and not unproven[name] then
		failures[#failures + 1] =
			format("%s: known as %s but it no longer fails; delete it from route_truth_known.lua", name, class)
	end
end
table.sort(failures)
if #failures > 0 then
	for _, problem in ipairs(problems) do
		print(problem)
	end
end
assert(
	#failures == 0,
	#failures
		.. " route truth findings outside the known set:\n"
		.. table.concat(failures, "\n", 1, math.min(#failures, 40))
)
assert(
	unjudgedSegs <= MAX_UNJUDGED,
	format("the fixture holds %d unjudged segments, more than MAX_UNJUDGED (%d)", unjudgedSegs, MAX_UNJUDGED)
)
print(
	format(
		"route truth: %d findings, all in the known set; %d pairs have an unjudged segment (%d segments)",
		#problems,
		unjudgedPairs,
		unjudgedSegs
	)
)
