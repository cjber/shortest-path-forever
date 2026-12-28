-- What a walk search derives from the walking maps counts toward the graph budget and is released with it. Road
-- ratios once stayed for every cluster a search had read, so memory grew with each new destination (#1500).
local ns = {}
assert(loadfile("tools/load_nav.lua"))(0, nil, nil, true)
for _, file in ipairs({
	"Data/RoadCells.lua",
	"Data/RoadEdges.lua",
	"Routing/PathGrid.lua",
	"Routing/Path.lua",
	"Routing/PathJobs.lua",
}) do
	assert(loadfile(file))("ShortestPathForever", ns)
end
local Grid, Path = ns.PathGrid, ns.Path
local st = Grid.State(0)
local D = ShortestPathForeverPathData[0]

local keys = {}
for key in pairs(D.packed.graph) do
	keys[#keys + 1] = key - 1
end
table.sort(keys)
assert(#keys > 300, "map 0 has graphs to read")

local function kept()
	collectgarbage("collect")
	collectgarbage("collect")
	return collectgarbage("count")
end

-- Every table keyed by cluster that is derived from a graph belongs to a cluster whose graph is held and charged.
local function owned()
	for _, field in ipairs({ "roadEdges", "roadIn", "roadStrong", "roadInStrong", "graphSize", "inBuilt" }) do
		for k in pairs(st[field]) do
			assert(st.nodes[k] and st.graphUsed[k], field .. " outlived the graph of cluster " .. k)
		end
	end
end

Path.graphKB = 1024
local before = kept()
for i = 1, 300 do
	local nodes = Grid.nodesOf(st, keys[i])
	if nodes[1] then
		Grid.roadEdges(st, nodes[1])
		Grid.roadEdges(st, nodes[1], true)
		Grid.roadEdgesIn(st, nodes[#nodes])
		Grid.roadEdgesIn(st, nodes[#nodes], true)
	end
end
local grown = (kept() - before) / 1024
owned()
-- The budget, the cluster being read past it, and the packed maps' bookkeeping; unreleased ratios took over 20 MB.
assert(grown < 4, ("reading 300 clusters' road ratios kept %.1f MB under a 1 MB budget"):format(grown))

-- A ratio's offset in its cluster counts the edges of the entrances before it, without decoding them all.
Path.graphKB = math.huge
local k = keys[301]
local nodes = Grid.nodesOf(st, k)
Grid.roadEdges(st, nodes[#nodes])
local strong = Grid.roadEdges(st, nodes[#nodes], true)
local decoded = 0
for _, id in ipairs(nodes) do
	if type(st.nadj[id]) == "table" then
		decoded = decoded + 1
	end
end
assert(#nodes > 1 and decoded == 1, decoded .. " entrances decoded to read one entrance's ratios")
-- The whole cluster's ratios read in order, to check that each entrance starts at its own.
local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function digit(s, i)
	return B64:find(s:sub(i, i), 1, true) - 1
end
for _, set in ipairs({
	{ baked = ns.RoadEdges, limit = Grid.OFFROAD, choice = Grid.OFFROAD, real = 1 },
	{ baked = ns.RoadEdgesStrong, limit = Grid.ROAD_MAX, choice = false, real = false, strong = true },
}) do
	local s, expected, pos = set.baked[0][k + 1] or "", {}, 1
	while pos <= #s do
		if s:sub(pos, pos) == "=" then
			for _ = 1, digit(s, pos + 1) * 64 + digit(s, pos + 2) do
				expected[#expected + 1] = { set.choice, set.real, set.choice, set.real }
			end
			pos = pos + 3
		else
			local edge = {}
			for j = 1, 4 do
				edge[j] = 1 + digit(s, pos + j - 1) / 63 * (set.limit - 1)
			end
			expected[#expected + 1], pos = edge, pos + 4
		end
	end
	local e = 0
	for i, id in ipairs(nodes) do
		local ratios = Grid.roadEdges(st, id, set.strong)
		for first = 0, #Grid.adjacent(st, id) / 3 * 4 - 4, 4 do
			e = e + 1
			local edge = expected[e] or { set.choice, set.real, set.choice, set.real }
			for j = 1, 4 do
				assert(ratios[first + j] == edge[j], "entrance " .. i .. " reads another entrance's ratios")
			end
		end
	end
end
assert(#strong == #Grid.adjacent(st, nodes[#nodes]) / 3 * 4, "strong ratios cover every edge")
for i = 1, #strong do
	assert(not strong[i] or strong[i] >= 1 and strong[i] <= Grid.ROAD_MAX, strong[i])
end

-- A reverse search that pauses while another releases its cluster publishes nothing the budget cannot release.
local now = 0
Path.clock = function()
	now = now + 1
	return now
end
local target = keys[302]
local id = Grid.nodesOf(st, target)[1]
Grid.Deadline(now)
local reverse = coroutine.create(function()
	Grid.preceding(st, id)
end)
local paused = false
while coroutine.status(reverse) ~= "dead" do
	assert(coroutine.resume(reverse))
	if not paused and coroutine.status(reverse) == "suspended" and st.nodes[target] then
		paused = true
		Grid.Deadline(math.huge)
		Path.graphKB = 0
		Grid.Idle()
		Path.graphKB = math.huge
		assert(not st.nodes[target], "the graph was released mid-search")
		Grid.Deadline(now)
	end
end
Grid.Deadline(math.huge)
assert(paused, "the reverse search paused")
owned()

-- An idle sweep also drops the neighbours' records an inbound list was read from without holding their graphs.
Grid.Idle()
for key in pairs(D.graph) do
	assert(st.nodes[key - 1], "records of cluster " .. (key - 1) .. " stayed outside the budget")
end

-- Entrances with only default edges, and as many of them, read one table, which goes with the states that held it.
local held, shared = setmetatable({}, { __mode = "v" }), 0
do
	local state, seen = Grid.State(0), {}
	for i = 1, 300 do
		for _, entrance in ipairs(Grid.nodesOf(state, keys[i])) do
			local ratios, default = Grid.roadEdges(state, entrance), true
			for j = 1, #ratios, 2 do
				default = default and ratios[j] == Grid.OFFROAD and ratios[j + 1] == 1
			end
			if default and #ratios > 0 then
				local first = seen[#ratios]
				assert(not first or first == ratios, "two default entrances hold a table each")
				shared = shared + (first and 1 or 0)
				seen[#ratios] = ratios
			end
		end
	end
	for length, ratios in pairs(seen) do
		held[length] = ratios
	end
end
assert(shared > 100 and next(held), "the sample read " .. shared .. " repeat default entrances")
st = nil -- luacheck: ignore 311 (the state must not keep its ratios past the reset)
Grid.Reset()
kept()
assert(not next(held), "default ratios outlived the states that read them")
