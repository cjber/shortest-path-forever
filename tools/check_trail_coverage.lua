-- Polestar (Fitz and Leffe) matches players' recorded XY trails to its walking grid. Each exported level is the
-- matched node's height. These checks compare the shipped walking maps with those levels in each capital.
--
--   1. SAMPLES: each trail record's Nav cell must hold a node within 3 yd of the matched height (the bake's own
--      same-layer limit, Grid.surface plus gap < 3). A failure is off map (no node in the cell) or a height gap.
--   2. PAIRS: every 8-adjacent pair of trail records whose heights differ by 3 yd or less must be walkable between
--      its two cell centres at those heights. Path.FindSync snaps the ends (6 cells, 10 yd), so this asks what the
--      runtime router can do, not what the bake stored node to node.
--
-- FindSync is the expensive half. Every city checks at most PAIRS_CAP pairs, taken at a fixed stride over a
-- deterministic order (clusters sorted, records in their stored order), and prints the stride it used.
--
-- A city passes while it is within tools/trail_coverage_allow.lua. The allowance holds the counts measured when the
-- check landed, so it passes on the current Nav; the baker work tightens it toward the real residual.
--
-- Usage: luajit tools/check_trail_coverage.lua [city ...]   (default: every city below)
--        SPF_TRAIL_ALLOW_STRICT=1   treat every allowance as zero, to prove the check can fail

local ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local DIGITS = {}
for i = 1, #ALPHABET do
	DIGITS[ALPHABET:byte(i)] = i - 1
end

-- Quarter-yard heights, weighted record counts, 4.17 yd cells from the denormalised Polestar rev.
local function num(s, i)
	local a, b, c = s:byte(i, i + 2)
	return DIGITS[a] * 4096 + DIGITS[b] * 64 + DIGITS[c]
end

-- City discs around the capital hub in the Nav frame (see the analysis behind issue #1628). Darnassus' hub is hand
-- set; the radii come from hub-distance histograms of the trails.
local CITIES = {
	{ name = "Stormwind", map = 0, x = -8832, y = 490, r = 450 },
	{ name = "Ironforge", map = 0, x = -4821, y = -1155, r = 350 },
	{ name = "Undercity", map = 0, x = 1568, y = 268, r = 450 },
	{ name = "Orgrimmar", map = 1, x = 1677, y = -4316, r = 650 },
	{ name = "Thunder Bluff", map = 1, x = -1197, y = 30, r = 450 },
	{ name = "Darnassus", map = 1, x = 9947, y = 2482, r = 450 },
}

-- FindSync pairs per city. The whole check stays within the four minutes the gate allows on one core; each city
-- prints the stride its sample used.
local PAIRS_CAP = 4000
-- What counts as the bake's same layer (CLIMB in tools/baker/gen_nav.py).
local GAP = 3
-- A failing-site bin, as in the analysis: nearby failures are one broken place, not many.
local BIN = 24
local WORST = 10

-- PathGrid keeps its decoder local; expose the pieces this check reads with, without changing the shipped file.
local handle = assert(io.open("Routing/PathGrid.lua"))
local source = handle:read("*a")
handle:close()
source = source .. "\nns.TrailCheck = { State = State, grid = grid, surface = surface }\n"

local ns = {}
for _, map in ipairs({ 0, 1 }) do
	assert(loadfile("tools/load_nav.lua"))(map)
end
assert(loadstring(source, "@Routing/PathGrid.lua"))("ShortestPathForever", ns)
assert(loadfile("Routing/Path.lua"))("ShortestPathForever", ns)
local Grid, Path = ns.TrailCheck, ns.Path
local floor, sqrt, format = math.floor, math.sqrt, string.format

local trails = assert(loadfile("tools/RoadTrails.lua"))()

-- Sorted keys, so every run reads the trails and checks the same pairs in the same order.
local function sortedKeys(t)
	local keys = {}
	for key in pairs(t) do
		keys[#keys + 1] = key
	end
	table.sort(keys)
	return keys
end

-- Every trail record as { k, cell, h, x, y }, in stored order (cell then level), per map.
local function recordsOf(map)
	local st = Grid.State(map)
	local C, ny = st.C, st.ny
	local records = {}
	for _, cluster in ipairs(sortedKeys(trails[map])) do
		local trail = trails[map][cluster]
		local k = cluster - 1
		local kx, ky = floor(k / ny) * C, (k % ny) * C
		for i = 1, #trail, 6 do
			local cell, level = num(trail, i), num(trail, i + 3)
			local h = (floor(level / 4) - 32768) / 4
			records[#records + 1] = {
				k = k,
				cell = cell,
				h = h,
				x = st.x0 + (kx + floor(cell / C) + 0.5) * st.cs,
				y = st.y0 + (ky + cell % C + 0.5) * st.cs,
			}
		end
	end
	return records
end

local byMap = { [0] = recordsOf(0), [1] = recordsOf(1) }

local wanted = {}
for i = 1, #arg do
	wanted[arg[i]:lower()] = true
end

local function distance(a, b, x, y)
	local dx, dy = a - x, b - y
	return sqrt(dx * dx + dy * dy)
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
			records[#records + 1] = r
			local list = index[r.k]
			if not list then
				list = {}
				index[r.k] = list
			end
			list[r.cell] = list[r.cell] or {}
			list[r.cell][#list[r.cell] + 1] = r
		end
	end

	-- SAMPLES.
	local failures, offMap, gapFail = {}, 0, 0
	for _, r in ipairs(records) do
		local node, gap
		if Grid.grid(st, r.k) then
			node, gap = Grid.surface(st, r.k, r.cell, -1, r.h)
		end
		if not node then
			offMap = offMap + 1
			failures[#failures + 1] = { x = r.x, y = r.y, h = r.h }
		elseif gap >= GAP then
			gapFail = gapFail + 1
			failures[#failures + 1] = { x = r.x, y = r.y, h = r.h, gap = gap }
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
						for _, a in ipairs(cells[cell]) do
							for _, b in ipairs(other) do
								if math.abs(a.h - b.h) <= GAP then
									pairList[#pairList + 1] = { a = a, b = b }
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
		if not Path.FindSync(city.map, { x = a.x, y = a.y, z = a.h }, { x = b.x, y = b.y, z = b.h }) then
			misses[#misses + 1] = {
				city = city,
				x = (a.x + b.x) / 2,
				y = (a.y + b.y) / 2,
				h = (a.h + b.h) / 2,
				dist = distance(a.x, a.y, b.x, b.y),
			}
		end
	end

	results[#results + 1] = {
		city = city,
		samples = #records,
		offMap = offMap,
		gapFail = gapFail,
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

print("city             map   samples  off map  gap >= 3  failing   share    pairs  checked  stride  unrouted")
for _, r in ipairs(results) do
	local share = r.samples > 0 and 100 * r.failing / r.samples or 0
	print(
		format(
			"%-16s %3d %9d %8d %9d %8d %7.1f%% %8d %8d %7d %9d",
			r.city.name,
			r.city.map,
			r.samples,
			r.offMap,
			r.gapFail,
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
			"  %-16s map %d  (%.1f, %.1f)  z %.1f  gap %.1f  n %d",
			site.city.name,
			site.city.map,
			site.x,
			site.y,
			site.h,
			site.gap,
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
