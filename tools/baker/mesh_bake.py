"""Bake compiled surface builds (tools/baker/surface_bake.py) into the packed walking mesh, one process per tile, in
parallel under tools/baker/surface_bake.py's memory rule.

    python3 tools/baker/mesh_bake.py SURFDIR RAWDIR OUTDIR --maps 0 1 2991 [--lanes 4] [--floor-gb 6]
        [--cap-mb 2930] [--cost-threads N] [--root ROOT]

Six passes, each resuming where a stopped bake left off (a tile whose output exists is skipped, and the reach pass
goes on from the heights it stored):
  falls   every tile's steps and falls (tools/baker/surface_falls.cpp), from its surface, its neighbours' and the raw
          faces in RAWDIR, to OUTDIR/falls/MAP/RR_CC.falls
  portals every tile's step portals (tools/baker/mesh_portals.cpp), from its surface, its steps and the raw faces, to
          OUTDIR/portals/MAP/RR_CC.portals
  reach   the map's walk from the seeds of tools/baker/mesh_seeds.lua (OUTDIR/seeds.txt) over every tile
          (tools/baker/mesh_prune.py), in rounds: each round floods every tile a neighbour may enter anew, from the
          neighbours' heights of the round before, until no tile is entered anew; to OUTDIR/reach/MAP/RR_CC.height
          and .exits, and OUTDIR/reach/MAP/done once the map is whole
  prune   every tile's surface less what the walk did not reach, failing on a near miss (mesh_prune.near_misses),
          with its gates and the steps and falls from what it keeps, to OUTDIR/MAP/RR_CC.pruned and .gates, and to
          .links the stored triangle of each surface triangle and the kept steps and falls into other tiles
  encode  every tile's blob (tools/baker/mesh_gen.py): its gates matched to its neighbours' pruned gates, its steps
          and falls across a border linked through the eight neighbours' .links, its gate graph costed by the
          runtime's own search, to OUTDIR/spm/MAP_RR_CC.spm, and its far copy to .far
  pack    every blob, as tools/baker/mesh_finish.py finishes it, into Lua blocks and Data/MeshIndex.lua
          (tools/baker/mesh_blocks.py) under ROOT (OUTDIR/lua unless given)
A pass starts only once the one before it has finished with no failures, since a tile reads its neighbours' outputs.
One line per tile and pass, with its seconds and peak resident memory, goes to OUTDIR/bake.log. Bake only a complete
SURFDIR, and into a fresh OUTDIR after any change to the surfaces, the seeds or the code.
"""

import argparse
import hashlib
import os
import pickle
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
import mesh_blocks  # noqa: E402
import mesh_finish  # noqa: E402
import mesh_gen  # noqa: E402
import mesh_in  # noqa: E402
import mesh_layout  # noqa: E402
import mesh_portals  # noqa: E402
import mesh_prune  # noqa: E402
import mesh_sections  # noqa: E402
import surface_bake  # noqa: E402
import surface_build  # noqa: E402
import surface_falls  # noqa: E402

from tools.baker import raw_extract  # noqa: E402

AROUND = [(dr, dc) for dr in (-1, 0, 1) for dc in (-1, 0, 1) if dr or dc]  # the eight neighbour tiles
COST_RESERVE = mesh_gen.COST_MEMORY  # an encode's cost pass, on top of the tile's own cap


def write(path, data):
    """Write bytes so a stopped bake never leaves a partial path."""
    tmp = Path(f"{path}.tmp")
    tmp.parent.mkdir(parents=True, exist_ok=True)
    tmp.write_bytes(data)
    os.replace(tmp, path)


def tile_name(rc):
    return f"{rc[0]:02d}_{rc[1]:02d}"


def seeds(out_dir, map_id):
    """The map's seed points from OUTDIR/seeds.txt: [(x, y, z or None, rp, zp)] world yards."""
    points = []
    for line in (Path(out_dir) / "seeds.txt").read_text().splitlines():
        m, x, y, z, rp, zp = line.split()
        if int(m) == map_id:
            points.append((float(x), float(y), None if z == "nil" else float(z), float(rp), float(zp)))
    return points


def falls_path(out_dir, map_id, rc):
    return Path(out_dir) / "falls" / str(map_id) / f"{tile_name(rc)}.falls"


def portals_path(out_dir, map_id, rc):
    return Path(out_dir) / "portals" / str(map_id) / f"{tile_name(rc)}.portals"


def reach_path(out_dir, map_id, rc):
    return Path(out_dir) / "reach" / str(map_id) / tile_name(rc)


def load_tile(surf_dir, out_dir, map_id, rc):
    """The tile's surface build with its steps, falls and portals attached."""
    mesh = surface_build.read_surface(Path(surf_dir) / str(map_id) / f"{tile_name(rc)}.surf", rc)
    surface_falls.attach(mesh, falls_path(out_dir, map_id, rc))
    mesh_portals.attach(mesh, portals_path(out_dir, map_id, rc))
    return mesh


def read_height(path):
    return pickle.loads(path.read_bytes()) if path.exists() else None


def reach_tile(surf_dir, out_dir, map_id, rc):
    """One round of the reach pass for one tile: its flood from its neighbours' heights of the round before, to
    RR_CC.height.next when it reached more, and to RR_CC.wake the neighbours its exits now enter anew."""
    mesh = load_tile(surf_dir, out_dir, map_id, rc)
    S = mesh_prune.Surface(mesh)
    base = reach_path(out_dir, map_id, rc)
    mine = mesh_prune.exits(mesh, S)
    if not base.with_suffix(".exits").exists():
        write(base.with_suffix(".exits"), pickle.dumps(mine, protocol=5))
    around = {}
    for dr, dc in AROUND:
        other = reach_path(out_dir, map_id, (rc[0] + dr, rc[1] + dc))
        height = read_height(other.with_suffix(".height"))
        if height is not None:
            around[rc[0] + dr, rc[1] + dc] = (pickle.loads(other.with_suffix(".exits").read_bytes()), height)
    start = read_height(base.with_suffix(".height"))
    height = mesh_prune.reach(mesh, S, seeds(out_dir, map_id), around, start)
    before = np.full(S.n, -np.inf) if start is None else start
    _zoff, border, out = mine
    wake = {mesh_in.neighbour(rc, side) for s, side, *_ in border if height[s] > before[s]}
    wake |= {tile for s, _ledge, tile, _u, _at in out if height[s] > before[s]}
    if start is None or np.any(height > before):
        write(base.with_suffix(".height.next"), pickle.dumps(height, protocol=5))
    print(f"reached {int((height > -np.inf).sum())} of {S.n} wake {len(wake)}", flush=True)
    write(base.with_suffix(".wake"), "".join(f"{r} {c}\n" for r, c in sorted(wake)).encode())


def reach_map(args, out, map_id, tiles, floor, cap):
    """The reach pass for one map: rounds of reach_tile until no tile is woken. Returns the failed labels."""
    done = out / "reach" / str(map_id) / "done"
    if done.exists():
        return []
    have = set(tiles)
    woken = sorted(have)  # a stopped pass goes on from its stored heights, so every tile looks again
    me = [sys.executable, str(Path(__file__).resolve())]
    rounds = 0
    while woken:
        rounds += 1
        for rc in woken:
            reach_path(out, map_id, rc).with_suffix(".wake").unlink(missing_ok=True)
        jobs = [
            (
                f"reach\t{map_id}\t{tile_name(rc)}",
                [*me, "reach", args.surf_dir, args.out_dir, str(map_id), *map(str, rc)],
                reach_path(out, map_id, rc).with_suffix(".wake"),
            )
            for rc in woken
        ]
        print(f"reach map {map_id} round {rounds}: {len(jobs)} tiles", flush=True)
        failed = surface_bake.run(jobs, args.lanes, floor, cap, out / "bake.log")
        if failed:
            return failed
        next_round = set()
        for rc in woken:  # the round's heights stand only once every tile of it read the round before's
            base = reach_path(out, map_id, rc)
            if base.with_suffix(".height.next").exists():
                os.replace(base.with_suffix(".height.next"), base.with_suffix(".height"))
            for line in base.with_suffix(".wake").read_text().splitlines():
                tile = tuple(int(v) for v in line.split())
                if tile in have:
                    next_round.add(tile)
        woken = sorted(next_round)
    write(done, f"{rounds}\n".encode())
    return []


def prune_tile(surf_dir, out_dir, map_id, rc):
    mesh = load_tile(surf_dir, out_dir, map_id, rc)
    height = read_height(reach_path(out_dir, map_id, rc).with_suffix(".height"))
    if height is None:
        raise ValueError(f"tile {rc}: no reached heights; run the reach pass first")
    if near := mesh_prune.near_misses(mesh_prune.Surface(mesh), height):
        raise ValueError(f"tile {rc}: dropped floor near reached floor, a missing link: (yd², corner) {near[:10]}")
    heights = {}

    def landed(tile, t):
        if tile not in heights:
            heights[tile] = read_height(reach_path(out_dir, map_id, tile).with_suffix(".height"))
        return heights[tile] is not None and heights[tile][t] > -np.inf

    pruned, keep, twin = mesh_prune.prune(mesh, height, landed)
    lay = mesh_layout.layout(pruned)
    stored = [-1] * len(mesh.tris)
    for t, s in zip(keep, lay.new, strict=True):
        stored[t] = s
    for t, u in twin.items():
        stored[t] = stored[u]  # a neighbour's fall onto a dropped twin lands on the one kept
    kept = mesh_layout.kept_records(
        pruned, lay, pruned.falls
    )  # the encoder's records, so `out` indexes them as it stores
    out = [(i, f.end_tile, f.end_tri, f.landing) for i, f in enumerate(kept) if f.end_tile != rc]
    keys = (
        "pruned",
        "tris",
        "gates",
        "falls",
        "steps",
        "falls_unreached",
        "falls_steep",
        "portals",
    )
    print(" ".join(f"{k} {pruned.stats[k]}" for k in keys), f"admitted {len(pruned.falls) - len(kept)}", flush=True)
    del mesh
    base = Path(out_dir) / str(map_id) / tile_name(rc)
    write(base.with_suffix(".gates"), pickle.dumps((pruned.z_base, pruned.gates), protocol=5))
    write(base.with_suffix(".links"), pickle.dumps((stored, out), protocol=5))
    write(base.with_suffix(".pruned"), pickle.dumps(pruned, protocol=5))


def encode_tile(out_dir, map_id, rc, threads):
    base = Path(out_dir) / str(map_id)
    mesh = pickle.loads((base / f"{tile_name(rc)}.pruned").read_bytes())
    meshes = {rc: mesh}
    for side in range(4):
        other = mesh_in.neighbour(rc, side)
        path = base / f"{tile_name(other)}.gates"
        if path.exists():
            z_base, gates = pickle.loads(path.read_bytes())
            meshes[other] = mesh_in.TileMesh(other, None, z_base, *[None] * 7, gates, [], {})
    mesh_in.match_gates(meshes)
    # every landing tile has a surface, so the prune pass wrote its links: a missing one is an error, not a filter,
    # since the receiver finds a record by its index in this tile's records
    links = {}
    for dr in (-1, 0, 1):
        for dc in (-1, 0, 1):
            path = base / f"{tile_name((rc[0] + dr, rc[1] + dc))}.links"
            if path.exists():
                links[rc[0] + dr, rc[1] + dc] = pickle.loads(path.read_bytes())
    lay = mesh_layout.layout(mesh)

    def stored(tile, t):
        """The stored index of surface triangle t of a neighbour (a landing the neighbour's prune kept, seeded by
        the fall)."""
        s = links[tile][0][t]
        if s < 0:
            raise ValueError(f"tile {rc}: a landing on triangle {t} of {tile}, which its prune dropped")
        return s

    records = mesh_layout.fall_records(mesh, lambda tile, t: lay.new[t] if tile == rc else stored(tile, t))
    incoming = [
        mesh_layout.Incoming((src[0] - rc[0], src[1] - rc[1]), i, stored(rc, end_tri), landing)
        for src, (_stored, out) in sorted(links.items())
        for i, end_tile, end_tri, landing in out
        if end_tile == rc
    ]
    with tempfile.TemporaryDirectory(dir=base) as work:
        enc = mesh_gen.encode({rc: mesh}, {rc: lay}, {rc: records}, {rc: incoming}, map_id, Path(work), threads=threads)
        raw, far = enc[rc].raw, enc[rc].far
    size = mesh_gen.sizes(raw)
    print(" ".join(f"{k} {v}" for k, v in size.items()), flush=True)
    write(Path(out_dir) / "spm" / f"{map_id:04d}_{tile_name(rc)}.spm", mesh_sections.compress(raw))
    # the far copy last: the encode pass counts a tile done once its .far exists
    write(Path(out_dir) / "spm" / f"{map_id:04d}_{tile_name(rc)}.far", mesh_sections.compress(far))


def verify_resume(out, args, binaries, seeds):
    """Bind every resumable pass to its producers, seed points and input bytes."""
    digest = hashlib.sha256()

    def add(path, label):
        with path.open("rb") as stream:
            digest.update(f"{label}\0".encode())
            digest.update(hashlib.file_digest(stream, "sha256").digest())

    for binary in binaries:
        add(binary, f"native/{binary.name}")
    root = mesh_gen.ROOT
    bake_dir = root / "tools/baker"
    # Python stages and their local imports, plus the Lua exporters invoked by encode and pack.
    sources = """grid.py mesh_bake.py mesh_blocks.py mesh_corners.lua mesh_finish.py mesh_flood.lua mesh_gen.py
        mesh_in.py mesh_landing.py mesh_layout.py mesh_portals.py mesh_prune.py mesh_range.py mesh_raw.py
        mesh_sections.py mesh_seeds.lua mesh_units.py overhead.py player.py raw_extract.py surface_bake.py
        surface_build.py surface_falls.py surface_gen.py terrain.py"""
    for source in sorted(
        [
            *(bake_dir / name for name in sources.split()),
            root / "tests/mesh_env.lua",
            root / "tools/forever_tools/fsio.py",
            *(root / "Routing").glob("Mesh*.lua"),
        ]
    ):
        add(source, source.relative_to(root))
    digest.update(b"seeds\0" + hashlib.sha256(seeds).digest())
    # Stream each selected tile once. A same-size replacement with a restored timestamp can still change the bake.
    for directory, suffix in ((args.surf_dir, "surf"), (args.raw_dir, "rawtri")):
        directory = Path(directory).resolve()
        for map_id in sorted(set(args.maps)):
            digest.update(f"{suffix}/{map_id}\0".encode())
            for path in sorted((directory / str(map_id)).glob(f"*.{suffix}")):
                if suffix == "surf" and not surface_build.current(path):
                    sys.exit(f"{path} needs a current surface build")
                if suffix == "rawtri":
                    try:
                        raw_extract.check_grid(path)
                    except ValueError as error:
                        sys.exit(str(error))
                add(path, path.relative_to(directory))
    stamp = out / ".surface-inputs"
    value = digest.hexdigest().encode()
    if stamp.exists():
        if stamp.read_bytes() != value:
            sys.exit(f"{out} has different baked inputs. Use a fresh output directory.")
    elif any(out.iterdir()):
        sys.exit(f"{out} has no surface input stamp. Use a fresh output directory.")
    else:
        write(stamp, value)


def bake(args):
    out = Path(args.out_dir)
    out.mkdir(parents=True, exist_ok=True)
    binary = surface_build.binary(surface_falls.SOURCE)  # compiled once, before any lane starts
    portals = surface_build.binary(mesh_portals.SOURCE)
    flood = surface_build.binary(mesh_gen.FLOOD)
    listing = subprocess.run(
        ["luajit", "tools/baker/mesh_seeds.lua"], cwd=mesh_gen.ROOT, check=True, capture_output=True
    ).stdout
    seeds = b"".join(sorted(listing.splitlines(keepends=True)))
    verify_resume(out, args, (binary, portals, flood), seeds)
    seeds_txt = out / "seeds.txt"
    if seeds_txt.exists() and seeds_txt.read_bytes() != seeds:
        sys.exit(f"{seeds_txt} differs from the bake's seeds. Use a fresh output directory.")
    if not seeds_txt.exists():
        write(seeds_txt, seeds)
    floor, cap = int(args.floor_gb * surface_bake.GB), args.cap_mb * surface_bake.MB
    if cap < COST_RESERVE:  # an encode's cost pass sets its own limit, which may not exceed the one it inherits
        sys.exit(f"--cap-mb must be at least {COST_RESERVE // surface_bake.MB} for the encode's cost pass")
    maps = list(dict.fromkeys(args.maps))
    tiles = []
    for map_id in maps:
        for path in sorted((Path(args.surf_dir) / str(map_id)).glob("*.surf"), key=lambda p: -p.stat().st_size):
            tiles.append((map_id, tuple(int(v) for v in path.stem.split("_"))))
    me = [sys.executable, str(Path(__file__).resolve())]
    passes = (
        (
            "falls",
            lambda m, rc: falls_path(out, m, rc),
            lambda m, rc: [binary, args.surf_dir, args.raw_dir, str(m), *map(str, rc), falls_path(out, m, rc)],
            0,
        ),
        (
            "portals",
            lambda m, rc: portals_path(out, m, rc),
            lambda m, rc: [
                portals,
                args.surf_dir,
                args.raw_dir,
                falls_path(out, m, rc),
                str(m),
                *map(str, rc),
                portals_path(out, m, rc),
            ],
            0,
        ),
        (
            "prune",
            lambda m, rc: out / str(m) / f"{tile_name(rc)}.pruned",
            lambda m, rc: [*me, "prune", args.surf_dir, args.out_dir, str(m), *map(str, rc)],
            0,
        ),
        (
            "encode",
            lambda m, rc: out / "spm" / f"{m:04d}_{tile_name(rc)}.far",
            lambda m, rc: [*me, "encode", args.out_dir, str(m), *map(str, rc), str(args.cost_threads)],
            COST_RESERVE,
        ),
    )
    for name, output, argv, reserve in passes:
        if name == "prune":
            for map_id in maps:
                failed = reach_map(args, out, map_id, [rc for m, rc in tiles if m == map_id], floor, cap)
                if failed:
                    print(f"{len(failed)} tiles failed reach: {failed}; run again to go on", file=sys.stderr)
                    sys.exit(1)
        jobs = [
            (f"{name}\t{m}\t{tile_name(rc)}", argv(m, rc), output(m, rc))
            for m, rc in tiles
            if not output(m, rc).exists()
        ]
        print(f"{name}: {len(jobs)} tiles", flush=True)
        failed = surface_bake.run(jobs, args.lanes, floor, cap, out / "bake.log", reserve)
        if failed:
            print(f"{len(failed)} tiles failed {name}: {failed}; run again to retry them", file=sys.stderr)
            sys.exit(1)
    root = Path(args.root) if args.root else out / "lua"
    blobs, fars = mesh_blocks.read_blobs(out / "spm")
    names = mesh_blocks.write(
        root,
        *mesh_finish.finish_all(
            blobs, fars, args.lanes, args.raw_dir, mesh_blocks.pack_near_tile, mesh_blocks.pack_far_group
        ),
    )
    print(f"{root / 'Mesh'}: {len(blobs)} tiles in {len(names)} blocks")


def main():
    if sys.argv[1:2] in (["reach"], ["prune"], ["encode"]):  # one tile's pass, as the bake runs it
        one = argparse.ArgumentParser()
        one.add_argument("command")
        if sys.argv[1] in ("reach", "prune"):
            one.add_argument("surf_dir")
        one.add_argument("out_dir")
        for name in ("map", "row", "col"):
            one.add_argument(name, type=int)
        if sys.argv[1] == "encode":
            one.add_argument("threads", type=int)
        args = one.parse_args()
        if args.command == "reach":
            reach_tile(args.surf_dir, args.out_dir, args.map, (args.row, args.col))
        elif args.command == "prune":
            prune_tile(args.surf_dir, args.out_dir, args.map, (args.row, args.col))
        else:
            encode_tile(args.out_dir, args.map, (args.row, args.col), args.threads)
        return
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("surf_dir")
    ap.add_argument("raw_dir")
    ap.add_argument("out_dir")
    ap.add_argument("--maps", type=int, nargs="+", required=True)
    ap.add_argument("--lanes", type=int, default=os.cpu_count(), help="most tiles at once")
    ap.add_argument("--floor-gb", type=float, default=6.0, help="MemAvailable kept free if every tile grows to its cap")
    ap.add_argument("--cap-mb", type=int, default=2930, help="address-space cap per tile (ulimit -v)")
    ap.add_argument(
        "--cost-threads",
        type=int,
        help="searches each encode's cost program runs at once (tools/baker/mesh_flood.cpp); the cores over the lanes "
        "unless given, since every lane's program runs at once and each thread takes stack under its address-space "
        "cap (mesh_gen.COST_MEMORY)",
    )
    ap.add_argument("--root", help="where the pack goes (tools/baker/mesh_blocks.py --root); OUTDIR/lua unless given")
    args = ap.parse_args()
    if args.cost_threads is None:
        args.cost_threads = max(1, (os.cpu_count() or 1) // args.lanes)
    bake(args)


if __name__ == "__main__":
    main()
