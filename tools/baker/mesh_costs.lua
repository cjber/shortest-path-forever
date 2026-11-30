-- The gate graph costs for tools/baker/mesh_gen.py: for each named tile, the exact in-tile walking cost between the
-- S3 nodes of each piece, by the runtime's own search (Mesh.Costs), so the corridor the router plans and the walk it
-- searches price a stretch alike. Run from the repository root:
--     luajit tools/baker/mesh_costs.lua LUADIR MAP OUT KEY...
-- LUADIR holds tools/pack_mesh.py's Mesh<MAP>*.lua, KEY is row * 100 + col. OUT gets "edge KEY FROM TO CS" lines (CS
-- centi-seconds of running) and "unbound KEY GATE" for a gate row the decoder binds to no border edge.
--
-- Walks start at gates and landings and end at gates and the ledges of falls that land in the tile. The others are
-- never shorter than a path the corridor already has: a walk out of a ledge or into a landing is no shorter than the
-- straight line or walk that reaches past it (the corridor starts and ends at any node of the piece by straight
-- distance), and a ledge whose landing is in another tile has no fall edge to leave by.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local dir, map, out = arg[1], tonumber(arg[2]), arg[3]
assert(dir and map and out and arg[4], "usage: luajit tools/baker/mesh_costs.lua LUADIR MAP OUT KEY...")
local ns = env.load()
local Mesh, T = ns.Mesh, ns.MeshTile

ShortestPathForeverMesh = {}
assert(loadfile(dir .. "/Mesh" .. map .. ".lua"))()
for i = 1, math.huge do
	local f = loadfile(dir .. "/Mesh" .. map .. "_" .. i .. ".lua")
	if not f then
		break
	end
	f()
end

local RUN = 7 -- yd/s, the format's running speed for S3 costs

-- A gate's point: its midpoint along the border, moved onto the nearest of its bound edges.
local function gatePoint(tile, g)
	local mx, my = T.GateMid(tile, g)
	local alongY = tile.gate[g].side < 2
	local m = alongY and my or mx
	local best, bd
	for _, k in ipairs(tile.gateEdges[g]) do
		local t, e = math.floor(k / 3), k % 3
		local p = { T.corners(tile, t) }
		local ax, ay, az = T.vertex(tile, p[e + 1])
		local bx, by, bz = T.vertex(tile, p[(e + 1) % 3 + 1])
		local ua, ub = alongY and ay or ax, alongY and by or bx
		local s = math.max(0, math.min(1, (m - ua) / (ub - ua)))
		local d = math.abs(ua + s * (ub - ua) - m)
		if not bd or d < bd then
			best, bd = { t = t, x = ax + s * (bx - ax), y = ay + s * (by - ay), z = az + s * (bz - az) }, d
		end
	end
	return best
end

-- Node n's point { t, x, y, z } in global steps and its piece, or nil when it has none (an unbound gate, or a fall whose
-- landing tile is not loaded).
local function point(tile, n)
	local kind, ref = tile.node[n + 1], tile.ref[n + 1]
	if kind == 0 then
		if not tile.gateEdges[ref + 1] then
			return nil
		end
		return gatePoint(tile, ref + 1), tile.gatePiece[ref + 1]
	end
	local rec = tile.fall[ref + 1]
	local land = T.Get(map, T.Beside(tile.row, tile.col, rec.side))
	if not land then
		return nil
	end
	T.Geometry(land)
	Mesh.FallEnds(tile, ref + 1, land)
	if kind == 1 then
		return { t = rec.start, x = rec.qx, y = rec.qy, z = rec.qz }, T.piece(tile, rec.start)
	end
	return { t = rec.finish, x = rec.lx, y = rec.ly, z = rec.lz }, T.piece(tile, rec.finish)
end

local f = assert(io.open(out, "w"))
T.limit = 64
for i = 4, #arg do
	local key = tonumber(arg[i])
	local row, col = math.floor(key / 100), key % 100
	local tile = assert(T.Get(map, row, col), "no tile " .. key)
	T.Pin(tile)
	T.Bind(tile)
	T.Graph(tile)
	for g = 1, tile.ngates do
		if not tile.gateEdges[g] then
			f:write(string.format("unbound %d %d\n", key, g - 1))
		end
	end
	local byPiece = {}
	for n = 0, tile.nnodes - 1 do
		local p, k = point(tile, n)
		if p then
			local kind = tile.node[n + 1]
			p.row, p.col, p.n = row, col, n
			p.from = kind ~= 1
			p.to = kind == 0 or (kind == 1 and tile.fall[tile.ref[n + 1] + 1].side == 7)
			byPiece[k] = byPiece[k] or {}
			table.insert(byPiece[k], p)
		end
	end
	local allow = { [key] = true }
	for _, list in pairs(byPiece) do
		for _, from in ipairs(list) do
			local targets = {}
			for _, to in ipairs(from.from and list or {}) do
				if to ~= from and to.to then
					targets[#targets + 1] = { row = row, col = col, t = to.t, x = to.x, y = to.y, z = to.z, n = to.n }
				end
			end
			if targets[1] then
				Mesh.Costs(map, from, targets, allow)
				for _, to in ipairs(targets) do
					if to.g then
						local cs = math.floor(to.g / T.STEPS / RUN * 100 + 0.5)
						f:write(string.format("edge %d %d %d %d\n", key, from.n, to.n, cs))
					end
				end
			end
		end
	end
	T.Unpin(tile)
end
f:close()
