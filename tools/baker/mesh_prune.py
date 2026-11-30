"""Drop the triangles of a built tile no route can reach, by the client's movement rules.

A triangle is kept when the player can get onto it from a seed: a tile border edge, a triangle a fall from a
neighbour tile can land on, or a triangle under a shipped point a route starts or ends at (tools/baker/mesh_seeds.lua).
The moves are the runtime's: across shared edges, shared corners and joins; on a steep triangle only strictly
downhill (Mesh.Descends in Routing/Mesh.lua, which refuses a level step), so a steep triangle is reached only strictly
below the height it was entered at; a fall off any open edge that is not a tile border onto any surface the player
can reach while falling at running speed; and swimming, down through water to any surface in its column and up out of
it onto a surface within a step of its top. Falls have no height limit, because the
runtime's ghost and slow-fall policies take a fall of any height (Routing/MeshGraph.lua MeshTile.Allowed).

Heights compare exactly, as Mesh.Descends compares: every height the walk meets is a lattice height (half yards from
the tile's base), the step 2.0 yd, or a shipped point's height, all exact in a double.

The kept triangles keep their stacking (layer, above): a dropped surface still stands over the ones under it.
Adjacency, joins, pieces and gates are derived again from the kept triangles, as tools/baker/surface_gen.py derives
them.
"""

import heapq
import math
import sys
from collections import defaultdict
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import gen_nav  # noqa: E402
import mesh_in  # noqa: E402
import surface_gen  # noqa: E402

XY, ZS = mesh_in.XY_STEPS, mesh_in.Z_STEPS
RADIUS, STEP = surface_gen.RADIUS, surface_gen.STEP
CELL = 16.0  # yd, the side of a cell of the triangle index: any size gives the same answer


def reach(h):
    """Yards a running player covers sideways while falling h yd, plus the body's radius (h a number or an array)."""
    return gen_nav.RUN * np.sqrt(2 * np.maximum(h, 0.0) / gen_nav.GRAVITY) + RADIUS


class Surface:
    """A TileMesh as arrays in tile-local yards, with the lookups the reachability walk needs."""

    def __init__(self, mesh):
        self.mesh = mesh
        v = np.asarray(mesh.verts, np.float64).reshape(-1, 3)  # shaped, so a tile with no surface is empty arrays
        self.p = np.stack([v[:, 0] / XY, v[:, 1] / XY, v[:, 2] / ZS], 1)
        self.t = np.asarray(mesh.tris, np.int64).reshape(-1, 3)
        cls = np.asarray(mesh.cls, np.int64)
        self.n = len(self.t)
        z = self.p[self.t, 2]
        self.zmin, self.zmax = z.min(1), z.max(1)
        xy = self.p[self.t, :2]
        self.box = np.concatenate([xy.min(1), xy.max(1)], 1)  # x0 y0 x1 y1
        self.steep = cls == mesh_in.STEEP
        self.liquid = (cls == mesh_in.WATER) | (cls == mesh_in.OCEAN)
        self.lo, self.hi = mesh_in.XY_BIAS / XY, (mesh_in.XY_BIAS + mesh_in.TILE_STEPS) / XY
        self.corner = defaultdict(list)
        for i, tri in enumerate(mesh.tris):
            for v in tri:
                self.corner[v].append(i)
        self.joins = defaultdict(list)
        for j in mesh.joins:
            self.joins[j.a].append(j.b)
            self.joins[j.b].append(j.a)
        self.border = {
            (i, e)
            for i in range(self.n)
            for e in range(3)
            if mesh.adj[i][e] < 0 and mesh_in.on_line(mesh.verts, mesh.tris[i], e) is not None
        }
        self.index = self.cells(np.arange(self.n))
        self.water = self.cells(np.nonzero(self.liquid)[0])

    def cells(self, ids):
        cells = defaultdict(list)
        c = np.floor(self.box[ids] / CELL).astype(np.int64)
        for i, (x0, y0, x1, y1) in zip(ids, c, strict=True):
            for ci in range(x0, x1 + 1):
                for cj in range(y0, y1 + 1):
                    cells[ci, cj].append(i)
        return {k: np.asarray(v, np.int64) for k, v in cells.items()}

    def near(self, cells, box, pad, live=None):
        """Triangles of `cells` whose plan bounding box lies within pad yd of box, a triangle in several cells repeated,
        of those the mask function live keeps when given."""
        x0, y0 = math.floor((box[0] - pad) / CELL), math.floor((box[1] - pad) / CELL)
        x1, y1 = math.floor((box[2] + pad) / CELL), math.floor((box[3] + pad) / CELL)
        parts = [cells[i, j] for i in range(x0, x1 + 1) for j in range(y0, y1 + 1) if (i, j) in cells]
        if not parts:
            return np.zeros(0, np.int64)
        c = np.concatenate(parts)
        if live is not None:
            c = c[live(c)]
        return c[self.apart(box, c) <= pad]

    def apart(self, box, c):
        """Plan distance between box and each triangle of c's bounding box."""
        b = self.box[c]
        dx = np.maximum(0, np.maximum(b[:, 0] - box[2], box[0] - b[:, 2]))
        dy = np.maximum(0, np.maximum(b[:, 1] - box[3], box[1] - b[:, 3]))
        return np.hypot(dx, dy)

    def plan_distance(self, x, y, c):
        """Plan distance from (x, y) to each triangle of c, 0 inside."""
        p, t = self.p, self.t
        corners = [p[t[c, k], :2] for k in range(3)]
        a, b, cc = corners
        turn = np.sign((b[:, 0] - a[:, 0]) * (cc[:, 1] - a[:, 1]) - (b[:, 1] - a[:, 1]) * (cc[:, 0] - a[:, 0]))
        out = np.full(len(c), np.inf)
        inside = np.ones(len(c), bool)
        for k in range(3):
            u, v = corners[k], corners[(k + 1) % 3]
            inside &= ((v[:, 0] - u[:, 0]) * (y - u[:, 1]) - (v[:, 1] - u[:, 1]) * (x - u[:, 0])) * turn >= 0
            e = v - u
            length = (e * e).sum(1)
            s = np.clip(((x - u[:, 0]) * e[:, 0] + (y - u[:, 1]) * e[:, 1]) / np.where(length > 0, length, 1), 0, 1)
            out = np.minimum(out, np.hypot(u[:, 0] + s * e[:, 0] - x, u[:, 1] + s * e[:, 1] - y))
        out[inside] = 0
        return out


def reached(S, seeds):
    """Per triangle the height it is reached from: -inf unreached, inf wholly, else a steep triangle's part strictly
    below it.
    seeds: [(triangle, height)]."""
    mesh, p, t = S.mesh, S.p, S.t
    pz = p[:, 2]
    height = np.full(S.n, -np.inf)
    heap = []
    bottom = float(S.zmin.min()) if S.n else 0.0
    full = np.where(S.steep, S.zmax, np.inf)  # reached this high, a triangle can rise no further

    def live(c):
        return height[c] < full[c]

    def offer(u, h):
        h = min(h, S.zmax[u]) if S.steep[u] else math.inf
        if h > height[u]:
            height[u] = h
            heapq.heappush(heap, (-h, u))

    for u, h in seeds:
        offer(u, h)
    while heap:
        h, s = heapq.heappop(heap)
        h = -h
        if h < height[s]:
            continue
        for e in range(3):
            a, b = t[s, e], t[s, (e + 1) % 3]
            lo, hi = min(pz[a], pz[b]), max(pz[a], pz[b])
            if lo >= h:  # on steep ground, an edge no lower than the entry is only a level step away
                continue
            top = min(h, hi)  # the highest point of the edge the player stands on
            u = mesh.adj[s][e]
            if u >= 0:
                offer(u, top)
            for uu, eu in S.joins.get((s, e), ()):
                offer(uu, min(top + STEP, max(pz[t[uu, eu]], pz[t[uu, (eu + 1) % 3]])))
            if u < 0 and (s, e) not in S.border and not S.liquid[s]:
                box = (min(p[a, 0], p[b, 0]), min(p[a, 1], p[b, 1]), max(p[a, 0], p[b, 0]), max(p[a, 1], p[b, 1]))
                c = S.near(S.index, box, reach(top - bottom), live)
                drop = top - S.zmin[c]
                for u2 in c[(drop > 0) & (S.apart(box, c) <= reach(drop))]:
                    offer(int(u2), top)
        for v in t[s]:
            if pz[v] < h:
                for u in S.corner[v]:
                    offer(u, pz[v])
        if S.liquid[s]:  # dive to any surface in the column, climb out onto any within a step over the water
            c = S.near(S.index, S.box[s], RADIUS, live)
            for u in c[S.zmin[c] <= S.zmax[s] + STEP]:
                offer(int(u), S.zmax[s] + STEP)
        else:  # swim up from a surface under water
            c = S.near(S.water, S.box[s], RADIUS, live)
            for u in c[S.zmax[c] + STEP >= S.zmin[s]]:
                offer(int(u), math.inf)
    return height


def seeds_of(S, points, above):
    """Border triangles from their border edge's top, triangles a fall from a neighbour tile can land on, and the
    triangles under points. points: [(x, y, z or None, rp, zp)] tile-local yards with their plan and height precision.
    above: the highest surface (local yd) of any neighbour tile, None without one."""
    p, t = S.p, S.t
    out = [(s, max(p[t[s, e], 2], p[t[s, (e + 1) % 3], 2])) for s, e in S.border]
    if above is not None:
        edge = np.minimum.reduce([S.box[:, 0] - S.lo, S.box[:, 1] - S.lo, S.hi - S.box[:, 2], S.hi - S.box[:, 3]])
        out += [(int(u), math.inf) for u in np.nonzero(edge <= reach(above - S.zmin))[0]]
    for x, y, z, rp, zp in points:
        c = S.near(S.index, (x, y, x, y), rp + RADIUS)
        c = c[S.plan_distance(x, y, c) <= rp + RADIUS]
        if z is not None:
            c = c[(S.zmin[c] - STEP - zp <= z) & (z <= S.zmax[c] + STEP + zp)]
        out += [(int(u), math.inf if z is None else z + STEP + zp) for u in c]
    return out


def local_points(mesh, points):
    """World points [(x, y, z or None, rp, zp)] as tile-local yards, those that can seed a triangle of the tile."""
    lo, hi = mesh_in.XY_BIAS / XY, (mesh_in.XY_BIAS + mesh_in.TILE_STEPS) / XY
    zoff = mesh.z_base / mesh_in.Z_BASE_STEPS
    out = []
    for x, y, z, rp, zp in points:
        lx, ly = x - mesh.origin[0] + lo, y - mesh.origin[1] + lo
        if math.hypot(max(lo - lx, 0, lx - hi), max(lo - ly, 0, ly - hi)) <= rp + RADIUS:
            out.append((lx, ly, None if z is None else z - zoff, rp, zp))
    return out


def prune(mesh, points, above):
    """The TileMesh of the triangles reachable from the seeds. points: the map's world points (mesh_seeds.lua); above:
    the highest surface, world yd, of any neighbour tile, None without one."""
    S = Surface(mesh)
    local = None if above is None else above - mesh.z_base / mesh_in.Z_BASE_STEPS
    keep = np.nonzero(reached(S, seeds_of(S, local_points(mesh, points), local)) > -np.inf)[0].tolist()
    used = sorted({v for t in keep for v in mesh.tris[t]})
    number = {v: i for i, v in enumerate(used)}
    verts = [mesh.verts[v] for v in used]
    tris = [tuple(number[v] for v in mesh.tris[t]) for t in keep]
    cls = [mesh.cls[t] for t in keep]
    adj, walls = mesh_in.adjacency(tris)
    joins = surface_gen.find_joins(verts, tris, adj)
    piece = mesh_in.pieces_of(tris, adj, joins)
    gates = mesh_in.build_gates(verts, tris, adj, cls, piece)
    stats = dict(mesh.stats, pruned=len(mesh.tris) - len(keep), tris=len(tris), verts=len(verts), walls=walls)
    stats.update(joins=len(joins), gates=len(gates), pieces=len(set(piece)))
    return mesh_in.TileMesh(
        mesh.rc,
        mesh.origin,
        mesh.z_base,
        verts,
        tris,
        cls,
        [mesh.poly[t] for t in keep],
        piece,
        [mesh.layer[t] for t in keep],
        [mesh.above[t] for t in keep],
        adj,
        joins,
        gates,
        [],
        stats,
    )
