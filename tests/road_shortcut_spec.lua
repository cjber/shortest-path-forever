-- A custom road preference must reconsider the path inside an intermediate cluster.
local F = assert(loadfile("tests/nav_fixture.lua"))()
local C, CS, MAP = 67, (1600 / 3) / 67, 45001
local cells = {}
local function cell(x, y)
	cells[x] = cells[x] or {}
	cells[x][y] = { z = 20 }
end
for x = 60, 140 do
	cell(x, 30)
end
for y = 10, 30 do
	cell(67, y)
	cell(133, y)
end
for x = 67, 133 do
	cell(x, 10)
	cell(x, 17)
end
local cross, straight = math.floor(CS), math.floor(66 * CS)
F.install(
	MAP,
	F.format2({
		nx = 3,
		ny = 1,
		cell = cells,
		node = {
			{ 66, 30, 1, out = { { 67, 30, cross, cross } } },
			{ 67, 30, 1, out = { { 66, 30, cross, cross }, { 133, 30, straight, straight } } },
			{ 133, 30, 1, out = { { 67, 30, straight, straight }, { 134, 30, cross, cross } } },
			{ 134, 30, 1, out = { { 133, 30, cross, cross } } },
		},
	})
)
local ns = {}
assert(loadfile("Routing/PathGrid.lua"))("ShortestPathForever", ns)
assert(loadfile("Routing/Path.lua"))("ShortestPathForever", ns)
assert(loadfile("Routing/PathJobs.lua"))("ShortestPathForever", ns)
local st, Path = ns.PathGrid.State(MAP), ns.Path
st.road[1] = {}
for y = 10, 30 do
	st.road[1][y] = 1
	st.road[1][66 * C + y] = 1
end
for x = 0, 66 do
	st.road[1][x * C + 10] = 1
end
local function bake()
	local edges, strong = Path.BakeRoadEdges(MAP)
	ns.RoadEdges = { [MAP] = {} }
	ns.RoadEdgesStrong = { [MAP] = {} }
	for k, s in pairs(edges) do
		ns.RoadEdges[MAP][k + 1] = s
	end
	for k, s in pairs(strong) do
		ns.RoadEdgesStrong[MAP][k + 1] = s
	end
	st.roadEdges, st.roadIn, st.roadStrong, st.roadInStrong = {}, {}, {}, {}
end
bake()
local function point(x, y)
	return { x = (x + 0.5) * CS, y = (y + 0.5) * CS }
end
local from, to = point(60, 30), point(140, 30)
local function profile(factor)
	return {
		key = "synthetic-road-" .. factor,
		roads = true,
		roadFactor = factor,
		Point = function()
			return 1
		end,
		Chord = function()
			return 1
		end,
		Near = function()
			return false
		end,
		Charged = function()
			return false
		end,
	}
end
local _, default = Path.FindSync(MAP, from, to, false, profile(1.5))
local _, strong = Path.FindSync(MAP, from, to, false, profile(3))
assert(default and strong)
-- The default's 66-cell shortcut crosses off-road ground. At 3x, the 106-cell
-- U-shaped road is cheaper despite being physically longer. Endpoints and
-- crossing edges are identical. Each inside corner cuts two axis steps to one
-- diagonal, so the selected interior is 102 + 2*sqrt(2) cells long. Each walk's
-- baked ratios are quantised to 63 steps over its range, so allow half a step
-- at 3x and half a step at 1.5x on the shortcut's baked integer-yard cost.
local OFFROAD, ROAD_MAX = ns.PathGrid.OFFROAD, ns.PathGrid.ROAD_MAX
local quantError = straight * ((ROAD_MAX - 1) + (OFFROAD - 1)) / 63 / 2
assert(
	math.abs((strong - default) - ((102 + 2 * math.sqrt(2)) * CS - straight)) <= quantError + 1e-8,
	("custom preference retained baked shortcut: default %.17g strong %.17g"):format(default, strong)
)
for _, factor in ipairs({ 1.5, 3, 1.5, 3 }) do
	local hz = profile(factor)
	local expected = factor == 3 and strong or default
	local forward = Path.FindManySync(MAP, from, { to }, false, false, hz)[1]
	local inbound = Path.FindManySync(MAP, to, { from }, false, true, hz)[1]
	assert(math.abs(forward - expected) < 1e-8, "forward batch uses new shortcut")
	assert(math.abs(inbound - expected) < 1e-8, "inbound batch uses new shortcut")
end

-- The same U has only faint paint: at 10% it cannot justify the detour even at 3x.
for roadCell in pairs(st.road[1]) do
	st.road[1][roadCell] = 0.1
end
bake()
local faint = profile(3)
faint.key = "faint-road"
local faintPoints, faintCost = Path.FindSync(MAP, from, to, false, faint)
assert(faintPoints, faintCost)
assert(math.abs(faintCost - default) <= quantError + 1e-8, "partial paint must not receive full-road preference")

-- A full road along a shallower U is about 1.38 times the straight walk: the default takes it, and a preference below
-- that must plan with the straight walk it draws, not the road the bake chose.
st.road[1] = {}
for y = 17, 30 do
	st.road[1][y] = 1
	st.road[1][66 * C + y] = 1
end
for x = 0, 66 do
	st.road[1][x * C + 17] = 1
end
bake()
local function shallow(factor)
	local hz = profile(factor)
	hz.key = "shallow-road-" .. factor
	local _, cost = Path.FindSync(MAP, from, to, false, hz)
	local forward = Path.FindManySync(MAP, from, { to }, false, false, hz)[1]
	local inbound = Path.FindManySync(MAP, to, { from }, false, true, hz)[1]
	assert(math.abs(forward - cost) < 1e-8 and math.abs(inbound - cost) < 1e-8, "batches agree with the walk")
	return cost
end
assert(shallow(1.5) > default + 100, "the default takes the shallow road")
assert(math.abs(shallow(1.25) - default) <= quantError + 1e-8, "a lower preference reports the straight walk")

print("road_shortcut_spec: ok")
