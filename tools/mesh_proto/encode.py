"""Measurement encoder for the triangle-mesh runtime prototype (Routing/Mesh.lua).

Reads raw navmesh tiles through gen_nav.read_tile and writes one zlib stream per tile: a shared-vertex triangle mesh
quantised to 1/32 yd in x and y and 1/16 yd in z, triangle adjacency, border edges, extra links and drops.

    NAV_MM=<extract>/trinity0/mmaps python3 tools/mesh_proto/encode.py OUT_DIR [MAP ROW_LO ROW_HI COL_LO COL_HI]

Output: OUT_DIR/<map>_<row>_<col>.mesh and OUT_DIR/index.txt (one line per tile: row col raw bytes, zlib bytes,
vertices, triangles, base64 block bytes); .b64 files hold the 16 KiB blocks, one per line.
"""

import base64
import math
import os
import struct
import sys
import zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "baker"))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import gen_nav  # noqa: E402
from baker.geometry import poly_distance  # noqa: E402

QXY, QZ = 32, 16
BIAS_XY, BIAS_Z = 512, 1024 * 16  # local x/y bias (16 yd), z bias (1024 yd)
T = gen_nav.T
BLOCK = 16384


def origin(rc):
    return (31 - rc[0]) * T, (31 - rc[1]) * T


def quant(rc, p):
    ox, oy = origin(rc)
    return (
        round((p[0] - ox) * QXY) + BIAS_XY,
        round((p[1] - oy) * QXY) + BIAS_XY,
        round(p[2] * QZ) + BIAS_Z,
    )


def u16(values, delta):
    """Two byte planes of 16-bit values, delta coded modulo 65536 when asked."""
    out, prev = [], 0
    for v in values:
        d = (v - prev) & 0xFFFF if delta else v & 0xFFFF
        out.append(d)
        prev = v
    return bytes(d & 255 for d in out) + bytes(d >> 8 for d in out)


def prepare(rc):
    """One tile's mesh, as the state finish() writes out once every tile's triangles can resolve its drops."""
    polys, links, edges, drops = gen_nav.read_tile(rc)
    keys = sorted({quant(rc, p) for _, pts, _, _ in polys for p in pts})
    vid = {k: i for i, k in enumerate(keys)}
    tris, steep, owner = [], [], {}
    tri_of_poly = {}
    for i, pts, _water, st in polys:
        ids = [vid[quant(rc, p)] for p in pts]
        first = len(tris)
        for k in range(1, len(ids) - 1):
            a, b, c = ids[0], ids[k], ids[k + 1]
            if len({a, b, c}) < 3:
                continue
            tris.append((a, b, c))
            steep.append(1 if st else 0)
        tri_of_poly[i] = range(first, len(tris))
        for t in tri_of_poly[i]:
            owner[t] = i
    # undirected shared-vertex edges give the adjacency; a poly's own fan diagonals are among them
    seen, nbr = {}, [[0, 0, 0] for _ in tris]
    for t, tri in enumerate(tris):
        for k in range(3):
            a, b = tri[k], tri[(k + 1) % 3]
            key = (min(a, b), max(a, b))
            if key in seen and seen[key][0] != t:
                u, ku = seen[key]
                nbr[t][k], nbr[u][ku] = u + 1, t + 1
            else:
                seen[key] = (t, k)
    # links the vertex match missed (subtile seams) keep their own portal
    extra = []
    for i, j, p1, p2 in links:
        if i not in tri_of_poly or j not in tri_of_poly:
            continue
        q1, q2 = quant(rc, (*p1, 0))[:2], quant(rc, (*p2, 0))[:2]
        mid = ((q1[0] + q2[0]) / 2, (q1[1] + q2[1]) / 2)

        def edge_tri(poly):
            best = None
            for t in tri_of_poly[poly]:
                for k in range(3):
                    a, b = keys[tris[t][k]], keys[tris[t][(k + 1) % 3]]
                    d = seg_dist(mid, a[:2], b[:2])
                    if best is None or d < best[0]:
                        best = (d, t, k)
            return best

        ei, ej = edge_tri(i), edge_tri(j)
        if ei is None or ej is None or ei[0] > 0.6 or ej[0] > 0.6:
            continue
        if nbr[ei[1]][ei[2]] == ej[1] + 1:
            continue
        extra.append((ei[1], ej[1], q1, q2))
    border = []
    for (axis, at), i, lo, hi, z in edges:
        if i not in tri_of_poly:
            continue
        mid = ((lo + hi) / 2, at) if axis == "y" else (at, (lo + hi) / 2)
        q = quant(rc, (*mid, 0))[:2]
        best = None
        for t in tri_of_poly[i]:
            for k in range(3):
                a, b = keys[tris[t][k]], keys[tris[t][(k + 1) % 3]]
                d = seg_dist(q, a[:2], b[:2])
                if best is None or d < best[0]:
                    best = (d, t, k)
        # at is rounded to 0.1 yd by read_tile, so the midpoint can sit 0.05 yd off the edge
        if best and best[0] < 0.1 * QXY:
            border.append((best[1], best[2]))
    return {
        "rc": rc,
        "keys": keys,
        "tris": tris,
        "nbr": nbr,
        "steep": steep,
        "extra": extra,
        "border": border,
        "drops": drops,
        "corners": [[tuple(p) for p in (map(lambda i: keys[i], t))] for t in tris],
    }


def finish(state, resolved):
    """The tile's bytes: resolved holds each drop as (start triangle, end tile, end triangle, start xyz, end xyz)."""
    rc, keys, tris, nbr = state["rc"], state["keys"], state["tris"], state["nbr"]
    steep, extra, border = state["steep"], state["extra"], state["border"]
    nv, nt = len(keys), len(tris)
    body = [
        struct.pack("<6I", nv, nt, len(extra), len(border), len(resolved), 0),
        u16([k[0] for k in keys], True),
        u16([k[1] for k in keys], True),
        u16([k[2] for k in keys], True),
        u16([tris[t][0] for t in range(nt)], True),
        u16([tris[t][1] for t in range(nt)], False),
        u16([tris[t][2] for t in range(nt)], False),
        u16([nbr[t][0] - (t + 1) if nbr[t][0] else -(t + 1) for t in range(nt)], False),
        u16([nbr[t][1] - (t + 1) if nbr[t][1] else -(t + 1) for t in range(nt)], False),
        u16([nbr[t][2] - (t + 1) if nbr[t][2] else -(t + 1) for t in range(nt)], False),
        bytes(steep),
        u16([a for a, _, _, _ in extra], False),
        u16([b for _, b, _, _ in extra], False),
        u16([q[0] for _, _, q1, _ in extra for q in (q1,)], False),
        u16([q1[1] for _, _, q1, _ in extra], False),
        u16([q2[0] for _, _, _, q2 in extra], False),
        u16([q2[1] for _, _, _, q2 in extra], False),
        u16([t for t, _ in border], False),
        bytes(k for _, k in border),
        b"".join(
            struct.pack("<H2BH6H", st, *et, et_tri, *quant(rc, s), *quant(et, e))
            for st, et, et_tri, s, e in resolved
        ),
    ]
    return b"".join(body)


class Index:
    """Every prepared tile's triangles in 8 yd buckets, to find the triangle nearest a point."""

    def __init__(self, states):
        self.cells = {}
        for state in states:
            rc = state["rc"]
            for t, corners in enumerate(state["corners"]):
                pts = [(*xy_of(rc, k), (k[2] - BIAS_Z) / QZ) for k in corners]
                xs, ys = [p[0] for p in pts], [p[1] for p in pts]
                for bx in range(int(min(xs) // 8), int(max(xs) // 8) + 1):
                    for by in range(int(min(ys) // 8), int(max(ys) // 8) + 1):
                        self.cells.setdefault((bx, by), []).append((rc, t, pts))

    def nearest(self, point):
        x, y, _ = point
        near = {}
        for dx in range(-3, 4):
            for dy in range(-3, 4):
                for rc, t, pts in self.cells.get((int(x // 8) + dx, int(y // 8) + dy), ()):
                    near[(rc, t)] = pts
        best = min(((poly_distance(point, pts), key) for key, pts in near.items()), default=None)
        return best[1] if best and best[0] <= 24 else None


def xy_of(rc, k):
    ox, oy = origin(rc)
    return (k[0] - BIAS_XY) / QXY + ox, (k[1] - BIAS_XY) / QXY + oy


def tile_of(point):
    return int(31 - point[0] / T), int(31 - point[1] / T)


def seg_dist(p, a, b):
    dx, dy = b[0] - a[0], b[1] - a[1]
    n = dx * dx + dy * dy
    t = 0 if n == 0 else max(0, min(1, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / n))
    return math.hypot(p[0] - (a[0] + t * dx), p[1] - (a[1] + t * dy))


def main():
    out = Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    map_id = int(sys.argv[2]) if len(sys.argv) > 2 else 0
    r0, r1, c0, c1 = (int(v) for v in sys.argv[3:7]) if len(sys.argv) > 6 else (52, 55, 31, 35)
    gen_nav.MM = os.environ.get("NAV_MM", gen_nav.MM)
    gen_nav.configure(map_id)
    wanted = [rc for rc in sorted(gen_nav.TILES) if r0 <= rc[0] <= r1 and c0 <= rc[1] <= c1]
    states = [prepare(rc) for rc in wanted]
    index = Index(states)
    lines = []
    for state in states:
        rc = state["rc"]
        resolved = []
        for start, end in state["drops"]:
            a, b = index.nearest(start), index.nearest(end)
            if a and b and a != b and a[0] == rc:
                resolved.append((a[1], b[0], b[1], start, end))
        raw = finish(state, resolved)
        nv, nt = len(state["keys"]), len(state["tris"])
        packed = zlib.compress(raw, 9)
        (out / f"{map_id}_{rc[0]}_{rc[1]}.mesh").write_bytes(packed)
        # the client inflates at most 16 KiB per call, so the shipped form is blocks of base64 zlib
        blocks = [base64.b64encode(zlib.compress(raw[n : n + BLOCK], 9)).decode() for n in range(0, len(raw), BLOCK)]
        (out / f"{map_id}_{rc[0]}_{rc[1]}.b64").write_text("\n".join(blocks) + "\n")
        lines.append(f"{rc[0]} {rc[1]} {len(raw)} {len(packed)} {nv} {nt} {sum(len(b) for b in blocks)}")
        print(lines[-1], flush=True)
    (out / "index.txt").write_text("\n".join(lines) + "\n")


if __name__ == "__main__":
    main()
