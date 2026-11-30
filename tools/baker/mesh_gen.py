"""Encode walking-mesh tiles as the blobs docs/nav-format.md describes.

A tile is a mesh_in.TileMesh: read from the Detour tiles (mesh_in.read_mesh, NAV_MM) or built from the client's raw
triangles (mesh_raw.read_raw_mesh, NAV_RAW). Per tile the encoder fixes the stored triangle order (a depth-first walk
over shared edges), numbers vertices by first use, writes the sections S0 to S3 and compresses the blob as one zlib
block. The gate graph's walking costs come from the runtime's own exact in-tile search (tools/baker/mesh_costs.lua runs
Routing/Mesh.lua), so the corridor the router picks and the walk it searches agree. An edge whose cost another path of
stored edges already matches is left out, which keeps every gate graph distance.

    NAV_MM=<mmaps> python3 tools/baker/mesh_gen.py bake OUT --rows 52 55 --cols 31 35    # OUT/<map>_<row>_<col>.spm
    NAV_RAW=<rawtri> python3 tools/baker/mesh_gen.py bake OUT --raw --rows 52 55 --cols 31 35
    python3 tools/pack_mesh.py OUT OUT/lua

Coding 1 (the format's reserved `coding` byte) is defined in this module: see encode_s1 and encode_s3.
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
import gen_nav  # noqa: E402
import mesh_in  # noqa: E402
import mesh_raw  # noqa: E402
import pack_mesh  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
MAGIC = b"SPM1"
VERSION = 1
PLAIN, PREDICTED = 0, 1  # the `coding` byte: plain varints, or the coding this module defines (encode_s1, encode_s3)
THIS_TILE = 7  # a fall's end_side when it lands in its own tile
RUN = gen_nav.RUN  # yd/s: S3 costs are centi-seconds of running at it
GATE, LEDGE, LANDING = 0, 1, 2  # S3 node kinds
FLAG_STEEP, FLAG_JUMP = 4, 8  # S3 edge flag bits; bits 0-1 hold a fall's class
FORK = multiprocessing.get_context("fork")  # workers inherit the configured gen_nav globals
LUA_MEMORY = 1536 << 20  # bytes of address space a cost pass may take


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
    """The stored order: a depth-first walk over shared edges. The walk keeps a stack of placed triangles' edges, pushed
    in stored edge order and taken last in, first out. An edge whose reverse a placed triangle already holds is passed
    over; otherwise the walk places an unplaced triangle holding the reverse (the first in mesh order) or, with none,
    records the edge as open. When the stack runs out the next walk starts at the unplaced triangle with the smallest
    (y, x) corner. Every decision but the start depends only on what is placed, so a decoder replays it (coding 1).
    A triangle's stored rotation starts at its oldest corner, and vertices are numbered by first use."""
    n = len(mesh.tris)
    holders = {}
    for t, tri in enumerate(mesh.tris):
        for e in range(3):
            holders.setdefault((tri[e], tri[(e + 1) % 3]), []).append(t)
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
        across = holders.get((b, a))
        if across:
            place(across[0], (p, e))
        else:
            steps.append(OPEN_STEP)
    names = {}
    piece = [names.setdefault(mesh.piece[t], len(names)) for t in old]
    return Layout(verts, tris, old, new, rot, piece, entry, steps)


# ----------------------------------------------------------------------------------------------------------------
# Sections


@dataclass
class Record:
    """A fall this tile writes: the mesh's Fall with its end side and both triangles in stored numbering."""

    fall: object
    side: int
    start: int
    end: int


def side_of(rc, other):
    return next((side for side in range(4) if mesh_in.neighbour(rc, side) == other), None)


def fall_records(mesh, layouts):
    """The falls a tile stores: start and landing resolved to triangles, landing in this tile or across a side.
    A landing on a diagonal neighbour or farther has no end_side, so it is not written; nor is an unresolved end."""
    out = []
    for f in mesh.falls:
        if f.start_tri < 0 or f.end_tri < 0 or f.end_tile is None:
            continue
        side = THIS_TILE if f.end_tile == mesh.rc else side_of(mesh.rc, f.end_tile)
        if side is None:
            continue
        out.append(Record(f, side, layouts[mesh.rc].new[f.start_tri], layouts[f.end_tile].new[f.end_tri]))
    return out


def nodes_of(records, ngates):
    """S3 nodes in the format's order: every gate, every fall start ledge, every landing in this tile."""
    return (
        [(GATE, g) for g in range(ngates)]
        + [(LEDGE, i) for i in range(len(records))]
        + [(LANDING, i) for i, r in enumerate(records) if r.side == THIS_TILE]
    )


def fall_edges(records, nodes):
    """Ledge to landing edges for falls that land in their own tile: the fall's cost, class and jump bit."""
    index = {n: i for i, n in enumerate(nodes)}
    return [
        (
            index[LEDGE, i],
            index[LANDING, i],
            centi(r.fall.cost),
            r.fall.cls | (FLAG_JUMP if r.fall.kind == mesh_in.JUMP else 0),
        )
        for i, r in enumerate(records)
        if r.side == THIS_TILE
    ]


def s1_plain(mesh, lay):
    """S1 in coding 0: vertex deltas, high-water indices, the attribute byte, pieces, then the above heights."""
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
    out += attributes(mesh, lay)
    for p in lay.piece:
        varint(out, p)
    for t in lay.old:
        if mesh.above[t] is not None:
            varint(out, mesh.above[t])
    return out


def attributes(mesh, lay):
    """One byte per stored triangle: class, layer (capped at 15) and has_above."""
    return bytes(mesh.cls[t] | min(mesh.layer[t], 15) << 2 | (mesh.above[t] is not None) << 6 for t in lay.old)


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


def encode_s1(mesh, lay):
    """S1 in coding 1: the walk (layout) replaces the corner indices and predicts the positions.

    Connectivity, one varint per decision a decoder replaying the walk cannot infer: a walk's first triangle as three
    high-water corners (as coding 0); an edge then gets 0 (open) or the third corner c of the triangle across it,
    which has corners (b, a, c) across stored edge (a, b), stored rotated smallest first: 1 the next never-used
    vertex, 2 the rim vertex before a, 3 the rim vertex after b (Rim), k >= 4 vertex highwater - k + 4.
    Positions, in vertex order: a vertex first used across an edge is predicted as a + b - d (d the third corner of the
    triangle the walk came from), any other as the previous vertex. The residuals r follow as zigzag varints of
    r >> 2 for all x then all y, then one byte r & 3 per x then per y, then zigzag varints of r for all z. Then the
    attribute bytes (as coding 0), the pieces (a varint per triangle: 0 for the piece of the triangle the walk came
    from, else piece + 1) and the above heights (as coding 0).
    """
    conn = bytearray()
    basis = [None] * len(lay.verts)
    high = -1
    rim = Rim()
    for step in lay.steps:
        if step == OPEN_STEP:
            varint(conn, 0)
            continue
        tri = lay.tris[step]
        if lay.entry[step] is None:
            for v in tri:
                varint(conn, 0 if v > high else high - v + 1)
                high = max(high, v)
            rim.place(tri)
            continue
        p, e = lay.entry[step]
        a, b, d = lay.tris[p][e], lay.tris[p][(e + 1) % 3], lay.tris[p][(e + 2) % 3]
        c = next(v for v in tri if v != a and v != b)
        if c > high:
            high = c
            varint(conn, 1)
            basis[c] = (a, b, d)
        else:
            left, right = rim.beside(a, b)
            varint(conn, 2 if c == left else 3 if c == right else high - c + 4)
        rim.place(tri)
    residuals = []
    prev = (0, 0, 0)
    for v, xyz in enumerate(lay.verts):
        guess = prev
        if basis[v]:
            a, b, d = (lay.verts[i] for i in basis[v])
            guess = tuple(a[i] + b[i] - d[i] for i in range(3))
        residuals.append(tuple(xyz[i] - guess[i] for i in range(3)))
        prev = xyz
    out = conn
    for i in (0, 1):
        for r in residuals:
            zigzag(out, r[i] >> 2)
    out += bytes(r[i] & 3 for i in (0, 1) for r in residuals)
    for r in residuals:
        zigzag(out, r[2])
    out += attributes(mesh, lay)
    for t, via in enumerate(lay.entry):
        varint(out, 0 if via and lay.piece[via[0]] == lay.piece[t] else lay.piece[t] + 1)
    for t in lay.old:
        if mesh.above[t] is not None:
            varint(out, mesh.above[t])
    return out


def encode_s2(mesh, lay):
    out = bytearray()
    for g in mesh.gates:
        out.append(g.side | g.floor << 2)
        for n in (g.lo, g.hi, g.z0, g.z1, len(g.peers)):
            varint(out, n)
        for index, lo, hi in g.peers:
            for n in (index, lo, hi):
                varint(out, n)
    for j in mesh.joins:
        for t, e in (j.a, j.b):
            st, se = lay.edge(t, e)
            varint(out, st)
            out.append(se)
    return out


def encode_s3(records, nodes, edges):
    """S3 in coding 0: fall records, nodes, then edges sorted by (from, to) with from as a delta."""
    out = bytearray()
    for r in records:
        f = r.fall
        out.append((1 if f.kind == mesh_in.JUMP else 0) | f.cls << 1)
        varint(out, r.start)
        out.append(r.side)
        varint(out, r.end)
        varint(out, round(max(f.height, 0.0) * 4))
        varint(out, centi(f.cost))
    for kind, ref in nodes:
        out.append(kind)
        varint(out, ref)
    prev = 0
    for a, b, cs, flag in sorted(edges):
        varint(out, a - prev)
        varint(out, b)
        varint(out, cs)
        out.append(flag)
        prev = a
    return out


def blob(mesh, lay, records, edges, coding=PLAIN):
    """The tile's blob before compression."""
    nodes = nodes_of(records, len(mesh.gates))
    if len(lay.verts) >= 65535 or len(lay.tris) >= 65535:
        raise ValueError(f"tile {mesh.rc}: too large for the decoder's 16-bit indexes")
    if any(z < 0 or z >= 32768 for _x, _y, z in lay.verts):
        raise ValueError(f"tile {mesh.rc}: a height step is out of the decoder's range")
    s1 = encode_s1(mesh, lay) if coding == PREDICTED else s1_plain(mesh, lay)
    s2 = encode_s2(mesh, lay)
    s3 = encode_s3(records, nodes, edges)
    s0 = bytearray()
    counts = (len(lay.verts), len(lay.tris), len(set(lay.piece)), len(mesh.joins), len(mesh.gates))
    for n in (*counts, len(records), len(nodes), len(edges)):
        varint(s0, n)
    head = bytearray(MAGIC + bytes((VERSION, coding, 1 if records else 0)) + struct.pack("<i", mesh.z_base))
    for s in (s0, s1, s2, s3):
        varint(head, len(s))
    return bytes(head + s0 + s1 + s2 + s3)


def compress(raw):
    return zlib.compress(raw, 9)


# ----------------------------------------------------------------------------------------------------------------
# The gate graph (S3 edges)


def prune(n, edges):
    """The edges no other path of kept edges matches: taken cheapest first, an edge is kept only when the kept graph's
    distance between its ends is still above its cost. Every distance of the full graph is kept, so the corridor's
    A* finds the same costs."""
    dist = np.full((n, n), np.inf)
    np.fill_diagonal(dist, 0.0)
    kept = []
    for a, b, cs, flag in sorted(edges, key=lambda e: (e[2], e[0], e[1])):
        if dist[a, b] <= cs:
            continue
        kept.append((a, b, cs, flag))
        np.minimum(dist, dist[:, a, None] + cs + dist[None, b, :], out=dist)
    return kept


def graph_edges(walks, records, nodes):
    """S3 edges: the walking edges pruned against walking paths alone (a walk is open under every fall policy), and
    every fall that lands in its own tile."""
    return prune(len(nodes), [(a, b, cs, 0) for a, b, cs in walks]) + fall_edges(records, nodes)


def run_costs(meshes, layouts, records, map_id, work, jobs):
    """Every tile's walking costs between its S3 nodes, from tools/baker/mesh_costs.lua over the tiles encoded without
    edges, one luajit per tile and `jobs` at a time. Returns {rc: [(from, to, centi-seconds)]}."""
    blobs = {(map_id, *rc): compress(blob(m, layouts[rc], records[rc], [])) for rc, m in meshes.items()}
    lua = work / "lua"
    lua.mkdir(parents=True, exist_ok=True)
    for name, text in pack_mesh.pack(blobs).items():
        (lua / name).write_text(text)

    def one(rc):
        out = work / f"costs_{rc[0]:02d}_{rc[1]:02d}.txt"
        started = time.time()
        subprocess.run(
            ["nice", "-n", "10", "luajit", "tools/baker/mesh_costs.lua", str(lua), str(map_id), str(out)]
            + [str(rc[0] * 100 + rc[1])],
            cwd=ROOT,
            check=True,
            preexec_fn=lambda: resource.setrlimit(resource.RLIMIT_AS, (LUA_MEMORY, LUA_MEMORY)),
        )
        print(f"costs {rc[0]:02d}_{rc[1]:02d} {time.time() - started:.0f} s", file=sys.stderr, flush=True)
        return out.read_text().splitlines()

    walks, unbound = {rc: [] for rc in meshes}, []
    with ThreadPoolExecutor(jobs) as pool:
        for rc, lines in zip(meshes, pool.map(one, meshes), strict=True):
            for line in lines:
                kind, _key, *rest = line.split()
                if kind == "edge":
                    walks[rc].append(tuple(int(v) for v in rest))
                else:
                    unbound.append((rc, int(rest[0])))
    if unbound:
        raise ValueError(f"gate rows the decoder binds to no border edge: {unbound[:10]}")
    return walks


# ----------------------------------------------------------------------------------------------------------------
# Baking


def read_tile(rc, raw):
    return mesh_raw.read_raw_mesh(rc) if raw else mesh_in.read_mesh(rc)


def read_tiles(tiles, raw, jobs):
    with FORK.Pool(jobs) as pool:
        found = dict(zip(tiles, pool.starmap(read_tile, [(rc, raw) for rc in tiles]), strict=True))
    mesh_in.match_gates(found)
    mesh_in.resolve_landings(found)
    return found


@dataclass
class Encoded:
    """A tile as written: its stored order, fall records, S3 nodes and edges, the walking edges they were pruned from,
    and the blob before compression."""

    lay: Layout
    records: list
    nodes: list
    walks: list
    edges: list
    raw: bytes


def encode_all(meshes, map_id, work, jobs=1):
    """{rc: Encoded} for every tile: the stored order, the fall records, the gate graph and the blob."""
    layouts = {rc: layout(m) for rc, m in meshes.items()}
    records = {rc: fall_records(m, layouts) for rc, m in meshes.items()}
    walks = run_costs(meshes, layouts, records, map_id, work, jobs)
    out = {}
    for rc, m in meshes.items():
        lay, rec = layouts[rc], records[rc]
        nodes = nodes_of(rec, len(m.gates))
        edges = graph_edges(walks[rc], rec, nodes)
        out[rc] = Encoded(lay, rec, nodes, walks[rc], edges, blob(m, lay, rec, edges))
    return out


def sizes(raw):
    """Zlib bytes of the blob through S1 (the mesh), then what S2 and S3 add (gates and joins, falls and graph)."""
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
    if args.raw:
        gen_nav.MAP = args.map
        tiles = raw_tiles(args.map, args.rows, args.cols)
    else:
        gen_nav.configure(args.map, args.rows, args.cols)
        tiles = sorted(gen_nav.TILES)
    started = time.time()
    meshes = read_tiles(tiles, args.raw, args.jobs)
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
    lua = out / "lua"
    lua.mkdir(exist_ok=True)
    for name, text in pack_mesh.pack(blobs).items():
        (lua / name).write_text(text)
    print(f"{n} tiles, read {read_s:.0f} s, total {time.time() - started:.0f} s", file=sys.stderr)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="command", required=True)
    b = sub.add_parser("bake", help="encode tiles as OUT/<map>_<row>_<col>.spm and OUT/lua")
    b.add_argument("out")
    b.add_argument("--map", type=int, default=0)
    b.add_argument("--rows", type=int, nargs=2)
    b.add_argument("--cols", type=int, nargs=2)
    b.add_argument(
        "--raw", action="store_true", help="build tiles from NAV_RAW's raw triangles, not NAV_MM's Detour tiles"
    )
    b.add_argument("--jobs", type=int, default=2)
    args = ap.parse_args()
    bake(args)


if __name__ == "__main__":
    main()
