-- Endpoint budgets measure the actual directed connector, including its selected terminal layer and bare tail.
local F = assert(loadfile("tests/nav_fixture.lua"))()
local ns = {}
for _, name in ipairs({ "PathGrid", "Path", "PathJobs" }) do
	assert(loadfile("Routing/" .. name .. ".lua"))("ShortestPathForever", ns)
end
local G, Path = ns.PathGrid, ns.Path
local C, CS = 67, (1600 / 3) / 67
local id = 49200
local function install(cells, floors, links)
	id = id + 1
	F.install(id, F.format2({ nx = 1, ny = 1, cell = cells, floor = floors, link = links, node = { { 10, 10, 1 } } }))
	local st = G.State(id)
	assert(G.grid(st, 0))
	return st, id
end
local function near(a, b)
	assert(a and math.abs(a - b) < 1e-9, tostring(a) .. " vs " .. b)
end
local function point(x, y, z)
	return { x = x * CS, y = y * CS, z = z or 20 }
end

-- A dry floor over water and a wet floor over land charge the selected layer in both directions.
for _, wet in ipairs({ false, true }) do
	local st = install({ [10] = { [10] = { z = 0, water = not wet } } }, { { 10, 10, 30, wet and 2 or 1, 0 } })
	local floorNode = C * C
	st.road[0] = { [10 * C + 10] = 1 }
	assert(G.roads(st, 0)[G.cellOf(st, 0, floorNode)], "selected floor uses its cluster-0 road cell")
	for _, x in ipairs({ 10.1, 10.9 }) do
		local exact = 0.4 * CS * (wet and 3 or 1)
		local k, n, time =
			G.toward(st, { swim = 3, roadFactor = 3 }, 0, floorNode, x, 10.5, 10.5, 10.5, true, nil, nil, true)
		assert(k == 0 and n == floorNode)
		near(time, exact)
		local rk, rn, reverseTime =
			G.toward(st, { swim = 3, roadFactor = 3 }, 0, floorNode, 10.5, 10.5, x, 10.5, true, nil, nil, true)
		assert(rk == 0 and rn == floorNode)
		near(reverseTime, exact)
		assert(G.toward(st, { swim = 3, roadFactor = 3 }, 0, floorNode, x, 10.5, 10.5, 10.5, true, nil, exact + 1e-10))
		assert(not G.toward(st, { swim = 3 }, 0, floorNode, x, 10.5, 10.5, 10.5, true, nil, exact / 2))
	end
	local _, _, walking = G.toward(st, { swim = 1 }, 0, floorNode, 10.1, 10.5, 10.5, 10.5, true, nil, nil, true)
	near(walking, 0.4 * CS)
end

-- Across a land/water boundary each part is charged as the surface it crosses, the terminal tail too, so the
-- connector costs the same both ways: 0.8 of a cell walked and 0.5 swum.
local st = install({ [10] = { [10] = { z = 20 } }, [11] = { [10] = { z = 20, water = true } } })
local land, water = 10 * C + 10, 11 * C + 10
local k, n, forward = G.toward(st, { swim = 3 }, 0, land, 10.2, 10.5, 11.5, 10.5, true, nil, nil, true)
assert(k == 0 and n == water)
near(forward, (0.8 + 0.5 * 3) * CS)
local _, _, backward = G.toward(st, { swim = 3 }, 0, water, 11.5, 10.5, 10.2, 10.5, true, nil, nil, true)
near(backward, (0.8 + 0.5 * 3) * CS)
local _, _, walking = G.toward(st, { swim = 1 }, 0, land, 10.2, 10.5, 11.5, 10.5, true, nil, nil, true)
near(walking, 1.3 * CS)
assert(not G.toward(st, { swim = 3 }, 0, land, 10.2, 10.5, 11.5, 10.5, false, nil, nil, true))
assert(not G.toward(st, {
	factor = function()
		return 4
	end,
}, 0, land, 10.2, 10.5, 11.5, 10.5, true, 1, nil, true))
st.road[0] = { [land] = 1 }
assert(not G.toward(st, { swim = 3, roadFactor = 3 }, 0, land, 10.2, 10.5, 11.5, 10.5, true, nil, forward + 1e-10))
local _, _, reference =
	G.toward(st, { swim = 3, roadFactor = 3 }, 0, land, 10.2, 10.5, 11.5, 10.5, true, nil, nil, true)
near(reference, forward)

-- Multi-cell floor traversal follows its links and charges each layer it crosses: the dry floor, then the reached
-- wet layer, not the dry base below it.
local layered = install({ [10] = { [10] = { z = 0 } }, [11] = { [10] = { z = 0 } } }, {
	{ 10, 10, 30, 1, 1 },
	{ 11, 10, 30, 2, 2 },
})
local lk, ln, elapsed = G.toward(layered, { swim = 3 }, 0, C * C, 10.2, 10.5, 11.5, 10.5, true, nil, nil, true)
assert(lk == 0 and ln == C * C + 1)
near(elapsed, (0.8 + 0.5 * 3) * CS)

-- A one-way connector cannot become a reverse reference, even when a surface exists at each end.
local directed = install(
	{ [10] = { [10] = { z = 32, flags = 1 } }, [11] = { [10] = { z = 20 } } },
	nil,
	{ { 10, 10, 1, 0, 16 } }
)
assert(G.toward(directed, {}, 0, land, 10.5, 10.5, 11.5, 10.5, false, nil, nil, true))
-- Format 4's move bit certifies the centre line, as for a doorway at y = .4 through .6.
local directedLink = directed.links[0][land + 1]
directed.links[0][land + 1] = nil
directed.fmt = 4
directed.moves[0][land + 1] = 1
assert(G.toward(directed, {}, 0, land, 10.5, 10.9, 11.5, 10.9, false, nil, nil, true))
directed.links[0].clearance = { [land * 64] = 2 ^ 8 }
assert(G.toward(directed, {}, 0, land, 10.5, 10.5, 11.5, 10.5, false, nil, nil, true))
assert(
	not G.toward(directed, {}, 0, land, 10.5, 10.9, 11.5, 10.9, false, nil, nil, true),
	"a clear centre line does not certify an off-centre doorway crossing"
)
directed.links[0][land + 1] = directedLink
directed.fmt = 2
local dk, dn, dt = G.toward(directed, {}, 0, water, 11.5, 10.5, 10.5, 10.5, false, nil, nil, true)
assert(dk == nil and dn == false and dt == nil)

-- A shallow chord between centres is pulled across dry steps whatever their clearance bits say, since those bits
-- describe a step's centre line rather than whether the ground can be walked.
local turn = install({
	[10] = { [10] = { z = 20 } },
	[11] = { [10] = { z = 20 }, [11] = { z = 20 } },
	[12] = { [11] = { z = 20 } },
})
turn.fmt = 4
turn.moves[0][land + 1], turn.moves[0][water + 1], turn.moves[0][water + 2] = 17, 20, 1
local pathPoints = {
	x = { 10, 11, 11, 12 },
	y = { 10, 10, 11, 11 },
	sx = { 10.5, 11.5, 11.5, 12.5 },
	sy = { 10.5, 10.5, 11.5, 11.5 },
	n = { land, water, water + 1, 12 * C + 11 },
	k = { 0, 0, 0, 0 },
	z = { 20, 20, 20, 20 },
	t = { 0, CS, 2 * CS, 3 * CS },
	w = { 0, 0, 0, 0 },
}
assert(#G.smooth(turn, pathPoints) == 2, "wide dry steps permit smoothing on shallow chords")
turn.links[0].clearance = { [land * 64] = 2 ^ 8 }
assert(#G.smooth(turn, pathPoints) == 2, "a pulled segment may cross a narrow dry step")

-- A level approach turns onto a broad ramp. The drawn line crosses the ramp's flagged diagonal; the endpoint
-- shortcut still respects the clearance bits.
local ridge = install({
	[10] = { [10] = { z = 20 } },
	[11] = { [10] = { z = 20 }, [11] = { z = 24 } },
})
ridge.fmt = 4
local crest = water + 1
ridge.moves[0][land + 1], ridge.moves[0][water + 1], ridge.moves[0][crest + 1] = 17, 6, 136
ridge.links[0].clearance = { [land * 64] = 2 ^ 12, [crest * 64] = 2 ^ 15 }
local function steering(nodes, heights)
	local path = { x = {}, y = {}, sx = {}, sy = {}, z = heights, n = nodes, k = {}, w = {}, t = {} }
	for i, node in ipairs(nodes) do
		path.x[i], path.y[i] = math.floor(node / C), node % C
		path.sx[i], path.sy[i] = path.x[i] + 0.5, path.y[i] + 0.5
		path.k[i], path.w[i], path.t[i] = 0, 0, (i - 1) * CS
	end
	return G.smooth(ridge, path)
end
assert(#steering({ land, water, crest }, { 20, 20, 24 }) == 2, "a dry pulled segment crosses the narrow rise")
assert(#steering({ crest, water, land }, { 24, 20, 20 }) == 2, "the same centreline can be used downhill")
assert(#steering({ land, crest }, { 20, 24 }) == 2, "a sole narrow climb stays usable")
local budget = 2 * CS
local function diagonal(a, b, from, to, measured)
	return G.toward(ridge, {}, 0, a, from, from, to, to, false, nil, budget, measured, 0, b)
end
assert(not diagonal(land, crest, 10.6, 11.4), "the endpoint chord also keeps the broad uphill approach")
assert(diagonal(crest, land, 11.4, 10.6), "the reverse endpoint shortcut stays open")
assert(diagonal(land, crest, 10.6, 11.4, true), "the required uphill connector remains measurable")
ridge.links[0].clearance = nil
assert(#steering({ land, water, crest }, { 20, 20, 24 }) == 2, "a broad uphill diagonal stays direct")

-- Bare continuation is dry and off-road, including its final interval, while the road cell it leaves is charged as
-- road. A closed cell with any surface is blocked.
local bare, bareMap = install({ [10] = { [10] = { z = 20 } } })
bare.road[0] = { [land] = 1 }
local bk, bn, bt = G.toward(bare, { roadFactor = 3 }, 0, land, 10.5, 10.5, 12.2, 10.5, false, nil, nil, true)
assert(bk == nil and bn == true)
near(bt, 1.7 * CS)
local _, accepted = G.toward(bare, { roadFactor = 3 }, 0, land, 10.5, 10.5, 12.2, 10.5, false, nil, bt + 1e-10)
assert(accepted == false, "bare cells must not borrow the last road surface")
local _, _, charged = G.toward(bare, { roadFactor = 3 }, 0, land, 10.5, 10.5, 12.2, 10.5, false, nil, bt * 3 + 1e-10)
near(charged, (0.5 + 1.2 * 3) * CS)
local blocked = install({ [10] = { [10] = { z = 20, flags = 1 } }, [11] = { [10] = { z = 40 } } })
local ck, cn, ct = G.toward(blocked, {}, 0, land, 10.5, 10.5, 11.5, 10.5, false, nil, nil, true)
assert(ck == nil and cn == false and ct == nil)

-- Whole Path n=1: measured endpoint connectors permit the direct chord without adding centres.
local _, singleMap = install({ [10] = { [10] = { z = 20 } } })
local pts, cost = Path.FindSync(singleMap, point(10.1, 10.5), point(10.9, 10.5))
assert(pts and #pts == 2, "one-node path keeps its direct chord")
near(cost, 0.8 * CS)
-- A snapped bare start has no directed on-mesh reference. Keep the selected centre and the valid fallback.
local snapped, snappedCost = Path.FindSync(bareMap, point(11.1, 10.5), point(10.1, 10.5))
assert(snapped and #snapped == 3)
near(snappedCost, CS)
near(snapped[2].x, 10.5 * CS)
local reverse, reverseCost = Path.FindSync(bareMap, point(10.1, 10.5), point(11.1, 10.5))
assert(reverse)
near(reverseCost, CS)

-- A known position separated from the grid by a whole bare cell has no walking connector.
local remote, shore = point(12.1, 10.5), point(10.5, 10.5)
for _, ends in ipairs({ { remote, shore }, { shore, remote } }) do
	local route, reason = Path.FindSync(bareMap, ends[1], ends[2])
	assert(not route and reason == "offmesh", "a walk crosses a gap in the map")
end
local _, ledgeMap = install({ [10] = { [10] = { z = 20 } }, [12] = { [11] = { z = 80 } } })
assert(not Path.FindSync(ledgeMap, remote, shore), "an overhead ledge cannot bridge bare ground")
local overhead = install({ [10] = { [10] = { z = 20 } }, [12] = { [10] = { z = 80 } } })
local own = 12 * C + 10
assert(not G.snap(overhead, 0, own, remote.x, remote.y, remote.z), "a ledge above the endpoint cannot bridge a gap")
local slope = install({ [10] = { [10] = { z = 20 } }, [11] = { [10] = { z = 32 } }, [12] = { [10] = { z = 36 } } })
assert(G.snap(slope, 0, own, remote.x, remote.y, remote.z) == land, "continuous slopes can reach a matching height")
assert(G.snap(slope, 0, own, remote.x, remote.y, 70) == own, "a vertical fallback stays local")
-- Ground in the next cell four yards up, and an island at the point's own height across a bare cell.
do
	local cells = { [13] = { [10] = { z = 24 } }, [14] = { [10] = { z = 24 } } }
	local here, there = point(12.3, 10.5), point(14.5, 10.5, 24)
	local _, open = install(cells)
	assert(Path.FindSync(open, here, there), "ground in the next cell is reached")
	cells[10] = { [10] = { z = 20 } }
	local island, split = install(cells)
	local cell, across = 12 * C + 10, 10 * C + 10
	assert(G.snap(island, 0, cell, here.x, here.y, here.z) == 13 * C + 10, "an island across a gap hides joined ground")
	assert(Path.FindSync(split, here, there), "an island at the point's own height blocks its route")
	assert(Path.FindSync(split, there, here), "an island at the goal's own height blocks its route")
	-- A guessed height takes the nearest surface, gap or not; a known one never crosses it.
	assert(
		G.snap(island, 0, cell, here.x, here.y, here.z, true) == across,
		"a guessed height takes the nearest surface"
	)
	local gap = point(12.1, 10.5)
	assert(not Path.FindSync(bareMap, gap, shore), "a known height does not cross a gap")
	gap.guessed = 1458
	assert(Path.FindSync(bareMap, gap, shore), "a guessed start crosses a gap")
	assert(Path.FindSync(bareMap, shore, gap), "a guessed goal crosses a gap")
	assert(Path.FindManySync(bareMap, shore, { gap })[1], "a guessed batch target crosses a gap")
	assert(Path.FindManySync(bareMap, gap, { shore })[1], "a guessed batch source crosses a gap")
end
id = id + 1
F.install(
	id,
	F.format2({
		nx = 2,
		ny = 1,
		cell = { [C] = { [10] = { z = 20 } } },
		node = { { C, 10, 1 } },
	})
)
local edge, across = point(C - 0.1, 10.5), point(C + 0.5, 10.5)
assert(Path.FindSync(id, edge, across), "the adjacent surface can be across a tile edge")
assert(Path.FindSync(id, across, edge), "a goal can also stand across a tile edge")
assert(Path.FindManySync(id, across, { edge })[1], "batch targets use the neighbouring tile")
assert(Path.FindManySync(id, edge, { across })[1], "batch sources use the neighbouring tile")
edge.map = id
local batch = { from = edge, map = id, sourceCluster = 1, sourceNode = 10 }
assert(Path.ReuseMany(batch, edge, true), "sliced lookup can reuse a source across the seam")
remote.z = nil
assert(Path.FindSync(bareMap, shore, remote), "a map click without a height can still pick nearby ground")
print("path_connector_spec: ok")
