-- Builds mesh tiles in the frozen format (docs/nav-format.md, coding 0) for the mesh specs: triangulated ground with
-- holes, steep triangles, several tiles with their border gates and peers, and falls.
local build = {}

-- The grid (Routing/MeshTile.lua): a tile TILE_STEPS lattice steps a side, its vertices XY_BIAS steps in from its
-- corner, key row * ROW + col, tile (row, col) starting at world x (ORIGIN - row) * TILE_STEPS.
local TILE_STEPS, XY_BIAS, ROW, GRID = 2000, 16, 1000, 256
local ORIGIN = GRID / 2 - 1
build.TILE_STEPS, build.XY_BIAS, build.ROW = TILE_STEPS, XY_BIAS, ROW
local FAR_GROUP = 4 -- tiles a side of a far copies' stream (Routing/MeshTile.lua)

local function varint(n)
	assert(n >= 0 and n == math.floor(n), "varint " .. tostring(n))
	local out = {}
	repeat
		local b = n % 128
		n = math.floor(n / 128)
		out[#out + 1] = string.char(n > 0 and b + 128 or b)
	until n == 0
	return table.concat(out)
end

local function zigzag(n)
	return varint(n >= 0 and n * 2 or -n * 2 - 1)
end

local function i32(v)
	if v < 0 then
		v = v + 4294967296
	end
	return string.char(v % 256, math.floor(v / 256) % 256, math.floor(v / 65536) % 256, math.floor(v / 16777216))
end

-- A tile under construction: verts { ix, iy, iz } (local steps, half yards above z_base), tris { a, b, c } (1-based,
-- counter-clockwise), cls and piece per triangle, falls { step, start, edge, drow, dcol, finish, landing, height, cs }
-- (start and finish 0-based triangles, edge the ledge's edge of start, from corner edge + 1 to the next, landing an
-- { ix, iy } lattice point of finish; height and cs are stored only for a record into another tile, the runtime
-- derives them in the tile), portals { t, e, u, f, both } (1-based triangles, edge e from corner e + 1 to the next: the
-- ledge's triangle and edge and the landing's, and whether the step is walkable both ways). Joins are derived. A
-- record's `derived` (LAND_DERIVED bits: 1 the landing point, 2 the landing triangle) leaves those for the runtime;
-- its `ledge` ({ ix, iy } on start) stores a ledge other than the edge's ledge point.
function build.tile(row, col)
	return {
		row = row,
		col = col,
		verts = {},
		tris = {},
		cls = {},
		piece = {},
		falls = {},
		gates = {},
		portals = {},
		zbase = 0,
	}
end

-- Whether vertices a, b, c of `tile` turn counter-clockwise: a jittered quad that is not convex splits only along its
-- inner diagonal, as a baked mesh never folds a triangle back over its neighbour.
local function turns(tile, a, b, c)
	local p, q, r = tile.verts[a], tile.verts[b], tile.verts[c]
	return (q[1] - p[1]) * (r[2] - p[2]) - (q[2] - p[2]) * (r[1] - p[1]) > 0
end

-- A grid of quads over local steps [x0, x0 + n s] by [y0, y0 + m s], jittered inside by `jitter` steps from `rng` and
-- split along a random diagonal, leaving out quads where skip(i, j) and flagging those where steep(i, j). z(i, j) gives
-- vertex heights in yards. Returns the vertex index grid.
function build.grid(tile, o)
	local vid = {}
	for i = 0, o.n do
		for j = 0, o.m do
			local dx, dy = 0, 0
			if o.jitter and i > 0 and i < o.n and j > 0 and j < o.m then
				dx, dy = o.rng(-o.jitter, o.jitter), o.rng(-o.jitter, o.jitter)
			end
			local h = o.z and o.z(i, j) or 0
			tile.verts[#tile.verts + 1] = { o.x0 + i * o.s + dx, o.y0 + j * o.s + dy, math.floor(h * 2 + 0.5) }
			vid[i * 10000 + j] = #tile.verts
		end
	end
	for i = 0, o.n - 1 do
		for j = 0, o.m - 1 do
			if not (o.skip and o.skip(i, j)) then
				local a, b, c, d =
					vid[i * 10000 + j], vid[(i + 1) * 10000 + j], vid[(i + 1) * 10000 + j + 1], vid[i * 10000 + j + 1]
				local cls = o.steep and o.steep(i, j) and 1 or 0
				local alongAC = o.rng and o.rng(0, 1) == 1
				if not (turns(tile, a, b, d) and turns(tile, b, c, d)) then
					alongAC = true
				elseif not (turns(tile, a, b, c) and turns(tile, a, c, d)) then
					alongAC = false
				end
				local first, second
				if alongAC then
					first, second = { a, b, c }, { a, c, d }
				else
					first, second = { a, b, d }, { b, c, d }
				end
				for _, tri in ipairs({ first, second }) do
					tile.tris[#tile.tris + 1] = tri
					tile.cls[#tile.cls + 1] = cls
					tile.piece[#tile.piece + 1] = o.piece or 0
				end
			end
		end
	end
	return vid
end

-- Gate rows for tiles that share borders: each open edge on a border line, runs of touching edges per side (all one
-- floor and piece here), peers matched by overlap with the neighbour's rows. Call once all tiles are built.
function build.gates(tiles)
	local function edges(tile)
		local count = {}
		for _, tri in ipairs(tile.tris) do
			for e = 1, 3 do
				local a, b = tri[e], tri[e % 3 + 1]
				count[a .. "," .. b] = (count[a .. "," .. b] or 0) + 1
			end
		end
		local bySide = { {}, {}, {}, {} }
		for t, tri in ipairs(tile.tris) do
			for e = 1, 3 do
				local a, b = tri[e], tri[e % 3 + 1]
				if not count[b .. "," .. a] then
					local va, vb = tile.verts[a], tile.verts[b]
					for axis = 0, 1 do
						for low = 0, 1 do
							local line = XY_BIAS + low * TILE_STEPS
							if va[axis + 1] == line and vb[axis + 1] == line then
								local side = axis * 2 + low
								local ua, ub = va[2 - axis], vb[2 - axis]
								local lo, hi, z0, z1 = ua, ub, va[3], vb[3]
								if ua > ub then
									lo, hi, z0, z1 = ub, ua, vb[3], va[3]
								end
								local l = bySide[side + 1]
								l[#l + 1] = { lo = lo, hi = hi, z0 = z0, z1 = z1, t = t }
							end
						end
					end
				end
			end
		end
		return bySide
	end
	for _, tile in pairs(tiles) do
		tile.gates = {}
		local bySide = edges(tile)
		for side = 0, 3 do
			local list = bySide[side + 1]
			table.sort(list, function(p, q)
				return p.lo < q.lo
			end)
			local run
			for _, ed in ipairs(list) do
				if run and math.abs(ed.lo - run.hi) <= 2 then
					run.hi, run.z1 = ed.hi, ed.z1
				else
					run = { side = side, floor = 0, lo = ed.lo, hi = ed.hi, z0 = ed.z0, z1 = ed.z1, peers = {} }
					tile.gates[#tile.gates + 1] = run
				end
			end
		end
	end
	local function beside(row, col, side)
		if side == 0 then
			return row + 1, col
		elseif side == 1 then
			return row - 1, col
		elseif side == 2 then
			return row, col + 1
		end
		return row, col - 1
	end
	for _, tile in pairs(tiles) do
		for _, g in ipairs(tile.gates) do
			local r, c = beside(tile.row, tile.col, g.side)
			local other = tiles[r * ROW + c]
			if other then
				local want = g.side % 2 == 0 and g.side + 1 or g.side - 1
				for h, q in ipairs(other.gates) do
					local lo, hi = math.max(g.lo, q.lo), math.min(g.hi, q.hi)
					if q.side == want and hi - lo >= 2 then
						g.peers[#g.peers + 1] = { h - 1, lo, hi }
					end
				end
			end
		end
	end
end

-- The ledge point of edge e (0-based, from corner e + 1) of triangle t (1-based): the triangle's lattice point nearest
-- the edge's midpoint, ties to the smaller (x, y) (docs/nav-format.md 4.4). Distances in doubled steps stay integers.
function build.ledge(tile, t, e)
	local tri = tile.tris[t]
	local p = {}
	for k = 1, 3 do
		p[k] = tile.verts[tri[k]]
	end
	local a, b = p[e + 1], p[(e + 1) % 3 + 1]
	local mx, my = a[1] + b[1], a[2] + b[2]
	local function inside(x, y)
		for k = 1, 3 do
			local u, v = p[k], p[k % 3 + 1]
			if (v[1] - u[1]) * (y - u[2]) - (v[2] - u[2]) * (x - u[1]) < 0 then
				return false
			end
		end
		return true
	end
	local best, bx, by
	local r = 0
	while not best or (2 * r - 1) * (2 * r - 1) <= best do
		local cx, cy = math.floor(mx / 2), math.floor(my / 2)
		for x = cx - r, cx + r + 1 do
			for y = cy - r, cy + r + 1 do
				if inside(x, y) then
					local d = (2 * x - mx) ^ 2 + (2 * y - my) ^ 2
					if not best or d < best or d == best and (x < bx or x == bx and y < by) then
						best, bx, by = d, x, y
					end
				end
			end
		end
		r = r + 1
	end
	return { bx, by }
end

-- The tile's blob: vertices renumbered in first use, corners rotated smallest first. S3 holds the steps and falls, one
-- link row each, in the order given, which must be by stored ledge edge key (docs/nav-format.md 4.4), the
-- `incoming` list { drow, dcol, record, finish, landing } (other tiles' records landing here, record 0-based) and, as
-- node list, the gates, the ledge of each record into another tile and each incoming landing; `edges`
-- { from, to, cs, flag } when given. The reach (docs/nav-format.md 4.5) is tile.comp (per triangle) with tile.ncomp and
-- tile.arcs { from, to, falls } when given; otherwise every triangle off steep ground is component 1, joined both ways
-- to every node, which over-approximates any walk and so prunes no node.
-- The runtime's mesh modules, loaded once, for reading a built tile back (its portals).
local loaded
local function mesh()
	loaded = loaded or require("mesh_env").load()
	return loaded
end

function build.blob(tile, edges, incoming)
	local new, order, rot, tris = {}, {}, {}, {}
	for t, tri in ipairs(tile.tris) do
		local best, r = math.huge, 1
		for k = 1, 3 do
			local v = new[tri[k]] or math.huge
			if v < best then
				best, r = v, k
			end
		end
		rot[t] = r - 1
		local out = {}
		for k = 0, 2 do
			local v = tri[(r - 1 + k) % 3 + 1]
			if not new[v] then
				order[#order + 1] = v
				new[v] = #order - 1
			end
			out[k + 1] = new[v]
		end
		tris[t] = out
	end
	local s1 = {}
	local px, py, pz = 0, 0, 0
	for _, v in ipairs(order) do
		local p = tile.verts[v]
		s1[#s1 + 1] = zigzag(p[1] - px) .. zigzag(p[2] - py) .. zigzag(p[3] - pz)
		px, py, pz = p[1], p[2], p[3]
	end
	local high = -1
	for _, tri in ipairs(tris) do
		for _, v in ipairs(tri) do
			if v > high then
				assert(v == high + 1)
				high = v
				s1[#s1 + 1] = varint(0)
			else
				s1[#s1 + 1] = varint(high - v + 1)
			end
		end
	end
	local npieces = 0
	for t = 1, #tris do
		s1[#s1 + 1] = string.char(tile.cls[t])
		npieces = math.max(npieces, tile.piece[t] + 1)
	end
	for t = 1, #tris do
		s1[#s1 + 1] = varint(tile.piece[t])
	end
	for t = 1, #tris do
		s1[#s1 + 1] = varint(tile.comp and tile.comp[t] or tile.cls[t] == 1 and 0 or 1)
	end
	local s2 = {}
	for _, g in ipairs(tile.gates) do
		s2[#s2 + 1] = varint(g.side + g.floor * 4) .. varint(g.lo) .. varint(g.hi) .. varint(g.z0) .. varint(g.z1)
		s2[#s2 + 1] = varint(#g.peers)
		for _, p in ipairs(g.peers) do
			s2[#s2 + 1] = varint(p[1]) .. varint(p[2]) .. varint(p[3])
		end
	end
	local portals = {}
	for i, q in ipairs(tile.portals) do
		local kl, kd = (q[1] - 1) * 3 + (q[2] - rot[q[1]]) % 3, (q[3] - 1) * 3 + (q[4] - rot[q[3]]) % 3
		portals[i] = { kl, kd, q[5] and 1 or 0 }
	end
	table.sort(portals, function(p, q)
		return p[1] < q[1]
	end)
	-- S3 columns in stored order (mesh_sections.S3_COLUMNS); a row per record, so columns 5 and 6 (landing codes and
	-- escapes) stay empty, and every landing is stored (LAND_DERIVED 0) unless the record's `derived` says otherwise
	local KEYS, COUNTS, FLAGS, FIRST, FAR, LAND_DERIVED, DX, DY = 1, 2, 3, 4, 7, 8, 9, 10
	local INC_TILE, INC_REF, INC_LAND, NODE_KIND, NODE_REF = 11, 12, 13, 14, 15
	local EDGE_ENDS, EDGE_COST, EDGE_FLAG, ARC_ENDS, ARC_FLAG = 16, 17, 18, 19, 20
	local col, ledges, far = {}, {}, { {}, {}, {} } -- far: the far copy's ledge flags, points, heights and costs
	for c = 1, 20 do
		col[c] = {}
	end
	local function put(c, v)
		col[c][#col[c] + 1] = v
	end
	local prevKey = 0
	for i, f in ipairs(tile.falls) do
		local key = f.start * 3 + (f.edge - rot[f.start + 1]) % 3
		assert(key >= prevKey, "falls out of ledge edge key order at record " .. i)
		local ledge = build.ledge(tile, f.start + 1, f.edge)
		local moved = f.ledge and (f.ledge[1] ~= ledge[1] or f.ledge[2] ~= ledge[2])
		local here = f.drow == 0 and f.dcol == 0
		put(KEYS, varint(key - prevKey))
		put(COUNTS, varint(1))
		local flags = string.char((f.step and 1 or 0) + (f.drow + 1) * 2 + (f.dcol + 1) * 8)
		put(FLAGS, flags)
		local derived = f.derived or 0
		if derived < 2 then
			put(FIRST, zigzag(f.finish - f.start))
		end
		put(LAND_DERIVED, string.char(derived + (moved and 4 or 0)))
		if moved then
			put(DX, zigzag(f.ledge[1] - ledge[1]))
			put(DY, zigzag(f.ledge[2] - ledge[2]))
			ledge = f.ledge
		end
		if derived % 2 == 0 then
			put(DX, zigzag(f.landing[1] - ledge[1] - f.drow * 8000))
			put(DY, zigzag(f.landing[2] - ledge[2] - f.dcol * 8000))
		end
		if not here then
			local values = varint(math.floor(math.max(f.height, 0) * 4 + 0.5)) .. varint(f.cs)
			put(FAR, values)
			ledges[#ledges + 1] = i - 1
			table.insert(far[1], flags)
			table.insert(far[2], varint(ledge[1]) .. varint(ledge[2]))
			table.insert(far[3], values)
		end
		prevKey = key
	end
	incoming = incoming or {}
	for _, inc in ipairs(incoming) do
		put(INC_TILE, zigzag(inc.drow) .. zigzag(inc.dcol))
		put(INC_REF, varint(inc.record) .. varint(inc.finish))
		put(INC_LAND, varint(inc.landing[1]) .. varint(inc.landing[2]))
	end
	local nodes = 0
	local function node(kind, ref)
		put(NODE_KIND, string.char(kind))
		put(NODE_REF, varint(ref))
		nodes = nodes + 1
	end
	for g = 0, #tile.gates - 1 do
		node(0, g)
	end
	for _, i in ipairs(ledges) do
		node(1, i)
	end
	for i = 0, #incoming - 1 do
		node(3, i)
	end
	edges = edges or {}
	table.sort(edges, function(p, q)
		if p[1] ~= q[1] then
			return p[1] < q[1]
		end
		return p[2] < q[2]
	end)
	local prev = 0
	for _, e in ipairs(edges) do
		put(EDGE_ENDS, varint(e[1] - prev) .. varint(e[2]))
		put(EDGE_COST, varint(e[3]))
		put(EDGE_FLAG, string.char(e[4]))
		prev = e[1]
	end
	local ncomp, arcs = tile.ncomp or 1, tile.arcs
	if not arcs then
		arcs = {}
		local gates, outs = #tile.gates, #ledges
		for n = 0, nodes - 1 do
			if n < gates + outs then
				arcs[#arcs + 1] = { 1, 2 + n }
			end
			if n < gates or n >= gates + outs then
				arcs[#arcs + 1] = { 2 + n, 1 }
			end
		end
	end
	table.sort(arcs, function(p, q)
		if p[1] ~= q[1] then
			return p[1] < q[1]
		end
		return p[2] < q[2]
	end)
	prev = 0
	for _, a in ipairs(arcs) do
		put(ARC_ENDS, varint(a[1] - prev) .. varint(a[2]))
		put(ARC_FLAG, string.char(a[3] and 1 or 0))
		prev = a[1]
	end
	local s3 = {}
	for c = 1, 20 do
		col[c] = table.concat(col[c])
		s3[c] = varint(#col[c])
	end
	for c = 1, 20 do
		s3[#s3 + 1] = col[c]
	end
	local counts = {
		#order,
		#tris,
		npieces,
		#tile.gates,
		#tile.falls,
		#incoming,
		nodes,
		#edges,
		ncomp,
		#arcs,
		#portals,
	}
	local s0 = {}
	for i, n in ipairs(counts) do
		s0[i] = varint(n)
	end
	local function assemble(flags, sections)
		local head = "SPM1" .. string.char(10, 0, (#tile.falls > 0 and 1 or 0) + flags) .. i32(tile.zbase)
		for _, s in ipairs(sections) do
			head = head .. varint(#s)
		end
		return head .. table.concat(sections)
	end
	-- the far copy (docs/nav-format.md 4.6): gate rows, the graph columns and the ledge columns
	local farCounts, farColumns = { 0, 0, 0, #tile.gates, #ledges, #incoming, nodes, #edges, 0, 0, 0 }, {}
	for c = INC_TILE, EDGE_FLAG do
		farColumns[#farColumns + 1] = col[c]
	end
	for c = 1, 3 do
		farColumns[#farColumns + 1] = table.concat(far[c])
	end
	local farS0, farS3 = {}, {}
	for i, n in ipairs(farCounts) do
		farS0[i] = varint(n)
	end
	for i, c in ipairs(farColumns) do
		farS3[i] = varint(#c)
	end
	local farBlob =
		assemble(2, { table.concat(farS0), "", table.concat(s2), table.concat(farS3) .. table.concat(farColumns) })
	local function full()
		return assemble(0, { table.concat(s0), table.concat(s1), table.concat(s2), table.concat(s3) })
	end
	if #portals > 0 then
		-- the portals' edges and landings are read off the decoded geometry, as Routing/MeshGraph.lua reads them
		s0[#s0] = varint(0)
		local T = mesh().MeshTile
		local built = T.Geometry(T.Parse(full(), tile.row, tile.col))
		s0[#s0] = varint(#portals)
		local opens = T.PortalEdges(built)
		local place = {}
		for i = 1, opens.n do
			place[opens.K[i]] = i
		end
		local bits, sides, flags, ranks = {}, {}, {}, {}
		for i = 1, math.floor((opens.n + 7) / 8) do
			bits[i] = 0
		end
		for i = 1, math.floor((#portals + 7) / 8) do
			flags[i] = 0
		end
		for p, q in ipairs(portals) do
			local i = assert(place[q[1]], "a portal's ledge is an open edge")
			local b = math.floor((i - 1) / 8) + 1
			bits[b] = bits[b] + 2 ^ ((i - 1) % 8)
			sides[p] = i
			b = math.floor((p - 1) / 8) + 1
			flags[b] = flags[b] + q[3] * 2 ^ ((p - 1) % 8)
		end
		local cells = T.PortalCells(opens, sides)
		for p, q in ipairs(portals) do
			local list, rank = T.PortalLandings(cells, sides[p]), nil
			for r, i in ipairs(list) do
				if opens.K[i] == q[2] then
					rank = r - 1
				end
			end
			ranks[p] = varint(assert(rank, "a portal's landing is among its ledge's landings"))
		end
		s2[#s2 + 1] = string.char(unpack(bits)) .. table.concat(ranks) .. string.char(unpack(flags))
	end
	return full(), rot, farBlob
end

-- The 0-based triangle index a built triangle keeps (the builder keeps the order).
function build.tri(t)
	return t - 1
end

-- Installs built tiles as map `map` of ShortestPathForeverMesh through env.store, each with the records of the others
-- that land in it as its incoming list.
-- Each tile's gate graph edges as the bake costs them (tools/baker/mesh_gen.py run_costs, unpruned): Mesh.Costs inside
-- the tile from every node a walk starts at (a gate or an incoming landing) to every node it ends at (a gate or a
-- ledge), walking, then with the tile's falls where that is cheaper (flag 1), in centi-seconds of running.
local RUN, XY_STEPS = 7, 15 -- yd/s (mesh_layout.RUN), steps per yard

-- Each tile's gate graph for tiles with gates (build.gates), by tile key, as build.install takes it: every gate to
-- every other gate of its tile, costing the straight run between their middles in centiseconds, rounded up, so no
-- edge is cheaper than its walk (the runtime's search bounds take that for granted).
function build.gateEdges(tiles)
	local function middle(g)
		local along, across = (g.lo + g.hi) / 2, XY_BIAS + g.side % 2 * TILE_STEPS
		if g.side < 2 then
			return across, along
		end
		return along, across
	end
	local edges = {}
	for key, tile in pairs(tiles) do
		local list = {}
		for i, g in ipairs(tile.gates) do
			local gx, gy = middle(g)
			for j, h in ipairs(tile.gates) do
				if i ~= j then
					local hx, hy = middle(h)
					local run = math.sqrt((gx - hx) ^ 2 + (gy - hy) ^ 2)
					list[#list + 1] = { i - 1, j - 1, math.ceil(run / XY_STEPS / RUN * 100), 0 }
				end
			end
		end
		edges[key] = list
	end
	return edges
end
local function costed(map, keys)
	local ns = mesh()
	local Mesh, T = ns.Mesh, ns.MeshTile
	T.Clear()
	local edgesByKey = {}
	for _, key in ipairs(keys) do
		local row, col = math.floor(key / ROW), key % ROW
		local tile = T.Get(map, row, col)
		T.Pin(tile)
		-- a tile the runtime refuses to load (a spec's broken fixture) has no graph: the walk that reads it fails as
		-- the runtime does
		local loads = pcall(T.Bind, tile) and pcall(T.Graph, tile)
		local all = {}
		for n = 0, loads and tile.nnodes - 1 or -1 do
			local kind, ref = tile.node[n + 1], tile.ref[n + 1] + 1
			local p
			if kind == 0 then
				p = T.GatePoint(tile, ref)
			elseif kind == 1 then
				local rec = T.Record(tile, ref)
				p = { t = rec.start, x = rec.qx, y = rec.qy }
			else
				local inc = tile.incoming[ref]
				p = { t = inc.finish, x = inc.lx, y = inc.ly }
			end
			if p then
				all[#all + 1] = {
					row = row,
					col = col,
					t = p.t,
					x = p.x,
					y = p.y,
					z = T.Height(tile, p.t, p.x, p.y),
					n = n,
					from = kind ~= 1,
					to = kind ~= 3,
				}
			end
		end
		T.Unpin(tile)
		local list = {}
		for _, from in ipairs(all) do
			if from.from then
				local walk, fall = {}, {}
				for _, to in ipairs(all) do
					if to ~= from and to.to then
						walk[#walk + 1] = { row = row, col = col, t = to.t, x = to.x, y = to.y, z = to.z }
						fall[#fall + 1] = { row = row, col = col, t = to.t, x = to.x, y = to.y, z = to.z }
					end
				end
				Mesh.Costs(map, from, walk, { [key] = true }, false)
				Mesh.Costs(map, from, fall, { [key] = true }, true)
				local k = 0
				for _, to in ipairs(all) do
					if to ~= from and to.to then
						k = k + 1
						local w, f = walk[k].g, fall[k].g
						local function cs(g)
							return math.floor(g / XY_STEPS / RUN * 100 + 0.5)
						end
						if w then
							list[#list + 1] = { from.n, to.n, cs(w), 0 }
						end
						if f and (not w or cs(f) < cs(w)) then
							list[#list + 1] = { from.n, to.n, cs(f), 1 }
						end
					end
				end
			end
		end
		edgesByKey[key] = list
	end
	T.Clear()
	return edgesByKey
end

-- Installs the tiles as map `map`'s pack. Without `edgesByKey` each tile's gate graph is costed as the bake does
-- (costed), so a walk can cross a tile between its ends.
function build.install(env, map, tiles, edgesByKey)
	if not edgesByKey then
		build.install(env, map, tiles, {})
		local keys = {}
		for key in pairs(tiles) do
			keys[#keys + 1] = key
		end
		table.sort(keys)
		edgesByKey = costed(map, keys)
	end
	ShortestPathForeverMesh = ShortestPathForeverMesh or {}
	local data =
		{ side = GRID, digest = "built", loaded = true, index = {}, tiles = {}, far = { index = {}, tiles = {} } }
	local incoming = {}
	local keys = {}
	for key in pairs(tiles) do
		keys[#keys + 1] = key
	end
	table.sort(keys)
	for _, key in ipairs(keys) do
		local src = tiles[key]
		for i, f in ipairs(src.falls) do
			if f.drow ~= 0 or f.dcol ~= 0 then
				local into = (src.row + f.drow) * ROW + src.col + f.dcol
				incoming[into] = incoming[into] or {}
				table.insert(incoming[into], {
					drow = -f.drow,
					dcol = -f.dcol,
					record = i - 1,
					finish = f.finish,
					landing = f.landing,
				})
			end
		end
	end
	-- far copies go FAR_GROUP x FAR_GROUP tiles to a stream, as tools/baker/mesh_finish.py far_groups packs them
	local groups = {}
	for key, tile in pairs(tiles) do
		local blob, _, far = build.blob(tile, edgesByKey and edgesByKey[key], incoming[key])
		data.index[key], data.tiles[key] = true, env.store(blob)
		local row, col = math.floor(key / ROW), key % ROW
		local first = (row - row % FAR_GROUP) * ROW + col - col % FAR_GROUP
		groups[first] = groups[first] or {}
		groups[first][row % FAR_GROUP * FAR_GROUP + col % FAR_GROUP + 1] = far
	end
	for first, slots in pairs(groups) do
		local head, body = {}, {}
		for i = 1, FAR_GROUP * FAR_GROUP do
			body[i] = slots[i] or ""
			head[i] = varint(#body[i])
		end
		data.far.index[first], data.far.tiles[first] = true, env.store(table.concat(head) .. table.concat(body))
	end
	ShortestPathForeverMesh[map] = data
end

-- World yards of a tile's local step position.
function build.world(row, col, ix, iy)
	return ((ORIGIN - row) * TILE_STEPS - XY_BIAS + ix) / 15, ((ORIGIN - col) * TILE_STEPS - XY_BIAS + iy) / 15
end

return build
