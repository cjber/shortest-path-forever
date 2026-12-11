---@class SPFNamespace
local ns = select(2, ...)

if ns.broken then
	return
end

-- The walking mesh's endpoint batches: Mesh.FindMany in Routing/MeshPath.lua's walk contract, kept apart so each file
-- holds one responsibility. A batch prices the targets its caller asks for, one at a time, sharing the source spread,
-- the gate search and the long-range layer across them.
local Mesh = ns.Mesh
local T, W, Ends = ns.MeshTile, ns.MeshWalk, ns.MeshEnds
local optsFor, answer, single = Mesh.WalkOpts, Mesh.WalkAnswer, Mesh.WalkSingle
local routesOf, routeKey, routes = Mesh.WalkRoutes, Mesh.WalkRouteKey, Mesh.WalkRouteStore
local NO_HAZARDS, ROUTES_KEPT, KEY, STEPS = Mesh.NoHazards, Mesh.RoutesKept, Mesh.KEY, T.STEPS
local abs = math.abs

---Walk costs from `from` to every one of `targets` (each target's to `from` when reverse) in one sliced job:
---settle(i, cost, reason) as each is known, cost the running yards Mesh.FindCost gives or false with reason "offmesh"
---or "unreachable"; settle(nil, nil, "error") when the search fails. A target in a tile touching from's, or one the
---hazard profile calls a connector walk, is walked alone. The rest share one search of the gate graph, Dijkstra from
---from's tile nodes: a target settles once its cheapest node's cost plus its own tile's search on to it is no more than
---every bound still open, so no unsettled node is on a cheaper walk, and its walk is drawn and measured as a single
---walk's is. A target in a square not touching from's is priced over the long-range layer (Routing/MeshCoarse.lua)
---instead: from's walks to its own square's entrances, the layer's ways, then the target's walks from its square's
---entrances, baked for a fixed place and searched in its square's tiles for any other. Each way is a real walk, so the
---cost is a walk's length, which the walk later drawn for a chosen leg measures exactly; a target the layer does not
---reach is walked alone. halt() is asked as the search runs; once it says stop the job ends,
---and batch.resume() queues the rest.
---Returns the batch, batch.job its queued job.
---@param store SPFEndStore? the journey's end spreads, shared by both endpoint batches and their replans
---@param role string? the journey endpoint the batch starts from ("start" or "goal")
---@param targetRole string? the journey endpoint a target is, when it is not a fixed place
function Mesh.FindMany(map, from, targets, waterWalking, reverse, hazards, settle, halt, store, role, targetRole, lazy)
	local opts = optsFor(map, waterWalking, hazards)
	opts.falls = true
	opts.endStore = store
	local stats = { searches = 0, expanded = 0, middle = 0, runDrawn = 0 }
	local function ends(target)
		if reverse then
			return target, from
		end
		return from, target
	end
	local src, singles, far, farOf, layerOf
	local connectorGroups, groupFor = {}, {}
	local C, st, srcR, srcIndex, want, starts
	-- the long-range layer: its targets, map data (decoded inside the job, so a first decode is sliced), search and
	-- the entrances its targets wait on
	local Coarse = ns.MeshCoarse
	local layer, layerData, lwant = {}, nil, {}
	local lst ---@type SPFCoarseSearch
	local begun, pops, backPops, layerStarted = nil, 0, 0, nil
	local wanted, offmesh, started, singleDone = {}, {}, {}, {}
	-- the batch's own point and every target placed; those near it, or connector walks, go alone
	local function setup()
		layerData = Coarse.Get(map)
		Mesh.Begin(map, { falls = true })
		src = W.place(map, from)
		Mesh.Release()
		singles, far, farOf, layerOf = {}, {}, {}, {}
		local s0 = src and Coarse.Square(src[1].tile.row, src[1].tile.col)
		for i, target in ipairs(targets) do
			local a, b = ends(target)
			local connector = hazards and hazards.ConnectorWalk(a, b)
			-- a baked place in a square apart from the batch's goes to the layer, which needs no tile of it
			local place = src and not connector and layerData and Coarse.PlaceOf(layerData, target)
			if place and not Coarse.Touching(s0, place.square) then
				layer[#layer + 1] = { i = i, place = place, target = target }
				layerOf[i] = #layer
			else
				Mesh.Begin(map, { falls = true })
				local placed = src and W.place(map, target)
				Mesh.Release()
				if not placed then
					offmesh[i] = true
				else
					---@cast src -nil
					local tile, home = placed[1].tile, src[1].tile
					local near = abs(tile.row - home.row) <= 1 and abs(tile.col - home.col) <= 1
					-- The same square rule FindCost uses: a target in a square touching the batch's is walked alone, so a
					-- batch's price for it is exactly the single walk a caller would get.
					near = near or (layerData ~= nil and Coarse.Touching(s0, Coarse.Square(tile.row, tile.col)))
					if connector or near then
						singles[#singles + 1] = i
						if connector and near and not reverse then
							local group = connectorGroups[tile.key] or { count = 0, goals = {} }
							group.count, group.goals[i] = group.count + 1, placed
							connectorGroups[tile.key], groupFor[i] = group, group
						end
					elseif layerData and not Coarse.Touching(s0, Coarse.Square(tile.row, tile.col)) then
						layer[#layer + 1] = { i = i, target = target, ends = placed, tile = tile }
						layerOf[i] = #layer
					else
						far[#far + 1] = { i = i, ends = placed, tile = tile, target = target }
						farOf[i] = #far
					end
				end
			end
		end
	end
	-- The entrances of square s a search of its tiles from seeds { graph, node, cost, length } reaches, backwards when
	-- `back`: for each, e, the seed state its walk starts from, the cost and the length.
	local function entrances(s, seeds, back)
		local inside = {}
		for row, col in Coarse.Tiles(s) do
			inside[row * T.ROW + col] = true
		end
		local p = C.pass(seeds, nil, nil, back, inside)
		p.run()
		local d = layerData --[[@as table]]
		local e, last = (d.first[s] or 1) - 1, d.last[s] or 0
		return function()
			while e < last do
				e = e + 1
				local id = d.node[e]
				if p.done[id] then
					local root = id
					while p.parent[root] do
						root = p.parent[root]
					end
					return e, root, p.done[id], p.real[id]
				end
			end
		end
	end
	-- Connect placed endpoints to their square by the gate graph. The spread, its end lengths and the entrance rows
	-- live in the journey's store, so the other batch and every later search reuse them.
	local sourceSeeds, srcEntry
	local function sourceSpread()
		if not srcR then
			srcEntry = Ends.ConnectSpread(store, role, map, C, waterWalking, src, reverse, hazards)
			srcR, sourceSeeds, srcIndex = srcEntry.R, srcEntry.seeds, srcEntry.index
		end
		return srcR, sourceSeeds, srcIndex
	end
	local function connect(points, back, isSource)
		local spread
		if isSource then
			sourceSpread()
			spread = srcEntry
		else
			spread = Ends.ConnectSpread(store, targetRole, map, C, waterWalking, points, back, hazards)
		end
		if spread.entry and spread.entry.rows then
			return spread.entry.rows
		end
		local tile = points[1].tile
		local costs, walks = {}, {}
		for e, root, c, r in entrances(Coarse.Square(tile.row, tile.col), spread.seeds, back) do
			local n = root % KEY
			local k = spread.index[n]
			local length = k and Ends.Length(spread.entry, opts, k, points, tile, back)
			if length then
				costs[e], walks[e] = c, length + r
			end
		end
		local rows = { costs = costs, walks = walks }
		if spread.entry then
			spread.entry.rows = rows
		end
		return rows
	end
	-- A far target's walk through the gate graph from the batch's tile, and a reverse search from its own nodes back:
	-- run out with no start node settled, that proves there is no walk.
	local function prepareFar(f)
		if f.prepared then
			return
		end
		local key = f.tile.key
		local g = C.graph(f.tile.row, f.tile.col)
		local _, fNodeAt = Ends.targets(map, f.tile)
		f.R = Ends.NodeSpread(store, targetRole, map, C, waterWalking, f.ends, not reverse, hazards, fNodeAt)
		f.back, f.pops = C.pass({}, src[1].x, src[1].y, not reverse), 0
		f.keys = {}
		for k, n in pairs(fNodeAt) do
			if g and f.R.cost[k] then
				local id = key * KEY + n
				want[id] = want[id] or {}
				want[id][#want[id] + 1] = { f, k }
				f.keys[k] = id
				f.back.seed(g, n, f.R.cost[k])
				-- nodes the shared search settled before this target was asked for already price it
				if st and st.done[id] then
					local c = st.done[id] + f.R.cost[k]
					if not f.U or c < f.U then
						f.U, f.id, f.k = c, id, k
					end
				end
			end
		end
		f.prepared = true
	end
	local function prepareLayer(f)
		if f.prepared then
			return
		end
		if not f.ends then
			Mesh.Begin(map, { falls = true })
			f.ends = W.place(map, f.target)
			Mesh.Release()
			f.tile = f.ends[1].tile
		end
		if not f.place then
			f.entrances = connect(f.ends, not reverse, false)
		end
		f.prepared = true
	end
	-- The entrances a layer target waits on, into the layer search's want lists.
	local function addLayerWants(f)
		local d = layerData --[[@as table]]
		local place, x, y = f.place, f.target.x, f.target.y
		local function got(e, c, length)
			lwant[e] = lwant[e] or {}
			lwant[e][#lwant[e] + 1] = { f, c, length }
			if lst and lst.done[e] then
				local total = lst.done[e] + c
				if not f.U or total < f.U then
					f.U, f.length, f.via = total, lst.real[e] + length, e
				end
			end
		end
		if place then
			-- a forward walk ends entrance to place, a reverse one starts place to entrance
			for e, c in pairs(reverse and place.to or place.from) do
				local factor = hazards and hazards.Segment(map, d.ex[e] / STEPS, d.ey[e] / STEPS, x, y) or 1
				got(e, factor * c, c)
			end
		else
			for e, c in pairs(f.entrances.costs) do
				got(e, c, f.entrances.walks[e])
			end
		end
		f.wants = true
	end
	local function sortWants()
		for _, list in pairs(lwant) do
			table.sort(list, function(a, b)
				if a[1].i ~= b[1].i then
					return a[1].i < b[1].i
				end
				return a[2] < b[2]
			end)
		end
	end
	-- The layer's search, seeded at the entrances of the batch's square with the gate-graph walks to them that keep to
	-- its tiles; each layer target waits on its square's entrances. With none of them reached the layer has nothing to
	-- start from, and its targets join the gate-graph search.
	local function startLayer()
		local d = layerData --[[@as table]]
		local entries = connect(src, reverse, true)
		local lseeds, lengths = entries.costs, entries.walks
		local any = next(lseeds) ~= nil
		local open = {}
		for _, f in ipairs(layer) do
			if f.wanted and not f.settled then
				prepareLayer(f)
				if any and (f.place or next(f.entrances.costs)) then
					open[#open + 1] = f
					f.inLayer = true
				else
					f.moved = true
					far[#far + 1] = { i = f.i, ends = f.ends, tile = f.tile, target = f.target, wanted = true }
					farOf[f.i] = #far
				end
			end
		end
		if not open[1] then
			return
		end
		for _, f in ipairs(open) do
			addLayerWants(f)
		end
		sortWants()
		-- The one-target price still falls back to an exact walk when the coarse graph cannot connect its ends.
		if #targets == 1 and not Coarse.Connected(d, lseeds, lwant) then
			lseeds = {}
		end
		if reverse and next(lseeds) then
			Coarse.Reverse(d)
		end
		lst = Coarse.Search(map, d, lseeds, lengths, hazards, reverse)
		lst.halt = halt
		layerStarted = true
	end
	local function moveLayer(f)
		f.moved = true
		prepareLayer(f)
		far[#far + 1] = { i = f.i, ends = f.ends, tile = f.tile, target = f.target, wanted = true }
		farOf[f.i] = #far
	end
	-- A layer target's route, kept for Mesh.Find to draw it along.
	local function remember(f)
		local kept, chain, e = routesOf(hazards, waterWalking), {}, f.via
		local data = assert(layerData, "a layer target needs its layer data")
		while e do
			chain[#chain + 1] = e
			e = lst.parent[e]
		end
		local seed = chain[#chain]
		-- the search's parents run back to the batch's square; walking order starts at the walk's start
		if not reverse then
			for k = 1, #chain / 2 do
				chain[k], chain[#chain + 1 - k] = chain[#chain + 1 - k], chain[k]
			end
		end
		if kept.n >= ROUTES_KEPT then
			kept = { n = 0 }
			routes[hazards or NO_HAZARDS][waterWalking == true] = kept
		end
		local a, b = ends(f.target)
		kept[routeKey(map, a, b)] = { data = data, chain = chain, middle = lst.real[f.via] - lst.real[seed] }
		kept.n = kept.n + 1
	end
	-- The gate-graph search from the batch's tile. Its state, and the layer's, live across adds: a target asked for
	-- later settles from what they have already settled, or makes them go on.
	local function ensureFar()
		if st then
			return
		end
		local _, seeded = sourceSpread()
		sourceSeeds = nil
		local seeds = {}
		for k, seed in ipairs(seeded) do
			seeds[k] = { seed[1], seed[2], seed[3] }
		end
		st = C.pass(seeds, nil, nil, reverse)
		want, starts = want or {}, {}
		for _, sd in ipairs(seeds) do
			starts[sd[1].key * KEY + sd[2]] = true
		end
	end
	-- far target f's walk through the gate graph to its cheapest node, measured
	local function draw(f)
		local order, how, viaFall, crossX, crossY = {}, {}, {}, {}, {}
		local id = f.id
		while id do
			order[#order + 1] = id
			id = st.parent[id]
		end
		-- the search's parents run back to the batch's tile; walking order starts at the walk's start
		if not reverse then
			for k = 1, #order / 2 do
				order[k], order[#order + 1 - k] = order[#order + 1 - k], order[k]
			end
		end
		for k = 2, #order do
			-- a forward search keeps how a node is reached on the node, a reverse one on the node it leaves
			local o = reverse and order[k - 1] or order[k]
			how[k], viaFall[k], crossX[k], crossY[k] = st.how[o], st.viaFall[o], st.crossX[o], st.crossY[o]
		end
		local first, last
		local line = {}
		if reverse then
			local _, path, root = f.R.path(f.k)
			W.addPath(line, path, f.tile)
			W.pin(line[1], f.ends[root])
			W.middleLine(line, map, C, opts, stats, order, how, viaFall, crossX, crossY)
			_, path, root = srcR.path(srcIndex[order[#order] % KEY])
			W.addReversed(line, path, src[1].tile)
			W.pin(line[#line], src[root])
			first, last = f.ends, src
		else
			local _, path, root = srcR.path(srcIndex[order[1] % KEY])
			W.addPath(line, path, src[1].tile)
			W.pin(line[1], src[root])
			W.middleLine(line, map, C, opts, stats, order, how, viaFall, crossX, crossY)
			_, path, root = f.R.path(f.k)
			W.addReversed(line, path, f.tile)
			W.pin(line[#line], f.ends[root])
			first, last = src, f.ends
		end
		local w = { points = W.finish(line), startOff = first[1].off, goalOff = last[1].off }
		w.cost, w.wet = opts.measure(w.points)
		local a, b = ends(targets[f.i])
		local _, cost = answer(map, a, b, w)
		return cost
	end
	local function openFar()
		local left = 0
		for _, f in ipairs(far) do
			if f.wanted and not f.settled then
				left = left + 1
			end
		end
		return left
	end
	local function openLayer()
		local left = 0
		for _, f in ipairs(layer) do
			if f.wanted and not f.settled and not f.moved then
				left = left + 1
			end
		end
		return left
	end
	-- Starts every target asked for since the last run: its own end spread, a far target's back pass, a layer
	-- target's entrances, or a single walk.
	local function admit()
		for i in ipairs(targets) do
			if wanted[i] and not started[i] then
				started[i] = true
				if offmesh[i] then
					settle(i, false, "offmesh")
				elseif farOf[i] then
					C = C or W.corridor(map, opts, stats)
					local f = far[farOf[i]]
					f.wanted = true
					ensureFar()
					prepareFar(f)
				elseif layerOf[i] then
					C = C or W.corridor(map, opts, stats)
					local f = layer[layerOf[i]]
					f.wanted = true
					if layerStarted then
						if lst then
							prepareLayer(f)
							if not f.wants then
								addLayerWants(f)
								sortWants()
							end
						else
							moveLayer(f)
						end
					end
				end
			end
		end
	end
	local function go()
		if not singles then
			setup()
			if not lazy then
				for i = 1, #targets do
					wanted[i] = true
				end
			end
		end
		if not begun then
			begun = true
			C = W.corridor(map, opts, stats)
		end
		admit()
		if openLayer() > 0 and not layerStarted then
			startLayer()
		end
		for _, f in ipairs(far) do
			if f.wanted and not f.settled and not f.prepared then
				ensureFar()
				prepareFar(f)
			end
		end
		-- every single asked for, priced alone, before the shared searches
		for _, i in ipairs(singles) do
			if wanted[i] and not singleDone[i] then
				if halt() then
					return
				end
				singleDone[i] = true
				local a, b = ends(targets[i])
				local group = groupFor[i]
				local localMiss
				if group and group.count > 1 then
					if not group.misses then
						group.misses = W.localMisses(map, src, group.goals, optsFor(map, waterWalking, nil).rate)
					end
					localMiss = group.misses[i]
				end
				settle(i, single(map, a, b, waterWalking, hazards, localMiss))
			end
		end
		-- A cost settled plus the target tile's search is a walk; once the least open bound reaches it, none cheaper.
		-- Targets asked for after the shared search passed their nodes settle here without popping another.
		local function settleFar(top, all)
			local settled = 0
			for _, f in ipairs(far) do
				if f.wanted and not f.settled and (all or (f.U and (not top or f.U <= top))) then
					f.settled, f.back = true, false
					settled = settled + 1
					if f.U then
						settle(f.i, draw(f))
					else
						settle(f.i, false, "unreachable")
					end
					if halt() then
						return settled
					end
				end
			end
			return settled
		end
		local farLeft = openFar()
		while true do
			if farLeft == 0 then
				break
			end
			if not st.top() then
				settleFar(nil, true)
				break
			end
			farLeft = farLeft - settleFar(st.top(), false)
			if farLeft == 0 then
				break
			end
			-- the batch's search runs to the next wanted node; the far targets' reverse searches between them take no more
			-- steps than it has, each turn going to the one with the fewest
			local r
			while st.top() and farLeft > 0 do
				local id = st.pop()
				pops = pops + 1
				if id and want[id] then
					r = id
					break
				end
				-- Once the next open node costs more than a target's cheapest walk, that walk is proved; do not pop on
				-- to its own nodes first.
				local nextTop = st.top()
				farLeft = farLeft - settleFar(nextTop, false)
				if farLeft == 0 then
					break
				end
				while backPops < pops do
					local p
					for _, f in ipairs(far) do
						if f.wanted and f.back and (not p or f.pops < p.pops or (f.pops == p.pops and f.i < p.i)) then
							p = f
						end
					end
					if not p then
						break
					end
					local back = p.back --[[@as SPFGatePass]]
					-- a target that reaches no node of its tile starts with nothing open: no walk, as when it runs out
					local b = back.top() and back.pop()
					p.pops, backPops = p.pops + 1, backPops + 1
					if b and starts[b] then
						p.back = false
					elseif not back.top() then
						p.back, p.settled, farLeft = false, true, farLeft - 1
						settle(p.i, false, "unreachable")
					end
				end
				if halt() then
					return
				end
			end
			if farLeft == 0 then
				break
			end
			for _, fk in ipairs(r and want[r] or {}) do
				local f, k = fk[1], fk[2]
				if f.wanted and not f.settled then
					local c = st.done[r] + f.R.cost[k]
					if not f.U or c < f.U then
						f.U, f.id, f.k, f.back = c, r, k, false
					end
				end
			end
			local top = st.top()
			farLeft = farLeft - settleFar(top, false)
			if not top then
				farLeft = farLeft - settleFar(nil, true)
			end
		end
		local layerOpen = openLayer()
		while layerOpen > 0 do
			if not lst then
				-- the layer cannot start: every open target walks alone, as the layer loop does when it runs dry
				for _, f in ipairs(layer) do
					if f.wanted and not f.settled and not f.moved then
						f.settled, layerOpen = true, layerOpen - 1
						local a, b = ends(f.target)
						settle(f.i, single(map, a, b, waterWalking, hazards))
					end
				end
				break
			end
			local r = lst.run(lwant, true)
			if r == "halt" then
				return
			end
			for _, wc in ipairs(r and lwant[r] or {}) do
				local f = wc[1]
				if f.wanted and not f.settled then
					local c = lst.done[r] + wc[2]
					if not f.U or c < f.U then
						f.U, f.length, f.via = c, lst.real[r] + wc[3], r
					end
				end
			end
			local top = lst.top()
			for _, f in ipairs(layer) do
				if f.wanted and not f.settled and not f.moved and (not r or f.U and (not top or f.U <= top)) then
					f.settled, layerOpen = true, layerOpen - 1
					if f.U then
						remember(f)
						settle(f.i, f.length / STEPS)
					else
						local a, b = ends(f.target)
						settle(f.i, single(map, a, b, waterWalking, hazards))
					end
					if halt() then
						return
					end
				end
			end
		end
	end
	local batch = {}
	function batch.resume()
		batch.job = Mesh.Queue(function()
			settle(nil, nil, "error")
		end, go)
		batch.job.kind, batch.job.phase = "many", "far search"
		return batch.job
	end
	-- Ask for one target's exact cost: it is priced with the batch's shared source spread and searches and its settle
	-- names the target's index in `targets`.
	function batch.add(target)
		local index
		for i, known in ipairs(targets) do
			if known.map == target.map and known.x == target.x and known.y == target.y and known.z == target.z then
				index = i
				break
			end
		end
		if not index then
			targets[#targets + 1], index = target, #targets + 1
		end
		wanted[index] = true
		if not singles or not started[index] then
			batch.resume()
		elseif not batch.job or batch.job.done then
			batch.resume()
		end
		return index
	end
	if not lazy then
		for i = 1, #targets do
			wanted[i] = true
		end
	end
	if not lazy then
		batch.resume()
	end
	return batch
end
