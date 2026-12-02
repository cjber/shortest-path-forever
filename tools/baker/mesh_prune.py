"""Drop the triangles of a built tile no route can use, by the client's movement rules.

A triangle is kept when the player can get onto it from a seed, or can leave it for a target. The seeds are the tile
border edges, the landings of a neighbour tile's steps and falls into this one, and the triangles under the shipped
points a route starts or ends at (tools/baker/mesh_seeds.lua). The targets are the border edges, the triangles under the
shipped points, and the ledges of this tile's steps and falls into a neighbour, so a hilltop or roof the walk cannot
climb onto stays while the player can walk or fall off it. The moves are the runtime's: across shared edges, shared
corners and joins; on a steep triangle only strictly downhill (Mesh.Descends in Routing/Mesh.lua, which refuses a level
step), so a steep triangle is reached only strictly below the height it was entered at; the tile's baked steps and falls
(tools/baker/surface_falls.py), each taken from a ledge strictly below the height its triangle was entered at and
entering its landing at the landing's height; the tile's portals (tools/baker/mesh_portals.py), taken from the lowest
end of the ledge edge when it is strictly below that height and entering the landing at the landing edge's highest end
(any crossing of the two edges is walkable), and back the same way when the portal is two-way; and swimming, down
through water to any surface in its column and up out of it onto a surface within a step of its top. Leaving is the same
moves searched backward, each triangle holding the least entry height that still reaches a target. A player may stand
anywhere on a kept triangle, so the kept steps and falls are those whose ledge lies below the top of a kept triangle and
whose landing is kept, and the kept portals those whose two triangles are kept, renumbered with the kept triangles; a
fall into another tile keeps that tile's surface numbering.

Heights compare exactly, as Mesh.Descends compares: every height the walk meets is a lattice height (half yards from
the tile's base), the step 2.0 yd, a shipped point's height, or a fall end's height on its triangle's plane, rounded
once from its exact value, which no lattice height lies close enough to for the rounding to change an order.

Adjacency, joins, pieces and gates are derived again from the kept triangles, as tools/baker/surface_gen.py derives
them; a piece also holds what the tile's own steps link.
"""

import dataclasses
import heapq
import math
import sys
from collections import defaultdict
from fractions import Fraction
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import mesh_in  # noqa: E402
import surface_gen  # noqa: E402

XY, ZS = mesh_in.XY_STEPS, mesh_in.Z_STEPS
RADIUS, STEP = surface_gen.RADIUS, surface_gen.STEP
CELL = 16.0  # yd, the side of a cell of the triangle index: any size gives the same answer


def end_height(mesh, t, point):
    """The tile-local height (yd) of triangle t's plane at a stored fall end (steps)."""
    pts = [mesh.verts[v] for v in mesh.tris[t]]
    return float(mesh_in.plane_z(pts, Fraction(point[0]), point[1]) / ZS)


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


def reached(S, seeds, falls):
    """Per triangle the height it is reached from: -inf unreached, inf wholly, else a steep triangle's part strictly
    below it.
    seeds: [(triangle, height)]; falls: per ledge triangle, [(ledge height, landing triangle, landing height)] of the
    falls that land in this tile."""
    mesh, p, t = S.mesh, S.p, S.t
    pz = p[:, 2]
    height = np.full(S.n, -np.inf)
    heap = []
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
        for v in t[s]:
            if pz[v] < h:
                for u in S.corner[v]:
                    offer(u, pz[v])
        for ledge, u, landing in falls.get(s, ()):
            if ledge < h:
                offer(u, landing)
        if S.liquid[s]:  # dive to any surface in the column, climb out onto any within a step over the water
            c = S.near(S.index, S.box[s], RADIUS, live)
            for u in c[S.zmin[c] <= S.zmax[s] + STEP]:
                offer(int(u), S.zmax[s] + STEP)
        else:  # swim up from a surface under water
            c = S.near(S.water, S.box[s], RADIUS, live)
            for u in c[S.zmax[c] + STEP >= S.zmin[s]]:
                offer(int(u), math.inf)
    return height


def border_seeds(S):
    """Border triangles, each from its border edge's top."""
    p, t = S.p, S.t
    return [(s, max(p[t[s, e], 2], p[t[s, (e + 1) % 3], 2])) for s, e in S.border]


def point_seeds(S, points):
    """The triangles under points, each from the point's height plus a step. points: [(x, y, z or None, rp, zp)]
    tile-local yards with their plan and height precision."""
    out = []
    for x, y, z, rp, zp in points:
        c = S.near(S.index, (x, y, x, y), rp + RADIUS)
        c = c[S.plan_distance(x, y, c) <= rp + RADIUS]
        if z is not None:
            c = c[(S.zmin[c] - STEP - zp <= z) & (z <= S.zmax[c] + STEP + zp)]
        out += [(int(u), math.inf if z is None else z + STEP + zp) for u in c]
    return out


def meets(h, need):
    """Whether entry height h meets the bound need: (height, strict), h above it, or at it when not strict; None is
    met by no height."""
    return need is not None and (h > need[0] or (h == need[0] and not need[1]))


ANY = (-math.inf, False)  # the bound every entry meets


def leaves(S, targets, into):
    """Per triangle the bound an entry height must meet for the walk to reach a target from it, None when none can:
    the moves `reached` takes, searched backward. A ground triangle's entry is always inf, so its bound is ANY or None;
    a steep triangle keeps a bound only its top meets. targets: [(triangle, bound)]; into: per landing triangle,
    [(ledge triangle, ledge height, landing height)] of the falls within the tile."""
    mesh, p, t = S.mesh, S.p, S.t
    pz = p[:, 2]
    need = [None] * S.n
    work = []

    def lower(s, k):
        if not S.steep[s]:
            k = ANY if meets(math.inf, k) else None
        elif not meets(S.zmax[s], k):
            k = None
        if k is not None and (need[s] is None or k < need[s]):
            need[s] = k
            work.append(s)

    for s, k in targets:
        lower(s, k)
    while work:
        u = work.pop()
        k = need[u]
        # a step up of STEP meets k from below it by STEP, exactly
        k_up = k if k[0] == -math.inf else (Fraction(k[0]) - Fraction(STEP), k[1])
        for f in range(3):
            a, b = t[u, f], t[u, (f + 1) % 3]
            lo, hi = min(pz[a], pz[b]), max(pz[a], pz[b])
            s = mesh.adj[u][f]
            if s >= 0 and meets(hi, k):  # offered min(h, hi): it meets k when h and hi do
                lower(s, max(k, (lo, True)))
            if meets(hi, k):  # offered min(min(h, top) + STEP, hi) across a join
                for s, e in S.joins.get((u, f), ()):
                    sa, sb = pz[t[s, e]], pz[t[s, (e + 1) % 3]]
                    if meets(max(sa, sb) + STEP, k):
                        lower(s, max(k_up, (min(sa, sb), True)))
        for v in t[u]:
            if meets(pz[v], k):
                for s in S.corner[v]:
                    lower(s, (pz[v], True))
        for s, ledge, landing in into.get(u, ()):
            if meets(landing, k):
                lower(s, (ledge, True))
        c = S.near(S.water, S.box[u], RADIUS)  # dived or climbed out onto from water
        for s in c[S.zmin[u] <= S.zmax[c] + STEP]:
            if meets(S.zmax[s] + STEP, k):
                lower(int(s), ANY)
        if S.liquid[u]:  # swum up into from a surface under it
            c = S.near(S.index, S.box[u], RADIUS)
            for s in c[~S.liquid[c] & (S.zmax[u] + STEP >= S.zmin[c])]:
                lower(int(s), ANY)
    return need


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


def prune(mesh, points, arrivals):
    """The TileMesh of the triangles reachable from the seeds or able to reach a target, with their falls and
    portals, and the surface triangle of each of its triangles. A fall into another tile keeps that tile's surface
    numbering. mesh: a surface build with its falls and portals attached; points: the map's world points
    (mesh_seeds.lua); arrivals: [(triangle, stored landing)] of the neighbour tiles' falls into this one
    (surface_falls.arrivals)."""
    S = Surface(mesh)
    ledges = [end_height(mesh, f.start_tri, f.ledge) for f in mesh.falls]
    inside, into = defaultdict(list), defaultdict(list)

    def move(s, ledge, u, landing):
        inside[s].append((ledge, u, landing))
        into[u].append((s, ledge, landing))

    for f, ledge in zip(mesh.falls, ledges, strict=True):
        if f.end_tile == mesh.rc:
            move(f.start_tri, ledge, f.end_tri, end_height(mesh, f.end_tri, f.landing))

    def ends(t, e):
        return S.p[S.t[t, e], 2], S.p[S.t[t, (e + 1) % 3], 2]

    for g in mesh.portals:
        (t, e), (u, f) = g.ledge, g.landing
        move(t, min(ends(t, e)), u, max(ends(u, f)))
        if g.both:
            move(u, min(ends(u, f)), t, max(ends(t, e)))
    borders, under = border_seeds(S), point_seeds(S, local_points(mesh, points))
    height = reached(S, borders + under + [(u, end_height(mesh, u, at)) for u, at in arrivals], inside)
    targets = [(s, (min(S.p[S.t[s, e], 2], S.p[S.t[s, (e + 1) % 3], 2]), True)) for s, e in S.border]
    targets += [(u, ANY) for u, _h in under]
    targets += [
        (f.start_tri, (ledge, True)) for f, ledge in zip(mesh.falls, ledges, strict=True) if f.end_tile != mesh.rc
    ]
    need = leaves(S, targets, into)
    leaving = (height == -np.inf) & np.array([k is not None for k in need], bool)
    keep, twin = one_per_place(mesh, np.nonzero((height > -np.inf) | leaving)[0].tolist())
    new = {t: i for i, t in enumerate(keep)}
    new.update((t, new[u]) for t, u in twin.items())

    def edge(t, e):
        """Edge e of surface triangle t as the kept triangle's (t's twin's) edge."""
        return mesh.tris[twin.get(t, t)].index(mesh.tris[t][e])  # both counter-clockwise: the same directed edge

    top = np.where(S.steep, S.zmax, np.inf)  # a player stands anywhere on a kept triangle
    falls = [
        dataclasses.replace(
            f,
            start_tri=new[f.start_tri],
            edge=edge(f.start_tri, f.edge),
            end_tri=new[f.end_tri] if f.end_tile == mesh.rc else f.end_tri,
        )
        for f, ledge in zip(mesh.falls, ledges, strict=True)
        if f.start_tri in new and ledge < top[f.start_tri] and (f.end_tile != mesh.rc or f.end_tri in new)
    ]
    portals = [
        mesh_in.Portal((new[g.ledge[0]], edge(*g.ledge)), (new[g.landing[0]], edge(*g.landing)), g.both)
        for g in mesh.portals
        if g.ledge[0] in new and g.landing[0] in new
    ]
    used = sorted({v for t in keep for v in mesh.tris[t]})
    number = {v: i for i, v in enumerate(used)}
    verts = [mesh.verts[v] for v in used]
    tris = [tuple(number[v] for v in mesh.tris[t]) for t in keep]
    cls = [mesh.cls[t] for t in keep]
    adj, walls = mesh_in.adjacency(tris)
    joins = surface_gen.find_joins(verts, tris, adj)
    # a twin's edges were folded walls and now link where its neighbours do: a step or fall across one is walked
    merged, joined = {new[u] for u in twin.values()}, {k for j in joins for k in (j.a, j.b)}

    def is_open(t, e):
        return adj[t][e] < 0 and (t, e) not in joined

    falls = [f for f in falls if f.start_tri not in merged or is_open(f.start_tri, f.edge)]
    # a portal's edges stay open (mesh_sections.open_edges): an edge whose neighbour went can now seam with another
    # open edge, and that join crosses it, so the portal goes and its step is stored as a record (mesh_layout)
    portals = [g for g in portals if is_open(*g.ledge) and is_open(*g.landing)]
    steps = [(f.start_tri, f.end_tri) for f in falls if f.kind == mesh_in.STEP and f.end_tile == mesh.rc]
    piece = mesh_in.pieces_of(tris, adj, joins, steps)
    gates = mesh_in.build_gates(verts, tris, adj, cls, piece)
    stats = dict(mesh.stats, pruned=len(mesh.tris) - len(keep), tris=len(tris), verts=len(verts), walls=walls)
    stats.update(joins=len(joins), gates=len(gates), pieces=len(set(piece)), falls=len(falls), steps=len(steps))
    stats.update(falls_unreached=len(mesh.falls) - len(falls), arrivals=len(arrivals), leaving=int(leaving.sum()))
    stats.update(falls_steep=sum(cls[f.start_tri] == mesh_in.STEEP for f in falls), portals=len(portals))
    pruned = mesh_in.TileMesh(
        mesh.rc,
        mesh.origin,
        mesh.z_base,
        verts,
        tris,
        cls,
        [mesh.poly[t] for t in keep],
        piece,
        adj,
        joins,
        gates,
        falls,
        stats,
        portals,
    )
    return pruned, keep, twin


def one_per_place(mesh, keep):
    """keep less every triangle on the same three vertices as another, and {dropped: the one kept}. Weld rounds a
    liquid surface and the ground under it onto one stored triangle where they lie within the lattice's half z step
    (surface_gen.bed leaves such ground where its float clipping misses the bed), and two triangles on one vertex set
    fold every edge into a wall (mesh_in.adjacency), each a sealed island to the walk. The format holds one floor per
    place: the lowest class stays, ground before steep before liquid, since such water is less than one z step
    (0.5 yd) deep, which the player wades and never swims."""
    first, twin = {}, {}
    for t in sorted(keep, key=lambda t: (mesh.cls[t], t)):
        u = first.setdefault(frozenset(mesh.tris[t]), t)
        if u != t:
            twin[t] = u
    return [t for t in keep if t not in twin], twin
