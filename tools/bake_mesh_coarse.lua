-- The long-range walking layer (docs/nav-format.md 9): per map, the entrances of every map square (ADT, 4 x 4 tiles)
-- with the walking cost between each pair inside the square and across each seam, and each fixed place's cost to and
-- from its square's entrances. Searched with the runtime's own gate graph (Routing/MeshCorridor.lua) as a swimmer
-- with falls, the batch searches' terms. Run from the repo root on a pack tools/baker/mesh_blocks.py wrote:
--     luajit tools/bake_mesh_coarse.lua PACK [MAP] > OUT
-- OUT holds, per map, a line "map ID BYTES" and then that many bytes; tools/baker/mesh_coarse.py indexes them into
-- Data/MeshCoarse.lua.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")

local pack = assert(arg[1], "usage: luajit tools/bake_mesh_coarse.lua PACK [MAP]")
local only = tonumber(arg[2])
local ns = env.load()
for _, file in ipairs({
	"Data/Routes.lua",
	"Data/Transports.lua",
	"Data/Taxi.lua",
	"Data/Portals.lua",
	"Data/Teleports.lua",
}) do
	assert(loadfile(file))("ShortestPathForever", ns)
end
env.unpack(pack)
local T, W, Mesh = ns.MeshTile, ns.MeshWalk, ns.Mesh
local C0 = ns.MeshCoarse
local floor, char = math.floor, string.char
local KEY, STEPS, ROW, SWIM = Mesh.KEY, T.STEPS, T.ROW, T.SWIM

-- the swimmer's rate, as Routing/MeshPath.lua rates a search with no hazard profile
local function rate(tile, t)
	return T.class(tile, t) >= 2 and SWIM or 1
end
local OPTS = { falls = true, swim = true, rate = rate }
-- a seam crossing's key is entrance a * CROSS + entrance b: above any entrance count
local CROSS = 2 ^ 20

local out = {}
local function u8(v)
	assert(v >= 0 and v < 256 and v == floor(v), v)
	out[#out + 1] = char(v)
end
local function u16(v)
	assert(v >= 0 and v < 65536 and v == floor(v), v)
	out[#out + 1] = char(v % 256, floor(v / 256))
end
local function varint(v)
	assert(v >= 0 and v == floor(v), v)
	while v >= 128 do
		out[#out + 1] = char(v % 128 + 128)
		v = floor(v / 128)
	end
	out[#out + 1] = char(v)
end

-- A binary heap of (cost, id) for the Dijkstras below.
local function dijkstra(seeds, edges)
	local d, done = {}, {}
	local hc, hi, n = {}, {}, 0
	local function push(c, id)
		n = n + 1
		local j = n
		while j > 1 do
			local p = floor(j / 2)
			if hc[p] <= c then
				break
			end
			hc[j], hi[j] = hc[p], hi[p]
			j = p
		end
		hc[j], hi[j] = c, id
	end
	for id, c in pairs(seeds) do
		d[id] = c
		push(c, id)
	end
	while n > 0 do
		local c, u = hc[1], hi[1]
		local lc, li = hc[n], hi[n]
		hc[n], hi[n], n = nil, nil, n - 1
		if n > 0 then
			local j = 1
			while true do
				local l, s = 2 * j, j
				local sc = lc
				if l <= n and hc[l] < sc then
					s, sc = l, hc[l]
				end
				if l + 1 <= n and hc[l + 1] < sc then
					s = l + 1
				end
				if s == j then
					break
				end
				hc[j], hi[j] = hc[s], hi[s]
				j = s
			end
			hc[j], hi[j] = lc, li
		end
		if not done[u] and c <= d[u] then
			done[u] = true
			local e = edges[u]
			if e then
				for i = 1, #e, 2 do
					local v, nc = e[i], c + e[i + 1]
					if not d[v] or nc < d[v] then
						d[v] = nc
						push(nc, v)
					end
				end
			end
		end
	end
	return d
end

local places = assert(loadfile("tools/walk_places.lua"))(ns)
local maps = {}
for map in pairs(ShortestPathForeverMesh) do
	if not only or map == only then
		maps[#maps + 1] = map
	end
end
table.sort(maps)
for _, map in ipairs(maps) do
	local stats = { searches = 0, expanded = 0, middle = 0, runDrawn = 0 }
	local squares, list = {}, {}
	for key in pairs(ShortestPathForeverMesh[map].index) do
		local s = C0.Square(floor(key / ROW), key % ROW)
		if not squares[s] then
			squares[s] = true
			list[#list + 1] = s
		end
	end
	table.sort(list)
	-- the entrances { id, node (gate-graph id), square, x, y (global steps) }, by node in entOf, and the ways that leave
	-- their square as { from, to, cost }
	local ents, entOf, pending, offOut, offIn = {}, {}, {}, {}, {}
	local inner = {}
	local placed = {}
	local C = W.corridor(map, OPTS, stats)
	for _, place in ipairs(places[map] or {}) do
		local p = place.point
		local row, col = T.At(p.x, p.y)
		local s = C0.Square(row, col)
		if squares[s] then
			placed[s] = placed[s] or {}
			table.insert(placed[s], place)
		end
	end
	for si, s in ipairs(list) do
		local keys, graphs = {}, {}
		for r, c in C0.Tiles(s) do
			local g = C.graph(r, c)
			if g then
				graphs[#graphs + 1] = g
				keys[g.key] = true
			end
		end
		-- the square's gate graph as id -> { to, cost, ... }, its reverse, and its border nodes in node order: a node
		-- with a way into another square, or one another square's way lands on
		local adj, radj, border, side = {}, {}, {}, {}
		local function link(u, v, c)
			adj[u] = adj[u] or {}
			local e = adj[u]
			e[#e + 1], e[#e + 2] = v, c
			radj[v] = radj[v] or {}
			e = radj[v]
			e[#e + 1], e[#e + 2] = u, c
		end
		for _, g in ipairs(graphs) do
			assert(g.nnodes <= C0.NODES, "a tile with more nodes than the layer keeps")
			for n = 0, g.nnodes - 1 do
				local u = g.key * KEY + n
				local x, y = C.at(g, n)
				local isBorder = false
				C.expand(g, n, x, y, function(og, m, cost)
					local v = og.key * KEY + m
					if keys[og.key] then
						link(u, v, cost)
					else
						isBorder = true
						side[u] = side[u] or C0.Square(floor(og.key / ROW), og.key % ROW)
						pending[#pending + 1] = { u, v, cost }
					end
				end)
				C.expandIn(g, n, x, y, function(og)
					if not keys[og.key] then
						isBorder = true
						side[u] = side[u] or C0.Square(floor(og.key / ROW), og.key % ROW)
					end
				end)
				if isBorder then
					border[#border + 1] = u
				end
			end
		end
		-- entrances: the border nodes grouped by their tile, the square they lead to and mutual reach, each group's first
		-- node its entrance. A group spans one tile's seam, not the square's: a seam-wide group sends every crossing
		-- through one node, a detour of hundreds of yards on a long seam. A border node's offsets are its walk from and
		-- to its entrance, charged on the seam crossings, so a way through the layer is a real walk: its cost bounds the
		-- exact cost from above.
		local list2, dist, rdist = {}, {}, {}
		for _, u in ipairs(border) do
			local own
			for _, e in ipairs(list2) do
				if
					e.side == side[u]
					and floor(e.node / KEY) == floor(u / KEY)
					and dist[e.node][u]
					and rdist[e.node][u]
				then
					own = e
					break
				end
			end
			if not own then
				local x, y = C.at(C.graphOf(u), u % KEY)
				own = { node = u, square = s, side = side[u], x = x, y = y }
				list2[#list2 + 1] = own
				ents[#ents + 1] = own
				own.id = #ents
				dist[u] = dijkstra({ [u] = 0 }, adj)
				rdist[u] = dijkstra({ [u] = 0 }, radj)
			end
			entOf[u] = own
			offOut[u], offIn[u] = dist[own.node][u], rdist[own.node][u]
		end
		-- a way a to b is kept unless a walk through another entrance c costs no more than one code step over it
		-- (MeshCoarse.RATIO): the codes cannot tell the two apart, and the search finds the cost through c.
		for _, a in ipairs(list2) do
			local row, da = {}, dist[a.node]
			for j, b in ipairs(list2) do
				local ab = a ~= b and da[b.node]
				if ab then
					for _, c in ipairs(list2) do
						local ac, cb = da[c.node], dist[c.node][b.node]
						if c ~= a and c ~= b and ac and cb and ac + cb <= ab * C0.RATIO then
							ab = nil
							break
						end
					end
				end
				row[j] = ab or nil
			end
			inner[a.id] = row
		end
		-- each fixed place in the square: its cost to and from every entrance, its tile's search out to the tile's
		-- nodes and on through the square
		for _, place in ipairs(placed[s] or {}) do
			Mesh.Begin(map, { falls = true })
			local ends = W.place(map, place.point)
			Mesh.Release()
			if ends then
				local tile = ends[1].tile
				local nodes, at = {}, {}
				for n, q in pairs(W.tileNodes(map, tile) or {}) do
					if q then
						nodes[#nodes + 1] = { tile = tile, t = q.t, x = q.x, y = q.y }
						at[#nodes] = tile.key * KEY + n
					end
				end
				local fwd = C.spread({ [tile.key] = true }, ends, nodes, {})
				local back = C.spread({ [tile.key] = true }, ends, nodes, { reverse = true })
				local fs, bs = {}, {}
				for k, id in pairs(at) do
					fs[id], bs[id] = fwd.cost[k], back.cost[k]
				end
				place.to, place.from = dijkstra(fs, adj), dijkstra(bs, radj)
				place.list, place.ends = list2, ends
				place.square = s
			end
		end
		C.keep({})
		if si % 50 == 0 then
			collectgarbage()
			io.stderr:write(("map %d: %d of %d squares, %d entrances\n"):format(map, si, #list, #ents))
		end
	end

	-- The blob (docs/nav-format.md 9.1): squares and their entrances, the cost matrices, the seam crossings, the places.
	out = {}
	u16(#list)
	local count = {}
	for _, e in ipairs(ents) do
		count[e.square] = (count[e.square] or 0) + 1
	end
	for _, s in ipairs(list) do
		u16(s)
		u16(count[s] or 0)
	end
	-- each entrance's tile node, x and y as u16 columns, every entrance's low bytes then every high byte: the columns
	-- deflate far better than rows
	local fields = { {}, {}, {} }
	for i, e in ipairs(ents) do
		local n, key = e.node % KEY, floor(e.node / KEY)
		local r, c = floor(key / ROW), key % ROW
		e.qx, e.qy = C0.Quantize(e.square, e.x, e.y)
		fields[1][i], fields[2][i], fields[3][i] = ((r % 4) * 4 + c % 4) * C0.NODES + n, e.qx, e.qy
		e.x, e.y = C0.Place(e.square, e.qx, e.qy)
	end
	for _, f in ipairs(fields) do
		for _, v in ipairs(f) do
			assert(v >= 0 and v < 65536 and v == floor(v), v)
			out[#out + 1] = char(v % 256)
		end
		for _, v in ipairs(f) do
			out[#out + 1] = char(floor(v / 256))
		end
	end
	-- the inner ways: every row's reach bits first, then every row's codes
	local codes = {}
	local first = 1
	for _, s in ipairs(list) do
		local last = first
		while ents[last + 1] and ents[last + 1].square == s do
			last = last + 1
		end
		if ents[first] and ents[first].square == s then
			for i = first, last do
				local row, bits, bit = inner[i], 0, 1
				for j = first, last do
					if row[j - first + 1] then
						bits = bits + bit
					end
					bit = bit * 2
					if bit == 256 or j == last then
						u8(bits)
						bits, bit = 0, 1
					end
				end
				local bitsAt = #out
				for j = first, last do
					local c = row[j - first + 1]
					if c then
						local q = C0.Code(c, ents[i].x, ents[i].y, ents[j].x, ents[j].y)
						u8(q)
						if q == C0.ESCAPE then
							varint(floor(c / STEPS * 4 + 0.5))
						end
					end
				end
				for k = bitsAt + 1, #out do
					codes[#codes + 1] = out[k]
					out[k] = nil
				end
			end
			first = last + 1
		end
	end
	for _, c in ipairs(codes) do
		out[#out + 1] = c
	end
	-- crossings: entrance a to entrance b
	local cross = {}
	for _, p in ipairs(pending) do
		local a, b = entOf[p[1]], entOf[p[2]]
		if a and b then
			local c = offOut[p[1]] + p[3] + offIn[p[2]]
			local k = a.id * CROSS + b.id
			if not cross[k] or c < cross[k] then
				cross[k] = c
			end
		end
	end
	local keys = {}
	for k in pairs(cross) do
		keys[#keys + 1] = k
	end
	table.sort(keys)
	-- as three columns, each after its length in bytes: the step in entrance from, entrance to against from, and the
	-- cost coded as the inner ways' are
	varint(#keys)
	local main, columns = out, { {}, {}, {} }
	local prev = 0
	for _, k in ipairs(keys) do
		local a, b = floor(k / CROSS), k % CROSS
		out = columns[1]
		varint(a - prev)
		prev = a
		local d = b - a
		out = columns[2]
		varint(d >= 0 and d * 2 or -d * 2 - 1)
		out = columns[3]
		local ea, eb = ents[a], ents[b]
		local q = C0.Code(cross[k], ea.x, ea.y, eb.x, eb.y)
		u8(q)
		if q == C0.ESCAPE then
			varint(floor(cross[k] / STEPS * 4 + 0.5))
		end
	end
	out = main
	for _, column in ipairs(columns) do
		local text = table.concat(column)
		varint(#text)
		out[#out + 1] = text
	end
	-- places: key, point (tenths of a yard), then cost to and from each entrance of its square
	local done = {}
	for _, s in ipairs(list) do
		for _, place in ipairs(placed[s] or {}) do
			if place.list then
				done[#done + 1] = place
			end
		end
	end
	varint(#done)
	for _, place in ipairs(done) do
		u8(#place.key)
		out[#out + 1] = place.key
		local qx, qy = C0.PlaceKey(place.point)
		varint(qx)
		varint(qy)
		u16(place.square)
		for _, e in ipairs(place.list) do
			local a, b = place.to[e.node], place.from[e.node]
			varint(a and floor(a / STEPS * 4 + 0.5) + 1 or 0)
			varint(b and floor(b / STEPS * 4 + 0.5) + 1 or 0)
		end
	end
	for _, place in ipairs(done) do
		assert(not place.point.band, "a fixed anchor must have no floor band")
		local identity = C0.PlaceIdentity(place.point)
		u8(#place.key)
		out[#out + 1] = place.key
		u8(#identity)
		out[#out + 1] = identity
	end
	local blob = table.concat(out)
	io.write(("map %d %d\n"):format(map, #blob), blob)
	io.stderr:write(
		("map %d: %d squares, %d entrances, %d crossings, %d places, %d bytes\n"):format(
			map,
			#list,
			#ents,
			#keys,
			#done,
			#blob
		)
	)
end
