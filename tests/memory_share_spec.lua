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
print("memory share spec OK")
