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
local offset = 0
for i, id in ipairs(nodes) do
	assert(st.roadEdges[k].at[i] == offset, "entrance " .. i .. " reads another entrance's ratios")
	assert(st.roadStrong[k].at[i] == offset, "entrance " .. i .. " reads another entrance's strong ratios")
	offset = offset + #Grid.adjacent(st, id) / 3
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
