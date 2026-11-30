"""Read a Detour tile as the triangle mesh docs/nav-format.md describes.

A tile's walkable polygons are triangulated by the tile's own detail mesh, which carries the true surface heights,
welded into one vertex list on the format's integer lattice, and annotated with what the baker and the runtime need:
the steep and water classes, stacked floors, tile-border gates, joins across subtile seams, and the baked ledge drops.
Everything here is derived from the tile; falls beyond 14.57 yd and jumps need the extractor patch (the spec says what).

    NAV_MM=<extract>/trinity<MAP>/mmaps python3 tools/baker/mesh_in.py MAP ROW COL    # one tile's statistics

From Python (after gen_nav.configure(map_id)): mesh = read_mesh((row, col)); mesh.tris, mesh.gates, mesh.joins, ...
"""

import heapq
import math
import struct
import sys
from bisect import bisect_left
from collections import defaultdict
from dataclasses import dataclass, field
from fractions import Fraction
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import gen_nav  # noqa: E402
from baker.tiles import load_tile  # noqa: E402

TILE = 1600 / 3  # yards, one ADT tile
XY_STEPS = 15  # lattice steps per yard: Recast's 0.2667 yd cell is 4 steps, so polygon corners are exact
TILE_STEPS = 8000  # steps across a tile (TILE * XY_STEPS)
XY_BIAS = (
    16  # coordinates are stored this many steps past the tile's minimum corner: a border corner may sit a hair out
)
Z_STEPS = 2  # height steps per yard: Recast's 0.5 yd voxel; heights are exact multiples from the tile's own base
Z_BASE_STEPS = 256  # the tile's height base is stored in this many steps per yard
STEP_UP = 2.0  # yd, the player's step: two edges whose ends differ by no more than this are one walkable seam
BORDER_TOLERANCE = 1  # steps: a vertex this near a tile line is on it
SEAM_OVERLAP = 2  # steps: two open edges must overlap this much to be joined or counted as stacked
FALL_SAFE = 14.57  # yd, Player::HandleFall ignores a fall below this
FALL_PERCENT = (0.018, 0.2426)  # damage as a share of maximum health: 0.018 * fall - 0.2426, from FALL_SAFE up
BUCKET = 128  # steps (8.5 yd), the side of a spatial-index cell

GROUND, STEEP, WATER, OCEAN = 0, 1, 2, 3
CLASS_OF_AREA = {
    gen_nav.AREA_GROUND: GROUND,
    gen_nav.AREA_GROUND_STEEP: STEEP,
    gen_nav.AREA_WATER: WATER,
    gen_nav.AREA_OCEAN: OCEAN,
}
SIDES = ("-X", "+X", "-Y", "+Y")  # a tile's four borders; X is the world's north axis, Y its west axis
SAFE, DAMAGING, LETHAL = 0, 1, 2  # fall classes
WALK, FALL, JUMP = 0, 1, 2  # edge kinds
OPEN, WALL = -1, -2  # adjacency with no neighbour: an open edge (a join or gate may link it), or folded ground's wall


def fall_fraction(fall):
    """The share of a full-health player's maximum health a fall of this many yards takes (0 below FALL_SAFE)."""
    return max(0.0, FALL_PERCENT[0] * fall - FALL_PERCENT[1]) if fall >= FALL_SAFE else 0.0


def fall_class(fall):
    """SAFE below FALL_SAFE, LETHAL once a full-health player loses all of it, DAMAGING between."""
    fraction = fall_fraction(fall)
    return SAFE if fraction == 0.0 else LETHAL if fraction >= 1.0 else DAMAGING


def tile_origin(rc):
    """World (X, Y) of a tile's minimum corner: gen_nav's row and column layout."""
    return (31 - rc[0]) * TILE, (31 - rc[1]) * TILE


def neighbour(rc, side):
    """The tile across a side: -X is the next row, +X the previous row; -Y the next column, +Y the previous."""
    return {0: (rc[0] + 1, rc[1]), 1: (rc[0] - 1, rc[1]), 2: (rc[0], rc[1] + 1), 3: (rc[0], rc[1] - 1)}[side]


@dataclass
class Detail:
    """The tile's polygon detail: per polygon (first extra vertex, first triangle, extra vertices, triangles)."""

    meshes: list
    verts: list  # (x, y, z) in Detour's frame
    tris: list  # (a, b, c, flags)
    base: int  # polygons from here on are off-mesh connections and have no detail


def read_detail(path):
    """The detail section of a Detour tile: the part gen_nav.read_tile leaves out. Links are 16 bytes at this layout."""
    data = Path(path).read_bytes()
    header = struct.unpack_from("<4s14i10f", data, 20)
    polys, verts, links, meshes, vertices, triangles, nodes, connections, base = header[6:15]
    offset = 120 + verts * 12 + polys * 32 + links * 16
    end = offset + meshes * 12 + vertices * 12 + triangles * 4 + nodes * 16 + connections * 36
    if end != len(data) or meshes != base:
        raise ValueError(f"Unexpected Detour section layout: {path}")
    detail = [struct.unpack_from("<IIBB", data, offset + i * 12) for i in range(meshes)]
    offset += meshes * 12
    detail_verts = [struct.unpack_from("<3f", data, offset + i * 12) for i in range(vertices)]
    offset += vertices * 12
    detail_tris = [struct.unpack_from("<4B", data, offset + i * 4) for i in range(triangles)]
    return Detail(detail, detail_verts, detail_tris, base), header[-7:-4]


@dataclass
class Gate:
    """A run of border edges on one side of a tile, on one floor of one piece, with the neighbour gates it meets."""

    side: int
    lo: int  # steps along the border (Y for the X sides, X for the Y sides), tile-local with XY_BIAS
    hi: int
    z0: int  # height steps at lo and hi
    z1: int
    floor: int  # how many distinct pieces have a border edge under this one (floors), lowest 0
    piece: int
    cls: int
    edges: list  # (triangle, edge) pairs in order along the border
    peers: list = field(default_factory=list)  # (gate index in the neighbour tile, overlap lo, overlap hi)


@dataclass
class Join:
    """Two triangle edges that overlap without sharing vertices (a subtile seam or a split edge): walkable across."""

    a: tuple  # (triangle, edge)
    b: tuple
    ends: tuple  # ((x, y), (x, y)) of the overlap, in steps


@dataclass
class Fall:
    """A baked one-way edge from a ledge to a landing: a drop, or (with a patch that bakes them) a jump."""

    kind: int
    start: tuple  # world (X, Y, Z)
    end: tuple
    start_tri: int  # -1 when no triangle of its tile lies within the connection's radius and one climb
    end_tile: tuple  # (row, col) holding the landing, or None when its tile is not loaded
    end_tri: int
    height: float  # yd fallen
    cost: float  # running yards, the walk plus the fall's time at the player's speed
    cls: int
    radius: float  # yd, how far sideways Detour may attach either end to the mesh
    # (x, y) steps: the triangle's lattice point nearest, in plan, the triangle's point nearest in space the end
    ledge: tuple = None  # in this tile, on start_tri, for the connection's start
    landing: tuple = None  # in end_tile, on end_tri, for the connection's end


@dataclass
class TileMesh:
    rc: tuple
    origin: tuple  # world (X, Y) of the minimum corner
    z_base: int  # height steps of 1/Z_BASE_STEPS yd: a vertex's height is z_base / 256 + z * 0.5
    verts: list  # (x, y, z): x, y in XY_STEPS per yd from the origin less XY_BIAS, z in Z_STEPS per yd from z_base
    tris: list  # (a, b, c) counter-clockwise in (x, y)
    cls: list  # per triangle: GROUND, STEEP, WATER or OCEAN
    poly: list  # per triangle: the Detour polygon it came from
    piece: list  # per triangle: its connected piece of walkable surface within the tile
    layer: list  # per triangle: how many surfaces lie under its centre
    above: list  # per triangle: height step of the next surface over its centre, or None
    adj: list  # per triangle: its three neighbours across shared edges, else OPEN or WALL (adjacency)
    joins: list
    gates: list
    falls: list
    stats: dict

    def world(self, v):
        x, y, z = self.verts[v]
        return (
            self.origin[0] + (x - XY_BIAS) / XY_STEPS,
            self.origin[1] + (y - XY_BIAS) / XY_STEPS,
            self.z_base / Z_BASE_STEPS + z / Z_STEPS,
        )

    def height_at(self, tri, x, y):
        """The surface height (yd) of a triangle at a tile-local point in steps, by its plane."""
        return self.z_base / Z_BASE_STEPS + plane_z([self.verts[v] for v in self.tris[tri]], x, y) / Z_STEPS

    def local(self, x, y):
        """World X, Y to tile-local steps (with the bias)."""
        return (x - self.origin[0]) * XY_STEPS + XY_BIAS, (y - self.origin[1]) * XY_STEPS + XY_BIAS


def cross(o, a, b):
    return (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0])


def contains(p, a, b, c):
    """Is p inside or on the boundary of a counter-clockwise triangle."""
    return cross(a, b, p) >= 0 and cross(b, c, p) >= 0 and cross(c, a, p) >= 0


class Index:
    """A bucket grid over a tile's triangles for point queries."""

    def __init__(self, verts, tris):
        self.verts, self.tris = verts, tris
        self.cells = defaultdict(list)
        self.box = []  # per triangle: its corners' (min x, min y, max x, max y) in steps
        for t, tri in enumerate(tris):
            xs, ys = [verts[v][0] for v in tri], [verts[v][1] for v in tri]
            self.box.append((min(xs), min(ys), max(xs), max(ys)))
            for i in range(min(xs) // BUCKET, max(xs) // BUCKET + 1):
                for j in range(min(ys) // BUCKET, max(ys) // BUCKET + 1):
                    self.cells[i, j].append(t)

    def at(self, x, y):
        """Every triangle containing the point (steps)."""
        for t in self.cells.get((int(x) // BUCKET, int(y) // BUCKET), ()):
            a, b, c = (self.verts[v][:2] for v in self.tris[t])
            if contains((x, y), a, b, c):
                yield t


def build_triangles(path, raw, polys, origin):
    """Weld the detail triangles of the walkable polygons on the lattice. Returns the raw lists and the counts lost."""
    detail, bmin = read_detail(path)
    z_base = round(bmin[1] * Z_BASE_STEPS)
    xy_error = z_error = 0.0
    index, verts, tris, cls, poly, flats = {}, [], [], [], [], defaultdict(int)

    def vertex(point):
        nonlocal xy_error, z_error
        # Detour's frame is (west, up, north); the world's is (north, west, up)
        x, y = (point[2] - origin[0]) * XY_STEPS + XY_BIAS, (point[0] - origin[1]) * XY_STEPS + XY_BIAS
        z = (point[1] - z_base / Z_BASE_STEPS) * Z_STEPS
        key = (round(x), round(y), round(z))
        xy_error = max(xy_error, abs(x - key[0]), abs(y - key[1]))
        z_error = max(z_error, abs(z - key[2]))
        if key not in index:
            index[key] = len(verts)
            verts.append(key)
        return index[key]

    raw_verts, raw_polys, _ = raw
    walkable = {i: (area, water) for i, _pts, water, _steep in polys for area in [raw_polys[i][3]]}
    for i in sorted(walkable):
        first_vertex, first_tri, extra, count = detail.meshes[i]
        corners = [tuple(raw_verts[v * 3 : v * 3 + 3]) for v in raw_polys[i][0]]
        ring = corners + detail.verts[first_vertex : first_vertex + extra]
        for k in range(first_tri, first_tri + count):
            a, b, c = (vertex(ring[v]) for v in detail.tris[k][:3])
            if len({a, b, c}) < 3:
                flats["collapsed"] += 1
                continue
            area = cross(*(verts[v] for v in (a, b, c)))
            if area == 0:
                flats["flat"] += 1
                continue
            if area < 0:
                b, c = c, b
            tris.append((a, b, c))
            cls.append(CLASS_OF_AREA[walkable[i][0]])
            poly.append(i)
    return z_base, verts, tris, cls, poly, {"xy_error": xy_error / XY_STEPS, "z_error": z_error / Z_STEPS, **flats}


def adjacency(tris):
    """Neighbours across shared directed edges: adj[t][e] is the triangle across edge e (v[e] to v[e+1]), OPEN or
    WALL. Edge a -> b links only when one triangle holds a -> b and one holds b -> a. A directed edge two or more
    triangles hold is folded ground: which holder meets the reverse is ambiguous, so every holder of it and of its
    reverse is a WALL, linked by neither adjacency nor a join (the decoder's rule, Routing/MeshTile.lua). Returns adj
    and the number of WALL edges."""
    holders = defaultdict(list)
    for t, tri in enumerate(tris):
        for e in range(3):
            holders[tri[e], tri[(e + 1) % 3]].append(t)
    adj, walls = [[OPEN] * 3 for _ in tris], 0
    for t, tri in enumerate(tris):
        for e in range(3):
            mine, other = holders[tri[e], tri[(e + 1) % 3]], holders.get((tri[(e + 1) % 3], tri[e]), ())
            if len(mine) > 1 or len(other) > 1:
                adj[t][e] = WALL
                walls += 1
            elif other:
                adj[t][e] = other[0]
    return adj, walls


def winding(ring, verts, v):
    """How many times a closed ring of vertices winds counter-clockwise around vertex v in (x, y)."""
    p, n = verts[v], 0
    for i, u in enumerate(ring):
        a, b = verts[u], verts[ring[(i + 1) % len(ring)]]
        if a[1] <= p[1] < b[1] and cross(a, b, p) > 0:
            n += 1
        elif b[1] <= p[1] < a[1] and cross(a, b, p) < 0:
            n -= 1
    return n


def ear_clip(verts, ring):
    """Triangles over a simple counter-clockwise ring of vertices, cutting the first ear from the ring's start each
    time, or None when no ear can be cut (a ring vertex on an ear's diagonal blocks it)."""
    ring, out = list(ring), []
    while len(ring) > 3:
        for i in range(len(ring)):
            a, b, c = ring[i - 1], ring[i], ring[(i + 1) % len(ring)]
            pa, pb, pc = verts[a], verts[b], verts[c]
            if cross(pa, pb, pc) <= 0 or any(contains(verts[u], pa, pb, pc) for u in ring if u not in (a, b, c)):
                continue
            out.append((a, b, c))
            del ring[i]
            break
        else:
            return None
    return [*out, tuple(ring)] if cross(*(verts[u] for u in ring)) > 0 else None


def apart(p, q):
    """Do two counter-clockwise triangles of points share no area in (x, y): some edge of one has the other wholly
    on or right of it."""
    return any(all(cross(s[i - 1], s[i], r) <= 0 for r in o) for s, o in ((p, q), (q, p)) for i in range(3))


def plane_error(tri, p):
    """(numerator, denominator) of p's height minus the height of tri's plane under it, in z steps, exactly."""
    a, b, c = tri
    d = cross(a, b, c)
    s = (p[0] - a[0]) * (c[1] - a[1]) - (p[1] - a[1]) * (c[0] - a[0])
    t = (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0])
    return (p[2] - a[2]) * d - s * (b[2] - a[2]) - t * (c[2] - a[2]), d


def crossing_error(u, w, a, b):
    """(numerator, denominator) of the height gap where segment u-w crosses segment a-b inside both, or None. The
    heights are linear along each segment."""
    den = (w[0] - u[0]) * (b[1] - a[1]) - (w[1] - u[1]) * (b[0] - a[0])
    if den == 0:
        return None  # parallel: an original edge along a diagonal has its ends on it, checked as vertices
    lam = (a[0] - u[0]) * (b[1] - a[1]) - (a[1] - u[1]) * (b[0] - a[0])
    mu = (a[0] - u[0]) * (w[1] - u[1]) - (a[1] - u[1]) * (w[0] - u[0])
    if den < 0:
        den, lam, mu = -den, -lam, -mu
    if not (0 < lam < den and 0 < mu < den):
        return None  # ends are vertices, checked as such
    return u[2] * den + lam * (w[2] - u[2]) - a[2] * den - mu * (b[2] - a[2]), den


def simplify(verts, tris, cls, poly, bound, classify):
    """Remove interior vertices while the surface stays within each triangle's vertical bound of the input surface.

    bound[t] is the most, in z steps (an int or Fraction), the height over triangle t may move; classify(points, p)
    is the class of a triangle of lattice points refilling a fan of polygon p. A vertex goes only when its star is a
    closed fan of one class and one bound that winds once around it; the hole is refilled by ear clipping from each
    ring start, keeping the fill with the least error, and every refill triangle must classify as its fan.

    The error is exact and measured against the input triangles, not the current ones: the difference of two
    piecewise planar surfaces over one footprint peaks at a corner of their overlay, so it is taken at every input
    vertex inside a refill triangle and every crossing of a refill diagonal with an input edge. Vertices go in order
    of least error. Open edges keep their vertices and stay one to a triangle, and no refill diagonal repeats an edge
    a live triangle holds, so the footprint, borders, joins and pieces do not change. A bound of 0 removes exactly
    the coplanar vertices.

    Returns (verts, tris, cls, poly, stats) with unused vertices dropped and the rest in their input order."""
    source = [tuple(verts[v] for v in tri) for tri in tris]
    tris, cls, poly, bound = list(tris), list(cls), list(poly), list(bound)
    cover = [[t] for t in range(len(tris))]
    alive = [True] * len(tris)
    star, live = defaultdict(set), defaultdict(int)  # live: how many live triangles hold each directed edge
    for t, tri in enumerate(tris):
        for e, v in enumerate(tri):
            star[v].add(t)
            live[v, tri[(e + 1) % 3]] += 1
    version = defaultdict(int)

    def fan(v):
        ts = sorted(star[v])
        if len(ts) < 3 or len({(cls[t], bound[t]) for t in ts}) > 1:
            return None
        nxt = {}
        for t in ts:
            k = tris[t].index(v)
            nxt[tris[t][(k + 1) % 3]] = tris[t][(k + 2) % 3]
        if len(nxt) != len(ts):
            return None
        ring, u = [], next(iter(nxt))
        while u in nxt and len(ring) < len(ts):
            ring.append(u)
            u = nxt[u]
        if len(ring) != len(ts) or u != ring[0] or winding(ring, verts, v) != 1:
            return None  # an open fan (v is on the surface's boundary) or one folded over itself
        return ts, ring

    def error(tri, under, ring):
        """The refill triangle's exact error against the input triangles under it, and those triangles."""
        pts = tuple(verts[u] for u in tri)
        under = [o for o in under if not apart(pts, source[o])]
        worst = Fraction(0)
        for p in {p for o in under for p in source[o]} - set(pts):
            if contains(p, *pts):
                n, d = plane_error(pts, p)
                worst = max(worst, Fraction(abs(n), d))
        edges = {(a, b) for a, b in zip(ring, ring[1:] + ring[:1], strict=True)}
        for i in range(3):
            if (tri[i], tri[(i + 1) % 3]) in edges:
                continue  # a ring edge keeps its heights
            u, w = pts[i], pts[(i + 1) % 3]
            for o in under:
                for k in range(3):
                    gap = crossing_error(u, w, source[o][k], source[o][(k + 1) % 3])
                    if gap is not None:
                        worst = max(worst, Fraction(abs(gap[0]), gap[1]))
        return worst, under

    def plan(v):
        """(error, fill with the input triangles under each) for removing v, or None when it may not go."""
        found = fan(v)
        if found is None:
            return None
        ts, ring = found
        limit, c = bound[ts[0]], cls[ts[0]]
        under = sorted({o for t in ts for o in cover[t]})
        best = None
        sides = set(zip(ring, ring[1:] + ring[:1], strict=True))
        opened = {(a, b) for a, b in sides if not live[b, a]}
        for r in range(len(ring)):
            fill = ear_clip(verts, ring[r:] + ring[:r])
            if fill is None or any(classify([verts[u] for u in tri], poly[ts[0]]) != c for tri in fill):
                continue
            # each star triangle holds at most its one ring side open; a refill triangle holding two open edges
            # would lose a join between them, since joins pair edges of two triangles
            if any(sum((tri[e], tri[(e + 1) % 3]) in opened for e in range(3)) > 1 for tri in fill):
                continue
            # a diagonal another surface already holds, either way, would pair with it and link the two
            diagonals = {(tri[e], tri[(e + 1) % 3]) for tri in fill for e in range(3)} - sides
            if any(live[d] or live[d[1], d[0]] for d in diagonals):
                continue
            checked = [error(tri, under, ring) for tri in fill]
            worst = max(e for e, _ in checked)
            if worst <= limit and (best is None or worst < best[0]):
                best = (worst, ts, fill, [o for _, o in checked])
                if worst == 0:
                    break
        return best

    heap = []  # (error, vertex, version, plan): a plan holds while the vertex's star is the version it was made at
    for v in sorted(star):
        found = plan(v)
        if found is not None:
            heap.append((found[0], v, 0, found))
    heapq.heapify(heap)
    removed, worst = 0, Fraction(0)
    while heap:
        e, v, seen, (_e, ts, fill, unders) = heapq.heappop(heap)
        if seen != version[v]:
            continue
        for t in ts:
            alive[t] = False
            for k, u in enumerate(tris[t]):
                star[u].discard(t)
                live[u, tris[t][(k + 1) % 3]] -= 1
        for tri, under in zip(fill, unders, strict=True):
            t = len(tris)
            tris.append(tri)
            cls.append(cls[ts[0]])
            poly.append(poly[ts[0]])
            bound.append(bound[ts[0]])
            cover.append(under)
            alive.append(True)
            for k, u in enumerate(tri):
                star[u].add(t)
                live[u, tri[(k + 1) % 3]] += 1
        del star[v]
        removed, worst = removed + 1, max(worst, e)
        for u in {u for tri in fill for u in tri}:
            version[u] += 1
            again = plan(u)
            if again is not None:
                heapq.heappush(heap, (again[0], u, version[u], again))
    keep = [t for t in range(len(tris)) if alive[t]]
    used = sorted({v for t in keep for v in tris[t]})
    renum = {v: i for i, v in enumerate(used)}
    return (
        [verts[v] for v in used],
        [tuple(renum[v] for v in tris[t]) for t in keep],
        [cls[t] for t in keep],
        [poly[t] for t in keep],
        {"removed": removed, "max_error": worst},
    )


def on_line(verts, tri, e):
    """The tile side an edge lies on, or None: both ends within BORDER_TOLERANCE of one border line."""
    a, b = verts[tri[e]], verts[tri[(e + 1) % 3]]
    for axis, side in ((0, 0), (1, 2)):
        for low, line in ((0, XY_BIAS), (1, XY_BIAS + TILE_STEPS)):
            if abs(a[axis] - line) <= BORDER_TOLERANCE and abs(b[axis] - line) <= BORDER_TOLERANCE:
                return side + low
    return None


def find_joins(verts, tris, adj):
    """Pairs of open edges that run along each other in opposite directions at a walkable height: the seams Recast's
    subtile merge leaves where one side has an extra vertex. Not tile borders, which the gates handle, nor WALL
    edges."""
    open_edges = [
        (t, e) for t, tri in enumerate(tris) for e in range(3) if adj[t][e] == OPEN and on_line(verts, tri, e) is None
    ]
    cells = defaultdict(list)
    for t, e in open_edges:
        a, b = verts[tris[t][e]], verts[tris[t][(e + 1) % 3]]
        for i in range(min(a[0], b[0]) // BUCKET, max(a[0], b[0]) // BUCKET + 1):
            for j in range(min(a[1], b[1]) // BUCKET, max(a[1], b[1]) // BUCKET + 1):
                cells[i, j].append((t, e))
    seen, joins = set(), []
    for cell in cells.values():
        for i, (t, e) in enumerate(cell):
            for u, f in cell[i + 1 :]:
                if t == u or ((t, e), (u, f)) in seen:
                    continue
                seen.add(((t, e), (u, f)))
                a, b = verts[tris[t][e]], verts[tris[t][(e + 1) % 3]]
                c, d = verts[tris[u][f]], verts[tris[u][(f + 1) % 3]]
                ends = overlap(a, b, c, d)
                if ends is not None:
                    joins.append(Join((t, e), (u, f), ends))
    return joins


def overlap(a, b, c, d):
    """The shared stretch of edges a->b and c->d when they run opposite ways along one line, else None. The longer
    edge is the line the other's ends are measured against (on a tie, the one with the greater ends), since a short
    edge's lattice direction drifts off a long partner's far end; so the answer does not depend on the edges' order."""
    if ((d[0] - c[0]) ** 2 + (d[1] - c[1]) ** 2, (c, d)) > ((b[0] - a[0]) ** 2 + (b[1] - a[1]) ** 2, (a, b)):
        a, b, c, d = c, d, a, b
    ux, uy = b[0] - a[0], b[1] - a[1]
    length = math.hypot(ux, uy)
    if length == 0:
        return None
    ux, uy = ux / length, uy / length
    # c and d must lie within a step of the line through a and b, and run against it
    if (
        any(abs((p[0] - a[0]) * uy - (p[1] - a[1]) * ux) > 1.0 for p in (c, d))
        or (d[0] - c[0]) * ux + (d[1] - c[1]) * uy >= 0
    ):
        return None
    s0, s1 = max(0.0, (d[0] - a[0]) * ux + (d[1] - a[1]) * uy), min(length, (c[0] - a[0]) * ux + (c[1] - a[1]) * uy)
    if s1 - s0 < SEAM_OVERLAP:
        return None

    def at(s):
        return round(a[0] + ux * s), round(a[1] + uy * s)

    def z_at(p, q, point):  # the height along an edge at a point, steps
        span = (q[0] - p[0]) ** 2 + (q[1] - p[1]) ** 2
        k = ((point[0] - p[0]) * (q[0] - p[0]) + (point[1] - p[1]) * (q[1] - p[1])) / span
        return p[2] + k * (q[2] - p[2])

    for s in (s0, s1):
        p = at(s)
        if abs(z_at(a, b, p) - z_at(c, d, p)) > STEP_UP * Z_STEPS:
            return None
    return at(s0), at(s1)


def pieces_of(tris, adj, joins):
    """Connected pieces of surface within the tile: triangles joined by shared edges and by joins."""
    parent = list(range(len(tris)))

    def root(x):
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    for t, row in enumerate(adj):
        for u in row:
            if u >= 0:
                parent[root(t)] = root(u)
    for j in joins:
        parent[root(j.a[0])] = root(j.b[0])
    names = {}
    return [names.setdefault(root(t), len(names)) for t in range(len(tris))]


def stacking(verts, tris):
    """Per triangle, how many surfaces lie under its centre and the height step of the nearest one over it."""
    index = Index(verts, tris)
    layer, above = [], []
    for t, tri in enumerate(tris):
        pts = [verts[v] for v in tri]
        cx, cy = sum(p[0] for p in pts) / 3, sum(p[1] for p in pts) / 3
        z = sum(p[2] for p in pts) / 3
        under, over = 0, None
        for u in index.at(cx, cy):
            if u == t:
                continue
            q = [verts[v] for v in tris[u]]
            zu = plane_z(q, cx, cy)
            if zu < z - 1:
                under += 1
            elif zu > z + 1 and (over is None or zu < over):
                over = zu
        layer.append(under)
        above.append(None if over is None else round(over))
    return layer, above


def plane_z(pts, x, y):
    """The height (steps) at (x, y) of the plane through three points: u weighs c's rise, w weighs b's."""
    (ax, ay, az), (bx, by, bz), (cx, cy, cz) = pts
    det = (by - ay) * (cx - ax) - (bx - ax) * (cy - ay)
    u = ((by - ay) * (x - ax) - (bx - ax) * (y - ay)) / det
    w = ((y - ay) * (cx - ax) - (x - ax) * (cy - ay)) / det
    return az + u * (cz - az) + w * (bz - az)


def floors(edges, piece):
    """Per border edge (lo, hi, z0, z1, triangle, edge) of one side, sorted: how many distinct pieces have an edge
    under it, one that overlaps it by SEAM_OVERLAP and is lower at the middle of the overlap (compared exactly). Many
    short edges of one surface count once, and a piece that passes over itself counts under its own upper edge."""
    longest = max((hi - lo for lo, hi, *_ in edges), default=0)
    los = [lo for lo, *_ in edges]
    out = []
    for lo, hi, z0, z1, _t, _e in edges:
        under = set()
        for lo2, hi2, a0, a1, u, _f in edges[bisect_left(los, lo - longest) : bisect_left(los, hi)]:
            left, right = max(lo, lo2), min(hi, hi2)
            if right - left < SEAM_OVERLAP:
                continue
            # heights at the overlap's middle (left + right) / 2, each scaled by 2 * its edge's length
            mine = 2 * z0 * (hi - lo) + (left + right - 2 * lo) * (z1 - z0)
            theirs = 2 * a0 * (hi2 - lo2) + (left + right - 2 * lo2) * (a1 - a0)
            if theirs * (hi - lo) < mine * (hi2 - lo2):
                under.add(piece[u])
        out.append(len(under))
    return out


def build_gates(verts, tris, adj, cls, piece):
    """Group a tile's border edges into gates: runs along one side of one floor, piece and class. Edges on one side
    that overlap along the border are stacked surfaces, and an edge's floor is the number of distinct pieces under it
    (floors), so the rule needs no threshold."""
    by_side = defaultdict(list)
    for t, tri in enumerate(tris):
        for e in range(3):
            # a WALL on the border is still a border edge: the decoder binds every unlinked border edge to its gate
            if adj[t][e] < 0 and (side := on_line(verts, tri, e)) is not None:
                a, b = verts[tri[e]], verts[tri[(e + 1) % 3]]
                axis = 1 if side < 2 else 0  # the coordinate running along the border
                lo, hi = (a, b) if a[axis] <= b[axis] else (b, a)
                if hi[axis] - lo[axis] >= 1:
                    by_side[side].append((lo[axis], hi[axis], lo[2], hi[2], t, e))
    gates = []
    for side in sorted(by_side):
        edges = sorted(by_side[side])
        runs = {}
        for (lo, hi, z0, z1, t, e), floor in zip(edges, floors(edges, piece), strict=True):
            key = (floor, piece[t], cls[t])
            run = runs.get(key)
            if run is not None and abs(lo - run.hi) <= BORDER_TOLERANCE + 1:
                run.hi, run.z1 = hi, z1
                run.edges.append((t, e))
            else:
                run = Gate(side, lo, hi, z0, z1, floor, piece[t], cls[t], [(t, e)])
                runs[key] = run
                gates.append(run)
    gates.sort(key=lambda g: (g.side, g.floor, g.lo))
    return gates


def match_gates(meshes):
    """Fill every gate's peers: the gates across the border, by overlap along it and a step's height difference."""
    for rc, mesh in meshes.items():
        for gate in mesh.gates:
            other = meshes.get(neighbour(rc, gate.side))
            if other is None:
                continue
            for index, peer in enumerate(other.gates):
                if peer.side != gate.side ^ 1:
                    continue
                lo, hi = max(gate.lo, peer.lo), min(gate.hi, peer.hi)
                if hi - lo < SEAM_OVERLAP:
                    continue
                mid = (lo + hi) / 2
                # the tiles' height bases differ, so compare in yards
                if (
                    abs(
                        gate_z(gate, mid) / Z_STEPS
                        - gate_z(peer, mid) / Z_STEPS
                        + (mesh.z_base - other.z_base) / Z_BASE_STEPS
                    )
                    <= STEP_UP
                ):
                    gate.peers.append((index, lo, hi))


def gate_z(gate, s):
    if gate.hi == gate.lo:
        return gate.z0
    return gate.z0 + (s - gate.lo) / (gate.hi - gate.lo) * (gate.z1 - gate.z0)


def make_fall(mesh, index, kind, start, end, radius):
    """A costed one-way edge from start to end (world X, Y, Z), its start attached to the tile's triangle by snap."""
    sx, sy = mesh.local(start[0], start[1])
    height = start[2] - end[2]
    horizontal = math.hypot(end[0] - start[0], end[1] - start[1])
    start_tri, _d, at = snap(mesh, index, sx, sy, start[2], radius)
    return Fall(
        kind,
        start,
        end,
        start_tri,
        None,
        -1,
        height,
        gen_nav.drop_cost(horizontal, max(height, 0.0)),
        fall_class(height),
        radius,
        None if start_tri < 0 else lattice_point(mesh, start_tri, at),
    )


def build_falls(mesh, index, connections):
    """The tile's baked off-mesh connections as costed one-way edges, each start resolved to the triangle under it.
    The patch sets flag bit 0 on a jump; a fall has no flags."""
    # a connection's ends are in Detour's (west, up, north) frame, as the vertices are
    return [
        make_fall(mesh, index, JUMP if flags & 1 else FALL, (pos[2], pos[0], pos[1]), (pos[5], pos[3], pos[4]), radius)
        for pos, radius, _poly, flags in connections
    ]


def closest(p, a, b, c):
    """The point of a counter-clockwise triangle nearest p, in the plane."""
    if contains(p, a, b, c):
        return p
    best = None
    for u, v in ((a, b), (b, c), (c, a)):
        ex, ey = v[0] - u[0], v[1] - u[1]
        k = max(0.0, min(1.0, ((p[0] - u[0]) * ex + (p[1] - u[1]) * ey) / (ex * ex + ey * ey)))
        q = (u[0] + k * ex, u[1] + k * ey)
        if best is None or math.dist(p, q) < math.dist(p, best):
            best = q
    return best


def nearest_3d(p, a, b, c):
    """The point of triangle (a, b, c) nearest p in space, exactly when the coordinates are integers or Fractions:
    the corner, edge or face region p projects into, found from the barycentric signs."""

    def sub(u, v):
        return (u[0] - v[0], u[1] - v[1], u[2] - v[2])

    def dot(u, v):
        return u[0] * v[0] + u[1] * v[1] + u[2] * v[2]

    def at(o, u, k):
        return (o[0] + k * u[0], o[1] + k * u[1], o[2] + k * u[2])

    ab, ac = sub(b, a), sub(c, a)
    ap, bp, cp = sub(p, a), sub(p, b), sub(p, c)
    d1, d2, d3, d4, d5, d6 = dot(ab, ap), dot(ac, ap), dot(ab, bp), dot(ac, bp), dot(ab, cp), dot(ac, cp)
    if d1 <= 0 and d2 <= 0:
        return a
    if d3 >= 0 and d4 <= d3:
        return b
    if d6 >= 0 and d5 <= d6:
        return c
    vc, vb, va = d1 * d4 - d3 * d2, d5 * d2 - d1 * d6, d3 * d6 - d5 * d4
    if vc <= 0 and d1 >= 0 and d3 <= 0:
        return at(a, ab, Fraction(d1) / (d1 - d3))
    if vb <= 0 and d2 >= 0 and d6 <= 0:
        return at(a, ac, Fraction(d2) / (d2 - d6))
    if va <= 0 and d4 - d3 >= 0 and d5 - d6 >= 0:
        return at(b, sub(c, b), Fraction(d4 - d3) / ((d4 - d3) + (d5 - d6)))
    total = va + vb + vc
    return at(at(a, ab, Fraction(vb) / total), ac, Fraction(vc) / total)


def snap(mesh, index, x, y, z, radius):
    """The triangle an off-mesh end attaches to. Candidates are Detour's attach box: the triangles within radius yd of
    the end in the plane whose surface at their nearest point in the plane is within one walkable climb (STEP_UP) up
    or down. Of those the nearest in space wins, ties to the smaller triangle index, computed exactly so a tie is a
    true one (an end on an edge two triangles share). Returns (triangle, squared distance in steps squared as a
    Fraction, the plane position of its nearest point in steps), or (-1, None, None)."""
    reach = radius * XY_STEPS
    base = Fraction(mesh.z_base, Z_BASE_STEPS)
    p = (Fraction(x), Fraction(y), Fraction(z) * XY_STEPS)  # height in plane steps, so distance is isotropic
    best = (None, -1, None)
    # a triangle within reach has a corner box meeting the square of reach, so it is in one of these cells
    for i in range(math.floor(x - reach) // BUCKET, math.floor(x + reach) // BUCKET + 1):
        for j in range(math.floor(y - reach) // BUCKET, math.floor(y + reach) // BUCKET + 1):
            for t in index.cells.get((i, j), ()):
                # a step past reach, so the box only drops triangles the test below drops too, whatever its rounding
                x0, y0, x1, y1 = index.box[t]
                if x0 > x + reach + 1 or x1 < x - reach - 1 or y0 > y + reach + 1 or y1 < y - reach - 1:
                    continue
                q = closest((x, y), *(mesh.verts[v][:2] for v in mesh.tris[t]))
                if math.dist((x, y), q) / XY_STEPS > radius or abs(mesh.height_at(t, q[0], q[1]) - z) > STEP_UP:
                    continue
                a, b, c = (
                    (vx, vy, (base + Fraction(vz, Z_STEPS)) * XY_STEPS)
                    for vx, vy, vz in (mesh.verts[v] for v in mesh.tris[t])
                )
                n = nearest_3d(p, a, b, c)
                d = sum((n[k] - p[k]) ** 2 for k in range(3))
                if best[0] is None or (d, t) < best[:2]:
                    best = (d, t, n[:2])
    return (-1, None, None) if best[0] is None else (best[1], best[0], best[2])


def lattice_point(mesh, tri, p):
    """The lattice point (steps) in the closed triangle nearest p, ties to the smaller (x, y): where a fall's end is
    stored. Squares of growing radius around p are searched until no nearer point can remain; the triangle's corners
    are lattice points, so the search ends."""
    a, b, c = (mesh.verts[v][:2] for v in mesh.tris[tri])
    cx, cy = round(p[0]), round(p[1])
    best, r = None, 0
    # every point outside square r lies at least r + 0.5 from p, since p is within half a step of (cx, cy)
    while best is None or (r - 0.5) ** 2 < best[0]:
        for i in range(cx - r, cx + r + 1):
            for j in (cy - r, cy + r) if abs(i - cx) < r else range(cy - r, cy + r + 1):
                if contains((i, j), a, b, c):
                    best = min(best or (math.inf,), ((i - p[0]) ** 2 + (j - p[1]) ** 2, i, j))
        r += 1
    return best[1], best[2]


def resolve_landings(meshes):
    """Point every fall at the tile and triangle its landing attaches to among the loaded tiles (snap in each), the
    nearest in space, ties to the smaller (row, col) then triangle."""
    indexes = {rc: Index(m.verts, m.tris) for rc, m in meshes.items()}
    for mesh in meshes.values():
        for fall in mesh.falls:
            best = None
            for rc, other in meshes.items():
                x, y = other.local(fall.end[0], fall.end[1])
                t, d, at = snap(other, indexes[rc], x, y, fall.end[2], fall.radius)
                if t >= 0 and (best is None or (d, rc, t) < best[:3]):
                    best = (d, rc, t, at)
            if best:
                fall.end_tile, fall.end_tri = best[1], best[2]
                fall.landing = lattice_point(meshes[best[1]], best[2], best[3])


def read_mesh(rc):
    """One tile of the map gen_nav is configured for, as a TileMesh."""
    path = gen_nav.TILES[rc]
    polys, _links, _border, _drops = gen_nav.read_tile(rc)
    origin = tile_origin(rc)
    raw = load_tile(path)
    z_base, verts, tris, cls, poly, lost = build_triangles(path, raw, polys, origin)
    adj, walls = adjacency(tris)
    joins = find_joins(verts, tris, adj)
    piece = pieces_of(tris, adj, joins)
    layer, above = stacking(verts, tris)
    gates = build_gates(verts, tris, adj, cls, piece)
    mesh = TileMesh(rc, origin, z_base, verts, tris, cls, poly, piece, layer, above, adj, joins, gates, [], {})
    mesh.falls = build_falls(mesh, Index(verts, tris), raw[2])
    mesh.stats = {
        "polys": len(polys),
        "verts": len(verts),
        "tris": len(tris),
        "open_edges": sum(1 for row in adj for u in row if u < 0),
        "walls": walls,
        "joins": len(joins),
        "gates": len(gates),
        "pieces": len(set(piece)),
        "stacked": sum(1 for n in layer if n),
        **lost,
    }
    return mesh


def main():
    map_id, row, col = (int(v) for v in sys.argv[1:4])
    gen_nav.configure(map_id)
    mesh = read_mesh((row, col))
    for key, value in mesh.stats.items():
        print(f"{key:14} {value}")
    print(f"falls          {len(mesh.falls)}  classes {sorted({f.cls for f in mesh.falls})}")


if __name__ == "__main__":
    main()
