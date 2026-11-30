"""The mesh crop fixture for the runtime specs: Detour tiles read by tools/baker/mesh_in.py, written in the frozen tile
format (docs/nav-format.md, coding 0) and packed by tools/pack_mesh.py, with reference walks to score the runtime on.

    NAV_MM=<extract>/trinity0/mmaps python3 tests/mesh_fixture.py geometry OUT   # S0-S2, falls and nodes, no edges
    luajit tools/baker/mesh_costs.lua OUT/lua 0 OUT/costs.txt KEY...             # gate graph costs (optional)
    python3 tests/mesh_fixture.py finish OUT                                     # S3 edges, OUT/lua/Mesh0*.lua
    NAV_MM=... python3 tests/mesh_fixture.py pairs OUT                           # OUT/pairs.tsv reference walks

The gate graph costs need the runtime's exact in-tile search, so they come from the baker's Lua pass between the two
writes. Without OUT/costs.txt the tiles keep no walking edges and a walk searches every tile.
"""

import argparse
import math
import pickle
import random
import struct
import sys
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
sys.path.insert(0, str(ROOT / "tools" / "baker"))
import gen_nav  # noqa: E402
import mesh_in  # noqa: E402
import nav_reference  # noqa: E402
import pack_mesh  # noqa: E402

MAP = 0
CROP = [(r, c) for r in range(52, 56) for c in range(31, 36)]
RUN = 7.0  # yd/s, gen_nav's running speed: S3 costs are centi-seconds at it


def varint(n):
    assert n >= 0
    out = bytearray()
    while True:
        b = n & 0x7F
        n >>= 7
        if n:
            out.append(b | 0x80)
        else:
            out.append(b)
            return bytes(out)


def zigzag(n):
    return varint(n * 2 if n >= 0 else -n * 2 - 1)


def meshes(out):
    """mesh_in's tiles for the crop with gates matched and landings resolved, cached in OUT (the read takes a while)."""
    cache = out / "meshes.pkl"
    if cache.exists():
        return pickle.loads(cache.read_bytes())
    gen_nav.configure(MAP)
    found = {rc: mesh_in.read_mesh(rc) for rc in CROP if rc in gen_nav.TILES}
    mesh_in.match_gates(found)
    mesh_in.resolve_landings(found)
    cache.write_bytes(pickle.dumps(found))
    return found


def side_of(rc, other):
    for side in range(4):
        if mesh_in.neighbour(rc, side) == other:
            return side
    return None


def geometry(mesh):
    """S1 and the triangle renumbering: vertices in order of first use, corners rotated smallest first."""
    new, order, tris, rot = {}, [], [], []
    for tri in mesh.tris:
        # start at the smallest numbered corner, then number the new ones in the stored order, so they ascend
        seen = [new[v] if v in new else math.inf for v in tri]
        r = seen.index(min(seen))
        rot.append(r)
        for v in tri[r:] + tri[:r]:
            if v not in new:
                new[v] = len(order)
                order.append(v)
        tris.append([new[v] for v in tri[r:] + tri[:r]])
    body = bytearray()
    px = py = pz = 0
    for v in order:
        x, y, z = mesh.verts[v]
        body += zigzag(x - px) + zigzag(y - py) + zigzag(z - pz)
        px, py, pz = x, y, z
    high = -1
    for tri in tris:
        for v in tri:
            if v > high:
                assert v == high + 1
                high = v
                body += varint(0)
            else:
                body += varint(high - v + 1)
    above = []
    for t in range(len(tris)):
        has = mesh.above[t] is not None
        body.append(mesh.cls[t] | min(mesh.layer[t], 15) << 2 | has << 6)
        if has:
            above.append(mesh.above[t])
    for t in range(len(tris)):
        body += varint(mesh.piece[t])
    for a in above:
        body += varint(max(a, 0))
    return bytes(body), rot, len(order)


def edge_of(rot, t, e):
    return (e - rot[t]) % 3


def falls_of(mesh, meshes_by_rc):
    """The resolved falls this tile writes: (record, landing in this tile). A landing two tiles off or on a diagonal
    neighbour has no end_side and is left out, as is one whose start or end resolved to no triangle."""
    out, dropped = [], 0
    for f in mesh.falls:
        side = None
        if f.start_tri >= 0 and f.end_tri >= 0 and f.end_tile is not None:
            side = 7 if f.end_tile == mesh.rc else side_of(mesh.rc, f.end_tile)
        if side is None:
            dropped += 1
            continue
        out.append((f, side))
    return out, dropped


def encode(mesh, geo, falls, edges):
    """The tile blob, uncompressed. `edges` are (from, to, centi-seconds, flag) on the S3 node numbering."""
    s1, rot, nv = geo
    s2 = bytearray()
    for g in mesh.gates:
        s2.append(g.side | g.floor << 2)
        s2 += varint(g.lo) + varint(g.hi) + varint(g.z0) + varint(g.z1) + varint(len(g.peers))
        for index, lo, hi in g.peers:
            s2 += varint(index) + varint(lo) + varint(hi)
    for j in mesh.joins:
        (ta, ea), (tb, eb) = j.a, j.b
        s2 += varint(ta) + bytes([edge_of(rot, ta, ea)]) + varint(tb) + bytes([edge_of(rot, tb, eb)])
    s3 = bytearray()
    landings = []
    for i, (f, side) in enumerate(falls):
        s3.append(f.kind | f.cls << 1)
        s3 += varint(f.start_tri) + bytes([side]) + varint(f.end_tri)
        s3 += varint(round(max(f.height, 0) * 4)) + varint(round(f.cost / RUN * 100))
        if side == 7:
            landings.append(i)
    nodes = [(0, g) for g in range(len(mesh.gates))] + [(1, i) for i in range(len(falls))] + [(2, i) for i in landings]
    for kind, ref in nodes:
        s3.append(kind)
        s3 += varint(ref)
    prev = 0
    for a, b, cs, flag in sorted(edges):
        s3 += varint(a - prev) + varint(b) + varint(cs) + bytes([flag])
        prev = a
    pieces = max(mesh.piece) + 1 if mesh.piece else 0
    s0 = b"".join(
        varint(n)
        for n in (nv, len(mesh.tris), pieces, len(mesh.joins), len(mesh.gates), len(falls), len(nodes), len(edges))
    )
    zb = mesh.z_base
    head = b"SPM1" + bytes([1, 0, 1 if falls else 0]) + struct.pack("<i", zb)
    head += b"".join(varint(len(s)) for s in (s0, s1, s2, s3))
    return head + s0 + s1 + bytes(s2) + bytes(s3), nodes


def fall_edges(falls, nodes):
    """Ledge to landing edges for falls that land in their own tile, flagged with the fall class and jump bit."""
    index = {n: i for i, n in enumerate(nodes)}
    out = []
    for i, (f, side) in enumerate(falls):
        if side == 7:
            out.append(
                (index[(1, i)], index[(2, i)], round(f.cost / RUN * 100), f.cls | (8 if f.kind == mesh_in.JUMP else 0))
            )
    return out


def write(out, edges_by_tile):
    found = meshes(out)
    blobs, stats = {}, {"dropped_falls": 0}
    raw = out / "blobs"
    raw.mkdir(exist_ok=True)
    for rc, mesh in sorted(found.items()):
        geo = geometry(mesh)
        falls, dropped = falls_of(mesh, found)
        stats["dropped_falls"] += dropped
        _, nodes = encode(mesh, geo, falls, [])
        edges = edges_by_tile.get(rc, []) + fall_edges(falls, nodes)
        blob, _ = encode(mesh, geo, falls, edges)
        packed = zlib.compress(blob, 9)
        blobs[(MAP, *rc)] = packed
        (raw / f"{MAP:04d}_{rc[0]:02d}_{rc[1]:02d}.spm").write_bytes(packed)
    lua = out / "lua"
    lua.mkdir(exist_ok=True)
    for name, text in pack_mesh.pack(blobs).items():
        (lua / name).write_text(text)
    print(stats, sum(len(b) for b in blobs.values()), "bytes zlib over", len(blobs), "tiles")


def read_edges(out):
    edges = {}
    path = out / "costs.txt"
    if not path.exists():
        return edges
    for line in path.read_text().splitlines():
        kind, *rest = line.split()
        if kind == "edge":
            key, a, b, cs = (int(v) for v in rest)
            edges.setdefault((key // 100, key % 100), []).append((a, b, cs, 0))
    return edges


def pairs(out, count=40, seed=1):
    """Reference walks between poly centroids 150 to 1800 yd apart, and two long ones near 1500 and 2400 yd, tagged
    with whether the walk crosses steep ground or follows a drop."""
    graph = nav_reference.load(MAP, CROP)
    rng = random.Random(seed)
    keys = sorted(k for k, p in graph.polys.items() if not p["steep"])

    def centroid(k):
        pts = graph.polys[k]["pts"]
        return tuple(sum(q[i] for q in pts) / len(pts) for i in range(3))

    def line(a, b, tag=""):
        walk = graph.walk(a, b)
        if not walk:
            return " ".join(f"{v:.3f}" for v in (*a, *b)) + " - 0 -" + tag
        steep = any(graph.polys[u]["steep"] for u in walk.polys)
        drop = any(w not in graph.adj.get(u, ()) for u, w in zip(walk.polys, walk.polys[1:], strict=False))
        tags = ",".join(t for t, on in (("steep", steep), ("drop", drop)) if on) or "-"
        return " ".join(f"{v:.3f}" for v in (*a, *b)) + f" {walk.length:.3f} {len(walk.polys)} {tags}{tag}"

    lines = []
    while len(lines) < count:
        a, b = centroid(rng.choice(keys)), centroid(rng.choice(keys))
        if 150 < math.dist(a[:2], b[:2]) < 1800:
            lines.append(line(a, b))
    for want in (1500, 2400):
        while True:
            a, b = centroid(rng.choice(keys)), centroid(rng.choice(keys))
            d = math.dist(a[:2], b[:2])
            if want - 50 < d < want + 50:
                walked = line(a, b, f",long{want}")
                if " - 0 " not in walked:
                    lines.append(walked)
                    break
    (out / "pairs.tsv").write_text("\n".join(lines) + "\n")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("stage", choices=("geometry", "finish", "pairs"))
    ap.add_argument("out")
    args = ap.parse_args()
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    if args.stage == "geometry":
        write(out, {})
    elif args.stage == "finish":
        write(out, read_edges(out))
    else:
        pairs(out)


if __name__ == "__main__":
    main()
