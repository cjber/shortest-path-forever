-- One tile as tools/baker/mesh_flood.cpp searches it for tools/baker/mesh_gen.py's gate graph costs: the decoded tile,
-- read through the runtime's own accessors (Routing/MeshTile.lua and the modules it loads), and its S3 nodes. Run
-- from the repository root:
--     luajit tools/baker/mesh_flood.lua LUADIR MAP KEY OUT
-- LUADIR is a tools/baker/mesh_blocks.py --root, KEY is row * 100 + col.
--
-- The cost search is confined to its tile (allow holds the tile alone), so a gate edge leads nowhere and a record
-- landing in another tile is never taken: OUT holds the tile's own polygons, the edges beyond each polygon edge
-- inside the tile, and the records that land in it. Every coordinate is written to 17 significant digits, which
-- reads back as the same double.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local dir, map, key, out = arg[1], tonumber(arg[2]), tonumber(arg[3]), arg[4]
assert(dir and map and key and out, "usage: luajit tools/baker/mesh_flood.lua LUADIR MAP KEY OUT")
local ns = env.load()
local Mesh, T = ns.Mesh, ns.MeshTile
local floor = math.floor
local polygon, slot, cornerOf, vertex, polyOf = T.polygon, T.slot, T.cornerOf, T.vertex, T.polyOf
local STEEP = 1 -- the steep ground class (Routing/Mesh.lua)

env.unpack(dir)

local row, col = floor(key / 100), key % 100
local tile = assert(T.Get(map, row, col), "no tile " .. key)
T.Pin(tile)
T.Bind(tile)
T.Graph(tile)
if tile.falls then
	T.FallFrom(tile)
end

local f = assert(io.open(out, "w"))
local buf, n = {}, 0
local function put(...)
	for i = 1, select("#", ...) do
		n = n + 1
		buf[n] = select(i, ...)
	end
	if n > 4096 then
		f:write(table.concat(buf, " ", 1, n), "\n")
		n = 0
	end
end
local function num(x)
	return string.format("%.17g", x)
end

-- Node n's point, where a walk starts or ends there: t, x, y in global steps, or nil for an unbound gate.
local function point(k)
	local kind, ref = tile.node[k + 1], tile.ref[k + 1] + 1
	if kind == 0 then
		local p = T.GatePoint(tile, ref)
		if p then
			return p.t, p.x, p.y
		end
		return nil
	elseif kind == 1 then
		local rec = tile.fall[ref]
		return rec.start, rec.qx, rec.qy
	end
	local inc = tile.incoming[ref]
	return inc.finish, inc.lx, inc.ly
end

-- the records landing in the tile, in record order; the search takes them only from a tile with falls
-- (MeshTile.FallFrom)
local here = {}
for k = 1, tile.nfalls do
	if tile.fall[k].here then
		here[#here + 1] = k
	end
end
local unbound = {}
for g = 1, tile.ngates do
	if not tile.gateEdges[g] then
		unbound[#unbound + 1] = g - 1
	end
end

put("SPFFLOOD", 1, key, tile.falls and 1 or 0, tile.nv, tile.np, #here, tile.nnodes, #unbound)
for _, g in ipairs(unbound) do
	put(g)
end
for v = 0, tile.nv - 1 do
	local x, y = vertex(tile, v)
	put(num(x), num(y), (T.corner(tile, v) and 1 or 0) + (T.bitAt(tile.slope, v) and 2 or 0))
end
for P = 0, tile.np - 1 do
	local first, m = polygon(tile, P)
	put(m)
	for k = 0, m - 1 do
		put(cornerOf(tile, slot(tile, first + k)))
	end
	local t = slot(tile, first)
	if T.class(tile, t) == STEEP then
		local nx, ny = Mesh.Downhill(tile, t)
		put(1, num(nx), num(ny))
	else
		put(0)
	end
	-- the polygon edges beyond each edge: the one across it, else its joins (Routing/Mesh.lua beyond)
	for e = 0, m - 1 do
		local u, ue = slot(tile, first + e)
		local Q, j = T.Across(tile, u, ue)
		if Q ~= T.OPEN then
			put(1, Q, j, 0)
		else
			local at, joins = T.Joined(tile, u * 3 + ue)
			put(joins)
			for i = at, at + joins - 1 do
				local kb = T.JoinTo(tile, i)
				local w, we = floor(kb / 3), kb % 3
				local R = polyOf(tile, w)
				put(R, T.EdgeIn(tile, R, w, we), 1)
			end
		end
	end
end
local policy = { health = 1 } -- the policy of walks that may fall: every baked fall is safe, so it allows each one
for _, k in ipairs(here) do
	local rec = tile.fall[k]
	-- a fall's height is derived from the stored ends (MeshGraph.lua derive): one the corridor's single falls policy
	-- cannot take, or that does not drop, is a bake error (docs/nav-format.md 4.4)
	if not rec.step and not (rec.height > 0 and rec.height < T.FALL_SAFE) then
		error(string.format("tile %d: record %d falls %.17g yd from its stored ends", key, k, rec.height))
	end
	put(k, polyOf(tile, rec.start), polyOf(tile, rec.finish), rec.step and 1 or 0)
	put(T.Allowed(policy, rec.height) and 1 or 0, num(rec.qx), num(rec.qy), num(rec.lx), num(rec.ly), num(rec.cost))
end
for k = 0, tile.nnodes - 1 do
	local t, x, y = point(k)
	if t then
		put(k, tile.node[k + 1], T.piece(tile, t), polyOf(tile, t), num(x), num(y))
	else
		put(k, -1)
	end
end
f:write(table.concat(buf, " ", 1, n), "\n")
f:close()
T.Unpin(tile)
