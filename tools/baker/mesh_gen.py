"""Encode walking-mesh tiles as the blobs docs/nav-format.md describes.

A tile is a mesh_in.TileMesh built from the client's raw triangles (mesh_raw.read_raw_mesh, NAV_RAW). Per tile the
encoder fixes the stored triangle order (a depth-first walk over shared edges), numbers vertices by first use, writes
the sections S0 to S3 and compresses the blob as one zlib block. The gate graph's walking costs come from the runtime's
own exact in-tile search (Routing/Mesh.lua, compiled as tools/baker/mesh_flood.cpp), so the corridor the router picks
and the walk it searches agree. An edge whose cost another path of stored edges already matches is left out, which
keeps every gate graph distance.

    NAV_RAW=<rawtri> python3 tools/baker/mesh_gen.py bake OUT --rows 52 55 --cols 31 35  # OUT/<map>_<r>_<c>.spm, .far
    python3 tools/baker/mesh_blocks.py OUT --root OUT/lua

The layout is mesh_layout's and the blob's sections are mesh_sections'.
"""

import argparse
import math
import multiprocessing
import os
import resource
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import mesh_blocks  # noqa: E402
import mesh_finish  # noqa: E402
import mesh_in  # noqa: E402
import mesh_raw  # noqa: E402
import surface_build  # noqa: E402
from mesh_layout import (  # noqa: E402
    RUN,
    Layout,
    Reach,
    every_record,
    fall_records,
    incoming_of,
    kept_records,
    layout,
    nodes_of,
    reach_of,
    read_varint,
)
from mesh_sections import blob, compress, far_blob  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
FALLS = 1  # S3 edge flag: the walk takes the tile's own falls
COST_MEMORY = 1536 << 20  # bytes of address space each program of a cost pass may take
# searches each tile's cost program runs at once unless the bake sets it (mesh_bake.py --cost-threads): the output is
# the same for any count, since each search is independent and the lines are written in job order
COST_THREADS = os.cpu_count()
# most processes a tile's reach floods (mesh_reach.reach) share: each grows by ~250 MB on a large tile, and on 52_35
# four take the reach from 88 s to 34 s against 26 s for sixteen at 5 GB, its longest floods bounding it
REACH_JOBS = 4
FLOOD = Path(__file__).resolve().with_name("mesh_flood.cpp")  # the cost search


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


def node_arcs(reach, walks, falls):
    """`reach` with its node to node arcs as the cost search found them: an arc stays where the search walks between
    its nodes, unflagged when it walks with no falls, else flagged when it walks with them, and goes where it does not
    (docs/nav-format.md 4.5). The flood allows walks the search, which bends only at corners, cannot take."""
    walking, falling = ({(a, b) for a, b, _ in costs} for costs in (walks, falls))
    n = reach.ncomp + 1
    arcs = []
    for a, b, flag in reach.arcs:
        if a >= n and b >= n:
            pair = (a - n, b - n)
            if pair not in walking and pair not in falling:
                continue
            flag = 0 if pair in walking else FALLS
        arcs.append((a, b, flag))
    return Reach(reach.comp, reach.ncomp, arcs)


def run_costs(meshes, layouts, records, incoming, reaches, map_id, work, jobs, threads):
    """Every tile's costs between its S3 nodes over the tiles encoded without edges: tools/baker/mesh_flood.lua writes
    a tile as the runtime decodes it and tools/baker/mesh_flood.cpp searches it, one tile per pair and `jobs` at a
    time, each running `threads` searches at once. Returns {rc: [(from, to, centi-seconds)]} twice: walking, and
    walking with the tile's falls."""
    blobs = {
        (map_id, *rc): compress(blob(m, layouts[rc], records[rc], incoming[rc], reaches[rc], []))
        for rc, m in meshes.items()
    }
    lua = work / "lua"
    mesh_blocks.write(lua, blobs, {})  # the cost search reads no far copy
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
        subprocess.run(["nice", "-n", "10", flood, tile, out, str(threads)], check=True, preexec_fn=limit)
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
    and falls costs they were pruned from, and the blob and its far copy before compression."""

    lay: Layout
    records: list
    incoming: list
    reach: Reach
    nodes: list
    walks: list
    falls: list
    edges: list
    raw: bytes
    far: bytes


def encode(meshes, layouts, records, incoming, map_id, work, jobs=1, threads=COST_THREADS):
    """{rc: Encoded} for every tile of `meshes`, given its stored order, every record (fall_records) and its incoming
    list, whose indices are into the sources' kept records. The reach and the cost search take every record, since
    the search does not cross portals; the blob stores the kept ones. Dropping only records within the tile leaves
    the S3 nodes as they were."""
    every = {rc: every_record(m, layouts[rc], records[rc]) for rc, m in meshes.items()}
    reach_jobs = min(REACH_JOBS, threads)
    reaches = {rc: reach_of(m, layouts[rc], every[rc], incoming[rc], reach_jobs) for rc, m in meshes.items()}
    walks, falls = run_costs(meshes, layouts, every, incoming, reaches, map_id, work, jobs, threads)
    out = {}
    for rc, m in meshes.items():
        lay, rec, inc = layouts[rc], kept_records(m, layouts[rc], records[rc]), incoming[rc]
        reach = node_arcs(reaches[rc], walks[rc], falls[rc])
        nodes = nodes_of(rec, inc, len(m.gates))
        edges = graph_edges(len(nodes), walks[rc], falls[rc])
        raw, far = blob(m, lay, rec, inc, reach, edges), far_blob(m, rec, inc, nodes, edges)
        out[rc] = Encoded(lay, rec, inc, reach, nodes, walks[rc], falls[rc], edges, raw, far)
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
    blobs, fars = {}, {}
    print("tile      verts   tris  gates falls  walks edges     raw    mesh   gates  graph   zlib")
    table = {}
    for rc, enc in sorted(encoded.items()):
        m, packed, size = meshes[rc], compress(enc.raw), sizes(enc.raw)
        walks, edges = len(enc.walks), len(enc.edges)
        table[rc] = size
        blobs[(args.map, *rc)], fars[(args.map, *rc)] = packed, compress(enc.far)
        name = f"{args.map:04d}_{rc[0]:02d}_{rc[1]:02d}"
        (out / f"{name}.spm").write_bytes(packed)
        (out / f"{name}.far").write_bytes(fars[(args.map, *rc)])
        print(
            f"{rc[0]:02d}_{rc[1]:02d} {len(m.verts):9d} {len(m.tris):6d} {len(m.gates):6d} {len(m.falls):5d} "
            f"{walks:6d} {edges:5d} {size['raw']:7d} {size['mesh']:7d} {size['gates']:7d} "
            f"{size['graph']:6d} {size['zlib']:6d}"
        )
    n = len(table)
    if n:
        mean = {k: sum(e[k] for e in table.values()) / n for k in ("raw", "mesh", "gates", "graph", "zlib")}
        print("mean      " + " ".join(f"{k} {v:,.0f}" for k, v in mean.items()))
    mesh_blocks.write(out / "lua", mesh_finish.finish_all(blobs, fars, args.jobs), fars)
    print(f"{n} tiles, read {read_s:.0f} s, total {time.time() - started:.0f} s", file=sys.stderr)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="command", required=True)
    b = sub.add_parser("bake", help="encode tiles as OUT/<map>_<row>_<col>.spm and .far, and OUT/lua")
    b.add_argument("out")
    b.add_argument("--map", type=int, default=0)
    b.add_argument("--rows", type=int, nargs=2)
    b.add_argument("--cols", type=int, nargs=2)
    b.add_argument("--jobs", type=int, default=2)
    args = ap.parse_args()
    bake(args)


if __name__ == "__main__":
    main()
