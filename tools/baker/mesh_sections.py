"""The blob of a walking-mesh tile (docs/nav-format.md): sections S0 to S3 from its stored layout (mesh_layout).

Coding 1 (the format's `coding` byte) is defined in this module: see encode_s1, RecordColumns and edge_bound.
"""

import math
import struct
import sys
import zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import mesh_in  # noqa: E402
import mesh_landing  # noqa: E402
import mesh_range  # noqa: E402
import surface_gen  # noqa: E402
from mesh_layout import (  # noqa: E402
    GATE,
    INCOMING,
    LEDGE,
    OPEN_STEP,
    RUN,
    centi,
    join_keys,
    joined_keys,
    ledge_key,
    nodes_of,
    outline_next,
    stored_adjacency,
    varint,
    zigzag,
)

MAGIC = b"SPM1"
VERSION = 10
GATE_DIRECTIONS = 64  # flags bit 6: S2 gate heads hold an optional midpoint direction
# the `coding` byte: plain varints, or the codings encode_s1, RecordColumns and edge_bound define
PLAIN, PREDICTED = 0, 1


def s1_plain(mesh, lay, reach):
    """S1 in coding 0: vertex deltas, high-water indices, the class bytes, the pieces, then the components."""
    out = bytearray()
    px = py = pz = 0
    for x, y, z in lay.verts:
        zigzag(out, x - px)
        zigzag(out, y - py)
        zigzag(out, z - pz)
        px, py, pz = x, y, z
    high = -1
    for tri in lay.tris:
        for v in tri:
            if v > high:
                high = v
                varint(out, 0)
            else:
                varint(out, high - v + 1)
    out += classes(mesh, lay)
    for p in lay.piece:
        varint(out, p)
    return out + components(reach)


def classes(mesh, lay):
    """One byte per stored triangle: its class."""
    return bytes(mesh.cls[t] for t in lay.old)


def components(reach):
    """A varint per stored triangle: its component, 0 on steep ground. S1's last field in coding 0."""
    out = bytearray()
    for c in reach.comp:
        varint(out, c)
    return out


class Rim:
    """The rim of the placed triangles as coding 1 tracks it: `left[v]` the start of the latest placed edge into v whose
    reverse is not placed, `right[u]` the end of the latest such edge out of u."""

    def __init__(self):
        self.placed, self.left, self.right = set(), {}, {}

    def place(self, tri):
        edges = [(tri[e], tri[(e + 1) % 3]) for e in range(3)]
        self.placed.update(edges)
        for u, v in edges:
            if (v, u) not in self.placed:
                self.left[v], self.right[u] = u, v

    def beside(self, a, b):
        """For a triangle placed across the placed edge (a, b): the rim vertex before a and the one after b, each None
        when that rim edge has since been closed."""
        x, y = self.left.get(a), self.right.get(b)
        return (None if x is None or (a, x) in self.placed else x), (None if y is None or (y, b) in self.placed else y)


def rounded(num, den):
    """num / den rounded half up, in integers: the position pass's one rounding (Lua: floor((2 num + den) / (2 den)),
    exact in doubles at these sizes)."""
    return (2 * num + den) // (2 * den)


def outline_loops(lay, adj):
    """The open edges (adj -1, a wall included) traced into loops: from each unused open edge in key order (3 t + e),
    each next edge the unused open edge of smallest key leaving the vertex reached, until the loop is back at its
    start or no edge leaves. Returns each loop's vertices in order, its start first and not repeated."""
    leaving = {}
    for t, tri in enumerate(lay.tris):
        for e in range(3):
            if adj[t][e] < 0:
                leaving.setdefault(tri[e], []).append(3 * t + e)
    used, loops = set(), []
    for t, tri in enumerate(lay.tris):
        for e in range(3):
            k = 3 * t + e
            if adj[t][e] >= 0 or k in used:
                continue
            used.add(k)
            start, loop, cur = tri[e], [tri[e]], tri[(e + 1) % 3]
            while cur != start:
                loop.append(cur)
                k = next((k for k in leaving.get(cur, ()) if k not in used), None)
                if k is None:
                    break
                used.add(k)
                cur = lay.tris[k // 3][(k % 3 + 1) % 3]
            loops.append(loop)
    return loops


def step_in_frame(dx, dy, sx, sy):
    """Step (sx, sy) in the frame of the step (dx, dy) before it, not zero: both mirrored and swapped so that
    0 <= dy <= dx, then (along, across) = (sx, sy less sx * dy / dx rounded). Exact, so a decoder inverts it."""
    if dx < 0:
        dx, sx = -dx, -sx
    if dy < 0:
        dy, sy = -dy, -sy
    if dy > dx:
        dx, dy, sx, sy = dy, dx, sy, sx
    return sx, sy - rounded(sx * dy, dx)


# encode_positions' kinds of position residual, each with its own value models
PLAIN_STEP, FRAME_STEP, MEAN_STEP = 0, 1, 2


def encode_positions(enc, lay, adj):
    """S1 coding 1's positions, onto the range coder enc: the vertices in an order the connectivity fixes, each against
    a prediction from vertices before it. First every outline loop (outline_loops) in turn: a vertex not yet placed is
    its step from the loop's previous vertex, in the frame of the loop's step before that (step_in_frame) once the loop
    has one that is not zero, else as plain x and y deltas from the loop's previous vertex (the previous placed vertex
    for a loop's first). Then every vertex left, in id order, against the rounded mean of its placed neighbours
    (vertices sharing a triangle), or the previous placed vertex with none. Heights follow in the same order, each
    against the rounded mean of the heights of its neighbours placed before it, or the previous height with none.

    Each residual is a coded value (mesh_range). A vertex's x, then y: x under a model per kind (plain, frame, mean)
    and slot of the previous vertex's x, y under a model per kind and slot of its x. A height under a model per slot
    of the previous height's residual and count of the neighbours it was predicted from (at most NEAR)."""
    verts, nv = lay.verts, len(lay.verts)
    near = [set() for _ in range(nv)]
    for tri in lay.tris:
        for v in tri:
            near[v].update(tri)
    for v in range(nv):
        near[v].discard(v)
    models = [[mesh_range.probs(mesh_range.MODEL) for _ in range(mesh_range.CAP + 1)] for _ in range(6)]
    placed, order = [False] * nv, []
    prev, sx = (0, 0), 0

    def place(v, kind, rx, ry):
        nonlocal prev, sx
        sx = enc.value(models[2 * kind][sx], rx)
        enc.value(models[2 * kind + 1][sx], ry)
        placed[v] = True
        order.append(v)
        prev = verts[v][:2]

    for loop in outline_loops(lay, adj):
        for i, v in enumerate(loop):
            if placed[v]:
                continue
            x, y = verts[v][:2]
            p1 = verts[loop[i - 1]] if i else prev
            if i >= 2 and verts[loop[i - 2]][:2] != p1[:2]:
                p2 = verts[loop[i - 2]]
                place(v, FRAME_STEP, *step_in_frame(p1[0] - p2[0], p1[1] - p2[1], x - p1[0], y - p1[1]))
            else:
                place(v, PLAIN_STEP, x - p1[0], y - p1[1])
    for v in range(nv):
        if not placed[v]:
            known = [verts[q] for q in near[v] if placed[q]]
            guess = (
                (rounded(sum(q[0] for q in known), len(known)), rounded(sum(q[1] for q in known), len(known)))
                if known
                else prev
            )
            place(v, MEAN_STEP, verts[v][0] - guess[0], verts[v][1] - guess[1])
    heights = [mesh_range.probs(mesh_range.MODEL) for _ in range((mesh_range.CAP + 1) * (mesh_range.NEAR + 1))]
    done, pz, sz = [False] * nv, 0, 0
    for v in order:
        known = [verts[q][2] for q in near[v] if done[q]]
        guess = rounded(sum(known), len(known)) if known else pz
        sz = enc.value(heights[sz * (mesh_range.NEAR + 1) + min(len(known), mesh_range.NEAR)], verts[v][2] - guess)
        done[v], pz = True, verts[v][2]


def first_use(out, value, count):
    """A value numbered in order of first use, count values seen so far: 0 when it is the next new one (count), else
    value + 1."""
    varint(out, 0 if value == count else value + 1)
    return max(count, value + 1)


def walk_pieces(lay):
    """S1 coding 1's pieces: a varint per walk (first_use), in stored order of its first triangle. A walk crosses only
    shared edges, which pieces join (mesh_in.pieces_of), so its triangles share a piece."""
    out, count = bytearray(), 0
    for t, via in enumerate(lay.entry):
        if via is None:
            count = first_use(out, lay.piece[t], count)
        elif lay.piece[via[0]] != lay.piece[t]:
            raise ValueError(f"stored triangle {t} leaves its walk's piece")
    return out


def region_components(mesh, lay, adj, reach):
    """S1 coding 1's components: steep triangles are 0 by their class; the rest fall into regions, the non-steep
    triangles joined by shared edges (adj), each within one component (mesh_units: a component unions them). A
    varint per region, in stored order of its first triangle: its component numbered by first use from 1 (first_use
    on component - 1)."""
    out, count, seen = bytearray(), 0, [False] * len(lay.old)
    flat = [mesh.cls[t] != mesh_in.STEEP for t in lay.old]
    for t in range(len(lay.old)):
        if (reach.comp[t] == 0) == flat[t]:
            raise ValueError(f"stored triangle {t}: component {reach.comp[t]} on class {mesh.cls[lay.old[t]]}")
        if not flat[t] or seen[t]:
            continue
        c = reach.comp[t]
        count = first_use(out, c - 1, count)
        seen[t], todo = True, [t]
        while todo:
            for u in adj[todo.pop()]:
                if u >= 0 and flat[u] and not seen[u]:
                    if reach.comp[u] != c:
                        raise ValueError(f"stored triangles {t} and {u}: one region, components {c}, {reach.comp[u]}")
                    seen[u] = True
                    todo.append(u)
    return out


START = 5  # a walk's first triangle, as the decision context of what follows it


def encode_walk(enc, lay):
    """S1 coding 1's connectivity, onto the range coder enc, in walk order: a decision for each edge the walk crosses,
    which a decoder replaying the walk cannot infer, and a walk's first triangle as three values, its high-water
    corners (as coding 0). A decision is 0 (open) or the third corner c of the triangle across, which has corners
    (b, a, c) across stored edge (a, b), stored rotated smallest first: 1 the next never-used vertex, 2 the rim vertex
    before a, 3 the rim vertex after b (Rim), else 4 and the value highwater - c. Its bits (open, new, before, after)
    are coded under a context of the edge's index, the decision that placed the edge's triangle and the previous
    decision (START at a walk's first)."""
    decide = mesh_range.probs(3 * (START + 1) * (START + 1) * 4)
    starts, old = mesh_range.probs(mesh_range.MODEL), mesh_range.probs(mesh_range.MODEL)
    made, high, rim, last = [START] * len(lay.tris), -1, Rim(), START
    for step, via in lay.steps:
        if via is None:
            for v in lay.tris[step]:
                enc.value(starts, 0 if v > high else high - v + 1)
                high = max(high, v)
            rim.place(lay.tris[step])
            last = START
            continue
        p, e = via
        q = ((e * (START + 1) + made[p]) * (START + 1) + last) * 4
        d = 0
        if step != OPEN_STEP:
            a, b = lay.tris[p][e], lay.tris[p][(e + 1) % 3]
            c = next(v for v in lay.tris[step] if v != a and v != b)
            left, right = rim.beside(a, b)
            d = 1 if c > high else 2 if c == left else 3 if c == right else 4
            high = max(high, c)
            rim.place(lay.tris[step])
            made[step] = d
        for k in range(min(d + 1, 4)):
            enc.bit(decide, q + k, 1 if d > k else 0)
        if d == 4:
            enc.value(old, high - c)
        last = d


def encode_s1(mesh, lay, reach):
    """S1 in coding 1: the walk (layout) replaces the corner indices, and the positions follow the outlines.

    The byte count of a range coded stream (mesh_range) as a varint, then the stream: the connectivity
    (encode_walk), then the positions (encode_positions). Then the class bytes (as coding 0), the pieces
    (walk_pieces) and the components (region_components).
    """
    enc = mesh_range.Encoder()
    adj = stored_adjacency(mesh, lay)
    encode_walk(enc, lay)
    encode_positions(enc, lay, adj)
    coded = enc.finish()
    out = bytearray()
    varint(out, len(coded))
    return out + coded + classes(mesh, lay) + walk_pieces(lay) + region_components(mesh, lay, adj, reach)


def check_joins(mesh, lay):
    """Refuses a tile whose joins are not exactly the seams of its stored mesh. The blob stores no joins: a decoder
    derives every seam (surface_gen.seam) between open edges off the tile's sides, folded ground walls excluded
    (docs/nav-format.md 4.3, Routing/MeshGeometry.lua joins), so the bake's joins must be that set."""
    adj, _ = mesh_in.adjacency(lay.tris)
    derived = sorted(
        (min(a, b), max(a, b))
        for j in surface_gen.find_joins(lay.verts, lay.tris, adj)
        for a, b in [(3 * j.a[0] + j.a[1], 3 * j.b[0] + j.b[1])]
    )
    stored = join_keys(mesh, lay)
    if stored != derived:
        odd = sorted(set(stored) ^ set(derived))
        raise ValueError(f"tile {mesh.rc}: {len(odd)} joins differ from the seams of the stored mesh, first {odd[:3]}")


def portal_rows(mesh, lay):
    """Every portal as (ledge key, landing key, flags), key = tri * 3 + edge in stored numbering, sorted: flags bit 0
    when it is two-way."""
    return sorted(
        (3 * t + e, 3 * u + f, 1 if g.both else 0)
        for g in mesh.portals
        for (t, e), (u, f) in [(lay.edge(*g.ledge), lay.edge(*g.landing))]
    )


# How far a portal's landing edge may lie from its ledge's ends, in lattice steps: the falls stage's radius
# (surface_falls.cpp: the body polygon's corner radius and half a step's rounding on both axes) rounded up
PORTAL_REACH = math.ceil((surface_gen.REACH + math.sqrt(2) / mesh_in.XY_STEPS) * mesh_in.XY_STEPS)
PORTAL_CELL = 64  # steps: the side of portal_landings' search cells, which change only its speed


def open_edges(mesh, lay):
    """The edges a portal may use, ascending key: no triangle across (open or a folded wall), off the tile's sides and
    not joined (mesh_portals: a portal's edges are open, not a tile border, not joined)."""
    adj, _ = mesh_in.adjacency(lay.tris)
    joined = {k for pair in join_keys(mesh, lay) for k in pair}
    return [
        3 * t + e
        for t, tri in enumerate(lay.tris)
        for e in range(3)
        if adj[t][e] < 0 and 3 * t + e not in joined and mesh_in.on_line(lay.verts, tri, e) is None
    ]


def portal_landings(lay, opens, ledges):
    """Per ledge, the open edges its landing may be, nearest first: each faces the ledge (each edge's ends on or beyond
    the other's line on its outward side, not both on it), every pair of ends one from each edge differs in height by
    at most STEP_UP, and both ledge ends lie within PORTAL_REACH of the edge's box. The producer's portal rule passes
    every one of these tests (mesh_portals), so a landing is among them. Order: the square of the distance between
    the two edges' midpoints (doubled, so integer), then the key. Routing/MeshGraph.lua lists them the same way."""
    V, T, R, rise = lay.verts, lay.tris, PORTAL_REACH, mesh_in.STEP_UP * mesh_in.Z_STEPS

    def ends(k):
        t, e = divmod(k, 3)
        return V[T[t][e]], V[T[t][(e + 1) % 3]]

    def cross(a, b, p):
        return (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0])

    def faces(a, b, c, d):
        s, u = (cross(a, b, c), cross(a, b, d)), (cross(c, d, a), cross(c, d, b))
        return max(s) <= 0 and max(u) <= 0 and min(s) < 0 and min(u) < 0

    # each open edge in every cell of PORTAL_CELL steps its box grown by PORTAL_REACH meets; a ledge looks in its first
    # end's cell, which every edge passing the box test reaches
    cells = {}
    for k in opens:
        c, d = ends(k)
        for cx in range((min(c[0], d[0]) - R) // PORTAL_CELL, (max(c[0], d[0]) + R) // PORTAL_CELL + 1):
            for cy in range((min(c[1], d[1]) - R) // PORTAL_CELL, (max(c[1], d[1]) + R) // PORTAL_CELL + 1):
                cells.setdefault((cx, cy), []).append(k)
    out = {}
    for ledge in ledges:
        a, b = ends(ledge)
        found = []
        for k in cells.get((a[0] // PORTAL_CELL, a[1] // PORTAL_CELL), ()):
            c, d = ends(k)
            if (
                k != ledge
                and all(min(c[i], d[i]) - R <= p[i] <= max(c[i], d[i]) + R for p in (a, b) for i in (0, 1))
                and all(abs(p[2] - q[2]) <= rise for p in (a, b) for q in (c, d))
                and faces(a, b, c, d)
            ):
                dx, dy = c[0] + d[0] - a[0] - b[0], c[1] + d[1] - a[1] - b[1]
                found.append((dx * dx + dy * dy, k))
        out[ledge] = [k for _, k in sorted(found)]
    return out


def encode_portals(mesh, lay):
    """The portals: a bit per open edge (open_edges, bit i of byte i // 8) set on each ledge, then each portal's
    landing as its place among the ledge's landings (portal_landings) in ledge order, then the flags a bit a portal.
    A tile without portals stores none of it."""
    rows = portal_rows(mesh, lay)
    if not rows:
        return bytearray()
    opens = open_edges(mesh, lay)
    place = {k: i for i, k in enumerate(opens)}
    bits = bytearray((len(opens) + 7) // 8)
    flags = bytearray((len(rows) + 7) // 8)
    ranks = bytearray()
    ledges = []
    for i, (a, _b, f) in enumerate(rows):
        if a not in place:
            raise ValueError(f"tile {mesh.rc}: portal ledge {a} is not an open edge")
        bits[place[a] >> 3] |= 1 << (place[a] & 7)
        flags[i >> 3] |= f << (i & 7)
        ledges.append(a)
    if len(set(ledges)) != len(ledges):
        raise ValueError(f"tile {mesh.rc}: two portals share a ledge")
    landings = portal_landings(lay, opens, ledges)
    for a, b, _f in rows:
        if b not in landings[a]:
            raise ValueError(f"tile {mesh.rc}: portal {a} -> {b} lands off its ledge's landings")
        varint(ranks, landings[a].index(b))
    return bits + ranks + flags


def gate_direction(mesh, gate):
    """The downhill direction at a steep gate midpoint, when its exact border edge identifies it."""
    if gate.cls != mesh_in.STEEP:
        return 0
    mid = gate.lo + gate.hi
    axis = int(gate.side >= 2)
    line = mesh_in.XY_BIAS + (gate.side % 2) * mesh_in.TILE_STEPS

    def on_seam(edge):
        t, e = edge
        tri = mesh.tris[t]
        return all(mesh.verts[tri[k]][axis] == line for k in (e, (e + 1) % 3))

    for i, (lo, hi, z0, z1) in enumerate(gate.spans):
        if 2 * lo < mid < 2 * hi:
            if any(2 * a <= mid <= 2 * b for j, (a, b, _, _) in enumerate(gate.spans) if i != j):
                return 0
            if on_seam(gate.edges[i]):
                return 1 if z0 > z1 else 2 if z0 < z1 else 3
            return 0

    # A shared midpoint has no unique edge. Certify it only on a continuous exact seam whose
    # spans all have the same grade sign, so either triangle gives the same crossing constraint.
    if not any(2 * hi == mid for _, hi, _, _ in gate.spans[:-1]):
        return 0
    previous_hi, previous_z = gate.lo, gate.z0
    signs = set()
    for (lo, hi, z0, z1), edge in zip(gate.spans, gate.edges, strict=True):
        if lo != previous_hi or z0 != previous_z or not on_seam(edge):
            return 0
        signs.add(1 if z0 > z1 else 2 if z0 < z1 else 3)
        previous_hi, previous_z = hi, z1
    return signs.pop() if len(signs) == 1 and previous_hi == gate.hi else 0


def gate_rows(mesh):
    """S2's gate rows and the header flag they need."""
    directions = [gate_direction(mesh, g) for g in mesh.gates]
    tagged = any(directions)
    out = bytearray()
    for g, direction in zip(mesh.gates, directions, strict=True):
        head = g.side | (g.floor << 4 | direction << 2 if tagged else g.floor << 2)
        for n in (head, g.lo, g.hi, g.z0, g.z1, len(g.peers)):
            varint(out, n)
        for index, lo, hi in g.peers:
            for n in (index, lo, hi):
                varint(out, n)
    return out, GATE_DIRECTIONS if tagged else 0


def link_rows(mesh, lay, records):
    """The records as link rows, in their order: a record joins the row before it when both land in the tile, share
    kind and its ledge edge is the outline edge after the row's last (outline_next)."""
    adj, joined = stored_adjacency(mesh, lay), joined_keys(mesh, lay)
    rows = []
    for r in records:
        if rows and r.here and rows[-1][-1].here and r.fall.kind == rows[-1][-1].fall.kind:
            last = lay.edge(rows[-1][-1].fall.start_tri, rows[-1][-1].fall.edge)
            if outline_next(lay, adj, joined, *last) == lay.edge(r.fall.start_tri, r.fall.edge):
                rows[-1].append(r)
                continue
        rows.append([r])
    return rows


def landing_derived(lay, r):
    """Does the runtime derive record r's landing (mesh_landing.derived), so S3 stores none."""
    t, e = lay.edge(r.fall.start_tri, r.fall.edge)
    ledge = [lay.verts[v][:2] for v in lay.tris[t]]
    land = [lay.verts[v][:2] for v in lay.tris[r.end]]
    return mesh_landing.derived(ledge, e, land, r.fall.landing)


# MeshTile.Near's cells: NEAR_CELLS by NEAR_CELLS of 125 steps over tile-local steps less XY_BIAS, clamped to the grid
NEAR_CELL = 125
NEAR_CELLS = mesh_in.TILE_STEPS // NEAR_CELL


def near_cell(v):
    return min(NEAR_CELLS - 1, max(0, math.floor((v - mesh_in.XY_BIAS) / NEAR_CELL)))


class Landings:
    """mesh_landing.landing_triangle over the triangles MeshTile.Near visits for a ledge edge, the runtime's own
    candidates: every triangle whose box shares a cell with the edge's box grown by the reach."""

    def __init__(self, lay):
        self.lay, self.cells, self.answers = lay, {}, {}
        z = mesh_in.Z_STEPS
        self.corners = [tuple((lay.verts[v][0], lay.verts[v][1], lay.verts[v][2] / z) for v in tri) for tri in lay.tris]
        for u, cs in enumerate(self.corners):
            xs, ys = [c[0] for c in cs], [c[1] for c in cs]
            for i in range(near_cell(min(xs)), near_cell(max(xs)) + 1):
                for j in range(near_cell(min(ys)), near_cell(max(ys)) + 1):
                    self.cells.setdefault((i, j), []).append(u)

    def derived(self, r):
        """Does the runtime derive record r's landing triangle, so S3 stores none."""
        t, e = self.lay.edge(r.fall.start_tri, r.fall.edge)
        ledge = self.corners[t]
        a, b = ledge[e], ledge[(e + 1) % 3]
        reach = math.sqrt(mesh_landing.REACH2)
        seen = set()
        for i in range(near_cell(min(a[0], b[0]) - reach), near_cell(max(a[0], b[0]) + reach) + 1):
            for j in range(near_cell(min(a[1], b[1]) - reach), near_cell(max(a[1], b[1]) + reach) + 1):
                seen.update(self.cells.get((i, j), ()))
        u, fragile = mesh_landing.landing_triangle(
            ledge, e, [(u, self.corners[u]) for u in sorted(seen)], r.fall.kind == mesh_in.STEP
        )
        return u == r.end and not fragile

    def of(self, r):
        """Whether the runtime derives record r's landing point (landing_derived) and its landing triangle (derived),
        both False for a record leaving the tile; each answer once per record, keyed by everything the two read."""
        if not r.here:
            return False, False
        f = r.fall
        key = (f.start_tri, f.edge, f.kind, r.end, tuple(f.landing))
        if key not in self.answers:
            self.answers[key] = (landing_derived(self.lay, r), self.derived(r))
        return self.answers[key]


def ledge_delta(mesh, r):
    """Record r's ledge less its edge's ledge point (mesh_in.ledge_point, which the runtime finds from the edge), in
    steps: (0, 0) for a ledge the record need not store."""
    f = r.fall
    corners = [mesh.verts[v] for v in mesh.tris[f.start_tri]]
    if not mesh_in.contains(f.ledge, *(c[:2] for c in corners)):
        raise ValueError(f"tile {mesh.rc}: a ledge at {f.ledge}, off its triangle {f.start_tri}")
    point = mesh_in.ledge_point(corners, f.edge)
    return f.ledge[0] - point[0], f.ledge[1] - point[1]


def landing_delta(r):
    """Record r's landing less its ledge, in steps."""
    f = r.fall
    ts = mesh_in.TILE_STEPS
    return f.landing[0] - f.ledge[0] - r.delta[0] * ts, f.landing[1] - f.ledge[1] - r.delta[1] * ts


S3_COLUMNS = (
    "keys",
    "counts",
    "flags",
    "first",
    "codes",
    "escapes",
    "far",
    "derived",
    "dx",
    "dy",
    "inc_tile",
    "inc_ref",
    "inc_land",
    "node_kind",
    "node_ref",
    "edge_ends",
    "edge_cost",
    "edge_flag",
    "arc_ends",
    "arc_flag",
)
# The S3 columns a route crossing the tile reads besides its records (Routing/MeshWalk.lua): incoming, nodes and edges.
GRAPH_COLUMNS = S3_COLUMNS[S3_COLUMNS.index("inc_tile") : S3_COLUMNS.index("edge_flag") + 1]
# A far copy's S3 (far_blob): the graph columns, then each ledge node's record: flags, ledge point, height and cost.
FAR_COLUMNS = (*GRAPH_COLUMNS, "ledge_flags", "ledge_at", "ledge_far")
FAR_COPY = 2  # flags bit 1: the blob is a far copy (far_blob)


def record_flags(r):
    """A link row's flags byte, from its first record r: a step, and the tile it lands in (drow and dcol + 1)."""
    return (r.fall.kind == mesh_in.STEP) | (r.delta[0] + 1) << 1 | (r.delta[1] + 1) << 3


def far_values(r):
    """Record r's height in quarter yards and cost in centi-seconds, which a record into another tile stores since
    the runtime cannot derive them without the other tile."""
    return round(max(r.fall.height, 0.0) * 4), centi(r.fall.cost)


RECORD_COLUMNS = S3_COLUMNS[: S3_COLUMNS.index("dy") + 1]
BYTE_COLUMNS = {"flags", "codes", "derived"}
SIGNED_COLUMNS = {"first", "escapes", "dx", "dy"}


class RecordColumns:
    """The record columns (keys to dy). Coding 0 stores each value in its column: a byte, a zigzag or a varint.
    Coding 1 range codes them (mesh_range) into `keys` in the order put, which is the decoder's order (link row by
    link row), each column under its own value models with the previous value's slot as the context; the other nine
    columns stay empty, and a tile without records stores no stream."""

    def __init__(self, col, coding):
        self.col, self.enc = col, mesh_range.Encoder() if coding == PREDICTED else None
        self.models = {k: [mesh_range.probs(mesh_range.MODEL) for _ in range(mesh_range.CAP + 1)] for k in col}
        self.ctx = dict.fromkeys(RECORD_COLUMNS, 0)
        self.used = False

    def put(self, k, v):
        self.used = True
        if self.enc:
            self.ctx[k] = self.enc.value(self.models[k][self.ctx[k]], v)
        elif k in BYTE_COLUMNS:
            self.col[k].append(v)
        elif k in SIGNED_COLUMNS:
            zigzag(self.col[k], v)
        else:
            varint(self.col[k], v)

    def finish(self):
        if self.enc and self.used:
            self.col["keys"] += self.enc.finish()


def node_place(gates, incoming, node):
    """Where node stands in local steps as a box (x0, x1, y0, y1): a gate its span on its side of the tile, an
    incoming its landing; None for a ledge node, whose ledge a full tile reads off S1, which the graph does not
    need (MeshTile.Graph)."""
    kind, ref = node
    if kind == GATE:
        g = gates[ref]
        line = mesh_in.XY_BIAS + (mesh_in.TILE_STEPS if g.side % 2 else 0)
        return (line, line, g.lo, g.hi) if g.side < 2 else (g.lo, g.hi, line, line)
    if kind == INCOMING:
        x, y = incoming[ref].landing
        return x, x, y, y
    return None


def edge_bound(a, b):
    """Coding 1's floor under an edge's cost between places a and b (node_place): the centi-seconds of running the
    straight line between their nearest points, floor(sqrt(D2) / XY_STEPS / RUN * 100) = floor(isqrt(400 * D2) / 21)
    for D2 the squared distance in steps, exact in integers. No walk between them is shorter, so the stored excess
    is small and almost never negative; it is zigzagged, so any cost codes. None when either place is unknown."""
    if a is None or b is None:
        return None
    assert mesh_in.XY_STEPS * RUN == 105, "sqrt(400 * D2) / 21 is sqrt(D2) * 100 / 105, 105 being XY_STEPS * RUN"
    dx = max(0, a[0] - b[1], b[0] - a[1])
    dy = max(0, a[2] - b[3], b[2] - a[3])
    return math.isqrt(400 * (dx * dx + dy * dy)) // 21


def edge_order(places, edges, coding):
    """The edges in stored order as (from, to, flag, stored cost, signed): by from node, and within a from node by
    `to` in coding 0, each cost plain. In coding 1 a from node's edges between placed nodes come first, by excess over
    edge_bound, then its edges with a ledge end by cost, ties by `to`; the first of each run stores its excess (signed,
    a zigzag) or cost, each later one its increment over the one before, never negative in that order."""
    if coding != PREDICTED:
        return [(a, b, flag, cs, False) for a, b, cs, flag in sorted(edges)]
    keyed = []
    for a, b, cs, flag in edges:
        bound = edge_bound(places[a], places[b])
        keyed.append((a, bound is None, cs if bound is None else cs - bound, b, flag))
    out, run, last = [], None, 0
    for a, plain, v, b, flag in sorted(keyed):
        head = run != (a, plain)
        out.append((a, b, flag, v if head else v - last, head and not plain))
        run, last = (a, plain), v
    return out


def graph_columns(col, gates, incoming, nodes, edges, swim, coding):
    """The incoming list, nodes, and edges in edge_order with from as a delta, into GRAPH_COLUMNS of col; then the swim
    edges (the graph costed by a swimmer, empty where no cost differs) the same way in the same columns, their from
    deltas starting again at node 0. S0 counts the edges; the swim edges are the rest of edge_flag."""
    for c in incoming:
        zigzag(col["inc_tile"], c.delta[0])
        zigzag(col["inc_tile"], c.delta[1])
        varint(col["inc_ref"], c.record)
        varint(col["inc_ref"], c.end)
        varint(col["inc_land"], c.landing[0])
        varint(col["inc_land"], c.landing[1])
    for kind, ref in nodes:
        col["node_kind"].append(kind)
        varint(col["node_ref"], ref)
    places = [node_place(gates, incoming, n) for n in nodes] if coding == PREDICTED else [None] * len(nodes)
    for group in (edges, swim):
        prev = 0
        for a, b, flag, v, signed in edge_order(places, group, coding):
            varint(col["edge_ends"], a - prev)
            varint(col["edge_ends"], b)
            (zigzag if signed else varint)(col["edge_cost"], v)
            col["edge_flag"].append(flag)
            prev = a


def columns(col, names):
    """Every column's byte length as a varint, then the columns, in the order of names."""
    out = bytearray()
    for k in names:
        varint(out, len(col[k]))
    for k in names:
        out += col[k]
    return out


def encode_s3(mesh, lay, records, incoming, nodes, edges, swim, reach, coding):
    """S3: the records as link rows (link_rows), the incoming list, nodes, edges in edge_order with from as a
    delta, then the reach arcs the same way, stored as the columns of S3_COLUMNS: every column's byte length
    as a varint, then the columns (docs/nav-format.md 4.4). Coding 1 range codes the record columns (RecordColumns)
    and bounds the edge costs (graph_columns)."""
    col = {k: bytearray() for k in S3_COLUMNS}
    rc = RecordColumns({k: col[k] for k in RECORD_COLUMNS}, coding)
    if lay.landings is None:
        lay.landings = Landings(lay)
    adj, prev, landings = stored_adjacency(mesh, lay), 0, lay.landings
    for row in link_rows(mesh, lay, records):
        head = row[0]
        if max(map(abs, head.delta)) > 1:
            raise ValueError(f"tile {mesh.rc}: a record lands {head.delta} tiles away")
        key = ledge_key(lay, head.fall)
        rc.put("keys", key - prev)
        prev = key
        rc.put("counts", len(row))
        rc.put("flags", record_flags(head))
        ends = []
        for r in row:
            point, end = landings.of(r)
            moved = ledge_delta(mesh, r)
            rc.put("derived", point | end << 1 | (moved != (0, 0)) << 2)
            if moved != (0, 0):
                rc.put("dx", moved[0])
                rc.put("dy", moved[1])
            if not point:
                dx, dy = landing_delta(r)
                rc.put("dx", dx)
                rc.put("dy", dy)
            if not r.here:
                for v in far_values(r):
                    rc.put("far", v)
            if not end:
                ends.append(r)
        if ends:
            rc.put("first", ends[0].end - key // 3)
        for a, b in zip(ends, ends[1:], strict=False):
            if b.end == a.end:
                rc.put("codes", 0)
            elif b.end in adj[a.end]:
                rc.put("codes", 1 + adj[a.end].index(b.end))
            else:
                rc.put("codes", 4)
                rc.put("escapes", b.end - a.end)
    rc.finish()
    graph_columns(col, mesh.gates, incoming, nodes, edges, swim, coding)
    prev = 0
    for a, b, flag in reach.arcs:
        varint(col["arc_ends"], a - prev)
        varint(col["arc_ends"], b)
        col["arc_flag"].append(flag)
        prev = a
    return columns(col, S3_COLUMNS)


def blob(mesh, lay, records, incoming, reach, edges, swim, coding=PREDICTED):
    """The tile's blob before compression: `edges` the gate graph, `swim` its swim edges (graph_columns)."""
    nodes = nodes_of(records, incoming, len(mesh.gates))
    s1 = encode_s1(mesh, lay, reach) if coding == PREDICTED else s1_plain(mesh, lay, reach)
    check_joins(mesh, lay)
    gates, flags = gate_rows(mesh)
    s2 = gates + encode_portals(mesh, lay)
    s3 = encode_s3(mesh, lay, records, incoming, nodes, edges, swim, reach, coding)
    counts = (len(lay.verts), len(lay.tris), len(set(lay.piece)), len(mesh.gates))
    graph = (len(records), len(incoming), len(nodes), len(edges), reach.ncomp, len(reach.arcs), len(mesh.portals))
    return assemble(mesh, coding, flags | bool(records), (*counts, *graph), s1, s2, s3)


def assemble(mesh, coding, flags, counts, s1, s2, s3):
    """The header, then S0 holding `counts`, then the sections."""
    s0 = bytearray()
    for n in counts:
        varint(s0, n)
    head = bytearray(MAGIC + bytes((VERSION, coding, flags)) + struct.pack("<i", mesh.z_base))
    for s in (s0, s1, s2, s3):
        varint(head, len(s))
    return bytes(head + s0 + s1 + s2 + s3)


def far_blob(mesh, records, incoming, nodes, edges, swim, coding=PREDICTED):
    """The tile's far copy before compression (docs/nav-format.md 4.6): what a route that only crosses the tile reads
    (Routing/MeshWalk.lua), the same graph as the blob's, so a route over far copies equals one over the full
    tiles. S0 counts only gates, the ledge records, incoming, nodes and edges; S1 is empty; S2 holds the gate rows;
    S3 the FAR_COLUMNS. A ledge node's record keeps its index (the node's ref), which other tiles' incoming lists
    name, and stores its ledge point, which a full tile derives from S1 and the record. It takes the full blob's
    coding, so their graph columns are the same bytes."""
    col = {k: bytearray() for k in FAR_COLUMNS}
    graph_columns(col, mesh.gates, incoming, nodes, edges, swim, coding)
    ledges = [records[i] for kind, i in nodes if kind == LEDGE]
    for r in ledges:
        col["ledge_flags"].append(record_flags(r))
        varint(col["ledge_at"], r.fall.ledge[0])
        varint(col["ledge_at"], r.fall.ledge[1])
        for v in far_values(r):
            varint(col["ledge_far"], v)
    counts = (0, 0, 0, len(mesh.gates), len(ledges), len(incoming), len(nodes), len(edges), 0, 0, 0)
    gates, flags = gate_rows(mesh)
    return assemble(mesh, coding, flags | FAR_COPY | bool(records), counts, b"", gates, columns(col, FAR_COLUMNS))


def compress(raw):
    return zlib.compress(raw, 9)
