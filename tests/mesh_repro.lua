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
	return 31 - math.floor(p.x / T.TILE), 31 - math.floor(p.y / T.TILE)
end

---Whether the unpacked pack holds the tile under world point p of `map`.
function repro.covers(T, map, p)
	local data = ShortestPathForeverMesh and ShortestPathForeverMesh[map]
	local row, col = repro.tileOf(T, p)
	return data ~= nil and data.index[row * 100 + col] ~= nil
end

local function cross(ax, ay, bx, by, px, py)
	return (bx - ax) * (py - ay) - (by - ay) * (px - ax)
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
---`downhill`). The step's ground is read every lattice step (1/15 yd), each sample on the floor the previous one
---stood on; a sample counts for a steep triangle only strictly inside it, so a walk along a steep triangle's edge
---does not cross it. Inside-ness is interpolated from the step's two ends, read in exact lattice steps (X, Y), so it
---is exact (zero on the edge) when the ends are mesh corners.
function repro.uphill(T, map, walk)
	local S = T.STEPS
	for i = 2, #walk.points do
		local p, q = walk.points[i - 1], walk.points[i]
		if not q.link then
			local px, py, qx, qy = p.X, p.Y, q.X, q.Y
			local dx, dy = qx - px, qy - py
			local n = math.max(1, math.ceil(math.sqrt(dx * dx + dy * dy)))
			local z = p.z
			for k = 0, n - 1 do
				local u = (k + 0.5) / n
				local x, y = px + dx * u, py + dy * u
				local tile = T.Get(map, 31 - math.floor(x / T.TILE_STEPS), 31 - math.floor(y / T.TILE_STEPS))
				if tile then
					T.Geometry(tile)
					local t = T.Locate(tile, x, y, z)
					if t then
						z = T.Height(tile, t, x, y)
						if T.class(tile, t) == 1 then
							local a, b, c = T.corners(tile, t)
							local ax, ay, az = T.vertex(tile, a)
							local bx, by, bz = T.vertex(tile, b)
							local cx, cy, cz = T.vertex(tile, c)
							local inside = true
							for _, e in ipairs({ { ax, ay, bx, by }, { bx, by, cx, cy }, { cx, cy, ax, ay } }) do
								local w = (1 - u) * cross(e[1], e[2], e[3], e[4], px, py)
									+ u * cross(e[1], e[2], e[3], e[4], qx, qy)
								inside = inside and w > 0
							end
							local nx = (by - ay) * (cz - az) - (bz - az) * (cy - ay)
							local ny = (bz - az) * (cx - ax) - (bx - ax) * (cz - az)
							if inside and nx * dx + ny * dy < 0 then
								return { x = x / S, y = y / S }
							end
						end
					end
				end
			end
		end
	end
end

return repro
