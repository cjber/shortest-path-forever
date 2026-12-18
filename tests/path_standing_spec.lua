-- A floor that original collision separates from its cell's centre stands where the bake stored it.
local ns = {}
for _, name in ipairs({ "PathCeiling", "PathGrid", "Path", "PathJobs" }) do
	assert(loadfile("Routing/" .. name .. ".lua"))("ShortestPathForever", ns)
end
local G, Path = ns.PathGrid, ns.Path
local F = assert(loadfile("tests/nav_fixture.lua"))()
local C, CS = 67, (1600 / 3) / 67

local function near(a, b, why)
	assert(a and math.abs(a - b) < 1e-6, why .. ": " .. tostring(a) .. " vs " .. tostring(b))
end

-- Decode: the second node (delta 1) and the first floor (delta 3), each at the middle of its 64th.
local floors = "AAC" .. "DBgIAA" .. "ABgKAA" .. "AAAAAA"
local function tiny(floor)
	return {
		format = 4,
		cells = 2,
		cx0 = 0,
		cy0 = 0,
		nx = 1,
		ny = 1,
		swim = 3,
		zstep = 2,
		graph = {},
		height = { "Xy" },
		grid = { "BEAAy" },
		floor = { floor },
	}
end
local narrow = "ABA" -- node 0, direction 1, layer 0
_G.ShortestPathForeverPathData = {
	[50] = tiny(floors),
	[51] = tiny(floors .. "@AACBDA/gB"),
	[52] = tiny(floors .. "@AACBDA/gB" .. narrow),
	[53] = tiny(floors .. narrow),
}
local function state(map)
	local st = assert(G.State(map))
	assert(G.grid(st, 0))
	return st
end
for _, map in ipairs({ 51, 52 }) do
	local st = state(map)
	local x, y, off = G.spot(st, 0, 1)
	near(x, 0.5 / 64, "stored x")
	near(y, 1 + 32.5 / 64, "stored y")
	assert(off)
	x, y, off = G.spot(st, 0, 4)
	near(x, 1 + 63.5 / 64, "stored floor x")
	near(y, 1 + 1.5 / 64, "stored floor y")
	assert(off)
	x, y, off = G.spot(st, 0, 0)
	assert(x == 0.5 and y == 0.5 and not off, "an unlisted node stands at its centre")
end
local function clearance(map)
	local found = {}
	for key, value in pairs(state(map).links[0].clearance or {}) do
		found[#found + 1] = key .. "=" .. value
	end
	table.sort(found)
	return table.concat(found, ",")
end
assert(clearance(53) ~= "" and clearance(52) == clearance(53), "the section leaves the records after it intact")
assert(not state(50).links[0].stands, "a map without the section decodes as before")

-- A corridor of cells whose middle one stands a tenth of a cell from its west edge.
local map = 54
local row = {}
for y = 5, 15 do
	row[y] = { z = 20 }
end
F.install(
	map,
	F.format2({
		nx = 1,
		ny = 1,
		cell = { [10] = row },
		-- A second floor in the middle cell, on the far side of the wall.
		floor = { { 10, 10, 26, 1, 0 } },
		node = { { 10, 5, 1 } },
	})
)
local st = state(map)
local middle, above = 10 * C + 10, C * C
local function point(x, y, z)
	return { x = st.x0 + x * CS, y = st.y0 + y * CS, z = z }
end
local from, to = point(10.5, 6.5, 20), point(10.5, 14.5, 20)
local function routed()
	local drawn, reason = Path.FindSync(map, from, to)
	return assert(drawn, reason)
end
assert(#routed() == 2, "the corridor is one straight segment without a stored point")

st.links[0].stands = { [middle] = 64 * 6 + 32 }
local drawn = routed()
local met = false
for i, p in ipairs(drawn) do
	local gx, gy = (p.x - st.x0) / CS, (p.y - st.y0) / CS
	if math.floor(gx) == 10 and math.floor(gy) == 10 then
		near(gx, 10 + 6.5 / 64, "the drawn waypoint's x")
		near(gy, 10 + 32.5 / 64, "the drawn waypoint's y")
		met = true
		-- The steps into and out of it are the walk's own.
		for _, side in ipairs({ -1, 1 }) do
			near((drawn[i + side].y - st.y0) / CS, 10.5 + side, "the neighbouring waypoint")
		end
	end
end
assert(met, "no pulled segment passes through the cell's centre")

-- A point beside the wall belongs to the floor standing on its side of it, where the heights do not settle it.
local function snapped(x, z)
	local p = point(x, 10.5, z)
	return (G.snap(st, 0, middle, p.x, p.y, z))
end
assert(snapped(10.05, 23) == middle and snapped(10.95, 23) == above)
assert(snapped(10.95, 20) == middle and snapped(10.05, 26) == above, "a clear height still settles it")
st.links[0].stands = nil
assert(snapped(10.05, 23) == snapped(10.95, 23), "without a stored point the position in the cell is not asked")
print("path standing: ok")
