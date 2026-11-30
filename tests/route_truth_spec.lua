-- Route truth: start and goal pairs on the shipped walking map, judged against the raw navmesh it was baked from
-- (tests/fixtures/route_truth.lua, from tools/route_truth.py over a local bake's crop). Each pair is routed live and
-- held to the bounds tests/caves_cities_spec.lua uses: a walk shorter than the navmesh's shortest walk by more than
-- its ends' offsets from their cells, or a walk where the navmesh has none, is a false connection; one longer than
-- the octile bound is a missing shortcut ("shorter" counts the false connections these bounds catch). The fixture also
-- records, for the route the generator checked, how many drawn segments the navmesh does not join (no-walk): any is a
-- false connection too. A live route with another cost makes those counts stale.
--
-- A wall is two points a player could not walk between in game. Its walk must go round: a cost no more than the
-- straight line plus the ends' offsets is the straight line through the wall, and the spec names the step it takes.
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
assert(loadfile("tools/load_nav.lua"))(map)
local Path = ns.Path
Path.cacheKB = math.huge
local truth = assert(loadfile("tools/route_truth.lua"))(ns)
local OCTILE = truth.follow.OCTILE
local format, sqrt = string.format, math.sqrt

local function inCrop(p)
	local c = fixture.crop
	return p.x >= c[1] and p.x < c[2] and p.y >= c[3] and p.y < c[4]
end

local function verdict(r, reference)
	if not r.points then
		return reference and "no-route" or "both-none"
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
		return "false-connection"
	end
	if r.cost + r.credit < reference - r.slack or r.drawn < reference - r.slack then
		return "false-connection"
	end
	if r.drawn > reference * OCTILE + r.slack then
		return "missing-shortcut"
	end
	return "ok"
end

local SEGS = { "on-mesh", "drop", "bend", "no-walk", "off-mesh", "outside" }
local kinds, rows, problems, stale = {}, {}, {}, 0
for _, w in ipairs(fixture.pairs) do
	local name, kind, reference, cost, segs = w[1], w[2], w[9], w[10], w[11]
	local r = truth.route(map, { w[3], w[4], w[5] }, { w[6], w[7], w[8] })
	local v = verdict(r, reference)
	local shorter = v == "false-connection"
	local fresh = format("%.2f", r.cost or -1) == format("%.2f", cost or -1)
	if not fresh then
		stale = stale + 1
	elseif segs[4] > 0 and (v == "ok" or v == "missing-shortcut" or v == "unreferenced") then
		v = "false-connection"
	end
	local row = rows[kind]
	if not row then
		row = { kind = kind, pairs = 0, shorter = 0, verdicts = {}, ratios = {}, segs = { 0, 0, 0, 0, 0, 0 } }
		rows[kind], kinds[#kinds + 1] = row, kind
	end
	row.pairs = row.pairs + 1
	row.shorter = row.shorter + (shorter and 1 or 0)
	row.verdicts[v] = (row.verdicts[v] or 0) + 1
	if reference and r.drawn and v ~= "end-off-map" and v ~= "unreferenced" then
		row.ratios[#row.ratios + 1] = r.drawn / reference
	end
	if fresh then
		for i = 1, #SEGS do
			row.segs[i] = row.segs[i] + segs[i]
		end
	end
	if v == "false-connection" then
		problems[#problems + 1] = format(
			"false connection %s: (%.1f, %.1f, %s) -> (%.1f, %.1f, %s), cost %s, drawn %s, navmesh %s, no-walk segments %d",
			name,
			w[3],
			w[4],
			tostring(w[5]),
			w[6],
			w[7],
			tostring(w[8]),
			r.cost and format("%.1f", r.cost) or "none",
			r.drawn and format("%.1f", r.drawn) or "none",
			reference and format("%.1f", reference) or "none",
			segs[4]
		)
	end
end

local function line(row)
	table.sort(row.ratios)
	local n = #row.ratios
	local v = row.verdicts
	return format(
		"%-11s %5d %8d %8d %8d %8d %8d %8s %8s %8s %6d %6d %6d %6d",
		row.kind,
		row.pairs,
		v["false-connection"] or 0,
		row.shorter,
		v["missing-shortcut"] or 0,
		v["no-route"] or 0,
		(v["end-off-map"] or 0) + (v["unreferenced"] or 0),
		n > 0 and format("%.3f", (row.ratios[math.floor((n + 1) / 2)] + row.ratios[math.ceil((n + 1) / 2)]) / 2) or "-",
		n > 0 and format("%.3f", row.ratios[math.ceil(0.9 * n)]) or "-",
		n > 0 and format("%.3f", row.ratios[n]) or "-",
		row.segs[1] + row.segs[2],
		row.segs[3],
		row.segs[4],
		row.segs[5]
	)
end
local all = { kind = "all", pairs = 0, shorter = 0, verdicts = {}, ratios = {}, segs = { 0, 0, 0, 0, 0, 0 } }
print(
	format(
		"%-11s %5s %8s %8s %8s %8s %8s %8s %8s %8s %6s %6s %6s %6s",
		"kind",
		"pairs",
		"false",
		"shorter",
		"shortcut",
		"no-route",
		"unjudged",
		"ratio50",
		"ratio90",
		"ratiomax",
		"onmesh",
		"bend",
		"nowalk",
		"offmesh"
	)
)
for _, kind in ipairs(kinds) do
	local row = rows[kind]
	all.pairs = all.pairs + row.pairs
	all.shorter = all.shorter + row.shorter
	for k, n in pairs(row.verdicts) do
		all.verdicts[k] = (all.verdicts[k] or 0) + n
	end
	for _, x in ipairs(row.ratios) do
		all.ratios[#all.ratios + 1] = x
	end
	for i = 1, #SEGS do
		all.segs[i] = all.segs[i] + row.segs[i]
	end
	print(line(row))
end
print(line(all))
if stale > 0 then
	print(
		format(
			"%d routes changed since the fixture: their segment counts are left out; rerun tools/route_truth.py",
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
assert(
	#problems == 0,
	#problems .. " route truth failures:\n" .. table.concat(problems, "\n", 1, math.min(#problems, 40))
)
