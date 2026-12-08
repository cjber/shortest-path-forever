-- Checks the issue specs make on mesh walks: the walking pack to read on real terrain, whether it holds a point's tile,
-- and the exact properties a walk keeps (steep ground left only downhill, a wall not crossed).
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")

local repro = {}

---Unpacks the real walking pack: the shipped one once Data/MeshIndex.lua is baked, else the crop MESH_CROP names.
---Returns which it read, or nil when neither exists.
function repro.pack()
	local shipped = io.open("Data/MeshIndex.lua")
	if shipped then
		shipped:close()
		env.unpack(".")
		return "shipped pack"
	end
	return env.crop()
end

---The tile (row, col) under world point p.
function repro.tileOf(T, p)
	return T.At(p.x, p.y)
end

---Whether the unpacked pack holds the tile under world point p of `map`.
function repro.covers(T, map, p)
	local data = ShortestPathForeverMesh and ShortestPathForeverMesh[map]
	local row, col = repro.tileOf(T, p)
	return data ~= nil and data.index[row * T.ROW + col] ~= nil
end

local function cross(ax, ay, bx, by, px, py)
	return (bx - ax) * (py - ay) - (by - ay) * (px - ax)
end

---The plane distance in yards from (x, y) to segment pq.
function repro.apart(p, q, x, y)
	local dx, dy = q.x - p.x, q.y - p.y
	local n = dx * dx + dy * dy
	local s = n > 0 and math.max(0, math.min(1, ((x - p.x) * dx + (y - p.y) * dy) / n)) or 0
	return math.sqrt((p.x + s * dx - x) ^ 2 + (p.y + s * dy - y) ^ 2)
end

---Whether segments pq and ab cross at a point inside both (touching at an end does not count).
function repro.crosses(p, q, a, b)
	local d1, d2 = cross(a.x, a.y, b.x, b.y, p.x, p.y), cross(a.x, a.y, b.x, b.y, q.x, q.y)
	local d3, d4 = cross(p.x, p.y, q.x, q.y, a.x, a.y), cross(p.x, p.y, q.x, q.y, b.x, b.y)
	return d1 * d2 < 0 and d3 * d4 < 0
end

---The first step of `walk` that climbs steep ground, as { x, y } yards where it does, or nil. The mesh walks steep
---ground only downhill (docs/nav-format.md 4.2), and a fall or step (`link`) is not a walked line; a triangle's
---plane rises along a move exactly when the horizontal part of its normal points against the move (Routing/Mesh.lua
---`downhill`). Each step is followed over the triangles it crosses from the floor the walk stands on (MeshSight.Walk,
---steep ground passable both ways so the check sees it), never by finding a floor again under a point: a walk along
---the edge of its floor lies on that edge, and a point rounded off it would read the floor below. A steep triangle
---counts only where the step passes strictly inside it, so a walk along its edge does not cross it, and only over more
---than a rounding sliver. Inside-ness is interpolated from the step's two ends, read in exact lattice steps (X, Y), so
---it is exact (zero on the edge) when the ends are mesh corners. `ns` is the loaded namespace (tests/mesh_env.lua
---env.load).
function repro.uphill(ns, map, walk)
	local T, Sight = ns.MeshTile, ns.MeshSight
	local S = T.STEPS
	local function get(row, col)
		local tile = T.Get(map, row, col)
		if tile then
			T.Prepare(tile) -- Sight crosses border gates, which need the tile bound
			T.Graph(tile)
		end
		return tile
	end
	local function stand(v)
		local tile = get(T.ORIGIN - math.floor(v.X / T.TILE_STEPS), T.ORIGIN - math.floor(v.Y / T.TILE_STEPS))
		return tile, tile and T.Locate(tile, v.X, v.Y, v.z)
	end
	local tile, t = stand(walk.points[1])
	for i = 2, #walk.points do
		local p, q = walk.points[i - 1], walk.points[i]
		if q.link or not t then
			tile, t = stand(q)
		else
			local px, py, qx, qy = p.X, p.Y, q.X, q.Y
			local dx, dy = qx - px, qy - py
			-- a walk's turn points off the mesh corners (on an edge, or where it turns into steep ground) are rounded
			-- in doubles, so a step leaving one may pass a sliver of the triangle across that edge: up to about 1e-11
			-- steps at world coordinates. A walked share is at least a lattice step's millionth; less is rounding.
			local sliver = 1e-6 / math.sqrt(dx * dx + dy * dy)
			local climb
			local function visit(at, u0, s0, s1)
				if climb or s1 - s0 <= sliver or T.class(at, u0) ~= 1 then
					return
				end
				local u = (s0 + s1) / 2
				local a, b, c = T.corners(at, u0)
				local ax, ay, az = T.vertex(at, a)
				local bx, by, bz = T.vertex(at, b)
				local cx, cy, cz = T.vertex(at, c)
				for _, e in ipairs({ { ax, ay, bx, by }, { bx, by, cx, cy }, { cx, cy, ax, ay } }) do
					-- Fractional funnel points are rounded in lattice coordinates. Use MeshSight's
					-- 2^-32 coordinate bound projected onto this edge's normal: a rounded point
					-- on the edge still does not put the walk inside the steep triangle.
					local side = (1 - u) * cross(e[1], e[2], e[3], e[4], px, py)
						+ u * cross(e[1], e[2], e[3], e[4], qx, qy)
					local round = (math.abs(e[3] - e[1]) + math.abs(e[4] - e[2])) * 2 ^ -32
					if side <= round then
						return
					end
				end
				local nx = (by - ay) * (cz - az) - (bz - az) * (cy - ay)
				local ny = (bz - az) * (cx - ax) - (bx - ax) * (cz - az)
				if nx * dx + ny * dy < 0 then
					climb = { x = (px + dx * u) / S, y = (py + dy * u) / S }
				end
			end
			local nextTile, nextT = Sight.Walk(tile, t, px, py, qx, qy, get, visit, true)
			if climb then
				return climb
			end
			if nextTile then
				tile, t = nextTile, nextT
			else
				-- a wall stops the line: the walk's next step starts from its own floor
				tile, t = stand(q)
			end
		end
	end
end

return repro
