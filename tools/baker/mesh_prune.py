"""Drop the triangles of a built tile no route can use, by the client's movement rules.

A triangle is kept when the player can get onto it from a seed. The seeds are the triangles under the shipped points a
route starts or ends at (tools/baker/mesh_seeds.lua), and the walk runs over the whole map: `reach` floods one tile from
its seeds and from what its neighbours' floods enter it by, and the bake (tools/baker/mesh_bake.py) runs it tile by tile
until no tile is entered anew. A tile is entered across a border edge from a neighbour's reached border edge it overlaps
along the line, within a step in height, as a join is crossed; and by a neighbour's step or fall into it, taken from a
ledge strictly below the height its triangle was reached at. Floor no point leads onto, however it lies, is dropped:
the runtime starts a route off the mesh at its nearest kept floor.

The moves are the runtime's: across shared edges, shared corners and joins; on a steep triangle only strictly downhill
(Mesh.Descends in Routing/Mesh.lua, which refuses a level step), so a steep triangle is reached only strictly below the
height it was entered at; the tile's baked steps and falls (tools/baker/surface_falls.py), each taken from a ledge
strictly below the height its triangle was entered at and entering its landing at the landing's height; the tile's
portals (tools/baker/mesh_portals.py), taken from the lowest end of the ledge edge when it is strictly below that height
and entering the landing at the landing edge's highest end (any crossing of the two edges is walkable), and back the
same way when the portal is two-way; and swimming, down through water to any surface in its column and up out of it onto
a surface within a step of its top. A player may stand anywhere on a kept triangle, so the kept steps and falls are
those whose ledge lies below the top of a kept triangle and whose landing is kept, and the kept portals those whose two
triangles are kept, renumbered with the kept triangles; a fall into another tile keeps that tile's surface numbering.

A dropped floor (ground or liquid, joined across edges and joins) of at least NEAR_MISS yd² with a corner within the
player's radius in plan and a step in height of reached floor, off that floor in plan, nearest it on an open edge and
strictly past that edge's line (where the falls stage meets a surface), is one the walk all but enters: a missing link
(a join, a step, a seam), not floor nobody can reach, unless a wall at that edge bars the body from the floor (the falls
stage found one at every point of the edge that meets it). A corner over or under reached floor within a step is a
buried layer (no body fits between the two), and one nearest an edge with a neighbour or a join is covered by that
neighbour, so neither counts. `near_misses` lists them and the bake fails on any, so such a bug is loud rather than
silently deleted.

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
NEAR_MISS = 500.0  # yd², the least dropped floor near reached floor the bake fails on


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


def nearest(pts, x, y):
    """The squared plan distance (steps²) from lattice point (x, y) to a counter-clockwise triangle of lattice points
    pts, and the triangle's height (steps) at its plan point nearest (x, y), exactly."""
    if mesh_in.contains((x, y), *(q[:2] for q in pts)):
        return 0, mesh_in.plane_z(pts, Fraction(x), y)
    best = None
    for k in range(3):
        (ux, uy, uz), (vx, vy, vz) = pts[k], pts[(k + 1) % 3]
        ex, ey = vx - ux, vy - uy
        length = ex * ex + ey * ey
        s = min(max(Fraction((x - ux) * ex + (y - uy) * ey, length), 0), 1) if length else Fraction(0)
        d = (ux + s * ex - x) ** 2 + (uy + s * ey - y) ** 2
        if best is None or d < best[0]:
            best = (d, uz + s * (vz - uz))
    return best


def edge_distance(a, b, x, y):
    """The squared plan distance (steps²) from lattice point (x, y) to the segment of lattice points a b, exactly."""
    ex, ey = b[0] - a[0], b[1] - a[1]
    length = ex * ex + ey * ey
    s = min(max(Fraction((x - a[0]) * ex + (y - a[1]) * ey, length), 0), 1) if length else Fraction(0)
    return (a[0] + s * ex - x) ** 2 + (a[1] + s * ey - y) ** 2


def open_near(S, w, x, y, d, part, corner_support):
    """Whether triangle w's plan point nearest (x, y), d steps² away, lies on an open edge of w (one with no
    neighbour, no join and on no tile border, the edges tools/baker/surface_falls.py steps off) that the body leaving
    it meets (x, y) from: (x, y) lies strictly past the edge's line, as the stage meets a surface, and no wall bars the
    edge from the floor `part` (a set of triangles), the stage having found one at every point of it that meets them.
    A corner is also beyond step height if the falls pass proved a riser to it: the raw support the body can meet
    near the edge rises more than a step everywhere, even where the stored heights round it to a step."""
    mesh = S.mesh
    pts = [mesh.verts[v] for v in mesh.tris[w]]

    def past(a, b):  # strictly right of a to b, the outside of a counter-clockwise triangle's edge
        return (b[0] - a[0]) * (y - a[1]) - (b[1] - a[1]) * (x - a[0]) < 0

    return any(
        mesh.adj[w][e] < 0
        and not S.joins.get((w, e))
        and (w, e) not in S.border
        and past(pts[e], pts[(e + 1) % 3])
        and not mesh.walled.get((w, e), set()) & part
        and not corner_support <= mesh.risers.get((w, e), set())
        and edge_distance(pts[e], pts[(e + 1) % 3], x, y) == d
        for e in range(3)
    )


def reached(S, seeds, falls, start=None):
    """Per triangle the height it is reached from: -inf unreached, inf wholly, else a steep triangle's part strictly
    below it.
    seeds: [(triangle, height)]; falls: per ledge triangle, [(ledge height, landing triangle, landing height)] of the
    falls that land in this tile; start: heights an earlier flood of the tile reached, which this one goes on from."""
    mesh, p, t = S.mesh, S.p, S.t
    pz = p[:, 2]
    height = np.full(S.n, -np.inf) if start is None else np.array(start, np.float64)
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


def tile_moves(mesh, S):
    """Per ledge triangle, [(ledge height, landing triangle, landing height)] of the tile's steps, falls and portals
    that land in it."""
    inside = defaultdict(list)
    for f in mesh.falls:
        if f.end_tile == mesh.rc:
            ledge = end_height(mesh, f.start_tri, f.ledge)
            inside[f.start_tri].append((ledge, f.end_tri, end_height(mesh, f.end_tri, f.landing)))

    def ends(t, e):
        return S.p[S.t[t, e], 2], S.p[S.t[t, (e + 1) % 3], 2]

    for g in mesh.portals:
        (t, e), (u, f) = g.ledge, g.landing
        inside[t].append((min(ends(t, e)), u, max(ends(u, f))))
        if g.both:
            inside[u].append((min(ends(u, f)), t, max(ends(t, e))))
    return inside


def exits(mesh, S):
    """How the walk leaves the tile for its neighbours: its height base (yd); its border edges [(triangle, side, a, b,
    lowest, highest)], a and b their ends along the border line and lowest and highest their ends' heights, world yards;
    and its steps and falls into other tiles [(ledge triangle, ledge height, end tile, end triangle, stored
    landing)]."""
    zoff = mesh.z_base / mesh_in.Z_BASE_STEPS
    lo = mesh_in.XY_BIAS / XY
    border = []
    for s, e in sorted(S.border):
        side = mesh_in.on_line(mesh.verts, mesh.tris[s], e)
        pa, pb = S.p[S.t[s, e]], S.p[S.t[s, (e + 1) % 3]]
        axis = 1 if side < 2 else 0  # the coordinate running along the border
        off = mesh.origin[axis] - lo
        a, b = sorted((pa[axis] + off, pb[axis] + off))
        border.append((s, side, a, b, min(pa[2], pb[2]) + zoff, max(pa[2], pb[2]) + zoff))
    out = [
        (f.start_tri, end_height(mesh, f.start_tri, f.ledge), f.end_tile, f.end_tri, f.landing)
        for f in mesh.falls
        if f.end_tile != mesh.rc
    ]
    return zoff, border, out


def entries(mesh, mine, around):
    """[(triangle, height)] the walk enters the tile at from its neighbours' floods. mine: the tile's exits; around:
    {neighbour tile: (its exits, its reached heights)}. A border edge is entered from a reached border edge across
    it that it overlaps along the line, within a step in height, from the top of what was reached of that edge plus a
    step up to the edge's highest end, as a join is crossed; a step or fall into the tile, from a ledge strictly below
    the height its triangle was reached at, at its landing's height."""
    zoff, border, _out = mine
    found = []
    for (_zoff, _border, out), height in around.values():
        found += [
            (u, end_height(mesh, u, at)) for s, ledge, tile, u, at in out if tile == mesh.rc and ledge < height[s]
        ]
    rows = np.asarray([b[1:] for b in border], np.float64).reshape(-1, 5)
    for tile, ((their_zoff, theirs, _out), height) in around.items():
        for s, side, a, b, lowest, highest in theirs:
            if mesh_in.neighbour(tile, side) != mesh.rc or not lowest - their_zoff < height[s]:
                continue
            top = min(height[s] + their_zoff, highest)
            hit = (
                (rows[:, 0] == side ^ 1)
                & (np.minimum(rows[:, 2], b) > np.maximum(rows[:, 1], a))
                & (rows[:, 3] <= highest + STEP)
                & (lowest <= rows[:, 4] + STEP)
            )
            found += [(border[i][0], min(top + STEP, border[i][5]) - zoff) for i in np.nonzero(hit)[0]]
    return found


def reach(mesh, S, points, around, start=None):
    """The tile's reached heights (reached) from the points over it and its neighbours' entries, going on from start
    when an earlier flood of the tile gave it."""
    seeds = entries(mesh, exits(mesh, S), around)
    if start is None:
        seeds += point_seeds(S, local_points(mesh, points))
    return reached(S, seeds, tile_moves(mesh, S), start)


def near_misses(S, height, least=NEAR_MISS):
    """[(plan area yd², corner (x, y, z) tile yd)] of each dropped floor of at least `least` yd² with a corner of its
    rim within the player's radius in plan and a step in height of reached floor, off all such floor in plan and nearest
    one on an open edge of it (`open_near`), compared exactly. A floor is ground or
    liquid the walk did not reach, joined across shared edges and joins, and its rim the corners of its open edges;
    reached floor is a non-steep reached triangle, or the part of a steep one strictly below the height it was reached
    at."""
    mesh, p, t = S.mesh, S.p, S.t
    floor = (height == -np.inf) & ~S.steep
    xy = p[t, :2]
    u, v = xy[:, 1] - xy[:, 0], xy[:, 2] - xy[:, 0]
    area = 0.5 * np.abs(u[:, 0] * v[:, 1] - u[:, 1] * v[:, 0])
    seen = np.zeros(S.n, bool)
    found = []
    reach2 = (Fraction(RADIUS) * XY) ** 2  # the player's radius, squared, in plan steps²
    for first in np.nonzero(floor)[0]:
        if seen[first]:
            continue
        seen[first] = True
        part, stack = [], [int(first)]
        while stack:
            s = stack.pop()
            part.append(s)
            for e in range(3):
                for w in [mesh.adj[s][e], *(w for w, _ in S.joins.get((s, e), ()))]:
                    if w >= 0 and floor[w] and not seen[w]:
                        seen[w] = True
                        stack.append(w)
        size = float(area[part].sum())
        if size < least:
            continue
        members = set(part)
        rim = sorted({int(t[w, k]) for w in part for e in range(3) if mesh.adj[w][e] < 0 for k in (e, (e + 1) % 3)})
        corner_triangles = defaultdict(set)
        for w in part:
            for corner in mesh.tris[w]:
                corner_triangles[corner].add(w)
        for corner in rim:
            x, y, z = mesh.verts[corner]
            c = S.near(S.index, (p[corner, 0], p[corner, 1]) * 2, RADIUS, lambda c: height[c] > -np.inf)
            near = [
                (d, w, h)
                for w in sorted(set(c.tolist()))
                for d, h in [nearest([mesh.verts[v] for v in mesh.tris[w]], x, y)]
                if d <= reach2 and abs(h - z) <= STEP * ZS and h / ZS < height[w]
            ]
            # reached floor over or under the corner within a step leaves the body (HEIGHT, above STEP) no room
            # between the two, so no move joins them there: a buried layer, not a near miss. Off reached floor the
            # body steps only across an open edge; past any other edge it stands on the neighbour, which covers the
            # corner when it is floor within a step.
            if (
                near
                and min(d for d, _, _ in near) > 0
                and any(open_near(S, w, x, y, d, members, corner_triangles[corner]) for d, w, _ in near)
            ):
                found.append((size, (float(p[corner, 0]), float(p[corner, 1]), float(p[corner, 2]))))
                break
    return found


def prune(mesh, height, landed):
    """The TileMesh of the triangles reached, with their falls and portals, and the surface triangle of each of its
    triangles. A fall into another tile keeps that tile's surface numbering. mesh: a surface build with its falls and
    portals attached; height: its reached heights (reach); landed(tile, triangle): whether another tile's flood reached
    that triangle of its surface, so a fall into it is kept only onto kept floor."""
    S = Surface(mesh)
    ledges = [end_height(mesh, f.start_tri, f.ledge) for f in mesh.falls]
    keep, twin = one_per_place(mesh, np.nonzero(height > -np.inf)[0].tolist())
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
        if f.start_tri in new
        and ledge < top[f.start_tri]
        and (f.end_tri in new if f.end_tile == mesh.rc else landed(f.end_tile, f.end_tri))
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
    piece = mesh_in.pieces_of(tris, adj, joins, steps, portals)
    gates = mesh_in.build_gates(verts, tris, adj, cls, piece)
    stats = dict(mesh.stats, pruned=len(mesh.tris) - len(keep), tris=len(tris), verts=len(verts), walls=walls)
    stats.update(joins=len(joins), gates=len(gates), pieces=len(set(piece)), falls=len(falls), steps=len(steps))
    stats.update(falls_unreached=len(mesh.falls) - len(falls))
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
