-- Routing/Mesh.lua on the crop fixture (tests/mesh_fixture.py) against tools/nav_reference.py's Detour walks: the
-- length ratio per pair, each walk checked to stay on the mesh, each walk's search cost and heap peak (tiles decoded
-- included, measured on the long walks only since a count hook keeps LuaJIT from compiling), and each tile's
-- resident heap. Needs MESH_CROP, the fixture's directory; without it the spec has nothing to read and says so.
-- Detour's walk (A* between portal midpoints, then the funnel) is not the shortest, so the exact walk is at most as
-- long: a ratio above 1 is a defect, below 1 the reference's detour.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local ns = env.load()
local Mesh, T = ns.Mesh, ns.MeshTile
local dir = env.crop()
if not dir then
	print("mesh crop: MESH_CROP is not set, skipped")
	return
end
T.limit = 64
io.stdout:setvbuf("line")

-- Without S3 edges out of gates (the fixture writes them only from tools/baker/mesh_costs.lua's output; fall edges
-- alone join no tiles) the gate graph cannot join three tiles, so walks search every tile, and a pair with no reference
-- walk would be an exhaustive search: skipped.
local edges = false
for row = 52, 55 do
	for col = 31, 35 do
		local tile = T.Get(0, row, col)
		if tile then
			T.Graph(tile)
			for n = 1, tile.nnodes do
				edges = edges or (tile.node[n] == 0 and tile.first[n] < tile.first[n + 1])
			end
		end
	end
end
local opts = edges and {} or { corridor = false }

-- The farthest any point of the walk lies from the mesh, sampled every tenth of a yard (yards).
local function offMesh(points)
	local worst = 0
	for i = 2, #points do
		local a, b = points[i - 1], points[i]
		if not b.fall then
			local n = math.max(1, math.ceil(math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2) * 10))
			for k = 0, n do
				local x, y = a.x + (b.x - a.x) * k / n, a.y + (b.y - a.y) * k / n
				local tile = T.Get(0, 31 - math.floor(x / T.TILE), 31 - math.floor(y / T.TILE))
				local d = math.huge
				if tile then
					T.Geometry(tile)
					local _, near = T.Locate(tile, x * T.STEPS, y * T.STEPS)
					d = near / T.STEPS
				end
				worst = math.max(worst, d)
			end
		end
	end
	return worst
end

local ratios, misses, long, skipped = {}, 0, {}, 0
print("ref yd    mesh yd   ratio   off-mesh yd  expansions  tiles  ms       tags")
local function pair(v)
	local a = { x = tonumber(v[1]), y = tonumber(v[2]), z = tonumber(v[3]) }
	local b = { x = tonumber(v[4]), y = tonumber(v[5]), z = tonumber(v[6]) }
	local ref, tags = tonumber(v[7]), v[9]
	local want = tags:match("long(%d+)")
	collectgarbage("collect")
	local before = collectgarbage("count")
	local peak = before
	if want then
		debug.sethook(function()
			peak = math.max(peak, collectgarbage("count"))
		end, "", 1000000)
	end
	local started = os.clock()
	local walk = Mesh.Walk(0, a, b, opts)
	local ms = (os.clock() - started) * 1000
	debug.sethook()
	local row = { ref = ref, tags = tags, ms = ms, kb = math.max(peak, collectgarbage("count")) - before }
	if walk then
		row.length, row.expanded, row.tiles = walk.length, walk.stats.expanded, walk.stats.tiles
		row.off = offMesh(walk.points)
		if ref then
			row.ratio = walk.length / ref
			ratios[#ratios + 1] = row.ratio
		end
	end
	if (ref ~= nil) ~= (walk ~= nil) then
		misses = misses + 1
	end
	print(
		string.format(
			"%-9s %-9s %-7s %-12s %-11s %-6s %-8.0f %s",
			row.ref and string.format("%.1f", row.ref) or "-",
			row.length and string.format("%.1f", row.length) or "-",
			row.ratio and string.format("%.4f", row.ratio) or "-",
			row.off and string.format("%.4f", row.off) or "-",
			row.expanded or "-",
			row.tiles or "-",
			row.ms,
			row.tags
		)
	)
	if want then
		long[want] = row
	end
end

for line in io.lines(dir .. "/pairs.tsv") do
	local v = {}
	for w in line:gmatch("%S+") do
		v[#v + 1] = w
	end
	if v[7] ~= "-" or edges then
		pair(v)
	else
		skipped = skipped + 1
	end
end
if skipped > 0 then
	print(
		string.format(
			"%d pairs without a reference walk skipped: no gate edges to answer them without searching",
			skipped
		)
	)
end

table.sort(ratios)
local sum = 0
for _, x in ipairs(ratios) do
	sum = sum + x
end
print(
	string.format(
		"mesh crop: %d pairs, ratio min %.4f median %.4f mean %.4f max %.4f, %d reachability mismatches",
		#ratios,
		ratios[1],
		ratios[math.ceil(#ratios / 2)],
		sum / #ratios,
		ratios[#ratios],
		misses
	)
)
for _, want in ipairs({ "1500", "2400" }) do
	local r = long[want]
	if r then
		print(
			string.format(
				"long %s: %.1f yd (ref %.1f), %d expansions, %.0f ms, heap peak %.1f MB over the start, %d tiles held",
				want,
				r.length or 0,
				r.ref or 0,
				r.expanded or 0,
				r.ms,
				r.kb / 1024,
				r.tiles or 0
			)
		)
	end
end
local open, roots = Mesh.Size()
print(string.format("search arrays: %d nodes open at most, %d roots at most", open, roots))

-- Each tile's heap once indexed for a walk (geometry, gates and binding, the gate graph, the locate buckets).
T.Clear()
local sizes = {}
for row = 52, 55 do
	for col = 31, 35 do
		collectgarbage("collect")
		local before = collectgarbage("count")
		local tile = T.Get(0, row, col)
		if tile then
			T.Bind(tile)
			T.Graph(tile)
			T.Locate(tile, tile.gx + 4000, tile.gy + 4000)
			collectgarbage("collect")
			sizes[#sizes + 1] = { kb = collectgarbage("count") - before, nt = tile.nt, key = row * 100 + col }
		end
	end
end
table.sort(sizes, function(p, q)
	return p.kb < q.kb
end)
print(
	string.format(
		"resident tile: %d tiles, %.0f KB median, %.0f KB largest (%d triangles)",
		#sizes,
		sizes[math.ceil(#sizes / 2)].kb,
		sizes[#sizes].kb,
		sizes[#sizes].nt
	)
)
for _, x in ipairs(ratios) do
	assert(x <= 1 + 1e-9, "a mesh walk is longer than Detour's")
end
