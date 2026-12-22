-- Two equally fast walks around a corner. The incoming tile makes the final cluster use its reverse goal tree.
local F = assert(loadfile("tests/nav_fixture.lua"))()
local ns = {}
assert(loadfile("Routing/PathGrid.lua"))("ShortestPathForever", ns)
local G = ns.PathGrid
-- The corner is read from the walk handed to Grid.smooth, since the drawn line can be pulled straight past it.
local walked
local smooth = G.smooth
G.smooth = function(state, path, ends)
	walked = path
	return smooth(state, path, ends)
end
for _, name in ipairs({ "Path", "PathJobs" }) do
	assert(loadfile("Routing/" .. name .. ".lua"))("ShortestPathForever", ns)
end
local Path = ns.Path
local C, CS = 67, (1600 / 3) / 67
local id = 49050
local function point(x, y, z)
	return { x = (x + 0.5) * CS, y = (y + 0.5) * CS, z = z }
end

local function corner(options)
	id = id + 1
	local high = options.flat and 20 or 28
	F.install(
		id,
		F.format2({
			nx = 2,
			ny = 1,
			cell = {
				[66] = { [10] = { z = 20 } },
				[67] = { [10] = { z = 20 }, [11] = { z = high } },
				[68] = { [10] = { z = high }, [11] = { z = high } },
			},
			node = { { 66, 10, 1, out = { { 67, 10, 8, 8 } } }, { 67, 10, 1 } },
		})
	)
	local st = G.State(id)
	assert(G.grid(st, 0) and G.grid(st, 1))
	st.fmt = 4
	local entry = 66 * C + 10
	st.moves[0][entry + 1] = 1
	st.links[0].clearance = { [entry * 64] = 2 ^ 8 }
	local low, east, north, top = 10, C + 10, 11, C + 11
	local m = st.moves[1]
	m[low + 1], m[east + 1], m[north + 1], m[top + 1] = options.only and 3 or 7, 6, 9, options.only and 8 or 10
	if options.narrow then
		-- Format 4's upper bits mark a centreline-only step, east (0) or north (2).
		st.links[1].clearance = { [low * 64] = 2 ^ (options.inbound and 10 or 8), [east * 64] = 2 ^ 9 }
	end
	local profile
	if options.roads then
		st.road[1] = { [east] = 1, [low] = 1, [top] = 1 }
		profile = {
			key = "roads",
			roads = true,
			Charged = function()
				return false
			end,
		}
	end
	local a, b = point(options.inbound and 66 or 67, 10, 20), point(68, 11, high)
	if options.down then
		a, b = b, a
	end
	walked = nil
	local points, cost = Path.FindSync(id, a, b, false, profile)
	assert(points and math.abs(cost - (2 * CS + (options.inbound and 8 or 0))) < 1e-7, "the walking ETA stays exact")
	assert(walked, "the walk reaches Grid.smooth")
	for i = 1, #walked.x do
		local x, y = walked.x[i], walked.y[i]
		if x == 68 and y == 10 then
			return "east"
		end
		if x == 67 and y == 11 then
			return "north"
		end
	end
	error("the diagonal has no move and the walk needs a turn")
end
assert(corner({}) == "east", "the forward search settles the east branch first")
assert(corner({ narrow = true }) == "north", "an equally fast wider ascent wins")
assert(corner({ inbound = true }) == "north", "the reverse goal tree settles north first")
assert(corner({ inbound = true, narrow = true }) == "east", "the reverse tree tests clearance in travel direction")
assert(corner({ narrow = true, flat = true }) == "east", "flat ground keeps its original tie")
assert(corner({ narrow = true, only = true }) == "east", "a sole narrow ascent stays usable")
assert(corner({ narrow = true, down = true }) == corner({ down = true }), "downhill stays unchanged")
assert(corner({ narrow = true, roads = true }) == "east", "a more expensive off-road path cannot win a clearance tie")
print("uphill_choice_spec: ok")
