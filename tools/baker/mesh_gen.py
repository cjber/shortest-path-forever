"""Bake a tile's walkable navmesh into a compact polygon mesh with a border gate graph.

Reads one Detour tile through gen_nav.read_tile (the walkable polys, their links, border edges and ledge drops) and
builds, per tile:

  * shared vertices on the lattice the Recast bake already lies on (x, y at 1/7.5 yd, z at QZ yd), so quantising x and y
    loses nothing and z loses at most QZ / 2;
  * triangles, with ground classes (ground, steep, water) kept apart;
  * decimation: an interior vertex collapses onto a neighbour while the surface through every vertex ever removed in its
    star stays within the explicit error bound. Boundary, class-boundary and tile-border vertices never move;
  * a coplanar merge of triangles into convex polygons within the same bound;
  * a vertex-cache index coding (first-use numbering, back references, delta positions) in one zlib block per tile;
  * the border gate graph: each run of walkable tile-border edges is a gate, and each in-tile component (floor) stores
    the exact funnel-smoothed cost from every gate to every other gate it can walk to.

The mesh keeps the footprint of the source (boundary edges are never altered), so a route over it differs from the
source only by the height bound and by what the search does over bigger polygons.

    python3 tools/baker/mesh_gen.py curve --rows 52 55 --cols 31 35 --pairs 50      # the size / quality table
    python3 tools/baker/mesh_gen.py bake OUTDIR --map 0 --eps 0.25                    # one blob per tile for pack_mesh.py

NAV_MM names the directory of Detour tiles, as for gen_nav.py.
"""

import argparse
import heapq
import math
import multiprocessing
import os
import random
import struct
import sys
import time
import zlib
from collections import defaultdict
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "baker"))
import gen_nav  # noqa: E402
import nav_reference  # noqa: E402

T = 1600 / 3
GRID = 4000  # x and y steps across a tile: the source vertices lie on this lattice
QXY = T / GRID
QZ = 0.5  # z step (yd): the bake's heights are exact multiples of it from a tile's lowest point
Z_BASE = 256  # a tile's lowest height is stored in this many steps per yard
CLASS_GROUND, CLASS_STEEP, CLASS_WATER = 0, 1, 2
MAX_POLY = 8  # the most vertices a merged polygon holds
GATE_WIDTH = 16.0  # the widest run of border edges one gate stands for (yd)
FALL_LIMIT = gen_nav.FALL_LIMIT  # drops above this hurt; the runtime filters by the stored fall height
COST_STEP = 0.25  # gate row costs are stored to this step (yd)
MAGIC = b"SPM1"
FORK = multiprocessing.get_context("fork")  # workers inherit the configured gen_nav globals


# ----------------------------------------------------------------------------------------------------------------
# Source tile -> shared, quantised polygons


class Tile:
    """One tile's mesh in lattice units: verts [(x, y, z)], polys (rings of vertex ids), cls per poly, seam links
    (poly a, poly b, (x, y), (x, y)), drops ((x, y, z), (x, y, z)) and the tile's z origin in z steps."""

    def __init__(self, rc, verts, polys, cls, seams, drops, zbase):
        self.rc, self.verts, self.polys, self.cls = rc, verts, polys, cls
        self.seams, self.drops, self.zbase = seams, drops, zbase
        self.gates = []  # filled by build_gates

    def world_drops(self):
        return [
            tuple((self.origin_x + p[0] * QXY, self.origin_y + p[1] * QXY, self.zbase / Z_BASE + p[2] * QZ) for p in drop)
            for drop in self.drops
        ]

    def world(self, v):
        """Vertex id -> (X, Y, Z) in world yards."""
        x, y, z = self.verts[v]
        return self.origin_x + x * QXY, self.origin_y + y * QXY, self.zbase / Z_BASE + z * QZ

    @property
    def origin_x(self):
        return (31 - self.rc[0]) * T

    @property
    def origin_y(self):
        return (31 - self.rc[1]) * T


def quantise(rc, point, zbase):
    return (
        round((point[0] - (31 - rc[0]) * T) / QXY),
        round((point[1] - (31 - rc[1]) * T) / QXY),
        round((point[2] - zbase / Z_BASE) / QZ),
    )


def area2(verts, a, b, c):
    (ax, ay, _), (bx, by, _), (cx, cy, _) = verts[a], verts[b], verts[c]
    return (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)


def triangulate(verts, ring):
    """A fan over a convex ring from a vertex that leaves no zero-area triangle, when one exists."""
    n = len(ring)
    if n == 3:
        return [tuple(ring)]
    for s in range(n):
        r = ring[s:] + ring[:s]
        if all(area2(verts, r[0], r[i], r[i + 1]) != 0 for i in range(1, n - 1)):
            return [(r[0], r[i], r[i + 1]) for i in range(1, n - 1)]
    return [(ring[0], ring[i], ring[i + 1]) for i in range(1, n - 1)]


def read_source(rc):
    """The tile's walkable polys quantised and triangulated: (Tile with triangles, raw polys, links, drops). Triangles keep the class of their poly."""
    polys, links, _edges, drops = gen_nav.read_tile(rc)
    zbase = min((math.floor(p[2] * Z_BASE) for _i, pts, _w, _s in polys for p in pts), default=0)
    verts, ids = [], {}
    rings, cls = [], []
    for i, pts, water, steep in polys:
        ring = []
        for p in pts:
            q = quantise(rc, p, zbase)
            if q not in ids:
                ids[q] = len(verts)
                verts.append(q)
            if not ring or ring[-1] != ids[q]:
                ring.append(ids[q])
        if len(ring) > 1 and ring[0] == ring[-1]:
            ring.pop()
        if len(ring) < 3:
            continue
        klass = CLASS_WATER if water else CLASS_STEEP if steep else CLASS_GROUND
        for tri in triangulate(verts, ring):
            if area2(verts, *tri):
                rings.append(tri)
                cls.append(klass)
    tile = Tile(rc, verts, rings, cls, [], [], zbase)
    return tile, polys, links, drops


def seam_links(tile, polys, links):
    """Links the shared edges of the mesh do not carry: portals across an open seam between two source polys, as
    (poly a, poly b, p1, p2) with the portal ends in lattice units. A poly id is the triangle that owns the portal."""
    edge_of = {}  # source poly id -> set of its quantised edges
    ring_of = {i: pts for i, pts, _w, _s in polys}
    q = lambda p: quantise(tile.rc, p, tile.zbase)[:2]  # noqa: E731
    for i, pts in ring_of.items():
        n = len(pts)
        edge_of[i] = {frozenset((q(pts[k]), q(pts[(k + 1) % n]))) for k in range(n)}
    out = []
    for a, b, p1, p2 in links:
        if a not in ring_of or b not in ring_of:
            continue
        key = frozenset((q((*p1, 0)), q((*p2, 0))))
        if len(key) == 2 and key in edge_of[a] and key in edge_of[b]:
            continue
        out.append((a, b, q((*p1, 0)), q((*p2, 0))))
    return out


# ----------------------------------------------------------------------------------------------------------------
# Edge helpers shared by decimation, merging and the gate graph


def ring_edges(ring):
    return [(ring[k], ring[(k + 1) % len(ring)]) for k in range(len(ring))]


def edge_users(polys):
    users = defaultdict(list)
    for p, ring in enumerate(polys):
        for a, b in ring_edges(ring):
            users[(a, b) if a < b else (b, a)].append(p)
    return users


def on_border(verts, a, b):
    """Whether both ends of an edge lie on one tile border line (x or y at 0 or GRID)."""
    for axis in (0, 1):
        for line in (0, GRID):
            if verts[a][axis] == line and verts[b][axis] == line:
                return True
    return False


# ----------------------------------------------------------------------------------------------------------------
# Decimation


def decimate(tile, eps):
    """Collapse interior vertices of a triangle mesh while the new surface stays within eps (yd) of every vertex ever
    removed, and of each source triangle's centroid and edge midpoints. Every such sample stays attached to the triangle
    it falls in, so a collapse is judged against exactly the samples of its own surface, never those of another floor
    above or below. Vertices on a boundary, a class
    border or a tile edge never move. Returns a new Tile."""
    verts = tile.verts
    tris = [tuple(t) for t in tile.polys]
    cls = list(tile.cls)
    limit = eps / QZ + 1e-6  # in z steps
    locked = set()
    for (a, b), us in edge_users(tris).items():
        if len(us) != 2 or cls[us[0]] != cls[us[1]]:
            locked.update((a, b))
    star = defaultdict(set)
    for t, ring in enumerate(tris):
        for v in ring:
            star[v].add(t)
    sign = [1 if area2(verts, *ring) > 0 else -1 for ring in tris]
    held = defaultdict(list)  # triangle -> sample points of the source surface inside it, (x, y, z) in lattice units
    for t, ring in enumerate(tris):
        a, b, c = (verts[v] for v in ring)
        held[t] = [tuple(sum(p[k] for p in (a, b, c)) / 3 for k in range(3))] + [
            tuple((p[k] + q[k]) / 2 for k in range(3)) for p, q in ((a, b), (b, c), (c, a))
        ]
    stamp = defaultdict(int)

    def neighbours(v):
        return {w for t in star[v] for w in tris[t] if w != v}

    def evaluate(v, u):
        """(error in z steps, the new triangles, the samples each holds) of collapsing v onto u, or None."""
        shared = [t for t in star[v] if u in tris[t]]
        if len(shared) != 2:
            return None
        opposite = {w for t in shared for w in tris[t] if w not in (u, v)}
        if len(opposite) != 2 or neighbours(v) & neighbours(u) != opposite:
            return None
        fan = {}
        for t in star[v]:
            if t not in shared:
                ring = tuple(u if w == v else w for w in tris[t])
                if area2(verts, *ring) * sign[t] <= 0:
                    return None
                fan[t] = ring
        points = [verts[v]] + [p for t in star[v] for p in held[t]]
        gets = {t: [] for t in fan}
        worst = 0.0
        for x, y, zz in points:
            best = None
            for t, ring in fan.items():
                h = height_in(verts, ring, x, y)
                if h is not None and (best is None or abs(h - zz) < best[0]):
                    best = (abs(h - zz), t)
            if best is None or best[0] > limit:
                return None
            worst = max(worst, best[0])
            gets[best[1]].append((x, y, zz))
        return worst, fan, gets

    def best_collapse(v):
        if v in locked or v not in star:
            return None
        found = None
        for u in sorted(neighbours(v)):
            r = evaluate(v, u)
            if r is not None and (found is None or r[0] < found[0]):
                found = (r[0], u)
        return found

    heap = []
    for v in sorted(star):
        c = best_collapse(v)
        if c:
            heapq.heappush(heap, (c[0], v, c[1], stamp[v]))
    while heap:
        _e, v, u, st = heapq.heappop(heap)
        if st != stamp[v] or v not in star:
            continue
        _worst, fan, gets = evaluate(v, u)
        for t in [t for t in star[v] if t not in fan]:
            for w in tris[t]:
                star[w].discard(t)
            tris[t] = None
            held[t] = []
        for t, ring in fan.items():
            tris[t] = ring
            held[t] = gets[t]
            star[u].add(t)
        del star[v]
        touched = neighbours(u)
        for w in touched | {u}:
            stamp[w] += 1
        for w in sorted(touched):
            c = best_collapse(w)
            if c:
                heapq.heappush(heap, (c[0], w, c[1], stamp[w]))
    keep = [t for t, r in enumerate(tris) if r]
    return compact(tile, [tris[t] for t in keep], [cls[t] for t in keep])


def height_in(pos, ring, x, y):
    """The height of triangle ring at (x, y) in z steps, or None outside it."""
    (ax, ay, az), (bx, by, bz), (cx, cy, cz) = pos[ring[0]], pos[ring[1]], pos[ring[2]]
    d = (by - cy) * (ax - cx) + (cx - bx) * (ay - cy)
    if d == 0:
        return None
    l1 = ((by - cy) * (x - cx) + (cx - bx) * (y - cy)) / d
    l2 = ((cy - ay) * (x - cx) + (ax - cx) * (y - cy)) / d
    l3 = 1 - l1 - l2
    if min(l1, l2, l3) < -1e-9:
        return None
    return l1 * az + l2 * bz + l3 * cz


def compact(tile, polys, cls):
    """A Tile over the same vertices with only the ones the polys use, in first-use order."""
    new, rings = {}, []
    verts = []
    for ring in polys:
        out = []
        for v in ring:
            if v not in new:
                new[v] = len(verts)
                verts.append(tile.verts[v])
            out.append(new[v])
        rings.append(tuple(out))
    out = Tile(tile.rc, verts, rings, list(cls), [], list(tile.drops), tile.zbase)
    return out


# ----------------------------------------------------------------------------------------------------------------
# Coplanar merge


def reduce(source, eps):
    """(decimated, merged) meshes with a total height bound of eps: half of it to decimation, half to the merge."""
    dec = decimate(source, eps / 2)
    return dec, merge_coplanar(dec, eps / 2)


def merge_coplanar(tile, eps):
    """Merge neighbouring polygons of one class into convex polygons of up to MAX_POLY vertices when every vertex of
    the union stays within eps (yd) of its plane."""
    verts = tile.verts
    limit = eps / QZ + 1e-6
    rings = {p: list(r) for p, r in enumerate(tile.polys)}
    cls = dict(enumerate(tile.cls))
    owner = {}
    for p, ring in rings.items():
        for a, b in ring_edges(ring):
            owner[(a, b)] = p
    sign = 1 if sum(area2(verts, r[0], r[k], r[k + 1]) for r in rings.values() for k in range(1, len(r) - 1)) > 0 else -1

    def convex_at(a, b, c):
        return area2(verts, a, b, c) * sign >= 0

    changed = True
    while changed:
        changed = False
        for p in sorted(rings):
            if p not in rings:
                continue
            while True:
                ring = rings[p]
                joined = False
                for a, b in ring_edges(ring):
                    q = owner.get((b, a))
                    if q is None or q == p or cls[q] != cls[p] or len(rings[p]) + len(rings[q]) - 2 > MAX_POLY:
                        continue
                    union = joint(rings[p], rings[q], a, b)
                    if not union or not convex_ring(verts, union, sign) or not flat(verts, union, limit):
                        continue
                    for e in ring_edges(rings[q]):
                        owner.pop(e, None)
                    for e in ring_edges(rings[p]):
                        owner.pop(e, None)
                    rings[p] = union
                    del rings[q]
                    for e in ring_edges(union):
                        owner[e] = p
                    joined = changed = True
                    break
                if not joined:
                    break
    order = sorted(rings)
    return compact(tile, [tuple(rings[p]) for p in order], [cls[p] for p in order])


def joint(pr, qr, a, b):
    """The ring of p and q glued along the edge p holds as a->b and q as b->a."""
    i = next(k for k in range(len(pr)) if pr[k] == a and pr[(k + 1) % len(pr)] == b)
    j = next(k for k in range(len(qr)) if qr[k] == b and qr[(k + 1) % len(qr)] == a)
    pa = pr[i + 1 :] + pr[: i + 1]  # starts at b, ends at a
    out = pa + qr[j + 2 :] + qr[:j]
    return out if len(set(out)) == len(out) else None


def convex_ring(verts, ring, sign):
    n = len(ring)
    return all(area2(verts, ring[k], ring[(k + 1) % n], ring[(k + 2) % n]) * sign >= 0 for k in range(n))


def flat(verts, ring, limit):
    """Whether every vertex of the ring lies within limit z steps of its Newell plane."""
    c = [sum(verts[v][k] for v in ring) / len(ring) for k in range(3)]
    pts = [verts[v] for v in ring]
    plane = nav_reference.plane(pts, c)
    cx, cy, cz, gx, gy = plane
    return all(abs(cz + gx * (x - cx) + gy * (y - cy) - z) <= limit for x, y, z in pts)


# ----------------------------------------------------------------------------------------------------------------
# Coding


def varint(out, value):
    while value >= 0x80:
        out.append(value & 0x7F | 0x80)
        value >>= 7
    out.append(value)


def zigzag(value):
    return value * 2 if value >= 0 else -value * 2 - 1


def walk_encode(tile):
    """The edge-walk coding of a tile's polygons: a depth-first walk over shared edges. A polygon entered across an edge
    lists its other vertices, each as 0 (a vertex not seen yet) or the 1-based position in a most-recently-used list of
    the vertices seen, then one flag per remaining edge: 1 when the unvisited polygon across it is walked next. A walk
    that cannot reach everything starts again at a root that lists every vertex. Returns (visit order, listed vertices, streams)."""
    polys, verts = tile.polys, tile.verts
    by_edge = {}
    for p, ring in enumerate(polys):
        for a, b in ring_edges(ring):
            by_edge[(a, b)] = p
    seen, order, listed = [False] * len(polys), [], []
    recent = []  # vertices, most recently used first
    sizes, refs, flags = bytearray(), bytearray(), bytearray()
    px, py, pz = bytearray(), bytearray(), bytearray()
    known = {}

    def use(v, anchor):
        if v in known:
            at = recent.index(v)
            del recent[at]
            recent.insert(0, v)
            varint(refs, at + 1)
            return
        known[v] = len(listed)
        listed.append(v)
        recent.insert(0, v)
        varint(refs, 0)
        base = verts[anchor] if anchor is not None else (0, 0, 0)
        for stream, k in ((px, 0), (py, 1), (pz, 2)):
            varint(stream, zigzag(verts[v][k] - base[k]))

    def enter(p, ring):
        seen[p] = True
        order.append(p)
        sizes.append(len(ring) - 3)

    starts = sorted(range(len(polys)), key=lambda p: min((verts[v][1], verts[v][0]) for v in polys[p]))
    for root in starts:
        if seen[root]:
            continue
        ring = polys[root]
        enter(root, ring)
        prev = None
        for v in ring:
            use(v, prev)
            prev = v
        stack = [(root, ring_edges(ring), 0)]
        while stack:
            p, edges, i = stack.pop()
            if i == len(edges):
                continue
            a, b = edges[i]
            stack.append((p, edges, i + 1))
            q = by_edge.get((b, a))
            if q is None or seen[q]:
                flags.append(0)
                continue
            flags.append(1)
            child = polys[q]
            k = next(j for j in range(len(child)) if child[j] == b)
            ring = child[k:] + child[:k]  # b, a, then the rest
            enter(q, ring)
            prev = a
            for v in ring[2:]:
                use(v, prev)
                prev = v
            stack.append((q, ring_edges(ring)[1:], 0))
    return order, listed, {"sizes": sizes, "refs": refs, "flags": flags, "px": px, "py": py, "pz": pz}


def walk_decode(streams, npoly):
    """Inverse of walk_encode: (verts in listed order, polygons as rings of listed ids in visit order)."""
    sizes, refs, flags = streams["sizes"], streams["refs"], streams["flags"]
    pos = {k: 0 for k in ("refs", "px", "py", "pz")}
    verts, recent, polys = [], [], []
    fl = 0

    def take(name):
        value, pos[name] = read_varint(streams[name], pos[name])
        return value

    def read_ring(n, head, anchor):
        nonlocal verts
        ring = list(head)
        prev = anchor
        for _ in range(n):
            ref = take("refs")
            if ref:
                v = recent.pop(ref - 1)
            else:
                v = len(verts)
                base = verts[prev] if prev is not None else (0, 0, 0)
                verts.append(tuple(base[k] + unzigzag(take(name)) for k, name in enumerate(("px", "py", "pz"))))
            recent.insert(0, v)
            ring.append(v)
            prev = v
        return ring

    while len(polys) < npoly:
        n = sizes[len(polys)] + 3
        ring = read_ring(n, (), None)
        polys.append(ring)
        stack = [(ring_edges(ring), 0)]
        while stack:
            edges, i = stack.pop()
            if i == len(edges):
                continue
            a, b = edges[i]
            stack.append((edges, i + 1))
            f = flags[fl]
            fl += 1
            if not f:
                continue
            n = sizes[len(polys)] + 3
            ring = [b, a]
            recent_ring = read_ring(n - 2, (), a)
            ring += recent_ring
            polys.append(ring)
            stack.append((ring_edges(ring)[1:], 0))
    return verts, polys


def run_lengths(values):
    out = bytearray()
    run, last = 0, None
    for v in values:
        if v == last:
            run += 1
            continue
        if last is not None:
            varint(out, last)
            varint(out, run)
        last, run = v, 1
    if last is not None:
        varint(out, last)
        varint(out, run)
    return out


def coded_mesh(tile):
    """The geometry streams of a tile: (polygon order, listed vertices, bytes before compression)."""
    order, listed, st = walk_encode(tile)
    classes = run_lengths([tile.cls[p] for p in order])
    parts = [st["sizes"], st["refs"], st["flags"], st["px"], st["py"], st["pz"], classes]
    head = bytearray()
    for part in parts:
        varint(head, len(part))
    return order, listed, bytes(head + b"".join(parts))


def z(raw):
    return len(zlib.compress(raw, 9))


def fixed_blob(tile):
    """Quantised shared vertices (u16 x3) and u16 triangle or polygon indices with a size and class byte each."""
    out = bytearray()
    for x, y, zz in tile.verts:
        out += struct.pack("<HHH", x, y, zz)
    for ring, k in zip(tile.polys, tile.cls, strict=True):
        out += bytes((len(ring) - 3, k))
        out += struct.pack(f"<{len(ring)}H", *ring)
    return bytes(out)


def float_blob(source_polys, shared):
    """The source polys as float triples (per poly) or as shared float vertices plus u16 indices."""
    out = bytearray()
    if not shared:
        for _i, pts, _w, _s in source_polys:
            out.append(len(pts))
            for p in pts:
                out += struct.pack("<3f", *p)
        return bytes(out)
    ids = {}
    idx = bytearray()
    for _i, pts, _w, _s in source_polys:
        idx.append(len(pts))
        for p in pts:
            ids.setdefault(p, len(ids))
            idx += struct.pack("<H", ids[p])
    for p in ids:
        out += struct.pack("<3f", *p)
    return bytes(out + idx)


# ----------------------------------------------------------------------------------------------------------------
# A searchable view of tiles: the same polygon graph the reference walker uses


class MeshGraph(nav_reference.Reference):
    """The polygons of Tiles as a reference-walker graph, so the same search runs over the mesh and the source."""

    def __init__(self, tiles):  # noqa: super().__init__ loads Detour tiles; this loads meshes
        self.source = {}
        self.polys, self.adj, self.portal, self.drops = {}, {}, {}, {}
        self.cells = {}
        border = {}
        for tile in tiles:
            self.add_tile(tile, border)
        for key, es in border.items():
            es.sort(key=lambda t: t[1])
            for a in range(len(es)):
                for b in range(a + 1, len(es)):
                    if es[b][1] >= es[a][2] - 0.01:
                        break
                    u, w = es[a][0], es[b][0]
                    lo, hi = max(es[a][1], es[b][1]), min(es[a][2], es[b][2])
                    if u[0] != w[0] and hi - lo > 0.05 and abs(es[a][3] - es[b][3]) < 4:
                        axis, at = key
                        ends = ((lo, at), (hi, at)) if axis == "y" else ((at, lo), (at, hi))
                        self.adj.setdefault(u, set()).add(w)
                        self.adj.setdefault(w, set()).add(u)
                        self.portal[(u, w)] = self.portal[(w, u)] = ends
        for tile in tiles:
            for start, end in tile.world_drops():
                a, b = self.nearest(start), self.nearest(end)
                if a and b and a != b:
                    self.drops.setdefault(a, []).append((b, start, end))

    def add_tile(self, tile, border):
        rc = tile.rc
        world = [tile.world(v) for v in range(len(tile.verts))]
        for i, ring in enumerate(tile.polys):
            pts = [world[v] for v in ring]
            c = tuple(sum(p[a] for p in pts) / len(pts) for a in range(3))
            self.polys[(rc, i)] = {
                "pts": pts,
                "xy": [p[:2] for p in pts],
                "plane": nav_reference.plane(pts, c),
                "steep": tile.cls[i] == CLASS_STEEP,
                "zs": (min(q[2] for q in pts), max(q[2] for q in pts)),
            }
            xs, ys = [p[0] for p in pts], [p[1] for p in pts]
            for bx in range(int(min(xs) // 8), int(max(xs) // 8) + 1):
                for by in range(int(min(ys) // 8), int(max(ys) // 8) + 1):
                    self.cells.setdefault((bx, by), []).append((rc, i))
        by_edge = {}
        for i, ring in enumerate(tile.polys):
            for a, b in ring_edges(ring):
                by_edge[(a, b)] = i
        for (a, b), i in by_edge.items():
            j = by_edge.get((b, a))
            if j is not None:
                self.adj.setdefault((rc, i), set()).add((rc, j))
                self.portal[((rc, i), (rc, j))] = (world[a][:2], world[b][:2])
            elif on_border(tile.verts, a, b):
                p1, p2 = world[a], world[b]
                if tile.verts[a][0] == tile.verts[b][0]:  # constant x: an "x" border keyed by its world line
                    key, lo, hi = ("x", round(p1[0], 1)), *sorted((p1[1], p2[1]))
                else:
                    key, lo, hi = ("y", round(p1[1], 1)), *sorted((p1[0], p2[0]))
                border.setdefault(key, []).append(((rc, i), lo, hi, (p1[2] + p2[2]) / 2))
        for a, b, p1, p2 in tile.seams:
            for u, w in ((a, b), (b, a)):
                self.adj.setdefault((rc, u), set()).add((rc, w))
                self.portal[((rc, u), (rc, w))] = (
                    (tile.origin_x + p1[0] * QXY, tile.origin_y + p1[1] * QXY),
                    (tile.origin_x + p2[0] * QXY, tile.origin_y + p2[1] * QXY),
                )


# ----------------------------------------------------------------------------------------------------------------
# Whole-tile build


def attach(mesh, source, polys, links, drops):
    """Seam links and drops onto a mesh: a seam end picks the polygon owning the boundary edge it lies on, at the
    height of its source poly; a drop keeps its ends in lattice units."""
    rc = mesh.rc
    ring_of = {i: pts for i, pts, _w, _s in polys}
    edges = []
    for p, ring in enumerate(mesh.polys):
        for a, b in ring_edges(ring):
            edges.append((p, mesh.verts[a], mesh.verts[b]))
    bucket = defaultdict(list)
    for p, a, b in edges:
        for bx in range(min(a[0], b[0]) // 256, max(a[0], b[0]) // 256 + 1):
            for by in range(min(a[1], b[1]) // 256, max(a[1], b[1]) // 256 + 1):
                bucket[(bx, by)].append((p, a, b))

    def owner(i, mid):
        pts = ring_of[i]
        zs = [quantise(rc, q, mesh.zbase)[2] for q in pts]
        zref = sum(zs) / len(zs)
        best = None
        for p, a, b in bucket.get((mid[0] // 256, mid[1] // 256), ()):
            dx, dy = b[0] - a[0], b[1] - a[1]
            span = dx * dx + dy * dy
            t = ((mid[0] - a[0]) * dx + (mid[1] - a[1]) * dy) / span if span else 0
            if not -1e-6 <= t <= 1 + 1e-6:
                continue
            off = abs((mid[0] - a[0]) * dy - (mid[1] - a[1]) * dx) / math.sqrt(span)
            if off > 0.75:
                continue
            h = a[2] + (b[2] - a[2]) * t
            score = off + abs(h - zref) * 0.05
            if best is None or score < best[0]:
                best = (score, p)
        return best[1] if best else None

    seams = []
    for a, b, p1, p2 in seam_links(source, polys, links):
        mid = ((p1[0] + p2[0]) // 2, (p1[1] + p2[1]) // 2)
        pa, pb = owner(a, mid), owner(b, mid)
        if pa is not None and pb is not None and pa != pb:
            seams.append((pa, pb, p1, p2))
    mesh.seams = seams
    mesh.drops = [(quantise(rc, s, mesh.zbase), quantise(rc, e, mesh.zbase)) for s, e in drops]
    return mesh


def build_tile(rc, eps, merge=True):
    source, polys, links, drops = read_source(rc)
    dec, merged = reduce(source, eps)
    mesh = merged if merge else dec
    return attach(mesh, source, polys, links, drops), source


# ----------------------------------------------------------------------------------------------------------------
# Gates and rows


def build_gates(tile):
    """Gates: runs of tile-border boundary edges, each at most GATE_WIDTH yd and on one floor.

    A gate is (side, lo, hi, z, component, poly) with side 0..3 for x=0, x=GRID, y=0, y=GRID, lo and hi along the
    border in lattice units, z in z steps at the run's middle, the in-tile component it belongs to, and the first
    polygon on it."""
    comp = components(tile)
    users = edge_users(tile.polys)
    runs = defaultdict(list)
    for (a, b), us in users.items():
        if len(us) != 1 or not on_border(tile.verts, a, b):
            continue
        va, vb = tile.verts[a], tile.verts[b]
        if va[0] == vb[0]:
            side, lo, hi = (0 if va[0] == 0 else 1), min(va[1], vb[1]), max(va[1], vb[1])
        else:
            side, lo, hi = (2 if va[1] == 0 else 3), min(va[0], vb[0]), max(va[0], vb[0])
        runs[(side, comp[us[0]])].append((lo, hi, (va[2] + vb[2]) / 2, us[0]))
    gates = []
    width = GATE_WIDTH / QXY
    for (side, c), es in sorted(runs.items()):
        pieces = []
        for lo, hi, zz, p in sorted(es):  # an edge longer than a gate is cut into gate-wide pieces
            n = max(1, math.ceil((hi - lo) / width))
            pieces += [(lo + (hi - lo) * k // n, lo + (hi - lo) * (k + 1) // n, zz, p) for k in range(n)]
        cur = None
        for lo, hi, zz, p in pieces:
            if cur and lo <= cur[1] + 1 and hi - cur[0] <= width and abs(zz - cur[2]) <= 2 / QZ:
                cur[1] = max(cur[1], hi)
                cur[2] = (cur[2] * cur[4] + zz) / (cur[4] + 1)
                cur[4] += 1
            else:
                if cur:
                    gates.append(cur)
                cur = [lo, hi, zz, p, 1, side, c]
        if cur:
            gates.append(cur)
    tile.gates = [(g[5], g[0], g[1], round(g[2]), g[6], g[3]) for g in sorted(gates, key=lambda g: (g[5], g[0], g[6]))]
    return tile.gates


def components(tile):
    """Polygon -> in-tile component id over shared edges and seam links."""
    parent = list(range(len(tile.polys)))

    def find(a):
        while parent[a] != a:
            parent[a] = parent[parent[a]]
            a = parent[a]
        return a

    for us in edge_users(tile.polys).values():
        for u in us[1:]:
            parent[find(u)] = find(us[0])
    for a, b, *_ in tile.seams:
        parent[find(a)] = find(b)
    roots = {}
    return [roots.setdefault(find(p), len(roots)) for p in range(len(tile.polys))]


def gate_point(tile, gate):
    """A gate's centre in world yards and its poly key."""
    side, lo, hi, zz, _c, poly = gate
    mid = (lo + hi) / 2
    x, y = (0 if side == 0 else GRID, mid) if side < 2 else (mid, 0 if side == 2 else GRID)
    return (tile.origin_x + x * QXY, tile.origin_y + y * QXY, tile.zbase / Z_BASE + zz * QZ), (tile.rc, poly)


def gate_rows(tile, deadline=None):
    """Exact in-tile cost between every ordered pair of gates of one component: {(i, j): yards}. A pair with no walk
    (steep ground is walked only down) is absent."""
    graph = MeshGraph([tile])
    graph_gates = [gate_point(tile, g) for g in tile.gates]
    rows = {}
    for i, g in enumerate(tile.gates):
        peers = [j for j, h in enumerate(tile.gates) if h[4] == g[4] and j != i]
        if not peers:
            continue
        a, poly = graph_gates[i]
        src = graph.locate(a) or poly
        search = Search(graph, src, a)
        for j in peers:
            b, _ = graph_gates[j]
            tgt = graph.locate(b)
            if tgt is None:
                continue
            cost = search.cost(tgt, b)
            if cost is not None:
                rows[(i, j)] = cost
        if deadline and time.time() > deadline:
            break
    return rows


class Search:
    """Single-source Dijkstra over a MeshGraph by portal midpoints with the reference walker's steep rule, then a
    funnel pull per target: the exact in-tile cost to many points from one."""

    def __init__(self, graph, source, point):
        self.graph, self.point = graph, point
        g = graph

        def state(poly, zz):
            return (poly, round(zz, 2)) if g.polys[poly]["steep"] else (poly, None)

        self.state = state
        s0 = state(source, point[2])
        self.s0 = s0
        self.dist, self.prev = {s0: 0.0}, {}
        self.at, self.entry = {s0: point[:2]}, {s0: point[2]}
        heap = [(0.0, s0)]
        while heap:
            d, su = heapq.heappop(heap)
            if d > self.dist[su]:
                continue
            u = su[0]
            for w in g.adj.get(u, ()):
                if w not in g.polys:
                    continue
                p1, p2 = g.portal[(u, w)]
                m = ((p1[0] + p2[0]) / 2, (p1[1] + p2[1]) / 2)
                if g.polys[u]["steep"] and g.height(u, *m) > self.entry[su] + 0.01:
                    continue
                nd = d + math.dist(self.at[su], m)
                sw = state(w, g.height(w, *m))
                if nd < self.dist.get(sw, math.inf):
                    self.dist[sw], self.prev[sw], self.at[sw], self.entry[sw] = nd, su, m, g.height(w, *m)
                    heapq.heappush(heap, (nd, sw))
        self.best = {}
        for st, d in self.dist.items():
            if d < self.best.get(st[0], (math.inf,))[0]:
                self.best[st[0]] = (d, st)

    def cost(self, target, goal):
        """Funnel-pulled walk length from the source point to goal inside target, or None."""
        if target not in self.best:
            return None
        g = self.graph
        chain = [self.best[target][1]]
        while chain[-1] != self.s0:
            chain.append(self.prev[chain[-1]])
        chain.reverse()
        portals, c = [], None
        for (u, _), (w, _) in zip(chain, chain[1:], strict=False):
            p1, p2 = g.portal[(u, w)]
            m = ((p1[0] + p2[0]) / 2, (p1[1] + p2[1]) / 2)
            c = g.polys[u]["plane"][:2]
            portals.append((p1[:2], p2[:2]) if nav_reference.tri2(c, m, p1) < 0 else (p2[:2], p1[:2]))
        pts = nav_reference.funnel(self.point[:2], goal[:2], portals)
        return sum(math.dist(p, q) for p, q in zip(pts, pts[1:], strict=False) if p != q)


def encode_gates(tile, rows):
    """Gate records and their rows: per gate its cost to each later gate of its floor, as the excess over the straight
    distance in COST_STEP units (0 = no walk) in both directions."""
    out = bytearray()
    varint(out, len(tile.gates))
    prev = (0, 0)
    for side, lo, hi, zz, c, _poly in tile.gates:
        out.append(side | min(c, 63) << 2)
        varint(out, zigzag(lo - prev[0]))
        varint(out, hi - lo)
        varint(out, zigzag(zz - prev[1]))
        prev = (lo, zz)
    pts = [gate_point(tile, g)[0] for g in tile.gates]
    for i, g in enumerate(tile.gates):
        for j in range(len(tile.gates)):
            if i == j or tile.gates[j][4] != g[4]:
                continue
            cost = rows.get((i, j))
            if cost is None:
                varint(out, 0)
            else:
                straight = math.dist(pts[i][:2], pts[j][:2])
                varint(out, 1 + max(0, round((cost - straight) / COST_STEP)))
    return bytes(out)


def encode_extras(tile):
    """Seam links and drops: poly pairs with portal ends, and ledge/landing pairs with the fall in 1/4 yards."""
    out = bytearray()
    varint(out, len(tile.seams))
    for a, b, p1, p2 in tile.seams:
        varint(out, a)
        varint(out, b)
        for n in (*p1, *p2):
            varint(out, zigzag(n))
    varint(out, len(tile.drops))
    for s, e in tile.drops:
        for n in (*s[:2], *e[:2]):
            varint(out, zigzag(n))
        fall = round((s[2] - e[2]) * QZ * 4)
        varint(out, zigzag(fall))
        out.append(1 if (s[2] - e[2]) * QZ > FALL_LIMIT else 0)
    return bytes(out)


def encode_tile(tile, rows):
    """One tile's blob: magic, zbase and the zlib block of mesh, gates and extras."""
    _order, _listed, mesh = coded_mesh(tile)
    body = mesh + encode_gates(tile, rows) + encode_extras(tile)
    return MAGIC + struct.pack("<iI", tile.zbase, len(body)) + zlib.compress(body, 9)


# ----------------------------------------------------------------------------------------------------------------
# Decoding, used by the tests and by the curve to verify the coding is lossless


def read_varint(buf, pos):
    shift = value = 0
    while True:
        b = buf[pos]
        pos += 1
        value |= (b & 0x7F) << shift
        if b < 0x80:
            return value, pos
        shift += 7


def unzigzag(v):
    return v // 2 if v % 2 == 0 else -(v + 1) // 2


def decode_mesh(body):
    """Inverse of coded_mesh: (verts, polys, cls) with polygons in the coded order. Returns also the byte length."""
    pos, lengths = 0, []
    for _ in range(7):
        n, pos = read_varint(body, pos)
        lengths.append(n)
    parts = []
    for n in lengths:
        parts.append(body[pos : pos + n])
        pos += n
    sizes, refs, flags, px, py, pz, cl = parts
    verts, polys = walk_decode({"sizes": sizes, "refs": refs, "flags": flags, "px": px, "py": py, "pz": pz}, len(sizes))
    cls, at = [], 0
    while at < len(cl):
        k, at = read_varint(cl, at)
        run, at = read_varint(cl, at)
        cls.extend([k] * run)
    return verts, [tuple(r) for r in polys], cls, pos


# ----------------------------------------------------------------------------------------------------------------
# Measurement


def height_error(mesh, source, samples=4000, seed=1):
    """Max and mean |mesh height - source height| over sampled source points (vertices and centroids), and the number
    of samples no mesh polygon covers. The mesh height is the one of the polygon at the nearest height."""
    rng = random.Random(seed)
    pts = []
    for ring in source.polys:
        vs = [source.verts[v] for v in ring]
        pts.append(tuple(sum(p[k] for p in vs) / 3 for k in range(3)))
        pts.extend(vs)
    rng.shuffle(pts)
    pts = pts[:samples]
    bucket = defaultdict(list)
    for p, ring in enumerate(mesh.polys):
        xs = [mesh.verts[v][0] for v in ring]
        ys = [mesh.verts[v][1] for v in ring]
        for bx in range(min(xs) // 128, max(xs) // 128 + 1):
            for by in range(min(ys) // 128, max(ys) // 128 + 1):
                bucket[(bx, by)].append(p)
    planes = []
    for ring in mesh.polys:
        vs = [mesh.verts[v] for v in ring]
        c = [sum(q[k] for q in vs) / len(vs) for k in range(3)]
        planes.append(nav_reference.plane(vs, c))
    worst = total = 0.0
    missed = n = 0
    for x, y, zz in pts:
        best = None
        for p in bucket.get((int(x) // 128, int(y) // 128), ()):
            xy = [mesh.verts[v][:2] for v in mesh.polys[p]]
            if not inside(xy, x, y):
                continue
            cx, cy, cz, gx, gy = planes[p]
            h = cz + gx * (x - cx) + gy * (y - cy)
            if best is None or abs(h - zz) < best:
                best = abs(h - zz)
        if best is None:
            missed += 1
            continue
        n += 1
        worst = max(worst, best)
        total += best
    return worst * QZ, (total / n * QZ if n else 0.0), missed


def inside(xy, x, y):
    sign = 0
    n = len(xy)
    for i in range(n):
        (x1, y1), (x2, y2) = xy[i], xy[(i + 1) % n]
        c = (x2 - x1) * (y - y1) - (y2 - y1) * (x - x1)
        if c == 0:
            continue
        s = 1 if c > 0 else -1
        if sign == 0:
            sign = s
        elif s != sign:
            return False
    return True


def curve_tile(rc, epsilons, samples):
    """Per tile: the sizes of every stage and the height error of each decimation bound."""
    source, polys, links, drops = read_source(rc)
    out = {"rc": rc, "polys": len(polys), "tris": len(source.polys), "verts": len(source.verts)}
    raw = Path(gen_nav.TILES[rc]).read_bytes()
    out["detour"] = (len(raw), z(raw))
    for name, shared in (("per-poly floats", False), ("shared vertices", True)):
        b = float_blob(polys, shared)
        out[name] = (len(b), z(b))
    b = fixed_blob(source)
    out["quantised triangles"] = (len(b), z(b))
    _o, _l, b = coded_mesh(source)
    out["walk coded (lossless)"] = (len(b), z(b))
    for eps in epsilons:
        dec, mer = reduce(source, eps)
        for name, mesh, coder in (
            (f"decimated {eps}", dec, fixed_blob),
            (f"walk {eps}", dec, lambda m: coded_mesh(m)[2]),
            (f"merged {eps}", mer, lambda m: coded_mesh(m)[2]),
        ):
            b = coder(mesh)
            out[name] = (len(b), z(b))
        verts, rings, cls, _ = decode_mesh(coded_mesh(mer)[2])
        assert verts == [mer.verts[v] for v in coded_mesh(mer)[1]] and len(rings) == len(mer.polys)
        out[f"polys {eps}"] = (len(mer.polys), len(mer.verts), len(dec.polys), len(dec.verts))
        out[f"err {eps}"] = height_error(mer, source, samples)
        out[f"err tri {eps}"] = height_error(dec, source, samples)
        extras = encode_extras(attach(mer, source, polys, links, drops))
        out[f"seams and drops {eps}"] = (len(extras), z(extras))
    return out


def curve_worker(args):
    return curve_tile(*args)


def sample_pairs(source_graph, tiles, count, seed=7):
    """Pairs of ground points on distinct source polys, 80..1200 yd apart on the same map crop."""
    rng = random.Random(seed)
    keys = sorted(k for k, p in source_graph.polys.items() if not p["steep"] and not p["zs"][1] - p["zs"][0] > 3)
    pairs = []
    while len(pairs) < count * 4:
        a, b = rng.choice(keys), rng.choice(keys)
        pa, pb = source_graph.polys[a], source_graph.polys[b]
        ca = tuple(sum(q[k] for q in pa["pts"]) / len(pa["pts"]) for k in range(3))
        cb = tuple(sum(q[k] for q in pb["pts"]) / len(pb["pts"]) for k in range(3))
        if 80 <= math.dist(ca[:2], cb[:2]) <= 1200:
            pairs.append((ca, cb))
    return pairs


def quality(source_graph, mesh_graph, pairs, count):
    """Path lengths over the source and the mesh for the same pairs: [(source yd, mesh yd or None)]."""
    done = []
    for a, b in pairs:
        ref = source_graph.walk(a, b)
        if ref is None:
            continue
        got = mesh_graph.walk(a, b)
        done.append((ref.length, got.length if got else None))
        if len(done) >= count:
            break
    return done


def quality_worker(args):
    nav_mm, rcs, eps, merge, pairs, count = args
    gen_nav.MM = nav_mm
    gen_nav.configure(0)
    source_graph = nav_reference.Reference(0, rcs)
    tiles = [build_tile(rc, eps, merge)[0] for rc in rcs]
    return quality(source_graph, MeshGraph(tiles), pairs, count)


def summarize(done):
    ok = [m / r for r, m in done if m is not None and r > 1]
    miss = sum(1 for _r, m in done if m is None)
    if not ok:
        return "n/a"
    ok.sort()
    return f"mean {sum(ok) / len(ok):.4f} max {ok[-1]:.4f} p95 {ok[int(len(ok) * 0.95) - 1]:.4f} lost {miss} n {len(done)}"


def curve(args):
    gen_nav.configure(0, tuple(args.rows), tuple(args.cols))
    rcs = sorted(gen_nav.TILES)
    eps = [0.0, 0.1, 0.25, 0.5]
    t0 = time.time()
    with FORK.Pool(args.jobs) as pool:
        tiles = pool.map(curve_worker, [(rc, eps, args.samples) for rc in rcs])
    print(f"# {len(rcs)} tiles, {time.time() - t0:.0f}s")
    n = len(tiles)

    def avg(key, k):
        return sum(t[key][k] for t in tiles) / n

    print("| stage | raw B/tile | zlib B/tile |\n|---|---|---|")
    for key in tiles[0]:
        if key in ("rc", "polys", "tris", "verts") or key.startswith(("polys ", "err")):
            continue
        print(f"| {key} | {avg(key, 0):.0f} | {avg(key, 1):.0f} |")
    print("\n| eps | polys | verts | tris | tri verts | max err yd (tris) | max err yd (merged) | mean err (merged) |")
    for e in eps:
        p = [t[f"polys {e}"] for t in tiles]
        er = [t[f"err {e}"] for t in tiles]
        et = [t[f"err tri {e}"] for t in tiles]
        print(
            f"| {e} | {sum(x[0] for x in p) / n:.0f} | {sum(x[1] for x in p) / n:.0f} | {sum(x[2] for x in p) / n:.0f} "
            f"| {sum(x[3] for x in p) / n:.0f} | {max(x[0] for x in et):.3f} | {max(x[0] for x in er):.3f} "
            f"| {sum(x[1] for x in er) / n:.4f} (missed {sum(x[2] for x in er)}) |"
        )
    # path quality
    gen_nav.MM = os.environ["NAV_MM"]
    source_graph = nav_reference.Reference(0, rcs)
    pairs = sample_pairs(source_graph, rcs, args.pairs)
    chunks = [pairs[i::args.jobs] for i in range(args.jobs)]
    print("\n| eps (merged) | path length ratio mesh / source |\n|---|---|")
    for e in eps:
        with FORK.Pool(args.jobs) as pool:
            res = pool.map(quality_worker, [(os.environ["NAV_MM"], rcs, e, True, c, args.pairs // args.jobs + 1) for c in chunks])
        print(f"| {e} | {summarize([d for r in res for d in r])} |")


def bake(args):
    gen_nav.configure(args.map, tuple(args.rows) if args.rows else None, tuple(args.cols) if args.cols else None)
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    for rc in sorted(gen_nav.TILES):
        mesh, _ = build_tile(rc, args.eps)
        build_gates(mesh)
        blob = encode_tile(mesh, gate_rows(mesh))
        (out / f"{args.map:04d}_{rc[0]:02d}_{rc[1]:02d}.spm").write_bytes(blob)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("curve")
    c.add_argument("--rows", nargs=2, type=int, default=(52, 55))
    c.add_argument("--cols", nargs=2, type=int, default=(31, 35))
    c.add_argument("--pairs", type=int, default=50)
    c.add_argument("--samples", type=int, default=6000)
    c.add_argument("--jobs", type=int, default=6)
    b = sub.add_parser("bake")
    b.add_argument("out")
    b.add_argument("--map", type=int, default=0)
    b.add_argument("--eps", type=float, default=0.25)
    b.add_argument("--rows", nargs=2, type=int)
    b.add_argument("--cols", nargs=2, type=int)
    args = ap.parse_args()
    gen_nav.MM = os.environ.get("NAV_MM", gen_nav.MM)
    {"curve": curve, "bake": bake}[args.cmd](args)


if __name__ == "__main__":
    main()
