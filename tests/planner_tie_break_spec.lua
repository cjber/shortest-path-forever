-- The planner's label heap (Routing/Planner.lua): equal scores come out by the place they reach, then the mode that
-- reached it, then the label's arrival state and time, so the order edges became known never picks an equal route.
local ns = {}
assert(loadfile("Routing/Planner.lua"))("ShortestPathForever", ns)
local Before = ns.Planner.LabelBefore
assert(type(Before) == "function", "the planner orders its labels")

local function labels(entries)
	local out = { key = {}, node = {}, state = {}, time = {}, edge = {} }
	for _, entry in ipairs(entries) do
		local id = #out.node + 1
		out.key[id], out.node[id], out.state[id], out.time[id] = entry.key, entry.node, entry.state, entry.time
		if entry.mode then
			out.edge[id] = { mode = entry.mode }
		end
	end
	return out
end

local function entry(key, node, mode, state, time)
	return { key = key, node = node, mode = mode, state = state, time = time }
end

-- A lower score always comes first.
local l = labels({ entry(10, 5, "walk", 0, 10), entry(9, 9, "boat", 5, 100) })
assert(Before(l, 2, 1) and not Before(l, 1, 2), "score orders first")

-- Equal scores: the lower place, whatever order the edges were learned in.
l = labels({ entry(10, 7, "walk", 0, 10), entry(10, 3, "walk", 0, 10) })
assert(Before(l, 2, 1) and not Before(l, 1, 2), "place breaks an equal score")

-- Equal score and place: the mode's name.
l = labels({ entry(10, 3, "walk", 0, 10), entry(10, 3, "boat", 0, 10) })
assert(Before(l, 2, 1) and not Before(l, 1, 2), "mode breaks an equal place")

-- Equal score, place and mode: the smaller arrival state.
l = labels({ entry(10, 3, "walk", 8, 10), entry(10, 3, "walk", 2, 20) })
assert(Before(l, 2, 1) and not Before(l, 1, 2), "state breaks an equal mode")

-- Equal down to the state: the earlier arrival.
l = labels({ entry(10, 3, "walk", 2, 30), entry(10, 3, "walk", 2, 20) })
assert(Before(l, 2, 1) and not Before(l, 1, 2), "time breaks an equal state")

-- The start label has no edge; it sorts before a mode rather than reading nil.
l = labels({ entry(10, 3, "walk", 0, 10), entry(10, 3, nil, 0, 10) })
assert(Before(l, 2, 1) and not Before(l, 1, 2), "no edge sorts before a mode")

-- Every field equal: neither comes first, so insertion order stays the fallback.
l = labels({ entry(10, 3, "walk", 2, 20), entry(10, 3, "walk", 2, 20) })
assert(not Before(l, 1, 2) and not Before(l, 2, 1), "equal labels keep their order")

print("planner_tie_break_spec: ok")
