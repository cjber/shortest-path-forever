-- A decoded cluster's link lists and an entrance's default road ratios repeat thousands of times over. Each sequence
-- is held once: these tables were most of what a search kept (#1715, #1816).
local ns = {}
assert(loadfile("tools/load_nav.lua"))(1, nil, nil, true)
for _, file in ipairs({
	"Data/RoadCells.lua",
	"Data/RoadEdges.lua",
	"Routing/PathGrid.lua",
	"Routing/Path.lua",
	"Routing/PathJobs.lua",
}) do
	assert(loadfile(file))("ShortestPathForever", ns)
end
local Grid = ns.PathGrid

-- The upvalue a decode's link scratch is pooled in.
local function pooled()
	for i = 1, 20 do
		local name, value = debug.getupvalue(Grid.DropScratch, i)
		if name == "spare" then
			return value
		end
	end
end

-- Contents and order, against lists written out by hand: the same steps and drop from two cells and two clusters, a
-- shorter list that starts the same way, and reverse lists fed by two cells.
local F = assert(loadfile("tests/nav_fixture.lua"))()
local ground = {}
for gx = 8, 14 do
	ground[gx] = {}
	for gy = 8, 81 do
		ground[gx][gy] = { z = 20 }
	end
end
local records = {}
local function from(gx, gy, ...)
	for _, step in ipairs({ ... }) do
		records[#records + 1] = { gx, gy, step[1], step[2], step[3] }
	end
end
local east, west, north, drop = { 1, 0 }, { -1, 0 }, { 0, 1 }, { 2, 0, 5 }
from(10, 10, east, west, north, drop)
from(10, 12, east, west)
from(12, 10, west)
from(10, 77, east, west, north, drop)
_G.ShortestPathForeverPathData[42] = F.format3({ nx = 1, ny = 2, cell = ground, link = records })

local function step(dx, dy, cost)
	return dx + 8 + 16 * (dy + 8) + 256 + 16384 * (cost or 0)
end
local function cellKey(gx, gy)
	return (gx % 67) * 67 + gy % 67 + 1
end
local function reads(name, decoded, expected)
	local seen = 0
	for node, list in pairs(decoded) do
		if type(node) == "number" then
			seen = seen + 1
			local got, want = table.concat(list, ","), table.concat(expected[node] or {}, ",")
			assert(got == want, ("%s of node %d reads {%s}, not {%s}"):format(name, node, got, want))
		end
	end
	local count = 0
	for _ in pairs(expected) do
		count = count + 1
	end
	assert(seen == count, ("%s holds %d lists, not %d"):format(name, seen, count))
end

local small = Grid.State(42)
-- No search is queued, so nothing would drain a pooled scratch: a decode asked for directly keeps none.
assert(Grid.grid(small, 0))
assert(pooled() == nil, "a decode outside a search kept its link scratch")
local full = { step(1, 0), step(-1, 0), step(0, 1), step(2, 0, 5) }
reads("links", small.links[0], {
	[cellKey(10, 10)] = full,
	[cellKey(10, 12)] = { step(1, 0), step(-1, 0) },
	[cellKey(12, 10)] = { step(-1, 0) },
})
reads("linksIn", small.linksIn[0], {
	[cellKey(11, 10)] = { step(-1, 0), step(1, 0) },
	[cellKey(9, 10)] = { step(1, 0) },
	[cellKey(10, 11)] = { step(0, -1) },
	[cellKey(12, 10)] = { step(-2, 0, 5) },
	[cellKey(11, 12)] = { step(-1, 0) },
	[cellKey(9, 12)] = { step(1, 0) },
})
-- A sweep that keeps the player's cluster keeps its lists shared with what is decoded next.
Grid.Pin(42, { [0] = true })
Grid.Idle()
assert(Grid.grid(small, 1))
assert(
	small.links[1][cellKey(10, 77)] == small.links[0][cellKey(10, 10)],
	"a list was copied after a sweep kept its cluster"
)
Grid.Pin()

local st = Grid.State(1)

local keys = {}
for key in pairs(ShortestPathForeverPathData[1].packed.grid) do
	keys[#keys + 1] = key - 1
end
table.sort(keys)

local bySequence, lists, copies = {}, 0, 0
for i = 1, 12 do
	local k = keys[i * 40]
	if Grid.grid(st, k) then
		for _, links in ipairs({ st.links[k], st.linksIn[k] }) do
			for node, list in pairs(links) do
				if type(node) == "number" then
					local sequence = table.concat(list, ",")
					lists = lists + 1
					if not bySequence[sequence] then
						bySequence[sequence] = list
					elseif bySequence[sequence] ~= list then
						copies = copies + 1
					end
				end
			end
		end
	end
end
assert(lists > 1000, "the sample decoded " .. lists .. " link lists")
assert(copies == 0, ("%d of %d link lists are copies of another list"):format(copies, lists))

local ratios, shared, entrances = {}, 0, 0
for i = 1, 300 do
	for _, id in ipairs(Grid.nodesOf(st, keys[i])) do
		local r = Grid.roadEdges(st, id)
		local default = #r > 0
		for j = 1, #r, 2 do
			default = default and r[j] == Grid.OFFROAD and r[j + 1] == 1
		end
		if default then
			entrances = entrances + 1
			if ratios[#r] == r then
				shared = shared + 1
			end
			ratios[#r] = ratios[#r] or r
		end
	end
end
assert(entrances > 100, "the sample read " .. entrances .. " entrances with default ratios")
-- One table per edge count, whichever entrance asks.
local counts = 0
for _ in pairs(ratios) do
	counts = counts + 1
end
assert(shared == entrances - counts, ("%d default entrances hold %d tables"):format(entrances, entrances - shared))
-- The shared default ratios go with the states that held them.
local held = setmetatable({}, { __mode = "v" })
for length, r in pairs(ratios) do
	held[length], ratios[length] = r, nil
end
assert(next(held), "a default ratio array to watch")
st = nil -- luacheck: ignore 311 (the state must not keep its ratios past the reset)
Grid.Reset()
collectgarbage("collect")
collectgarbage("collect")
assert(not next(held), "default ratios outlived the states that read them")
print("memory share spec OK")
