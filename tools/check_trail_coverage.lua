-- Polestar (Fitz and Leffe) records where players walked, so its trails say where each capital has ground players use.
-- A record's height is Polestar's own grid node's and is never read. The ground itself comes from the original navmesh:
-- tools/trail_streets.tsv (tools/gen_trail_streets.py) lists the streets, ground and water a player can reach from the
-- city and come back from, inside every recorded 4.17 yd Polestar cell. These checks compare the shipped walking maps
-- with them.
--
--   1. SAMPLES: for each Polestar cell behind a trail record, some street in it must have a map floor in the same Nav
--      cell within 3 yd of its height (the bake's own same-layer limit), and water a swum one. A failure is a gap (a
--      street no floor holds) or bare (no street in the cell).
--   2. PAIRS: for every two 8-adjacent Nav cells with trail records, streets whose heights differ by 3 yd or less must
--      be walkable between the cell centres at those heights. Path.FindSync snaps the ends (6 cells, 10 yd), so this
--      asks what the runtime router can do, not what the bake stored node to node.
--
-- FindSync is the expensive half. Every city checks at most PAIRS_CAP pairs, taken at a fixed stride over a
-- deterministic order (clusters sorted, records in their stored order), and prints the stride it used.
--
-- A city passes while it is within tools/trail_coverage_allow.lua. The allowance holds the counts measured when the
-- check landed, so it passes on the current Nav; the baker work tightens it toward the real residual.
--
-- Usage: luajit tools/check_trail_coverage.lua [city ...]   (default: every city below)
--        SPF_TRAIL_ALLOW_STRICT=1   treat every allowance as zero, to prove the check can fail

local Trail = assert(loadfile("tools/trail_records.lua"))()
local CITIES, sortedKeys = Trail.cities, Trail.sortedKeys

-- FindSync pairs per city. The whole check stays within the four minutes the gate allows on one core; each city
-- prints the stride its sample used.
local PAIRS_CAP = 4000
-- What counts as the bake's same layer (CLIMB in tools/baker/gen_nav.py).
local GAP = 3
-- A map node that is swum.
local SWIM = 2
-- A failing-site bin, as in the analysis: nearby failures are one broken place, not many.
local BIN = 24
local WORST = 10

-- PathGrid keeps its decoder local; expose the pieces this check reads with, without changing the shipped file.
local handle = assert(io.open("Routing/PathGrid.lua"))
local source = handle:read("*a")
handle:close()
source = source .. "\nns.TrailCheck = { State = State, grid = grid }\n"

local ns = {}
for _, map in ipairs({ 0, 1 }) do
	assert(loadfile("tools/load_nav.lua"))(map)
end
assert(loadstring(source, "@Routing/PathGrid.lua"))("ShortestPathForever", ns)
assert(loadfile("Routing/Path.lua"))("ShortestPathForever", ns)
local Grid, Path = ns.TrailCheck, ns.Path
local floor, sqrt, format = math.floor, math.sqrt, string.format

-- Each record's streets per Polestar cell behind it, as { { dx, dy, low, high, water }, ... } with the Nav
-- cell they lie in relative to the record's, by "map:cluster:record".
local streets = {}
for line in io.lines("tools/trail_streets.tsv") do
	local map, cluster, key, columns = line:match("^(%d)\t(%d+)\t(%S+)\t(.+)")
	if map then
		local centres = {}
		for column in columns:gmatch("%S+") do
			local centre = {}
			for digit, ranges in column:gmatch("(%d)=([^;]+)") do
				for water, low, high in ranges:gmatch("(w?)([%d.-]+):([%d.-]+)") do
					centre[#centre + 1] = {
						dx = floor(digit / 3) - 1,
						dy = digit % 3 - 1,
						low = tonumber(low),
						high = tonumber(high),
						water = water == "w",
					}
				end
			end
			centres[#centres + 1] = centre
		end
		streets[map .. ":" .. cluster .. ":" .. key] = centres
	end
end

local byMap = {}
for _, map in ipairs({ 0, 1 }) do
	byMap[map] = Trail.records(map, ShortestPathForeverPathData[map])
end

local wanted = {}
for i = 1, #arg do
	wanted[arg[i]:lower()] = true
end

local function distance(a, b, x, y)
	local dx, dy = a - x, b - y
	return sqrt(dx * dx + dy * dy)
end

-- How far the nearest map floor is from a street's heights, or huge when its Nav cell has none.
local function streetGap(st, r, street)
	local gx = floor(r.k / st.ny) * st.C + floor(r.cell / st.C) + street.dx
	local gy = (r.k % st.ny) * st.C + r.cell % st.C + street.dy
	local k = floor(gx / st.C) * st.ny + floor(gy / st.C)
	local val = Grid.grid(st, k)
	local best = math.huge
	if not val then
		return best
	end
	local z, at, lc = st.z[k], st.at[k], gx % st.C * st.C + gy % st.C
	local node, upper = lc, at[-(lc + 1)]
	while node do
		local value = val[node + 1]
		if value == SWIM or value ~= 0 and not street.water then
			best = math.min(best, math.max(0, street.low - z[node + 1], z[node + 1] - street.high))
		end
		node = upper
		upper = upper and at[upper + 2] == lc and upper + 1 or nil
	end
	return best
end

-- Add the streets in a record's own Nav cell to the cell's, each height once, for its pairs.
local function addStreets(heights, centres)
	for _, centre in ipairs(centres) do
		for _, street in ipairs(centre) do
			if street.dx == 0 and street.dy == 0 then
				heights[(street.low + street.high) / 2] = true
			end
		end
	end
end

-- The worst failing samples per 24 yd site. A site keeps its widest gap as the row it prints.
local function sampleSites(city, failures)
	local sites = {}
	for _, f in ipairs(failures) do
		local key = city.name .. ":" .. floor(f.x / BIN) .. ":" .. floor(f.y / BIN)
		local site = sites[key]
		if not site then
			site = { city = city, x = f.x, y = f.y, h = f.h, gap = f.gap or -1, n = 0 }
			sites[key] = site
		end
		site.n = site.n + 1
		if (f.gap or -1) > site.gap then
			site.x, site.y, site.h, site.gap = f.x, f.y, f.h, f.gap or -1
		end
	end
	local list = {}
	for _, site in pairs(sites) do
		list[#list + 1] = site
	end
	table.sort(list, function(a, b)
		if a.n ~= b.n then
			return a.n > b.n
		end
		if a.gap ~= b.gap then
			return a.gap > b.gap
		end
		return a.city.name < b.city.name or (a.city.name == b.city.name and (a.x < b.x or (a.x == b.x and a.y < b.y)))
	end)
	return list
end

-- What a pair miss prints: its midpoint and the distance the map had to bridge. A miss with a short distance is the
-- sharper defect, so the list is shortest first.
local function siteOrder(a, b)
	if a.dist ~= b.dist then
		return a.dist < b.dist
	end
	return a.city.name < b.city.name or (a.city.name == b.city.name and (a.x < b.x or (a.x == b.x and a.y < b.y)))
end

local allow = assert(loadfile("tools/trail_coverage_allow.lua"))()
if os.getenv("SPF_TRAIL_ALLOW_STRICT") then
	for _, city in ipairs(CITIES) do
		allow[city.name] = { samples = 0, pairs = 0 }
	end
end

local selected = {}
for _, city in ipairs(CITIES) do
	if not next(wanted) or wanted[city.name:lower()] then
		selected[#selected + 1] = city
	end
end
assert(#selected > 0, "no city matched: " .. table.concat(arg, " "))

local results, allSites, allMisses = {}, {}, {}
local allChecked = 0
local over = false
for _, city in ipairs(selected) do
	local st = Grid.State(city.map)
	local C = st.C
	local records, index = {}, {}
	for _, r in ipairs(byMap[city.map]) do
		if distance(r.x, r.y, city.x, city.y) <= city.r then
			r.streets =
				assert(streets[city.map .. ":" .. r.k .. ":" .. r.key], "no streets row: run gen_trail_streets.py")
			records[#records + 1] = r
			index[r.k] = index[r.k] or {}
			index[r.k][r.cell] = index[r.k][r.cell] or { x = r.x, y = r.y, heights = {} }
			addStreets(index[r.k][r.cell].heights, r.streets)
		end
	end

	-- SAMPLES.
	local failures, gapFail, bare = {}, 0, 0
	for _, r in ipairs(records) do
		-- The record is as good as its worst Polestar cell, and a cell as good as its best held street.
		local held, missed = true, nil
		for _, centre in ipairs(r.streets) do
			local best, street
			for _, candidate in ipairs(centre) do
				local gap = streetGap(st, r, candidate)
				if not best or gap < best then
					best, street = gap, candidate
				end
			end
			if not best or best >= GAP then
				held = false
				missed = missed or street and { h = (street.low + street.high) / 2, gap = best }
			end
		end
		if missed then
			gapFail = gapFail + 1
			failures[#failures + 1] = { x = r.x, y = r.y, h = missed.h, gap = missed.gap }
		elseif not held then
			bare = bare + 1
			failures[#failures + 1] = { x = r.x, y = r.y }
		end
	end

	-- PAIRS: east, south, south-east and south-west cover every 8-adjacent cell pair once.
	local pairList = {}
	for _, cluster in ipairs(sortedKeys(index)) do
		local cells = index[cluster]
		for _, cell in ipairs(sortedKeys(cells)) do
			local cx, cy = floor(cell / C), cell % C
			for _, d in ipairs({ { 1, 0 }, { 0, 1 }, { 1, 1 }, { 1, -1 } }) do
				local nx, ny = cx + d[1], cy + d[2]
				if nx < C and ny >= 0 and ny < C then
					local other = cells[nx * C + ny]
					if other then
						for _, ah in ipairs(sortedKeys(cells[cell].heights)) do
							for _, bh in ipairs(sortedKeys(other.heights)) do
								if math.abs(ah - bh) <= GAP then
									pairList[#pairList + 1] = { a = cells[cell], b = other, ah = ah, bh = bh }
								end
							end
						end
					end
				end
			end
		end
	end

	local stride = math.max(1, math.ceil(#pairList / PAIRS_CAP))
	local checked, misses = 0, {}
	for i = 1, #pairList, stride do
		local pair = pairList[i]
		local a, b = pair.a, pair.b
		checked = checked + 1
		if not Path.FindSync(city.map, { x = a.x, y = a.y, z = pair.ah }, { x = b.x, y = b.y, z = pair.bh }) then
			misses[#misses + 1] = {
				city = city,
				x = (a.x + b.x) / 2,
				y = (a.y + b.y) / 2,
				h = (pair.ah + pair.bh) / 2,
				dist = distance(a.x, a.y, b.x, b.y),
			}
		end
	end

	results[#results + 1] = {
		city = city,
		samples = #records,
		gapFail = gapFail,
		bare = bare,
		failing = #failures,
		pairs = #pairList,
		checked = checked,
		stride = stride,
		misses = #misses,
	}
	for _, site in ipairs(sampleSites(city, failures)) do
		allSites[#allSites + 1] = site
	end
	for _, miss in ipairs(misses) do
		allMisses[#allMisses + 1] = miss
	end
	allChecked = allChecked + checked
end

print("city             map   samples      gap     bare  failing   share    pairs  checked  stride  unrouted")
for _, r in ipairs(results) do
	local share = r.samples > 0 and 100 * r.failing / r.samples or 0
	print(
		format(
			"%-16s %3d %9d %8d %8d %8d %7.1f%% %8d %8d %7d %9d",
			r.city.name,
			r.city.map,
			r.samples,
			r.gapFail,
			r.bare,
			r.failing,
			share,
			r.pairs,
			r.checked,
			r.stride,
			r.misses
		)
	)
end

-- The site lists are global so the worst ten are where the map is broken, not one city's worst row.
table.sort(allSites, function(a, b)
	if a.n ~= b.n then
		return a.n > b.n
	end
	if a.gap ~= b.gap then
		return a.gap > b.gap
	end
	return a.city.name < b.city.name or (a.city.name == b.city.name and (a.x < b.x or (a.x == b.x and a.y < b.y)))
end)
print("")
print(format("worst %d failing sample sites (24 yd bins, widest gap):", WORST))
for i = 1, math.min(WORST, #allSites) do
	local site = allSites[i]
	print(
		format(
			"  %-16s map %d  (%.1f, %.1f)  %s  n %d",
			site.city.name,
			site.city.map,
			site.x,
			site.y,
			site.h and format("z %.1f  gap %.1f", site.h, site.gap) or "bare",
			site.n
		)
	)
end

local worstMisses = allMisses
table.sort(worstMisses, siteOrder)
print("")
print(format("worst %d unrouted pairs (shortest distance first):", WORST))
for i = 1, math.min(WORST, #worstMisses) do
	local miss = worstMisses[i]
	print(
		format(
			"  %-16s map %d  (%.1f, %.1f)  z %.1f  dist %.1f",
			miss.city.name,
			miss.city.map,
			miss.x,
			miss.y,
			miss.h,
			miss.dist
		)
	)
end
print(
	format(
		"  %d of %d checked pairs have no route; checked is a deterministic 1-in-stride sample of the adjacent pairs",
		#allMisses,
		allChecked
	)
)

print("")
for _, r in ipairs(results) do
	local limit = allow[r.city.name]
	assert(limit, "no allowance for " .. r.city.name)
	if r.failing > limit.samples or r.misses > limit.pairs then
		over = true
		io.stderr:write(
			format(
				"%s: %d failing samples (allowance %d), %d unrouted pairs (allowance %d)\n",
				r.city.name,
				r.failing,
				limit.samples,
				r.misses,
				limit.pairs
			)
		)
	end
end
if over then
	os.exit(1)
end
