"""The stored layout of a walking-mesh tile (docs/nav-format.md): the format's integers (section 5), the stored triangle
order, the step and fall records in seam order, and the reach components and arcs. mesh_sections writes a layout as
the blob's sections; mesh_gen bakes tiles."""

import math
import sys
from dataclasses import dataclass, field
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import mesh_in  # noqa: E402
import mesh_portals  # noqa: E402
import mesh_reach  # noqa: E402
import player  # noqa: E402

RUN = player.RUN  # yd/s: S3 costs are centi-seconds of running at it
GATE, LEDGE, INCOMING = 0, 1, 3  # S3 node kinds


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
    `steps` the walk's decisions in order, each (stored triangle placed or OPEN_STEP for an edge it found no triangle
    across, the stored (triangle, edge) it decided on or None for a walk's first)."""

    verts: list
    tris: list
    old: list
    new: list
    rot: list
    piece: list  # per stored triangle: its piece, numbered in order of first use
    entry: list
    steps: list
    # mesh_sections.Landings over this order, kept: an encode writes each tile's blob twice (the cost search's input,
    # then the stored one) and derives each landing once
    landings: object = field(default=None, compare=False, repr=False)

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
        steps.append((new[t], via))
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
            steps.append((OPEN_STEP, (p, e)))
    names = {}
    piece = [names.setdefault(mesh.piece[t], len(names)) for t in old]
    return Layout(verts, tris, old, new, rot, piece, entry, steps)


# ----------------------------------------------------------------------------------------------------------------
# Steps, falls and reach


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


def reach_of(mesh, lay, records, incoming, jobs=1):
    """The tile's Reach: every S3 node, the tile's own steps and falls as links, and its portals, its floods shared
    out among `jobs` processes (mesh_reach.reach)."""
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
    comp, arcs = mesh_reach.reach(
        mesh.verts, mesh.tris, mesh.cls, mesh.adj, mesh.joins, links, mesh.portals, spec, jobs
    )
    names = {}
    for t in lay.old:
        if comp[t]:
            names.setdefault(comp[t], len(names) + 1)
    ncomp = len(names)

    def vertex(v):
        return names[v[1]] if v[0] == "c" else ncomp + 1 + v[1]

    return Reach([names.get(comp[t], 0) for t in lay.old], ncomp, sorted((vertex(a), vertex(b), f) for a, b, f in arcs))


def join_keys(mesh, lay):
    """Every join as (key_a, key_b), key = tri * 3 + edge in stored numbering, key_a < key_b, sorted."""
    return sorted(
        (min(a, b), max(a, b))
        for j in mesh.joins
        for a, b in [(3 * t + e for t, e in (lay.edge(*j.a), lay.edge(*j.b)))]
    )
