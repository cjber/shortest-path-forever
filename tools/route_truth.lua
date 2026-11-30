-- Route start and goal pairs through the real planner on the shipped walking maps, for tools/route_truth.py and
-- tests/route_truth_spec.lua.
--
--     luajit tools/route_truth.lua PAIRS     # PAIRS: "name map x1 y1 z1 x2 y2 z2" per line; prints one TSV row each
--
-- An unknown height is written "-". A row is name, whether each end stands on the map (nil when its height is unknown),
-- cost, drawn horizontal length, link credit, end slack, the first place tests/walk_follow.lua cannot follow, and the
-- drawn points as "x,y,z[,j]" (j marks a drop's departure).
-- From Lua, loadfile("tools/route_truth.lua")(ns) returns the module for a caller that already loaded the planner.
local arg1 = ...
local ns = type(arg1) == "table" and arg1 or nil
if not ns then
	ns = {}
	for _, file in ipairs({
		"Data/RoadCells.lua",
		"Data/RoadEdges.lua",
		"Routing/PathGrid.lua",
		"Routing/Path.lua",
		"Routing/PathJobs.lua",
	}) do
		assert(loadfile(file))("ShortestPathForever", ns)
	end
end
local Path, Grid = ns.Path, ns.PathGrid
local follow = assert(loadfile("tests/walk_follow.lua"))().new(ns)
local floor, sqrt, format = math.floor, math.sqrt, string.format

local M = { follow = follow }

-- One pair through Path.FindSync. drawn is the polyline's horizontal length; credit and slack are the lower bound's
-- allowances tests/caves_cities_spec.lua uses (walk_follow's linkCredit and the two ends' offsets from their cells).
function M.route(map, a, b)
	local st = Grid.State(map)
	local from, to = { x = a[1], y = a[2], z = a[3] }, { x = b[1], y = b[2], z = b[3] }
	local r = {
		standsA = from.z and follow.stands(map, from.x, from.y, from.z),
		standsB = to.z and follow.stands(map, to.x, to.y, to.z),
		slack = follow.offset(st, from.x, from.y) + follow.offset(st, to.x, to.y),
	}
	local points, cost = Path.FindSync(map, from, to)
	if not points then
		return r
	end
	local drawn = 0
	for i = 2, #points do
		drawn = drawn + sqrt((points[i].x - points[i - 1].x) ^ 2 + (points[i].y - points[i - 1].y) ^ 2)
	end
	r.points, r.cost, r.drawn = points, cost, drawn
	r.credit = follow.linkCredit(st, points)
	r.follow = follow.check(map, points, from.z, to.z)
	return r
end

-- How the walking map joins drawn points p and q: the base step and every floor link from p's node with q's cell
-- offset, as { gx, gy, tx, ty, k, lc, node, value, mask, direction, baseBit, dry, offCentre, links }.
function M.joint(map, p, q)
	local st = Grid.State(map)
	local gx, gy = floor((p.x - st.x0) / st.cs), floor((p.y - st.y0) / st.cs)
	local tx, ty = floor((q.x - st.x0) / st.cs), floor((q.y - st.y0) / st.cs)
	local k, lc = Grid.locate(st, p.x, p.y)
	local node = Grid.standing(st, k, lc, p.z)
	local tk, tlc = Grid.locate(st, q.x, q.y)
	local val = Grid.grid(st, k)
	Grid.grid(st, tk)
	local dx, dy = tx - gx, ty - gy
	local j = {
		gx = gx,
		gy = gy,
		tx = tx,
		ty = ty,
		k = k,
		lc = lc,
		node = node,
		tk = tk,
		tlc = tlc,
		value = node and val[node + 1],
		targetValue = st.val[tk][tlc + 1],
		z = node and st.z[k][node + 1],
		targetZ = st.val[tk][tlc + 1] ~= 0 and st.z[tk][tlc + 1] or nil,
		links = {},
	}
	if not node then
		return j
	end
	for d = 0, 7 do
		if Grid.DX[d] == dx and Grid.DY[d] == dy then
			j.direction = d
		end
	end
	if node < st.C * st.C then
		j.mask = st.moves[k][node + 1]
		j.baseBit = j.direction and floor(j.mask / 2 ^ j.direction) % 2 == 1
	end
	-- What the search's own step admits: dry on the centre line, dry off it, and with water allowed.
	local ks, nodes = {}, {}
	local function reaches(water, offCentre)
		for i = 1, Grid.neighbours(st, k, node, gx, gy, dx, dy, water, ks, nodes, nil, offCentre) do
			if ks[i] == tk and nodes[i] == Grid.standing(st, tk, tlc, q.z) then
				return true
			end
		end
		return false
	end
	j.dry, j.offCentre, j.wet = reaches(false, false), reaches(false, true), reaches(true, false)
	for _, e in ipairs(st.links[k][node + 1] or {}) do
		if e % 16 - 8 == dx and floor(e / 16) % 16 - 8 == dy then
			j.links[#j.links + 1] = {
				layer = floor(e / 256) % 64 - 1,
				cost = floor(e / 16384) % 4096,
				free = e >= Grid.FREE,
				walk = floor(e / 2 ^ 26) % 2 == 1,
			}
		end
	end
	return j
end

function M.describe(j)
	local links = {}
	for _, l in ipairs(j.links) do
		links[#links + 1] = format("layer %d cost %d%s%s", l.layer, l.cost, l.free and " free" or "", l.walk and " walk" or "")
	end
	return format(
		"cell (%d,%d) k=%d lc=%d node=%s value=%s z=%s -> cell (%d,%d) k=%d lc=%d value=%s z=%s; direction %s, "
			.. "base mask %s bit %s; search admits dry %s, off-centre %s, wet %s; floor links: %s",
		j.gx,
		j.gy,
		j.k,
		j.lc,
		tostring(j.node),
		tostring(j.value),
		tostring(j.z),
		j.tx,
		j.ty,
		j.tk,
		j.tlc,
		tostring(j.targetValue),
		tostring(j.targetZ),
		tostring(j.direction),
		tostring(j.mask),
		tostring(j.baseBit),
		tostring(j.dry),
		tostring(j.offCentre),
		tostring(j.wet),
		#links > 0 and table.concat(links, ", ") or "none"
	)
end

if type(arg1) == "string" then
	Path.cacheKB = math.huge
	local loaded = {}
	for line in io.lines(arg1) do
		local name, map, x1, y1, z1, x2, y2, z2 = line:match("^(%S+) (%S+) (%S+) (%S+) (%S+) (%S+) (%S+) (%S+)$")
		map = tonumber(map)
		if not loaded[map] then
			assert(loadfile("tools/load_nav.lua"))(map)
			loaded[map] = true
		end
		local r = M.route(map, { tonumber(x1), tonumber(y1), tonumber(z1) }, { tonumber(x2), tonumber(y2), tonumber(z2) })
		local pts = {}
		for _, p in ipairs(r.points or {}) do
			pts[#pts + 1] = format("%.2f,%.2f,%.2f%s", p.x, p.y, p.z or 0, p.jump and ",j" or "")
		end
		print(
			table.concat({
				name,
				tostring(r.standsA),
				tostring(r.standsB),
				r.cost and format("%.2f", r.cost) or "-",
				r.drawn and format("%.2f", r.drawn) or "-",
				r.credit and format("%.2f", r.credit) or "-",
				format("%.2f", r.slack),
				r.follow and format("%s@%.1f,%.1f", r.follow.kind, r.follow.x, r.follow.y) or "ok",
				table.concat(pts, " "),
			}, "\t")
		)
	end
end

return M
