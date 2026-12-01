-- The gate graph costs for tools/baker/mesh_gen.py: for each named tile, the exact in-tile walking cost between its
-- S3 nodes, by the runtime's own search (Mesh.Costs), so the corridor the router plans and the walk it searches price a
-- stretch alike. Run from the repository root:
--     luajit tools/baker/mesh_costs.lua LUADIR MAP OUT KEY...
-- LUADIR is a tools/pack_mesh.py --root, KEY is row * 100 + col. OUT gets "edge KEY FROM TO CS" lines for walks with no
-- falls, "fall KEY FROM TO CS" lines for walks that may take the tile's falls (CS centi-seconds of running), and
-- "unbound KEY GATE" for a gate row the decoder binds to no border edge.
--
-- Walks start at gates and the landings of other tiles' records in the tile, and end at gates and the ledges of the
-- tile's records into other tiles, the nodes the corridor (Routing/MeshCorridor.lua) enters and leaves by. A walk with
-- no falls stays in its piece; one with falls may leave it, so it is costed to every target in the tile. Every baked
-- fall is safe, so one policy that allows falls allows every one.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local dir, map, out = arg[1], tonumber(arg[2]), arg[3]
assert(dir and map and out and arg[4], "usage: luajit tools/baker/mesh_costs.lua LUADIR MAP OUT KEY...")
local ns = env.load()
local Mesh, T = ns.Mesh, ns.MeshTile

env.unpack(dir)

local RUN = 7 -- yd/s, the format's running speed for S3 costs

-- Node n's point { t, x, y, z } in global steps, or nil for an unbound gate.
local function point(tile, n)
	local kind, ref = tile.node[n + 1], tile.ref[n + 1] + 1
	if kind == 0 then
		return T.GatePoint(tile, ref)
	end
	local t, x, y
	if kind == 1 then
		local rec = tile.fall[ref]
		t, x, y = rec.start, rec.qx, rec.qy
	else
		local inc = tile.incoming[ref]
		t, x, y = inc.finish, inc.lx, inc.ly
	end
	return { t = t, x = x, y = y, z = T.Height(tile, t, x, y) }
end

-- Writes `kind` lines for the costs from each source in `list` to every target in `list` but itself.
local function costs(f, kind, key, list, allow, policy)
	for _, from in ipairs(list) do
		if from.from then
			local targets = {}
			for _, to in ipairs(list) do
				if to ~= from and to.to then
					targets[#targets + 1] =
						{ row = to.row, col = to.col, t = to.t, x = to.x, y = to.y, z = to.z, n = to.n }
				end
			end
			if targets[1] then
				Mesh.Costs(map, from, targets, allow, policy)
				for _, to in ipairs(targets) do
					if to.g then
						local cs = math.floor(to.g / T.STEPS / RUN * 100 + 0.5)
						f:write(string.format("%s %d %d %d %d\n", kind, key, from.n, to.n, cs))
					end
				end
			end
		end
	end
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
	local all, byPiece = {}, {}
	for n = 0, tile.nnodes - 1 do
		local p = point(tile, n)
		if p then
			local kind = tile.node[n + 1]
			p.row, p.col, p.n = row, col, n
			p.from, p.to = kind ~= 1, kind ~= 3
			all[#all + 1] = p
			local k = T.piece(tile, p.t)
			byPiece[k] = byPiece[k] or {}
			table.insert(byPiece[k], p)
		end
	end
	local allow = { [key] = true }
	for _, list in pairs(byPiece) do
		costs(f, "edge", key, list, allow, false)
	end
	-- with no fall in the tile, a walk that may take falls is the walk with none
	for k = 1, tile.nfalls do
		local rec = tile.fall[k]
		if rec.here and not rec.step then
			costs(f, "fall", key, all, allow, { health = 1 })
			break
		end
	end
	T.Unpin(tile)
end
f:close()
