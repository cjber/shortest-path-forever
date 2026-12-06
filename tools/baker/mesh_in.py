"""The triangle mesh docs/nav-format.md describes, and what the baker and the runtime need of it beyond the
surface build (tools/baker/surface_gen.py, surface_build.cpp): adjacency, simplification, tile-border gates, the
encoder's join guard and the stored ends of falls."""

import heapq
import math
import sys
from bisect import bisect_left
from collections import Counter, defaultdict
from dataclasses import dataclass, field
from fractions import Fraction
from itertools import pairwise
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from grid import ORIGIN, TILE, TILE_STEPS  # noqa: E402,F401  (the tile grid, defined in grid.py)

XY_STEPS = 15  # lattice steps per yard (4 steps is 0.2667 yd, so corners on that grid are exact)
XY_BIAS = (
    16  # coordinates are stored this many steps past the tile's minimum corner: a border corner may sit a hair out
)
Z_STEPS = 2  # height steps per yard (0.5 yd); heights are exact multiples from the tile's own base
Z_BASE_STEPS = 256  # the tile's height base is stored in this many steps per yard
STEP_UP = 2.0  # yd, the player's step: two edges whose ends differ by no more than this are one walkable seam
BORDER_TOLERANCE = 1  # steps: a vertex this near a tile line is on it
SEAM_OVERLAP = 2  # steps: two border edges must overlap this much to count as stacked or to match as gate peers
FALL_SAFE = 14.57  # yd, Player::HandleFall ignores a fall below this
FALL_PERCENT = (0.018, 0.2426)  # damage as a share of maximum health: 0.018 * fall - 0.2426, from FALL_SAFE up

GROUND, STEEP, WATER, OCEAN = 0, 1, 2, 3
SIDES = ("-X", "+X", "-Y", "+Y")  # a tile's four borders; X is the world's north axis, Y its west axis
SAFE, DAMAGING, LETHAL = 0, 1, 2  # fall classes
WALK, FALL, STEP = 0, 1, 3  # edge kinds
# How far, in sixteenths of a lattice step, an outline chord may pass from the outline vertices it replaces. Inward
# (cutting walkable area away) 72 is 0.3 yd, under the body's RADIUS. Outward (adding area) 8 is half a step, the
# error the body polygon's corners are allowed (surface_gen.SIDES), so the outline never grows past rounding.
OUTLINE_IN, OUTLINE_OUT = 72, 8
OPEN, WALL = -1, -2  # adjacency with no neighbour: an open edge (a join or gate may link it), or folded ground's wall


def fall_fraction(fall):
    """The share of a full-health player's maximum health a fall of this many yards takes (0 below FALL_SAFE)."""
    return max(0.0, FALL_PERCENT[0] * fall - FALL_PERCENT[1]) if fall >= FALL_SAFE else 0.0


def fall_class(fall):
    """SAFE below FALL_SAFE, LETHAL once a full-health player loses all of it, DAMAGING between."""
    fraction = fall_fraction(fall)
    return SAFE if fraction == 0.0 else LETHAL if fraction >= 1.0 else DAMAGING


def tile_origin(rc):
    """World (X, Y) of a tile's minimum corner: rows count X and columns count Y down from ORIGIN tiles."""
    return (ORIGIN - rc[0]) * TILE, (ORIGIN - rc[1]) * TILE


def neighbour(rc, side):
    """The tile across a side: -X is the next row, +X the previous row; -Y the next column, +Y the previous."""
    return {0: (rc[0] + 1, rc[1]), 1: (rc[0] - 1, rc[1]), 2: (rc[0], rc[1] + 1), 3: (rc[0], rc[1] - 1)}[side]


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
    spans: list = field(default_factory=list)  # per edge (lo, hi, z at lo, z at hi), the heights match_gates reads
    peers: list = field(default_factory=list)  # (gate index in the neighbour tile, stretch lo, stretch hi)


@dataclass
class Join:
    """Two open triangle edges along one lattice line, running opposite ways (surface_gen.seam): walkable across."""

    a: tuple  # (triangle, edge)
    b: tuple
    ends: tuple  # ((x, y), (x, y)) of the overlap, in steps


@dataclass
class Fall:
    """A baked one-way edge from a ledge to a landing: a step within STEP_UP, a drop, or (with a patch that bakes
    them) a jump."""

    kind: int
    start: tuple  # world (X, Y, Z)
    end: tuple
    start_tri: int  # the ledge's triangle in this tile
    edge: int  # the ledge's edge of start_tri, an open edge of the tile's outline
    end_tile: tuple  # (row, col) holding the landing
    end_tri: int  # the landing's triangle in end_tile
    height: float  # yd fallen (negative for a step up)
    cost: float  # running yards, the walk plus the fall's time at the player's speed
    cls: int
    # (x, y) steps
    ledge: tuple  # in this tile, on start_tri, for the connection's start: where the body leaves the edge
    # (surface_falls), ledge_point of the edge on ground
    # in end_tile, on end_tri, for the connection's end: the triangle's lattice point nearest, in plan, the
    # triangle's point nearest the end in space
    landing: tuple


@dataclass
class Portal:
    """A step stored as two facing open edges of one tile (tools/baker/mesh_portals.py): every straight crossing from
    a point of the ledge's edge to a point of the landing's is walkable, and back as well when `both`."""

    ledge: tuple  # (triangle, edge)
    landing: tuple
    both: bool


@dataclass
class TileMesh:
    rc: tuple
    origin: tuple  # world (X, Y) of the minimum corner
    z_base: int  # height steps of 1/Z_BASE_STEPS yd: a vertex's height is z_base / 256 + z * 0.5
    verts: list  # (x, y, z): x, y in XY_STEPS per yd from the origin less XY_BIAS, z in Z_STEPS per yd from z_base
    tris: list  # (a, b, c) counter-clockwise in (x, y)
    cls: list  # per triangle: GROUND, STEEP, WATER or OCEAN
    poly: list  # per triangle: the raw face it came from
    piece: list  # per triangle: its connected piece of walkable surface within the tile
    adj: list  # per triangle: its three neighbours across shared edges, else OPEN or WALL (adjacency)
    joins: list
    gates: list
    falls: list
    stats: dict
    portals: list = field(default_factory=list)
    walled: dict = field(default_factory=dict)  # surface_falls.read: walled ledges, for mesh_prune.near_misses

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


def adjacency(tris):
    """Neighbours across shared directed edges: adj[t][e] is the triangle across edge e (v[e] to v[e+1]), OPEN or
    WALL. Edge a -> b links only when one triangle holds a -> b and one holds b -> a. A directed edge two or more
    triangles hold is folded ground: which holder meets the reverse is ambiguous, so every holder of it and of its
    reverse is a WALL, linked by neither adjacency nor a join (the decoder's rule, Routing/MeshGeometry.lua). Returns
    adj and the number of WALL edges."""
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


def simple_ring(verts, ring):
    """Whether a ring of vertices is a simple polygon in (x, y): distinct points, no side doubling back along the
    one before it, and no two other sides touching."""
    pts = [verts[u][:2] for u in ring]
    n = len(pts)
    if len(set(pts)) != n:
        return False
    for i in range(n):
        p, q, r = pts[i - 1], pts[i], pts[(i + 1) % n]
        if cross(p, q, r) == 0 and (q[0] - p[0]) * (r[0] - q[0]) + (q[1] - p[1]) * (r[1] - q[1]) < 0:
            return False
        for j in range(i + 2, n):
            if i == 0 and j == n - 1:
                continue
            if segments_meet(pts[i], pts[(i + 1) % n], pts[j], pts[(j + 1) % n]):
                return False
    return True


def segments_meet(p, q, a, b):
    """Whether closed segments p-q and a-b share a point."""
    d = [cross(a, b, p), cross(a, b, q), cross(p, q, a), cross(p, q, b)]
    if d[0] * d[1] < 0 and d[2] * d[3] < 0:
        return True
    return any(
        d[k] == 0 and min(s[0], t[0]) <= o[0] <= max(s[0], t[0]) and min(s[1], t[1]) <= o[1] <= max(s[1], t[1])
        for k, (o, s, t) in enumerate(((p, a, b), (q, a, b), (a, p, q), (b, p, q)))
    )


def simplify(verts, tris, cls, poly, bound, frozen, classify, twins=()):
    """Remove vertices while the surface stays within each triangle's vertical bound of the input surface.

    bound[t] is the most, in z steps (an int or Fraction), the height over triangle t may move; classify(points, p)
    is the class of a triangle of lattice points refilling a fan of polygon p. A vertex goes when its star is a closed
    fan of one class and one bound that winds once around it, whatever the sources of the faces under it (a floor's
    reader asks its class and height, never its source); the hole is refilled by ear clipping from
    each ring start, keeping the fill with the least error, and every refill triangle must classify as its fan.

    An outline vertex v, not in frozen, goes too where its star splits into open chains x0 -> ... -> xk, one per time
    the outline passes through v (more than one at a pinch), each of at least two triangles of one class and bound.
    Each chain is planned on its own: the chord a = xk -> b = x0 must be an edge no live triangle holds, and the ring
    a, x0 .. xk must be a simple polygon, so the refill covers exactly the chain's footprint less or plus the sliver
    a, v, b. v and every outline vertex removed before it between a and b (skipped) must lie within OUTLINE_IN of the
    chord on its right and OUTLINE_OUT on its left, so the outline as a whole stays within those of the welded one.
    An outline refill takes its chain's class: the chain is one class, and the sliver it gains is within OUTLINE_OUT
    of it. The refill's error check covers the chord where it crosses input edges.

    The error is exact and measured against the input triangles, not the current ones: the difference of two
    piecewise planar surfaces over one footprint peaks at a corner of their overlay, so it is taken at every input
    vertex inside a refill triangle and every crossing of a refill diagonal with an input edge. Vertices go in order
    of least error. Open edges stay one to a triangle and no refill diagonal repeats an edge a live triangle holds;
    frozen holds the vertices of gate and join edges, so borders, joins and pieces do not change but by twin pairs. A
    bound of 0 removes exactly the coplanar vertices.

    twins pairs the vertices at one point on the two sides of a join. A frozen vertex v with exactly one twin w goes
    with w: v's chord a -> b and w's chord twin(b) -> twin(a) are one stretch of the seam on its two sides, so the
    pair stays a join. What one side cuts the other gains, so both sides take OUTLINE_IN on either side of the chord.

    Returns (verts, tris, cls, poly, stats) with unused vertices dropped and the rest in their input order."""
    source = [tuple(verts[v] for v in tri) for tri in tris]
    skipped = {}  # open edge (a, b): the outline vertices removed between a and b, in order
    tris, cls, poly, bound = list(tris), list(cls), list(poly), list(bound)
    cover = [[t] for t in range(len(tris))]
    alive = [True] * len(tris)
    star, live = defaultdict(set), defaultdict(int)  # live: how many live triangles hold each directed edge
    for t, tri in enumerate(tris):
        for e, v in enumerate(tri):
            star[v].add(t)
            live[v, tri[(e + 1) % 3]] += 1
    version = defaultdict(int)
    twin = {}  # v: the vertex at v's point across a join, or None when v has more than one
    for p, q in twins:
        for x, y in ((p, q), (q, p)):
            twin[x] = y if twin.get(x, y) == y else None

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

    def open_fans(v):
        """v's star as open chains x0 -> ... -> xk, one per place v is on the outline (more than one where the outline
        pinches at v), each with its triangles: v's out-edge v -> x0 and in-edge xk -> v are open. A chain of one
        triangle, or of mixed class or bound, is left out; none when the star is not such chains."""
        ts = sorted(star[v])
        nxt, held = {}, {}
        for t in ts:
            k = tris[t].index(v)
            a = tris[t][(k + 1) % 3]
            if a in nxt:
                return []
            nxt[a], held[a] = tris[t][(k + 2) % 3], t
        ends = set(nxt.values())
        if len(ends) != len(nxt):
            return []
        chains = []
        for t in ts:
            k = tris[t].index(v)
            chain = [tris[t][(k + 1) % 3]]
            if chain[0] in ends:
                continue
            while chain[-1] in nxt:
                chain.append(nxt[chain[-1]])
            chains.append((sorted(held[u] for u in chain[:-1]), chain))
        if sum(len(c) - 1 for _, c in chains) != len(ts):
            return []  # a closed fan as well
        return [(c_ts, c) for c_ts, c in chains if len(c_ts) > 1 and len({(cls[t], bound[t]) for t in c_ts}) == 1]

    def near_chord(p, pa, pb, paired):
        """Whether p is within OUTLINE_IN right of segment pa -> pb or OUTLINE_OUT left of it, in sixteenth steps."""
        lx, ly = pb[0] - pa[0], pb[1] - pa[1]
        length2 = lx * lx + ly * ly
        along = (p[0] - pa[0]) * lx + (p[1] - pa[1]) * ly
        c = cross(pa, pb, p)
        e = OUTLINE_OUT if c > 0 and not paired else OUTLINE_IN
        if along <= 0 or along >= length2:
            q = pa if along <= 0 else pb
            return 256 * ((p[0] - q[0]) ** 2 + (p[1] - q[1]) ** 2) <= e * e
        return 256 * c * c <= e * e * length2

    def within_cut(a, v, b, paired):
        pa, pb = verts[a], verts[b]
        run = (*skipped.get((a, v), ()), v, *skipped.get((v, b), ()))
        return all(near_chord(verts[u], pa, pb, paired) for u in run)

    def error(tri, under, kept):
        """The refill triangle's exact error against the input triangles under it, and those triangles. kept holds
        the edges that keep their heights: the ring's sides, an outline removal's chord excepted."""
        pts = tuple(verts[u] for u in tri)
        under = [o for o in under if not apart(pts, source[o])]
        worst = Fraction(0)
        for p in {p for o in under for p in source[o]} - set(pts):
            if contains(p, *pts):
                n, d = plane_error(pts, p)
                worst = max(worst, Fraction(abs(n), d))
        for i in range(3):
            if (tri[i], tri[(i + 1) % 3]) in kept:
                continue
            u, w = pts[i], pts[(i + 1) % 3]
            for o in under:
                for k in range(3):
                    gap = crossing_error(u, w, source[o][k], source[o][(k + 1) % 3])
                    if gap is not None:
                        worst = max(worst, Fraction(abs(gap[0]), gap[1]))
        return worst, under

    def plan_ring(ts, ring, chord, best):
        """best, or the refill of ring over star triangles ts when it has less error; chord is the outline chord
        (a, b), a refill of an outline vertex, which takes the class of its star, or None."""
        limit, c = bound[ts[0]], cls[ts[0]]
        under = sorted({o for t in ts for o in cover[t]})
        sides = set(zip(ring, ring[1:] + ring[:1], strict=True))
        opened = {(a, b) for a, b in sides if not live[b, a]}
        for r in range(len(ring)):
            fill = ear_clip(verts, ring[r:] + ring[:r])
            if fill is None or (
                chord is None and any(classify([verts[u] for u in tri], poly[ts[0]]) != c for tri in fill)
            ):
                continue
            # each star triangle holds at most its one ring side open; a refill triangle holding two open edges
            # would lose a join between them, since joins pair edges of two triangles
            if any(sum((tri[e], tri[(e + 1) % 3]) in opened for e in range(3)) > 1 for tri in fill):
                continue
            # a diagonal another surface already holds, either way, would pair with it and link the two
            diagonals = {(tri[e], tri[(e + 1) % 3]) for tri in fill for e in range(3)} - sides
            if any(live[d] or live[d[1], d[0]] for d in diagonals):
                continue
            checked = [error(tri, under, sides - {chord}) for tri in fill]
            worst = max(e for e, _ in checked)
            if worst <= limit and (best is None or worst < best[0]):
                best = (worst, ts, fill, [o for _, o in checked], chord, None)
                if worst == 0:
                    break
        return best

    def plan_side(v, paired):
        """(error, star, fill, the input triangles under each, outline chord, None) for removing v, or None when it
        may not go. The chord is (a, b) for an outline vertex, else None."""
        found = fan(v)
        if found is not None:
            return plan_ring(*found, None, None)
        if v in frozen and not paired:
            return None
        best = None
        for ts, chain in open_fans(v):
            a, b = chain[-1], chain[0]
            if within_cut(a, v, b, paired) and not live[a, b] and not live[b, a] and simple_ring(verts, chain):
                best = plan_ring(ts, chain, (a, b), best)
        return best

    def plan(v):
        """plan_side's plan for v alone, or for v with its twin w, whose part (w, version, star, fill, unders,
        chord) is the plan's last item."""
        best = plan_side(v, False)
        w = twin.get(v)
        if best is not None or v not in frozen or w is None or twin.get(w) != v:
            return best
        mine = plan_side(v, True)
        if mine is None or mine[4] is None or twin.get(mine[4][0]) is None or twin.get(mine[4][1]) is None:
            return None
        theirs = plan_side(w, True)
        if theirs is None or theirs[4] != (twin[mine[4][1]], twin[mine[4][0]]):
            return None
        return (max(mine[0], theirs[0]), *mine[1:5], (w, version[w], *theirs[1:5]))

    heap = []  # (error, vertex, version, plan): a plan holds while the vertex's star is the version it was made at
    for v in sorted(star):
        found = plan(v)
        if found is not None:
            heap.append((found[0], v, 0, found))
    heapq.heapify(heap)
    removed, outline, paired, worst = 0, 0, 0, Fraction(0)

    def apply(v, ts, fill, unders, chord):
        nonlocal removed, outline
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
        if not star[v]:
            del star[v]  # else v stays on the outline where it pinches
        version[v] += 1  # a plan of v's twin made v go too
        removed += 1
        if chord is not None:
            outline += 1
            a, b = chord
            skipped[a, b] = [*skipped.pop((a, v), ()), v, *skipped.pop((v, b), ())]

    while heap:
        e, v, seen, (_e, ts, fill, unders, chord, pair) = heapq.heappop(heap)
        if seen != version[v] or (pair is not None and (pair[1] != version[pair[0]] or not star[pair[0]])):
            continue
        apply(v, ts, fill, unders, chord)
        touched = {u for tri in fill for u in tri}
        if pair is not None:
            apply(pair[0], *pair[2:])
            paired += 1
            touched |= {u for tri in pair[3] for u in tri}
        worst = max(worst, e)
        touched |= {u for u in (v, pair and pair[0]) if u is not None and star.get(u)}
        # a paired plan reads its twin's star too
        touched |= {twin[u] for u in touched if twin.get(u) is not None}
        for u in touched:
            version[u] += 1
        for u in sorted(touched):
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
        {"removed": removed, "outline_removed": outline, "paired": paired, "max_error": worst},
    )


def on_line(verts, tri, e):
    """The tile side an edge lies on, or None: both ends within BORDER_TOLERANCE of one border line."""
    a, b = verts[tri[e]], verts[tri[(e + 1) % 3]]
    for axis, side in ((0, 0), (1, 2)):
        for low, line in ((0, XY_BIAS), (1, XY_BIAS + TILE_STEPS)):
            if abs(a[axis] - line) <= BORDER_TOLERANCE and abs(b[axis] - line) <= BORDER_TOLERANCE:
                return side + low
    return None


def faces_out(side, a, b):
    """Does the edge a -> b of a counter-clockwise triangle, on tile side `side`, face out of the tile: its triangle on
    the tile's side of it, so a body crossing it leaves the tile. Within BORDER_TOLERANCE of the line an edge may face
    in: the inner rim of a sliver along the border, whose outer edge is the one on the seam. Crossing the rim enters
    the tile, so it meets nothing across the seam and is no gate's edge."""
    axis = 1 if side < 2 else 0  # the coordinate running along the border
    along = b[axis] - a[axis]
    return along < 0 if side in (0, 3) else along > 0


def edge_span(side, a, b):
    """A gate edge's span (lo, hi, z at lo, z at hi) from its two directed ends a, b: their border coordinate and
    height, low end first."""
    axis = 1 if side < 2 else 0  # the coordinate running along the border
    return (a[axis], b[axis], a[2], b[2]) if a[axis] <= b[axis] else (b[axis], a[axis], b[2], a[2])


def pieces_of(tris, adj, joins, steps=(), portals=()):
    """Connected pieces of surface within the tile: triangles joined by shared edges, by joins, by the tile's own
    steps and by its portals (a step or portal may be one way, so a piece holds what a walk may join and the search
    decides). The cost search walks within a piece, so a portal outside one would cost its walks as falls."""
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
    for a, b in steps:
        parent[root(a)] = root(b)
    for g in portals:
        parent[root(g.ledge[0])] = root(g.landing[0])
    names = {}
    return [names.setdefault(root(t), len(names)) for t in range(len(tris))]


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
    (floors). A run goes on only to an edge starting at its end's height within the player's step, the bound
    match_gates crosses the seam by: stacked edges too short to count under one another (SEAM_OVERLAP) are kept in
    gates of their own, since every edge of a gate is reached across the seam from each of its peers."""
    by_side = defaultdict(list)
    for t, tri in enumerate(tris):
        for e in range(3):
            # a WALL on the border is still a border edge: the decoder binds every unlinked border edge to its gate
            if adj[t][e] < 0 and (side := on_line(verts, tri, e)) is not None:
                a, b = verts[tri[e]], verts[tri[(e + 1) % 3]]
                span = edge_span(side, a, b)
                if span[1] - span[0] >= 1 and faces_out(side, a, b):
                    by_side[side].append((*span, t, e))
    gates = []
    for side in sorted(by_side):
        edges = sorted(by_side[side])
        runs = defaultdict(list)  # (floor, piece, class) -> its runs, each open to the next edge along
        for (lo, hi, z0, z1, t, e), floor in zip(edges, floors(edges, piece), strict=True):
            key = (floor, piece[t], cls[t])
            ends = [
                r for r in runs[key] if abs(lo - r.hi) <= BORDER_TOLERANCE + 1 and abs(z0 - r.z1) <= STEP_UP * Z_STEPS
            ]
            if ends:
                run = min(ends, key=lambda r: (abs(z0 - r.z1), r.lo))
                run.hi, run.z1 = hi, z1
                run.edges.append((t, e))
                run.spans.append((lo, hi, z0, z1))
            else:
                run = Gate(side, lo, hi, z0, z1, floor, piece[t], cls[t], [(t, e)], [(lo, hi, z0, z1)])
                runs[key].append(run)
                gates.append(run)
    gates.sort(key=lambda g: (g.side, g.floor, g.lo))
    # the decoder binds each row by this key (MeshTile.Bind), so two rows holding one key leave one of them unbound
    keys = Counter((g.side, g.floor, g.lo, g.hi, g.z0, g.z1) for g in gates)
    if twice := [k for k, n in keys.items() if n > 1]:
        raise ValueError(f"gates the decoder cannot tell apart, (side, floor, lo, hi, z0, z1): {twice[:10]}")
    return gates


def match_gates(meshes):
    """Fill every gate's peers: the gates across the border it meets, one per stretch along it where the two gates'
    edges overlap and their heights differ by at most a step, for at least SEAM_OVERLAP. A gate's run may climb many
    yards along the border, so the straight line from its z0 to its z1 is no height for it: the edges' own are."""
    for rc, mesh in meshes.items():
        for gate in mesh.gates:
            if not gate.spans:
                raise ValueError(f"tile {rc}: a gate with no edge spans (gates are matched as build_gates makes them)")
            other = meshes.get(neighbour(rc, gate.side))
            if other is None:
                continue
            # the tiles' height bases differ, so compare in yards
            base = Fraction(mesh.z_base - other.z_base, Z_BASE_STEPS)
            for index, peer in enumerate(other.gates):
                if peer.side == gate.side ^ 1:
                    for lo, hi in stretches(gate.spans, peer.spans, base):
                        gate.peers.append((index, lo, hi))


def stretches(mine, theirs, base):
    """The whole-step stretches, ascending and at least SEAM_OVERLAP long, where edge spans mine and theirs (lo, hi, z0,
    z1 in steps along the border and height steps) overlap and mine stand within STEP_UP of theirs, base yards added
    to mine. On each pair's overlap the height difference is linear, so where it holds is one interval, found exactly;
    intervals that touch join, and each end rounds inward to a whole step."""
    found = []
    for m in bridged(mine):
        for t in bridged(theirs):
            left, right = max(m[0], t[0]), min(m[1], t[1])
            if left >= right:
                continue
            d0, d1 = ((span_z(m, s) - span_z(t, s)) / Z_STEPS + base for s in (left, right))
            # d runs linearly from d0 to d1 across [left, right]: where |d| <= STEP_UP, as fractions of the overlap
            if d0 == d1:
                u0, u1 = (0, 1) if abs(d0) <= STEP_UP else (1, 0)
            else:
                ua, ub = ((bound - d0) / (d1 - d0) for bound in (Fraction(-STEP_UP), Fraction(STEP_UP)))
                u0, u1 = max(0, min(ua, ub)), min(1, max(ua, ub))
            if u0 <= u1:
                found.append((left + u0 * (right - left), left + u1 * (right - left)))
    out = []
    for a, b in sorted(found):
        if out and a <= out[-1][1]:
            out[-1][1] = max(out[-1][1], b)
        else:
            out.append([a, b])
    return [(math.ceil(a), math.floor(b)) for a, b in out if math.floor(b) - math.ceil(a) >= SEAM_OVERLAP]


def span_z(span, s):
    """The height steps of an edge span (lo, hi, z0, z1) at border step s, exactly."""
    lo, hi, z0, z1 = span
    return z0 + Fraction(s - lo, hi - lo) * (z1 - z0)


def bridged(spans):
    """A gate's spans with each gap between one edge's end and the next edge's start spanned from height to height:
    build_gates runs an edge on across such a gap (up to BORDER_TOLERANCE + 1 steps), so the gate covers it."""
    out = list(spans)
    for (_, hi, _, z1), (lo, _, z0, _) in pairwise(spans):
        if lo > hi:
            out.append((hi, lo, z1, z0))
    return out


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


def lattice_point(a, b, c, p):
    """The lattice point (steps) in the closed counter-clockwise triangle of plan corners a, b, c nearest p, ties to the
    smaller (x, y): where a fall's end is stored. Squares of growing radius around p are searched until no point as near
    can remain; the triangle's corners are lattice points, so the search ends. The answer is the same from any centre
    within half a step of p, so the runtime's own search (Routing/MeshGraph.lua) finds it too."""
    cx, cy = round(p[0]), round(p[1])
    best, r = None, 0
    # every point outside square r - 1 lies at least r - 0.5 from p, since p is within half a step of (cx, cy); one
    # exactly that far may tie the best and be the smaller (x, y), so the search goes on through equality
    while best is None or (r - 0.5) ** 2 <= best[0]:
        for i in range(cx - r, cx + r + 1):
            for j in (cy - r, cy + r) if abs(i - cx) < r else range(cy - r, cy + r + 1):
                if contains((i, j), a, b, c):
                    best = min(best or (math.inf,), ((i - p[0]) ** 2 + (j - p[1]) ** 2, i, j))
        r += 1
    return best[1], best[2]


def ledge_point(corners, e):
    """Where a step or fall leaving edge e of the triangle with these corners stores its ledge unless it stores another
    (docs/nav-format.md 4.4): the triangle's lattice point nearest the edge's midpoint, ties to the smaller (x, y).
    The runtime finds it from the edge alone."""
    a, b = corners[e], corners[(e + 1) % 3]
    return lattice_point(*(v[:2] for v in corners), (Fraction(a[0] + b[0], 2), Fraction(a[1] + b[1], 2)))


def end_point(corners, z_base, x, y, z):
    """Where a fall's end at tile-local (x, y) steps and z yd is stored on the triangle with these corners (as its
    tile stores them, z_base that tile's height base): the triangle's lattice point nearest, in plan, the triangle's
    point nearest the end in space, heights in plan steps so distance is isotropic, computed exactly."""
    base = Fraction(z_base, Z_BASE_STEPS)
    a, b, c = ((vx, vy, (base + Fraction(vz, Z_STEPS)) * XY_STEPS) for vx, vy, vz in corners)
    n = nearest_3d((Fraction(x), Fraction(y), Fraction(z) * XY_STEPS), a, b, c)
    return lattice_point(*(v[:2] for v in corners), n[:2])
