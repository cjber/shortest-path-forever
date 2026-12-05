-- One tile as tools/baker/mesh_flood.cpp searches it for tools/baker/mesh_gen.py's gate graph costs and reach:
-- the decoded tile, read through the runtime's own accessors (Routing/MeshTile.lua and the modules it loads), and
-- its S3 nodes. Run from the repository root:
--     luajit tools/baker/mesh_flood.lua LUADIR MAP KEY OUT
-- LUADIR is a tools/baker/mesh_blocks.py --root, KEY is row * MeshTile.ROW + col.
--
-- The cost search is confined to its tile (allow holds the tile alone), so a gate edge leads nowhere and a record
-- landing in another tile is never taken: OUT holds the tile's own polygons, each triangle's polygon, the portal rows,
-- the edges beyond each polygon edge inside the tile (Routing/MeshEdges.lua Beyond), and the records that land in it.
-- For the swim costs (Routing/Mesh.lua run() under opts.rate) it writes the swim rate (MeshTile.SWIM), each vertex's
-- shore bit and each polygon's liquid class, the rate's inputs. Every coordinate is written to 17 significant digits,
-- which reads back as the same double.
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local dir, map, key, out = arg[1], tonumber(arg[2]), tonumber(arg[3]), arg[4]
assert(dir and map and key and out, "usage: luajit tools/baker/mesh_flood.lua LUADIR MAP KEY OUT")
local ns = env.load()
local Mesh, T, E = ns.Mesh, ns.MeshTile, ns.MeshEdges
local floor = math.floor
local polygon, slot, cornerOf, vertex, polyOf = T.polygon, T.slot, T.cornerOf, T.vertex, T.polyOf
local STEEP = 1 -- the steep ground class (Routing/Mesh.lua)
local WATER = 2 -- the first liquid class, swum (Routing/MeshPath.lua)

env.unpack(dir)

local row, col = floor(key / T.ROW), key % T.ROW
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
		local rec = T.Record(tile, ref)
		return rec.start, rec.qx, rec.qy
	end
	local inc = tile.incoming[ref]
	return inc.finish, inc.lx, inc.ly
end

-- the records landing in the tile, in record order; the search takes them only from a tile with falls
-- (MeshTile.FallFrom)
local here = {}
for k = 1, tile.nfalls do
	if T.Row(tile, k).here then
		here[#here + 1] = k
	end
end
local unbound = {}
for g = 1, tile.ngates do
	if not tile.gateEdges[g] then
		unbound[#unbound + 1] = g - 1
	end
end

put("SPFFLOOD", 3, key, tile.falls and 1 or 0, num(T.SWIM))
put(tile.nv, tile.np, tile.nt, tile.nportals, #here, tile.nnodes, #unbound)
for _, g in ipairs(unbound) do
	put(g)
end
for v = 0, tile.nv - 1 do
	local x, y = vertex(tile, v)
	local flag = (T.corner(tile, v) and 1 or 0) + (T.bitAt(tile.slope, v) and 2 or 0)
	put(num(x), num(y), flag + (T.bitAt(tile.shore, v) and 4 or 0))
end
for t = 0, tile.nt - 1 do
	put(polyOf(tile, t))
end
for p = 0, tile.nportals - 1 do
	local portal = T.Portal(tile, p)
	for i = 1, 4 do
		put(num(portal[i].x), num(portal[i].y), portal[i].v)
	end
end
-- no tile beyond this one: a border edge leads nowhere
local function none()
	return nil
end
for P = 0, tile.np - 1 do
	local first, m = polygon(tile, P)
	put(m)
	for k = 0, m - 1 do
		put(cornerOf(tile, slot(tile, first + k)))
	end
	-- a polygon is rated by its first triangle (Routing/Mesh.lua rateOf)
	local t = slot(tile, first)
	if T.class(tile, t) == STEEP then
		local nx, ny = Mesh.Downhill(tile, t)
		put(1, num(nx), num(ny))
	else
		put(0)
	end
	put(T.class(tile, t) >= WATER and 1 or 0)
	-- the polygon edges beyond each edge, as the search walks it: the one across it, else its joins and portals
	for e = 0, m - 1 do
		local count = E.Beyond(tile, P, e, none, false)
		put(count)
		for b = 1, count do
			local mode = E.bMode[b]
			assert(mode == E.SHARED or mode == E.JOIN or mode == E.PORTAL, "a border entry in a lone tile")
			put(mode, E.bPoly[b], E.bEdge[b])
			if mode == E.PORTAL then
				put(E.bP[b], E.bNL[b], E.bNR[b], E.bFL[b], E.bFR[b])
			end
		end
	end
end
for _, k in ipairs(here) do
	local rec = T.Record(tile, k)
	-- a fall's height is derived from the stored ends (MeshGraph.lua derive): one that does not drop or is not safe
	-- (the corridor takes every baked fall), is a bake error (docs/nav-format.md 4.4)
	if not rec.step and not (rec.height > 0 and rec.height < T.FALL_SAFE) then
		error(string.format("tile %d: record %d falls %.17g yd from its stored ends", key, k, rec.height))
	end
	put(k, polyOf(tile, rec.start), polyOf(tile, rec.finish), rec.step and 1 or 0)
	put(1, num(rec.qx), num(rec.qy), num(rec.lx), num(rec.ly), num(rec.cost))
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
