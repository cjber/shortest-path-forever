"""Encode walking-mesh tiles as the blobs docs/nav-format.md describes.

A tile is a mesh_in.TileMesh built from the client's raw triangles (mesh_raw.read_raw_mesh, NAV_RAW). Per tile the
encoder fixes the stored triangle order (a depth-first walk over shared edges), numbers vertices by first use, writes
the sections S0 to S3 and compresses the blob as one zlib block. The gate graph's walking costs come from the runtime's
own exact in-tile search (Routing/Mesh.lua, compiled as tools/baker/mesh_flood.cpp), so the corridor the router picks
and the walk it searches agree. An edge whose cost another path of stored edges already matches is left out, which
keeps every gate graph distance.

    NAV_RAW=<rawtri> python3 tools/baker/mesh_gen.py bake OUT --rows 52 55 --cols 31 35    # OUT/<map>_<row>_<col>.spm
    python3 tools/pack_mesh.py OUT --root OUT/lua

Coding 1 (the format's `coding` byte) is defined in this module: see encode_s1.
"""

import argparse
import math
import multiprocessing
import resource
import struct
import subprocess
import sys
import tempfile
import time
import zlib
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import mesh_in  # noqa: E402
import mesh_portals  # noqa: E402
import mesh_raw  # noqa: E402
import mesh_reach  # noqa: E402
import pack_mesh  # noqa: E402
import player  # noqa: E402
import surface_build  # noqa: E402
import surface_gen  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
MAGIC = b"SPM1"
VERSION = 7
PLAIN, PREDICTED = 0, 1  # the `coding` byte: plain varints, or the coding encode_s1 defines
RUN = player.RUN  # yd/s: S3 costs are centi-seconds of running at it
GATE, LEDGE, INCOMING = 0, 1, 3  # S3 node kinds
FALLS = 1  # S3 edge flag: the walk takes the tile's own falls
COST_MEMORY = 1536 << 20  # bytes of address space each program of a cost pass may take
COST_THREADS = 6  # searches each tile's cost program runs at once: its share of a machine other bakes share
FLOOD = Path(__file__).resolve().with_name("mesh_flood.cpp")  # the cost search


# ----------------------------------------------------------------------------------------------------------------
# Integers (format section 5)


def varint(out, value):
    if value < 0:
        raise ValueError(f"varint of a negative number: {value}")
    while value >= 0x80:
        out.append(value & 0x7F | 0x80)
        value >>= 7
    out.append(value)


def zigzag(out, value):
    varint(out, value * 2 if value >= 0 else -value * 2 - 1)


def read_varint(buf, pos):
    shift = value = 0
    while True:
        b = buf[pos]
        pos += 1
        value |= (b & 0x7F) << shift
        if b < 0x80:
            return value, pos
        shift += 7


def read_zigzag(buf, pos):
    v, pos = read_varint(buf, pos)
    return (v // 2 if v % 2 == 0 else -(v + 1) // 2), pos


def centi(yards):
    """Running yards as the format's centi-seconds."""
    return round(yards / RUN * 100)


# ----------------------------------------------------------------------------------------------------------------
# Stored order


@dataclass
class Layout:
    """A tile's stored order. `tris` are the stored triangles over stored vertex ids, rotated smallest first; `verts`
    the lattice vertices by stored id; `new[t]` the stored index of the mesh's triangle t and `rot[t]` the corner its
    stored rotation starts at, so the mesh's edge e of t is stored edge (e - rot[t]) % 3; `old` inverts new. `entry`
    holds per stored triangle the stored (triangle, edge) the walk crossed to reach it, None for a walk's first;
    `steps` the walk's decisions in order: a stored triangle placed, or OPEN_STEP for an edge it found no triangle
    across."""

    verts: list
    tris: list
    old: list
    new: list
    rot: list
    piece: list  # per stored triangle: its piece, numbered in order of first use
    entry: list
    steps: list

    def edge(self, t, e):
        """The stored (triangle, edge) of the mesh's edge e of triangle t."""
        return self.new[t], (e - self.rot[t]) % 3


OPEN_STEP = -1


def layout(mesh):
    """The stored order: a depth-first walk over the adjacency (mesh.adj). The walk keeps a stack of placed triangles'
    edges, pushed in stored edge order and taken last in, first out. An edge whose reverse a placed triangle already
    holds is passed over; otherwise the walk places the triangle the adjacency links across it or, with none (an open
    edge or a folded ground wall), records the edge as open. When the stack runs out the next walk starts at the
    unplaced triangle with the smallest (y, x) corner. Every decision but the start depends only on what is placed,
    so a decoder replays it (coding 1). A triangle's stored rotation starts at its oldest corner, and vertices are
    numbered by first use."""
    n = len(mesh.tris)
    starts = iter(sorted(range(n), key=lambda t: min((mesh.verts[v][1], mesh.verts[v][0]) for v in mesh.tris[t])))
    number, verts, tris, corners_of, old, entry, steps = {}, [], [], [], [], [], []
    new, rot = [-1] * n, [0] * n
    placed, stack = set(), []

    def place(t, via):
        tri = mesh.tris[t]
        # start at the oldest corner: new corners are numbered after every old one, so the rotation ascends from it
        r = min(range(3), key=lambda i: number.get(tri[i], math.inf))
        corners = tri[r:] + tri[:r]
        for v in corners:
            if v not in number:
                number[v] = len(verts)
                verts.append(mesh.verts[v])
        new[t], rot[t] = len(old), r
        old.append(t)
        tris.append(tuple(number[v] for v in corners))
        corners_of.append(corners)
        entry.append(via)
        steps.append(new[t])
        placed.update((corners[e], corners[(e + 1) % 3]) for e in range(3))
        stack.extend((new[t], e) for e in (2, 1, 0))

    while len(old) < n:
        if not stack:
            place(next(t for t in starts if new[t] < 0), None)
            continue
        p, e = stack.pop()
        a, b = corners_of[p][e], corners_of[p][(e + 1) % 3]
        if (b, a) in placed:
            continue
        across = mesh.adj[old[p]][(e + rot[old[p]]) % 3]
        if across >= 0:
            place(across, (p, e))
        else:
            steps.append(OPEN_STEP)
    names = {}
    piece = [names.setdefault(mesh.piece[t], len(names)) for t in old]
    return Layout(verts, tris, old, new, rot, piece, entry, steps)


# ----------------------------------------------------------------------------------------------------------------
# Sections


@dataclass
class Record:
    """A step or fall this tile writes: the mesh's Fall, its landing tile less this tile, and both triangles in stored
    numbering."""

    fall: object
    delta: tuple  # (drow, dcol)
    start: int
    end: int

    @property
    def here(self):
        return self.delta == (0, 0)


@dataclass
class Incoming:
    """A step or fall of another tile that lands in this one: the source tile less this tile, the record's index in
    the source's records, and its landing (stored triangle here, lattice point)."""

    delta: tuple
    record: int
    end: int
    landing: tuple


def fall_records(mesh, stored):
    """Every step and fall of the tile, in the mesh's order. stored(rc, t): the stored index of triangle t of tile rc,
    which must be encoded (a landing's tile always is). The encoder refuses a fall that is not safe: the corridor's
    falls edges take every in-tile fall under one policy (4.4). A link row stores a step or a fall, nothing else."""
    out = []
    for f in mesh.falls:
        if f.kind not in (mesh_in.STEP, mesh_in.FALL):
            raise ValueError(f"tile {mesh.rc}: a record of kind {f.kind} is neither a step nor a fall")
        if f.kind != mesh_in.STEP and f.cls != mesh_in.SAFE:
            raise ValueError(f"tile {mesh.rc}: a fall of {f.height} yd is not safe")
        delta = (f.end_tile[0] - mesh.rc[0], f.end_tile[1] - mesh.rc[1])
        out.append(Record(f, delta, stored(mesh.rc, f.start_tri), stored(f.end_tile, f.end_tri)))
    return out


def stored_adjacency(mesh, lay):
    """Per stored triangle, the stored triangle across each of its stored edges, -1 for none: the decoder's adjacency
    (Routing/MeshTile.lua across), where an open edge and a folded ground wall are alike."""
    return [
        [lay.new[u] if u >= 0 else -1 for u in (mesh.adj[t][(e + lay.rot[t]) % 3] for e in range(3))] for t in lay.old
    ]


def joined_keys(mesh, lay):
    """The stored keys (3 t + e) of every joined edge."""
    return {k for pair in join_keys(mesh, lay) for k in pair}


def outline_next(lay, adj, joined, t, e):
    """The outline edge after stored edge e of stored triangle t (4.4): turning about the edge's end v through the
    triangles that share an edge at v, the first edge leaving v with no triangle across it, as (triangle, edge). None
    when that edge is joined, or when the turn comes back to t. Routing/MeshGraph.lua follows the same turn."""
    v = lay.tris[t][(e + 1) % 3]
    w, k = t, (e + 1) % 3
    while True:
        n = adj[w][k]
        if n < 0:
            return None if 3 * w + k in joined else (w, k)
        w, k = n, lay.tris[n].index(v)
        if w == t:
            return None


def ledge_key(lay, f):
    """The stored key (3 t + e) of fall f's ledge edge."""
    t, e = lay.edge(f.start_tri, f.edge)
    return 3 * t + e


def seam_order(mesh, lay, keep):
    """The indices `keep` of mesh.falls in the order the blob stores them: as link rows (4.4), each a run of in-tile
    records of one kind on successive outline edges (outline_next) and each record into another tile a row of its own,
    sorted by the first edge's key, then kind, then landing tile and triangle. A run starts at an edge whose outline
    predecessor holds no record of its kind; the runs left are closed outlines, started at their smallest key."""
    adj, joined = stored_adjacency(mesh, lay), joined_keys(mesh, lay)
    here, rows = {}, []
    for i in keep:
        f = mesh.falls[i]
        k = (ledge_key(lay, f), f.kind)
        if f.end_tile != mesh.rc:
            rows.append(((*k, f.end_tile, f.end_tri), [i]))
        elif k in here:
            raise ValueError(f"tile {mesh.rc}: two in-tile records of kind {f.kind} leave edge key {k[0]}")
        else:
            here[k] = i

    def after(k):
        n = outline_next(lay, adj, joined, k[0] // 3, k[0] % 3)
        return n and (3 * n[0] + n[1], k[1])

    done = set()

    def run(k):
        first, out = k, []
        while k in here and k not in done:
            done.add(k)
            out.append(here[k])
            k = after(k)
        rows.append(((*first, mesh.rc, -1), out))

    followed = {after(k) for k in here}
    for k in sorted(here):
        if k not in followed:
            run(k)
    for k in sorted(here):
        if k not in done:
            run(k)
    rows.sort(key=lambda row: row[0])
    return [i for _, row in rows for i in row]


def kept_records(mesh, lay, records):
    """The records the blob stores, in its order (seam_order): every one but the steps a portal of the tile admits
    (mesh_portals.admitted). records: one per fall of the mesh, in its order (fall_records, or mesh.falls itself)."""
    drop = mesh_portals.admitted(mesh)
    return [records[i] for i in seam_order(mesh, lay, [i for i in range(len(records)) if i not in drop])]


def every_record(mesh, lay, records):
    """Every record, admitted steps too, in the order the blob stores them (seam_order). Records into another tile
    keep their order among themselves, so their ledge nodes are the kept records' (nodes_of)."""
    return [records[i] for i in seam_order(mesh, lay, range(len(records)))]


def incoming_of(rc, records):
    """The records of the tiles in `records` ({rc: [Record]}) that land in tile rc, by source tile then index."""
    return [
        Incoming((src[0] - rc[0], src[1] - rc[1]), i, r.end, r.fall.landing)
        for src in sorted(records)
        for i, r in enumerate(records[src])
        if (src[0] + r.delta[0], src[1] + r.delta[1]) == rc and not r.here
    ]


def nodes_of(records, incoming, ngates):
    """S3 nodes in the format's order: every gate, the ledge of every record that lands in another tile, and every
    incoming landing."""
    return (
        [(GATE, g) for g in range(ngates)]
        + [(LEDGE, i) for i, r in enumerate(records) if not r.here]
        + [(INCOMING, i) for i in range(len(incoming))]
    )


@dataclass
class Reach:
    """A tile's directed reachability (tools/baker/mesh_reach.py) as stored: `comp` per stored triangle (0 on steep
    ground, else its component from 1 in stored order) and `arcs` sorted (from, to, flag) over vertices 1..ncomp, the
    components, and ncomp + 1 + n, S3 node n."""

    comp: list
    ncomp: int
    arcs: list


def reach_of(mesh, lay, records, incoming):
    """The tile's Reach: every S3 node, the tile's own steps and falls as links, and its portals."""
    spec = []
    for kind, i in nodes_of(records, incoming, len(mesh.gates)):
        if kind == GATE:
            spec.append(("gate", mesh.gates[i].edges))
        elif kind == LEDGE:
            spec.append(("ledge", records[i].fall.start_tri, records[i].fall.ledge))
        else:
            spec.append(("landing", lay.old[incoming[i].end], incoming[i].landing))
    links = [
        (r.fall.start_tri, r.fall.ledge, r.fall.end_tri, r.fall.landing, r.fall.kind != mesh_in.STEP)
        for r in records
        if r.here
    ]
    comp, arcs = mesh_reach.reach(mesh.verts, mesh.tris, mesh.cls, mesh.adj, mesh.joins, links, mesh.portals, spec)
    names = {}
    for t in lay.old:
        if comp[t]:
            names.setdefault(comp[t], len(names) + 1)
    ncomp = len(names)

    def vertex(v):
        return names[v[1]] if v[0] == "c" else ncomp + 1 + v[1]

    return Reach([names.get(comp[t], 0) for t in lay.old], ncomp, sorted((vertex(a), vertex(b), f) for a, b, f in arcs))


def s1_plain(mesh, lay, reach):
    """S1 in coding 0: vertex deltas, high-water indices, the class bytes, the pieces, the components, then the
    terrain bits."""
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
    return out + components(reach) + terrain_bits(mesh, lay)


def classes(mesh, lay):
    """One byte per stored triangle: its class."""
    return bytes(mesh.cls[t] for t in lay.old)


def components(reach):
    """A varint per stored triangle: its component, 0 on steep ground. S1's, before the terrain bits, in either
    coding."""
    out = bytearray()
    for c in reach.comp:
        varint(out, c)
    return out


def terrain_bits(mesh, lay):
    """One bit per stored triangle, eight a byte from the lowest: set when it lies on the client's terrain height
    field. S1's last ceil(nt / 8) bytes, in either coding."""
    out = bytearray((len(lay.old) + 7) // 8)
    for k, t in enumerate(lay.old):
        if mesh.terrain[t]:
            out[k // 8] |= 1 << k % 8
    return bytes(out)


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


def encode_positions(lay, adj):
    """S1 coding 1's positions: the vertices in an order the connectivity fixes, each against a prediction from
    vertices before it. First every outline loop (outline_loops) in turn: a vertex not yet placed is its step from
    the loop's previous vertex, in the frame of the loop's step before that (step_in_frame) once the loop has one
    that is not zero, else as plain x and y deltas from the loop's previous vertex (the previous placed vertex for a
    loop's first). Then every vertex left, in id order, against the rounded mean of its placed neighbours (vertices
    sharing a triangle), or the previous placed vertex with none. Heights follow in the same order, each against the
    rounded mean of the heights of its neighbours placed before it, or the previous height with none. Every residual
    is a zigzag varint, x then y for a vertex: the byte length of the plain deltas, the plain deltas, the other x and
    y residuals in order, then the heights."""
    verts, nv = lay.verts, len(lay.verts)
    near = [set() for _ in range(nv)]
    for tri in lay.tris:
        for v in tri:
            near[v].update(tri)
    for v in range(nv):
        near[v].discard(v)
    placed, order, xy, plain = [False] * nv, [], bytearray(), bytearray()
    prev = (0, 0)

    def place(v, rx, ry, to=xy):
        nonlocal prev
        zigzag(to, rx)
        zigzag(to, ry)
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
                place(v, *step_in_frame(p1[0] - p2[0], p1[1] - p2[1], x - p1[0], y - p1[1]))
            else:
                place(v, x - p1[0], y - p1[1], plain)
    for v in range(nv):
        if not placed[v]:
            known = [verts[q] for q in near[v] if placed[q]]
            guess = (
                (rounded(sum(q[0] for q in known), len(known)), rounded(sum(q[1] for q in known), len(known)))
                if known
                else prev
            )
            place(v, verts[v][0] - guess[0], verts[v][1] - guess[1])
    z, done, pz = bytearray(), [False] * nv, 0
    for v in order:
        known = [verts[q][2] for q in near[v] if done[q]]
        zigzag(z, verts[v][2] - (rounded(sum(known), len(known)) if known else pz))
        done[v], pz = True, verts[v][2]
    head = bytearray()
    varint(head, len(plain))
    return head + plain + xy + z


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
    triangles joined by shared edges (adj), each within one component (mesh_reach: a component unions them). A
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


def encode_s1(mesh, lay, reach):
    """S1 in coding 1: the walk (layout) replaces the corner indices, and the positions follow the outlines.

    Connectivity, a decision a decoder replaying the walk cannot infer, in two streams: a byte for each edge the walk
    crosses, then varints, after the byte count as a varint. An edge gets 0 (open) or the third corner c of the
    triangle across it, which has corners (b, a, c) across stored edge (a, b), stored rotated smallest first: 1 the
    next never-used vertex, 2 the rim vertex before a, 3 the rim vertex after b (Rim), else 4 and the varint
    highwater - c. A walk's first triangle is three varints, its high-water corners (as coding 0). Then the positions
    (encode_positions), the class bytes (as coding 0), the pieces (walk_pieces), the components (region_components)
    and the terrain bits (as coding 0).
    """
    sym, more = bytearray(), bytearray()
    high = -1
    rim = Rim()
    for step in lay.steps:
        if step == OPEN_STEP:
            sym.append(0)
            continue
        tri = lay.tris[step]
        if lay.entry[step] is None:
            for v in tri:
                varint(more, 0 if v > high else high - v + 1)
                high = max(high, v)
            rim.place(tri)
            continue
        p, e = lay.entry[step]
        a, b = lay.tris[p][e], lay.tris[p][(e + 1) % 3]
        c = next(v for v in tri if v != a and v != b)
        if c > high:
            high = c
            sym.append(1)
        else:
            left, right = rim.beside(a, b)
            if c in (left, right):
                sym.append(2 if c == left else 3)
            else:
                sym.append(4)
                varint(more, high - c)
        rim.place(tri)
    out = bytearray()
    varint(out, len(sym))
    adj = stored_adjacency(mesh, lay)
    out += sym + more + encode_positions(lay, adj) + classes(mesh, lay)
    out += walk_pieces(lay) + region_components(mesh, lay, adj, reach)
    return out + terrain_bits(mesh, lay)


def join_keys(mesh, lay):
    """Every join as (key_a, key_b), key = tri * 3 + edge in stored numbering, key_a < key_b, sorted."""
    return sorted(
        (min(a, b), max(a, b))
        for j in mesh.joins
        for a, b in [(3 * t + e for t, e in (lay.edge(*j.a), lay.edge(*j.b)))]
    )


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


def encode_s2(mesh, lay):
    """S2: gate rows, then the portals (encode_portals). The joins are derived at decode (check_joins)."""
    out = bytearray()
    for g in mesh.gates:
        for n in (g.side | g.floor << 2, g.lo, g.hi, g.z0, g.z1, len(g.peers)):
            varint(out, n)
        for index, lo, hi in g.peers:
            for n in (index, lo, hi):
                varint(out, n)
    check_joins(mesh, lay)
    return out + encode_portals(mesh, lay)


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


def landing_delta(mesh, r):
    """Record r's landing less its ledge, in steps: the ledge is mesh_in.ledge_point of its edge, as the runtime finds
    it, so a ledge stored anywhere else is refused."""
    f = r.fall
    ledge = mesh_in.ledge_point([mesh.verts[v] for v in mesh.tris[f.start_tri]], f.edge)
    if ledge != tuple(f.ledge):
        raise ValueError(f"tile {mesh.rc}: a ledge at {f.ledge}, not its edge's ledge point {ledge}")
    ts = mesh_in.TILE_STEPS
    return f.landing[0] - ledge[0] - r.delta[0] * ts, f.landing[1] - ledge[1] - r.delta[1] * ts


S3_COLUMNS = (
    "keys",
    "counts",
    "flags",
    "first",
    "codes",
    "escapes",
    "far",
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


def encode_s3(mesh, lay, records, incoming, nodes, edges, reach):
    """S3 in coding 0: the records as link rows (link_rows), the incoming list, nodes, edges sorted by (from, to) with
    from as a delta, then the reach arcs the same way, stored as the columns of S3_COLUMNS: every column's byte length
    as a varint, then the columns (docs/nav-format.md 4.4)."""
    col = {k: bytearray() for k in S3_COLUMNS}
    adj, prev = stored_adjacency(mesh, lay), 0
    for row in link_rows(mesh, lay, records):
        head = row[0]
        if max(map(abs, head.delta)) > 1:
            raise ValueError(f"tile {mesh.rc}: a record lands {head.delta} tiles away")
        key = ledge_key(lay, head.fall)
        varint(col["keys"], key - prev)
        prev = key
        varint(col["counts"], len(row))
        col["flags"].append((head.fall.kind == mesh_in.STEP) | (head.delta[0] + 1) << 1 | (head.delta[1] + 1) << 3)
        zigzag(col["first"], head.end - key // 3)
        for r in row:
            dx, dy = landing_delta(mesh, r)
            zigzag(col["dx"], dx)
            zigzag(col["dy"], dy)
            if not r.here:
                varint(col["far"], round(max(r.fall.height, 0.0) * 4))
                varint(col["far"], centi(r.fall.cost))
        for a, b in zip(row, row[1:], strict=False):
            if b.end == a.end:
                col["codes"].append(0)
            elif b.end in adj[a.end]:
                col["codes"].append(1 + adj[a.end].index(b.end))
            else:
                col["codes"].append(4)
                zigzag(col["escapes"], b.end - a.end)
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
    prev = 0
    for a, b, cs, flag in sorted(edges):
        varint(col["edge_ends"], a - prev)
        varint(col["edge_ends"], b)
        varint(col["edge_cost"], cs)
        col["edge_flag"].append(flag)
        prev = a
    prev = 0
    for a, b, flag in reach.arcs:
        varint(col["arc_ends"], a - prev)
        varint(col["arc_ends"], b)
        col["arc_flag"].append(flag)
        prev = a
    out = bytearray()
    for k in S3_COLUMNS:
        varint(out, len(col[k]))
    for k in S3_COLUMNS:
        out += col[k]
    return out


def blob(mesh, lay, records, incoming, reach, edges, coding=PREDICTED):
    """The tile's blob before compression."""
    nodes = nodes_of(records, incoming, len(mesh.gates))
    s1 = encode_s1(mesh, lay, reach) if coding == PREDICTED else s1_plain(mesh, lay, reach)
    s2 = encode_s2(mesh, lay)
    s3 = encode_s3(mesh, lay, records, incoming, nodes, edges, reach)
    s0 = bytearray()
    counts = (len(lay.verts), len(lay.tris), len(set(lay.piece)), len(mesh.gates))
    graph = (len(records), len(incoming), len(nodes), len(edges), reach.ncomp, len(reach.arcs), len(mesh.portals))
    for n in (*counts, *graph):
        varint(s0, n)
    head = bytearray(MAGIC + bytes((VERSION, coding, 1 if records else 0)) + struct.pack("<i", mesh.z_base))
    for s in (s0, s1, s2, s3):
        varint(head, len(s))
    return bytes(head + s0 + s1 + s2 + s3)


def compress(raw):
    return zlib.compress(raw, 9)


# ----------------------------------------------------------------------------------------------------------------
# The gate graph (S3 edges)


def prune(n, edges, dist):
    """The edges no other path of kept edges matches: taken cheapest first, an edge is kept only when the kept graph's
    distance between its ends is still above its cost. dist holds the distances of the edges already kept and is
    updated in place, so every distance of those edges and `edges` together is kept and the corridor's A* finds the
    same costs."""
    kept = []
    for a, b, cs, flag in sorted(edges, key=lambda e: (e[2], e[0], e[1])):
        if dist[a, b] <= cs:
            continue
        kept.append((a, b, cs, flag))
        np.minimum(dist, dist[:, a, None] + cs + dist[None, b, :], out=dist)
    return kept


def unlinked(n):
    """The distances of no edges: 0 from a node to itself, else none."""
    dist = np.full((n, n), np.inf)
    np.fill_diagonal(dist, 0.0)
    return dist


def graph_edges(n, walks, falls):
    """S3 edges: the walking costs pruned against walking paths alone (a walk is open under every fall policy), then
    the costs with the tile's falls, each kept with the FALLS flag only where no path of the kept edges matches it, so
    the graph without FALLS edges keeps every walking distance and the whole graph every distance with falls."""
    dist = unlinked(n)
    kept = prune(n, [(a, b, cs, 0) for a, b, cs in walks], dist)
    return kept + prune(n, [(a, b, cs, FALLS) for a, b, cs in falls], dist)


def run_costs(meshes, layouts, records, incoming, reaches, map_id, work, jobs):
    """Every tile's costs between its S3 nodes over the tiles encoded without edges: tools/baker/mesh_flood.lua writes
    a tile as the runtime decodes it and tools/baker/mesh_flood.cpp searches it, one tile per pair and `jobs` at a
    time, each running COST_THREADS searches at once. Returns {rc: [(from, to, centi-seconds)]} twice: walking, and
    walking with the tile's falls."""
    blobs = {
        (map_id, *rc): compress(blob(m, layouts[rc], records[rc], incoming[rc], reaches[rc], []))
        for rc, m in meshes.items()
    }
    lua = work / "lua"
    pack_mesh.write(lua, blobs)
    flood = surface_build.binary(FLOOD)

    def limit():
        resource.setrlimit(resource.RLIMIT_AS, (COST_MEMORY, COST_MEMORY))

    def one(rc):
        name = f"{rc[0]:02d}_{rc[1]:02d}"
        tile, out = work / f"flood_{name}.txt", work / f"costs_{name}.txt"
        started = time.time()
        key = str(rc[0] * 100 + rc[1])
        export = ["luajit", "tools/baker/mesh_flood.lua", str(lua), str(map_id), key, str(tile)]
        subprocess.run(["nice", "-n", "10", *export], cwd=ROOT, check=True, preexec_fn=limit)
        subprocess.run(["nice", "-n", "10", flood, tile, out, str(COST_THREADS)], check=True, preexec_fn=limit)
        tile.unlink()
        print(f"costs {name} {time.time() - started:.0f} s", file=sys.stderr, flush=True)
        return out.read_text().splitlines()

    walks, falls, unbound = {rc: [] for rc in meshes}, {rc: [] for rc in meshes}, []
    with ThreadPoolExecutor(jobs) as pool:
        for rc, lines in zip(meshes, pool.map(one, meshes), strict=True):
            for line in lines:
                kind, _key, *rest = line.split()
                if kind == "unbound":
                    unbound.append((rc, int(rest[0])))
                else:
                    a, b, g = rest  # g in lattice steps, the double the search computes
                    cs = math.floor(float(g) / mesh_in.XY_STEPS / RUN * 100 + 0.5)
                    (walks if kind == "edge" else falls)[rc].append((int(a), int(b), cs))
    if unbound:
        raise ValueError(f"gate rows the decoder binds to no border edge: {unbound[:10]}")
    return walks, falls


# ----------------------------------------------------------------------------------------------------------------
# Baking


def read_tiles(map_id, tiles, jobs):
    with multiprocessing.Pool(jobs) as pool:
        found = dict(zip(tiles, pool.starmap(mesh_raw.read_raw_mesh, [(map_id, rc) for rc in tiles]), strict=True))
    mesh_in.match_gates(found)
    return found


@dataclass
class Encoded:
    """A tile as written: its stored order, fall records, incoming list, reachability, S3 nodes and edges, the walking
    and falls costs they were pruned from, and the blob before compression."""

    lay: Layout
    records: list
    incoming: list
    reach: Reach
    nodes: list
    walks: list
    falls: list
    edges: list
    raw: bytes


def encode(meshes, layouts, records, incoming, map_id, work, jobs=1):
    """{rc: Encoded} for every tile of `meshes`, given its stored order, every record (fall_records) and its incoming
    list, whose indices are into the sources' kept records. The reach and the cost search take every record, since
    the search does not cross portals; the blob stores the kept ones. Dropping only records within the tile leaves
    the S3 nodes as they were."""
    every = {rc: every_record(m, layouts[rc], records[rc]) for rc, m in meshes.items()}
    reaches = {rc: reach_of(m, layouts[rc], every[rc], incoming[rc]) for rc, m in meshes.items()}
    walks, falls = run_costs(meshes, layouts, every, incoming, reaches, map_id, work, jobs)
    out = {}
    for rc, m in meshes.items():
        lay, rec, inc, reach = layouts[rc], kept_records(m, layouts[rc], records[rc]), incoming[rc], reaches[rc]
        nodes = nodes_of(rec, inc, len(m.gates))
        edges = graph_edges(len(nodes), walks[rc], falls[rc])
        raw = blob(m, lay, rec, inc, reach, edges)
        out[rc] = Encoded(lay, rec, inc, reach, nodes, walks[rc], falls[rc], edges, raw)
    return out


def encode_all(meshes, map_id, work, jobs=1):
    """{rc: Encoded} for tiles that hold every landing of their steps and falls."""
    layouts = {rc: layout(m) for rc, m in meshes.items()}
    records = {rc: fall_records(m, lambda tile, t: layouts[tile].new[t]) for rc, m in meshes.items()}
    kept = {rc: kept_records(m, layouts[rc], records[rc]) for rc, m in meshes.items()}
    incoming = {rc: incoming_of(rc, kept) for rc in meshes}
    return encode(meshes, layouts, records, incoming, map_id, work, jobs)


def sizes(raw):
    """Zlib bytes of the blob through S1 (the mesh), then what S2 and S3 add (gates and portals, falls and graph)."""
    pos = 11
    lengths = []
    for _ in range(4):
        n, pos = read_varint(raw, pos)
        lengths.append(n)
    s0 = pos + lengths[0]
    ends = [s0 + lengths[1], s0 + lengths[1] + lengths[2], len(raw)]
    z = [len(compress(raw[:e])) for e in ends]
    return {"raw": len(raw), "mesh": z[0], "gates": z[1] - z[0], "graph": z[2] - z[1], "zlib": len(compress(raw))}


def raw_tiles(map_id, rows, cols):
    found = []
    for path in sorted((Path(mesh_raw.RAW) / str(map_id)).glob("*.rawtri")):
        r, c = map(int, path.stem.split("_"))
        if (rows is None or rows[0] <= r <= rows[1]) and (cols is None or cols[0] <= c <= cols[1]):
            found.append((r, c))
    return found


def bake(args):
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    tiles = raw_tiles(args.map, args.rows, args.cols)
    started = time.time()
    meshes = read_tiles(args.map, tiles, args.jobs)
    read_s = time.time() - started
    with tempfile.TemporaryDirectory(dir=out) as work:
        encoded = encode_all(meshes, args.map, Path(work), args.jobs)
    blobs = {}
    print("tile      verts   tris  gates falls  walks edges     raw    mesh   gates  graph   zlib")
    table = {}
    for rc, enc in sorted(encoded.items()):
        m, packed, size = meshes[rc], compress(enc.raw), sizes(enc.raw)
        walks, edges = len(enc.walks), len(enc.edges)
        table[rc] = size
        blobs[(args.map, *rc)] = packed
        (out / f"{args.map:04d}_{rc[0]:02d}_{rc[1]:02d}.spm").write_bytes(packed)
        print(
            f"{rc[0]:02d}_{rc[1]:02d} {len(m.verts):9d} {len(m.tris):6d} {len(m.gates):6d} {len(m.falls):5d} "
            f"{walks:6d} {edges:5d} {size['raw']:7d} {size['mesh']:7d} {size['gates']:7d} "
            f"{size['graph']:6d} {size['zlib']:6d}"
        )
    n = len(table)
    if n:
        mean = {k: sum(e[k] for e in table.values()) / n for k in ("raw", "mesh", "gates", "graph", "zlib")}
        print("mean      " + " ".join(f"{k} {v:,.0f}" for k, v in mean.items()))
    pack_mesh.write(out / "lua", blobs)
    print(f"{n} tiles, read {read_s:.0f} s, total {time.time() - started:.0f} s", file=sys.stderr)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="command", required=True)
    b = sub.add_parser("bake", help="encode tiles as OUT/<map>_<row>_<col>.spm and OUT/lua")
    b.add_argument("out")
    b.add_argument("--map", type=int, default=0)
    b.add_argument("--rows", type=int, nargs=2)
    b.add_argument("--cols", type=int, nargs=2)
    b.add_argument("--jobs", type=int, default=2)
    args = ap.parse_args()
    bake(args)


if __name__ == "__main__":
    main()
