-- Drawn walking lines: a clearance bit says a step's centre line is not clear (first bit) or has no room beside it
-- (second bit), not that the step is closed, so a pulled segment may cross both away from water. It reaches past a
-- hidden entry, never uses or spans a costed corner link, and records the crossed ground's heights as grade points.
local F = assert(loadfile("tests/nav_fixture.lua"))()
local ns = {}
for _, name in ipairs({ "PathGrid", "Path", "PathJobs" }) do
	assert(loadfile("Routing/" .. name .. ".lua"))("ShortestPathForever", ns)
end
local G, Path = ns.PathGrid, ns.Path
local C, CS = 67, (1600 / 3) / 67
local WALK = 2 ^ 26
local id = 49300
local function install(cells, floors, links, ny)
	id = id + 1
	F.install(
		id,
		F.format2({ nx = 1, ny = ny or 1, cell = cells, floor = floors, link = links, node = { { 10, 10, 1 } } })
	)
	local st = G.State(id)
	G.grid(st, 0)
	return st
end
local function install3(cells, floors)
	id = id + 1
	F.install(id, F.format3({ nx = 1, ny = 1, cell = cells, floor = floors, node = { { 10, 10, 1 } } }))
	local st = G.State(id)
	assert(G.grid(st, 0))
	return st
end
local function directed(st, masks, k)
	st.fmt = 4
	local moves = st.moves[k or 0]
	for i = 1, C * C do
		moves[i] = 0
	end
	for node, mask in pairs(masks) do
		moves[node + 1] = mask
	end
end
local function route(entries)
	local p = { x = {}, y = {}, sx = {}, sy = {}, z = {}, w = {}, t = {}, k = {}, n = {} }
	for i, e in ipairs(entries) do
		local x, y = e[1], e[2]
		p.x[i], p.y[i] = x, y
		p.sx[i], p.sy[i] = x + 0.5, y + 0.5
		p.z[i], p.w[i], p.t[i], p.k[i], p.n[i] = e[3] or 20, 0, (i - 1) * CS, math.floor(y / C), x * C + y % C
	end
	return p
end
local function point(st, x, y, z)
	return { map = id, x = st.x0 + x * CS, y = st.y0 + y * CS, z = z }
end
local function linkEntry(dx, dy, cost, walk)
	return dx + 8 + 16 * (dy + 8) + 256 + 16384 * cost + (walk and WALK or 0)
end

-- Dry ground whose first step, from (10, y) to (11, y), is flagged. water is a cell beside it, and which bit is set
-- decides the rest.
local land = 10 * C + 10
local function flagged(bit, water, y)
	y = y or 10
	local cells = {
		[10] = { [y] = { z = 20 } },
		[11] = { [y] = { z = 20 }, [y + 1] = { z = 20 } },
		[12] = { [y + 1] = { z = 20 } },
	}
	if water then
		cells[water[1]] = cells[water[1]] or {}
		cells[water[1]][water[2]] = { z = 20, water = true }
	end
	local st = install(cells, nil, nil, 2)
	local k, row = math.floor(y / C), y % C
	assert(G.grid(st, k))
	directed(st, { [10 * C + row] = 17, [11 * C + row] = 20, [11 * C + row + 1] = 1 }, k)
	st.links[k].clearance = { [(10 * C + row) * 64] = bit }
	return #G.smooth(st, route({ { 10, y }, { 11, y }, { 11, y + 1 }, { 12, y + 1 } }))
end
local CENTRE, BESIDE = 2 ^ 0, 2 ^ 8
assert(flagged(BESIDE) == 2, "a step with no room beside its centre line pulls into one segment")
assert(flagged(CENTRE) == 2, "a dry step whose centre line is not clear pulls into one segment")
assert(flagged(CENTRE, { 14, 11 }) == 2, "water further off changes nothing")
assert(flagged(CENTRE, { 9, 9 }) > 2, "beside water at the step's start, a flagged centre line is not crossed")
assert(flagged(CENTRE, { 12, 10 }) > 2, "beside water at the step's end, a flagged centre line is not crossed")
assert(flagged(CENTRE, nil, 67) == 2, "a flagged step at a cluster's edge pulls")
assert(flagged(CENTRE, { 9, 66 }, 67) > 2, "water in the next cluster is beside it too")
assert(flagged(BESIDE, { 9, 9 }) == 2, "beside water, a step with a clear centre line still pulls")

-- A post at (11, 11) hides the entry at (12, 12) from the start, but the endpoint at (12, 10) lies in sight.
local post = {}
for _, cell in ipairs({
	{ 10, 10 },
	{ 10, 11 },
	{ 10, 12 },
	{ 11, 12 },
	{ 12, 12 },
	{ 11, 10 },
	{ 12, 11 },
	{ 12, 10 },
}) do
	post[cell[1]] = post[cell[1]] or {}
	post[cell[1]][cell[2]] = { z = 20 }
end
local postState = install(post)
local around = route({
	{ 10, 10 },
	{ 10, 11 },
	{ 10, 12 },
	{ 11, 12 },
	{ 12, 12 },
	{ 12, 11 },
	{ 12, 10 },
})
local keep = G.smooth(postState, around)
assert(#keep == 2 and keep[1] == 1 and keep[2] == 7, "the segment reaches past an entry hidden by an obstacle")

-- A costed dry-walk corner link the walk took: no pulled segment spans it.
local taken = install({
	[10] = { [10] = { z = 20 } },
	[11] = { [10] = { z = 20 }, [11] = { z = 20 } },
	[12] = { [11] = { z = 20 } },
})
directed(taken, { [10 * C + 10] = 1, [11 * C + 10] = 4, [11 * C + 11] = 1 })
taken.links[0] = taken.links[0] or {}
taken.links[0][10 * C + 10 + 1] = { linkEntry(1, 1, 1, true) }
assert(
	#G.smooth(taken, route({ { 10, 10 }, { 11, 11 }, { 12, 11 } })) == 3,
	"a pulled segment may not span a costed corner link"
)

-- A costed dry-walk corner link the walk did not take: no pulled segment may use it either.
local untaken = install({
	[10] = { [10] = { z = 20 }, [11] = { z = 20 } },
	[11] = { [10] = { z = 20 }, [11] = { z = 20 } },
	[12] = { [11] = { z = 20 } },
})
directed(untaken, {
	[10 * C + 10] = 4,
	[10 * C + 11] = 1,
	[11 * C + 10] = 4,
	[11 * C + 11] = 1,
})
untaken.links[0] = untaken.links[0] or {}
untaken.links[0][10 * C + 10 + 1] = { linkEntry(1, 0, 1, true) }
local aroundLink = G.smooth(untaken, route({ { 10, 10 }, { 10, 11 }, { 11, 11 }, { 12, 11 } }))
assert(#aroundLink == 3 and aroundLink[2] == 2, "a pulled segment may not use a costed corner link")
-- The same rule holds from an endpoint: an optional shortcut may not use the link, a required connector may.
directed(untaken, { [land] = 4, [10 * C + 11] = 1, [11 * C + 11] = 1 })
local function endpoint(real)
	return G.toward(untaken, {}, 0, land, 10.4, 10.5, 11.5, 10.5, false, nil, 4 * CS, real)
end
assert(not endpoint(), "an optional endpoint segment may not use a costed corner link")
assert(endpoint(true) == 0, "a required connector may use a costed corner link")

-- Stacked floors: the grade point takes the walked upper floor's height (30), not the nearer base (14).
local stacked = install3({
	[10] = { [10] = { z = 14 }, [11] = { z = 14 } },
	[11] = { [10] = { z = 14 }, [11] = { z = 14 } },
	[12] = { [10] = { z = 14 }, [11] = { z = 14 } },
}, {
	{ 10, 10, 20, 1, { [0] = 1 } },
	{ 11, 10, 30, 1, { [2] = 1 } },
	{ 11, 11, 20, 1, { [0] = 1 } },
	{ 12, 11, 20, 1, {} },
})
local floorStart, floorGoal = point(stacked, 10.5, 10.5, 20), point(stacked, 12.5, 11.5, 20)
local stackedPoints = assert(Path.FindSync(id, floorStart, floorGoal))
local gradeFloor
for _, p in ipairs(stackedPoints) do
	if p.grade then
		gradeFloor = p
		assert(math.abs(p.z - 30) < 1e-9, "the grade point takes the crossed floor, not the base " .. tostring(p.z))
		break
	end
end
assert(gradeFloor, "stacked floors keep a grade point on the pulled segment")
assert(
	math.floor((gradeFloor.x - stacked.x0) / CS) == 11 and math.floor((gradeFloor.y - stacked.y0) / CS) == 10,
	"the grade point sits in the crossed cell"
)

-- The drawn height at each crossed cell's middle stays within the 2-yard grade tolerance of that cell's ground.
local ramp = install({
	[10] = { [10] = { z = 20 } },
	[11] = { [10] = { z = 30 }, [11] = { z = 20 } },
	[12] = { [11] = { z = 20 } },
})
directed(ramp, { [10 * C + 10] = 1, [11 * C + 10] = 4, [11 * C + 11] = 1 })
local rampStart, rampGoal = point(ramp, 10.5, 10.5, 20), point(ramp, 12.5, 11.5, 20)
local rampPoints = assert(Path.FindSync(id, rampStart, rampGoal))
local dx, dy = rampGoal.x - rampStart.x, rampGoal.y - rampStart.y
local span2 = dx * dx + dy * dy
local function along(t)
	local x, y = rampStart.x + dx * t, rampStart.y + dy * t
	for i = 2, #rampPoints do
		local a, b = rampPoints[i - 1], rampPoints[i]
		local ax, ay = a.x - rampStart.x, a.y - rampStart.y
		local bx, by = b.x - rampStart.x, b.y - rampStart.y
		local ta = (ax * dx + ay * dy) / span2
		local tb = (bx * dx + by * dy) / span2
		if t >= ta - 1e-9 and t <= tb + 1e-9 and tb > ta then
			local k = math.max(0, math.min(1, (t - ta) / (tb - ta)))
			return x, y, a.z + k * (b.z - a.z)
		end
	end
end
for _, s in ipairs({
	{ cell = { 11, 10 }, z = 30, inside = { 0.25, 0.5 } },
	{ cell = { 11, 11 }, z = 20, inside = { 0.5, 0.75 } },
}) do
	local t = (s.inside[1] + s.inside[2]) / 2
	local x, y, z = along(t)
	assert(x and y and z, "the drawn line crosses " .. s.cell[1] .. "," .. s.cell[2])
	assert(math.abs(z - s.z) <= 2 + 1e-6, "drawn height stays within 2 yards of the crossed ground")
end

-- A jump segment gets no grade points.
local jump = install({ [10] = { [10] = { z = 30 } }, [12] = { [10] = { z = 20 } } }, nil, { { 10, 10, 2, 0, 5 } })
local jumpPoints = assert(Path.FindSync(id, point(jump, 10.5, 10.5, 30), point(jump, 12.5, 10.5, 20)))
local jumps, gradesAfterJump = 0, 0
for i = 2, #jumpPoints do
	if jumpPoints[i - 1].jump then
		jumps = jumps + 1
		if jumpPoints[i].grade then
			gradesAfterJump = gradesAfterJump + 1
		end
	end
end
assert(jumps >= 1, "the drop is drawn as a jump")
assert(gradesAfterJump == 0, "a jump segment gets no grade points")

print("route_drawing_spec: ok")
