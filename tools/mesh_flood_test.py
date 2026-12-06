"""tools/baker/mesh_flood.cpp against the search it ports: on mesh_gen_test's synthetic tiles (steep ground, water, a
join, a bridge, falls, a jump and steps), on a tile whose one walk crosses steep ground (`steep_tile`), on rolling
hills (`terrain_tile`) and on hills round a lake every cost the compiled flood writes is the double Mesh.Costs
(Routing/Mesh.lua) computes for the same walk, and every swum cost the double the same search computes under the
swim rate (Routing/MeshPath.lua's rater: MeshTile.SWIM on liquid ground).

python3 -I tools/mesh_flood_test.py
"""

import math
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
# A baked flood input (map 1, tile 131_142) where two shore turn points a few ulps apart recompute each other
DRIFT_TILE = ROOT / "tools" / "fixtures" / "flood_1_131_142.txt"
sys.path.insert(0, str(ROOT / "tools"))
sys.path.insert(0, str(ROOT / "tools" / "baker"))
import mesh_blocks  # noqa: E402
import mesh_gen  # noqa: E402
import mesh_gen_test  # noqa: E402
import mesh_in  # noqa: E402
import mesh_layout  # noqa: E402
import mesh_sections  # noqa: E402
import mesh_units  # noqa: E402
import surface_build  # noqa: E402
import surface_gen  # noqa: E402
from grid import KEY  # noqa: E402
from mesh_in import GROUND, STEEP, WATER  # noqa: E402

# The walks mesh_flood.cpp costs, each by Mesh.Costs: from every node but a ledge to every node but a landing, within
# a piece with no falls, across the tile with them; on a tile with liquid ground the same again by Mesh.Costs's search
# under the swim rate. "KIND KEY FROM TO G" lines, G to 17 significant digits.
REFERENCE = r"""
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
local ns = env.load()
local Mesh, T = ns.Mesh, ns.MeshTile
local dir, map, key = arg[1], tonumber(arg[2]), tonumber(arg[3])
env.unpack(dir)
local row, col = math.floor(key / T.ROW), key % T.ROW
local tile = T.Get(map, row, col)
T.Pin(tile)
T.Bind(tile)
T.Graph(tile)
for g = 1, tile.ngates do
	if not tile.gateEdges[g] then
		print(string.format("unbound %d %d", key, g - 1))
	end
end
local all = {}
for n = 0, tile.nnodes - 1 do
	local kind, ref = tile.node[n + 1], tile.ref[n + 1] + 1
	local p
	if kind == 0 then
		p = T.GatePoint(tile, ref)
	elseif kind == 1 then
		local rec = T.Record(tile, ref)
		p = { t = rec.start, x = rec.qx, y = rec.qy }
	else
		local inc = tile.incoming[ref]
		p = { t = inc.finish, x = inc.lx, y = inc.ly }
	end
	if p then
		p = { row = row, col = col, t = p.t, x = p.x, y = p.y, n = n, from = kind ~= 1, to = kind ~= 3 }
		p.z = T.Height(tile, p.t, p.x, p.y)
		all[#all + 1] = p
	end
end
-- Mesh.Costs under opts.rate: liquid ground at MeshTile.SWIM, as Routing/MeshPath.lua rates a swimmer
local function swum(start, targets, allow, falls)
	Mesh.Guarded(function()
		Mesh.Begin(map, {
			falls = falls,
			allow = allow,
			rate = function(t2, t)
				return T.class(t2, t) >= 2 and T.SWIM or 1
			end,
		})
		local function placed(p)
			return { tile = Mesh.Use(p.row, p.col), t = p.t, x = p.x, y = p.y, z = p.z }
		end
		local list = {}
		for i, p in ipairs(targets) do
			list[i] = placed(p)
		end
		Mesh.Run({ placed(start) }, list)
		for i, p in ipairs(list) do
			targets[i].g = p.g
		end
		Mesh.Release()
	end)
end
local function costs(kind, list, falls, search)
	for _, from in ipairs(list) do
		local targets = {}
		for _, to in ipairs(list) do
			if to ~= from and to.to then
				targets[#targets + 1] = { row = row, col = col, t = to.t, x = to.x, y = to.y, z = to.z, n = to.n }
			end
		end
		if from.from and targets[1] then
			search(from, targets, { [key] = true }, falls)
			for _, to in ipairs(targets) do
				if to.g then
					print(string.format("%s %d %d %d %.17g", kind, key, from.n, to.n, to.g))
				end
			end
		end
	end
end
local function plain(start, targets, allow, falls)
	Mesh.Costs(map, start, targets, allow, falls)
end
local fall = false
for k = 1, tile.nfalls do
	local rec = T.Record(tile, k)
	fall = fall or rec.here and not rec.step
end
-- liquid polygons, each rated by its first triangle (Routing/Mesh.lua rateOf)
local wet = false
for P = 0, tile.np - 1 do
	wet = wet or T.class(tile, T.slot(tile, (T.polygon(tile, P)))) >= 2
end
costs("edge", all, false, plain)
if fall then
	costs("fall", all, true, plain)
end
if wet then
	costs("swim", all, false, swum)
	if fall then
		costs("swimfall", all, true, swum)
	end
end
"""


def parse(text):
    """{(kind, from, to): cost} and the unbound gates of a tile's lines; the reach lines are mesh_units_test's."""
    costs, unbound = {}, set()
    for line in text.splitlines():
        kind, _key, *rest = line.split()
        if kind == "unbound":
            unbound.add(int(rest[0]))
        elif kind in mesh_gen.COST_KINDS:
            costs[kind, int(rest[0]), int(rest[1])] = float(rest[2])
    return costs, unbound


def run(meshes):
    """{rc: (flood output, reference output)} for every tile of `meshes`, encoded as mesh_gen encodes them for the
    search: the kept records, no edges, the regions as components."""
    layouts = {rc: mesh_layout.layout(m) for rc, m in meshes.items()}
    records = {
        rc: mesh_layout.kept_records(m, layouts[rc], mesh_layout.fall_records(m, lambda tile, t: layouts[tile].new[t]))
        for rc, m in meshes.items()
    }
    incoming = {rc: mesh_layout.incoming_of(rc, records) for rc in meshes}
    blobs = {
        (0, *rc): mesh_sections.compress(
            mesh_sections.blob(m, layouts[rc], records[rc], incoming[rc], mesh_units.regions(m, layouts[rc]), [], [])
        )
        for rc, m in meshes.items()
    }
    flood = surface_build.binary(mesh_gen.FLOOD)
    out = {}
    with tempfile.TemporaryDirectory() as work:
        work = Path(work)
        lua = work / "lua"
        mesh_blocks.write(lua, blobs, {})  # the search reads no far copy
        script = work / "reference.lua"
        script.write_text(REFERENCE)
        for rc in meshes:
            key = str(rc[0] * KEY + rc[1])
            tile, got = work / f"{key}.flood", work / f"{key}.costs"
            export = ["luajit", "tools/baker/mesh_flood.lua", str(lua), "0", key, str(tile)]
            subprocess.run(export, cwd=ROOT, check=True)
            subprocess.run([flood, tile, got, str(mesh_gen.COST_THREADS)], check=True)
            reference = subprocess.run(
                ["luajit", str(script), str(lua), "0", key], cwd=ROOT, check=True, capture_output=True, text=True
            ).stdout
            out[rc] = got.read_text(), reference
    return out


# Quads of (x, y, z) corners in yd from the tile's -X, -Y corner, each two triangles: flat A (20 yd) with a gate on
# the -X border, steep S falling 12 yd east, and flat B (8 yd) running to a gate on the +X border. The tile's one walk
# (A's gate down to B's: a piece with two nodes, so the search aims at its one target) crosses both edges of S and its
# diagonal off their corners and turn grids, so where it turns into, across and out of steep ground decides its cost.
FAR = mesh_in.TILE_STEPS / mesh_in.XY_STEPS
STEEP_QUADS = (
    ([(0, 10, 20), (12, 10, 20), (12, 30, 20), (0, 30, 20)], GROUND),
    ([(12, 10, 20), (24, 10, 8), (24, 30, 8), (12, 30, 20)], STEEP),
    ([(24, 10, 8), (FAR, 5, 8), (FAR, 30, 8), (24, 30, 8)], GROUND),
)


def steep_tile():
    rc = (40, 40)
    verts, tris, cls, index = [], [], [], {}

    def vert(p):
        p = (
            mesh_in.XY_BIAS + round(p[0] * mesh_in.XY_STEPS),
            mesh_in.XY_BIAS + round(p[1] * mesh_in.XY_STEPS),
            p[2] * mesh_in.Z_STEPS,
        )
        if p not in index:
            index[p] = len(verts)
            verts.append(p)
        return index[p]

    for q, kind in STEEP_QUADS:
        ids = [vert(p) for p in q]
        tris += [(ids[0], ids[1], ids[2]), (ids[0], ids[2], ids[3])]
        cls += [kind, kind]
    adj, _walls = mesh_in.adjacency(tris)
    joins = surface_gen.find_joins(verts, tris, adj)
    m = mesh_in.TileMesh(
        rc, mesh_in.tile_origin(rc), 0, verts, tris, cls, list(range(len(tris))), [], adj, joins, [], [], {}
    )
    m.piece = mesh_in.pieces_of(tris, adj, joins)
    m.gates = mesh_in.build_gates(verts, tris, adj, cls, m.piece)
    meshes = {rc: m}
    mesh_in.match_gates(meshes)
    return meshes


def terrain_tile(n, cell, heights, liquid=lambda i, j: False):
    """A tile in its -X, -Y corner: an n by n grid of `cell` yd squares at heights(i, j) yd on their corners, each
    square two triangles classed by slope as the build does (surface_gen: ground to 50 degrees, steep to 61.6, none
    steeper), or liquid where liquid(i, j) holds for the square, gates on its -X and -Y borders."""
    rc = (41, 41)
    verts = [
        (
            mesh_in.XY_BIAS + round(i * cell * mesh_in.XY_STEPS),
            mesh_in.XY_BIAS + round(j * cell * mesh_in.XY_STEPS),
            round(heights(i, j) * mesh_in.Z_STEPS),
        )
        for j in range(n + 1)
        for i in range(n + 1)
    ]
    tris, cls = [], []
    for j in range(n):
        for i in range(n):
            a, b, c, d = (j * (n + 1) + i, j * (n + 1) + i + 1, (j + 1) * (n + 1) + i + 1, (j + 1) * (n + 1) + i)
            for tri in ((a, b, c), (a, c, d)) if (i + j) % 2 else ((a, b, d), (b, c, d)):
                p, q, r = (verts[v] for v in tri)
                ux, uy, uz = q[0] - p[0], q[1] - p[1], (q[2] - p[2]) * mesh_in.XY_STEPS / mesh_in.Z_STEPS
                wx, wy, wz = r[0] - p[0], r[1] - p[1], (r[2] - p[2]) * mesh_in.XY_STEPS / mesh_in.Z_STEPS
                nx, ny, nz = uy * wz - uz * wy, uz * wx - ux * wz, ux * wy - uy * wx
                cos = nz / (nx * nx + ny * ny + nz * nz) ** 0.5
                if liquid(i, j):
                    kind = WATER
                elif cos > math.cos(math.radians(50)):
                    kind = GROUND
                elif cos > math.cos(math.radians(61.6)):
                    kind = STEEP
                else:
                    continue
                tris.append(tri)
                cls.append(kind)
    adj, _walls = mesh_in.adjacency(tris)
    joins = surface_gen.find_joins(verts, tris, adj)
    m = mesh_in.TileMesh(
        rc, mesh_in.tile_origin(rc), 0, verts, tris, cls, list(range(len(tris))), [], adj, joins, [], [], {}
    )
    m.piece = mesh_in.pieces_of(tris, adj, joins)
    m.gates = mesh_in.build_gates(verts, tris, adj, cls, m.piece)
    meshes = {rc: m}
    mesh_in.match_gates(meshes)
    return meshes


# Rolling hills of sine waves, (amplitude yd, x and y frequency per cell, phase): ground, steep and too steep ground
# mixed, so walks turn into, across and out of steep ground at grid points, interval ends and corners.
HILLS = ((2.97, 1.1, 0.47, 0.07), (2.12, 0.63, 1.27, 4.14), (2.8, 0.97, 1.09, 0.87))


def hills(i, j):
    return 30 + sum(a * math.sin(fx * i + p) * math.cos(fy * j + p) for a, fx, fy, p in HILLS)


def lake(i, j):
    """A pond across the line between the middle of the grid's -X and -Y borders, its shore a ragged ring, and a
    channel in from the -X border, which splits its gate."""
    return (i - 4.5) ** 2 + (j - 4.2) ** 2 < 8 + (i * 7 + j * 3) % 5 or i < 3 and 9 <= j <= 10


def bowl(i, j):
    return 30 + 0.05 * ((i - 7) ** 2 + (j - 7) ** 2)


class Flood(unittest.TestCase):
    def test_every_cost_is_the_runtime_search(self):
        kinds = set()
        for rc, (got, want) in run(mesh_gen_test.pair()).items():
            with self.subTest(tile=rc):
                got, want = parse(got), parse(want)
                self.assertEqual(got, want)
                kinds |= {kind for kind, _a, _b in got[0]}
        self.assertEqual(kinds, set(mesh_gen.COST_KINDS))  # the fixture reaches every kind of walk

    def test_turn_points_a_rounding_apart_settle(self):
        # with an exact dominance test each recomputed root drifted by rounding and the search never ended
        flood = surface_build.binary(mesh_gen.FLOOD)
        with tempfile.TemporaryDirectory() as work:
            got = Path(work) / "costs"
            subprocess.run([flood, DRIFT_TILE, got, "1"], check=True, timeout=60)
            self.assertTrue(got.read_text())

    def test_steep_turns_cost_as_the_runtime_search(self):
        ((got, want),) = run(steep_tile()).values()
        got, want = parse(got), parse(want)
        self.assertEqual(len(want[0]), 1)  # the walk down from A to B; S is never climbed
        self.assertEqual(got, want)

    def test_hills_cost_as_the_runtime_search(self):
        meshes = terrain_tile(14, 3, hills)
        (m,) = meshes.values()
        self.assertGreater(sum(c == STEEP for c in m.cls), 50)
        ((got, want),) = run(meshes).values()
        got, want = parse(got), parse(want)
        self.assertGreater(len(want[0]), 100)  # walks between the many gates the hills cut
        self.assertEqual(got, want)

    def test_swimming_round_a_lake_costs_as_the_runtime_search(self):
        # walks between the gates either swim across the pond at the swim rate or run round it, turning at its shore
        meshes = terrain_tile(14, 3, bowl, lake)
        (m,) = meshes.values()
        self.assertGreater(sum(c == WATER for c in m.cls), 30)
        ((got, want),) = run(meshes).values()
        got, want = parse(got), parse(want)
        swim = {(a, b): g for (kind, a, b), g in want[0].items() if kind == "swim"}
        edge = {(a, b): g for (kind, a, b), g in want[0].items() if kind == "edge"}
        self.assertEqual(swim.keys(), edge.keys())
        self.assertTrue(any(swim[k] > edge[k] for k in swim))  # some walk crossed the pond
        self.assertTrue(all(swim[k] >= edge[k] for k in swim))
        self.assertEqual(got, want)


if __name__ == "__main__":
    unittest.main()
