"""Extract the client's terrain with the pinned TrinityCore extractors, one fresh extraction per map.

Per map: mapextractor, vmap4extractor and vmap4assembler fill a new scratch directory, extract<map>-*, which
tools/baker/raw_extract.py reads for the walking mesh. The expected tile list the patched mapextractor wrote
(maps/<map>.expected) becomes source.json, and mmaps_generator builds the targets into a durable per-map Detour
navmesh, trinity<map>/mmaps, the reference tools/nav_reference.py measures the mesh's walks against; the run fails
unless every expected tile finished. The game install is read only.
"""

import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from baker.inputs import complete  # noqa: E402
from forever_tools.fsio import atomic_write  # noqa: E402

HERE = Path(__file__).resolve().parent
LOCALE = "enUS"
# The pinned TrinityCore commit and the patches applied to it, in order; bake.sh builds from the same pins.
PINNED_REV = (HERE / "trinitycore.rev").read_text().strip()
PATCHES = tuple(HERE / name for name in ("trinitycore-client.patch", "trinitycore.patch", "trinitycore-nav.patch"))
TILE = re.compile(r"(\d{4})_(\d{2})_(\d{2})")
SKIPPED_SECTION = re.compile(rb"SPF-DB2-SKIPPED-SECTION FileDataId: 1349477 key=([A-F0-9]+) records=(\d+)")
SKIPPED_MODEL = re.compile(rb"SPF-MODEL-NOT-IN-BUILD FileDataId: (\d+)")
SKIPPED_MODEL_PATH = re.compile(rb"SPF-MODEL-NOT-IN-BUILD path: ([^\r\n]+)")


def active_build(wow: Path, product: str) -> str:
    """The Version of the product's one active row in .build.info."""
    lines = (wow / ".build.info").read_text().splitlines()
    if not lines:
        raise ValueError(f"{wow}/.build.info is empty")
    names = [field.split("!")[0] for field in lines[0].split("|")]
    for column in ("Product", "Active", "Version"):
        if column not in names:
            raise ValueError(f".build.info has no {column} column")
    rows = [dict(zip(names, line.split("|"), strict=False)) for line in lines[1:] if line.strip()]
    versions = [r["Version"] for r in rows if r["Product"] == product and r["Active"] == "1" and r["Version"]]
    if len(versions) != 1:
        raise ValueError(f"expected one active {product} Version in .build.info, found {sorted(versions) or 'none'}")
    return versions[0]


def expected_tiles(path: Path, map_id: int) -> list[tuple[int, int]]:
    """Tile (x, y) pairs from the mapextractor's inventory; an absent or empty list is an extraction failure."""
    if not path.is_file():
        raise ValueError(f"mapextractor wrote no tile inventory: {path}")
    names = path.read_text().split()
    tiles = []
    for name in names:
        match = TILE.fullmatch(name)
        if not match or int(match[1]) != map_id or max(int(match[2]), int(match[3])) > 63:
            raise ValueError(f"Invalid expected tile identifier: {name}")
        tiles.append((int(match[2]), int(match[3])))
    if not tiles or len(set(tiles)) != len(tiles):
        raise ValueError(f"Expected tile inventory is empty or repeats tiles: {path}")
    return sorted(tiles)


def inside(tile: tuple[int, int], rows, cols) -> bool:
    return (rows is None or rows[0] <= tile[0] <= rows[1]) and (cols is None or cols[0] <= tile[1] <= cols[1])


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def stage_commands(args, map_id: int) -> dict[str, list[str]]:
    """Every stage's argv with the machine-specific paths as tokens, so the recipe is stable across checkouts."""
    threads = "$THREADS"
    # Small cells (0.27 yd): the eroded agent radius stays 0.53 yd, but a wall now costs a doorway 0.27 yd of
    # rasterized width instead of 0.53, so doorways about 2 yd wide (Ironforge's shops and inn) stay open.
    return {
        "mapextractor": [
            "mapextractor", "-i", "$WOW", "-o", "$RUN", "-p", args.product, "-l", LOCALE, "-e", "3", "-f", "0",
        ],
        "vmap4extractor": [
            "vmap4extractor", "-d", "$WOW", "-p", args.product, "-dl", LOCALE, "-l", "--threads", threads,
        ],
        "vmap4assembler": ["vmap4assembler", "--threads", threads, "$RUN/Buildings", "$RUN/vmaps"],
        "mmaps_generator": [
            "mmaps_generator", "--input", "$RUN", "--output", "$OUT", "--threads", threads,
            "--skipJunkMaps", "false", "--bigBaseUnit", "false", str(map_id),
        ],
    }  # fmt: skip


def expand(argv: list[str], wow: Path, run: Path, output: Path, bin_dir: Path, threads: int) -> list[str]:
    subs = {"$WOW": str(wow), "$RUN": str(run), "$OUT": str(output), "$THREADS": str(threads)}
    out = [subs.get(a, a.replace("$RUN", str(run))) for a in argv]
    out[0] = str(bin_dir / argv[0])
    return out


def recipe_body(product: str, build: str, rev: str, patches, commands: dict) -> tuple[str, dict]:
    """The portable source recipe and its digest: what a map was baked from, without machine paths or binaries."""
    body = {
        "product": product,
        "build": build,
        "code": {"trinitycore": rev, "patches": {p.name: sha256(p) for p in patches}},
        "commands": commands,
    }
    return hashlib.sha256(json.dumps(body, sort_keys=True).encode()).hexdigest(), body


def recipe(args, build: str, commands: dict) -> tuple[str, dict]:
    """Hash the portable source recipe, retaining exact binaries separately for safe cache reuse."""
    digest, body = recipe_body(args.product, build, args.rev, args.patch, commands)
    body["binaries"] = {name: sha256(args.bin / name) for name in commands}
    return digest, body


def output_notes(output: bytes) -> dict:
    """The machine-readable skips in an extractor's output: inaccessible sections and files the build does not ship."""
    sections = [{"key": key.decode(), "records": int(count)} for key, count in SKIPPED_SECTION.findall(output)]
    return {
        "skipped_map_sections": sections,
        "skipped_models": sorted({int(file_data_id) for file_data_id in SKIPPED_MODEL.findall(output)}),
        "skipped_model_paths": sorted({path.decode() for path in SKIPPED_MODEL_PATH.findall(output)}),
    }


def measured(argv: list[str], cwd: Path, log: Path, env: dict | None = None) -> dict:
    """Run one fresh process, log its output and return wall and CPU seconds and peak RSS."""
    started = time.perf_counter()
    print(f"Running {Path(argv[0]).name}, log: {log}", flush=True)
    with log.open("ab") as sink:
        log_start = sink.tell()
        sink.write(("$ " + " ".join(argv) + "\n").encode())
        sink.flush()
        child = subprocess.Popen(
            argv,
            cwd=cwd,
            env={**os.environ, **(env or {})},
            stdin=subprocess.DEVNULL,
            stdout=sink,
            stderr=subprocess.STDOUT,
        )
        _, status, usage = os.wait4(child.pid, 0)
        child.returncode = os.waitstatus_to_exitcode(status)
    if child.returncode:
        raise RuntimeError(f"{Path(argv[0]).name} exited {child.returncode}; see {log}")
    with log.open("rb") as source:
        source.seek(log_start)
        notes = output_notes(source.read())
    return {
        "wall_seconds": time.perf_counter() - started,
        "cpu_seconds": usage.ru_utime + usage.ru_stime,
        "max_rss_kib": usage.ru_maxrss,
        **notes,
    }


def prepare(output: Path, manifest: dict) -> None:
    """Write source.json before any tile is built; refuse preexisting tiles the manifest cannot vouch for."""
    mmaps = output / "mmaps"
    path = mmaps / "source.json"
    text = json.dumps(manifest, indent=2, sort_keys=True) + "\n"
    if path.is_file():
        if json.loads(path.read_text()) != manifest:
            raise ValueError(f"{path} differs from this run's build, recipe, crop or tiles; use a new --out")
        return
    leftovers = [p for p in (*mmaps.glob("*.mmtile"), *(mmaps / "status").glob("*")) if p.is_file()]
    if leftovers:
        raise ValueError(f"{mmaps} holds {len(leftovers)} tile files or statuses without source.json")
    atomic_write(path, text)


def pending(mmaps: Path, targets: list[tuple[int, int]], map_id: int) -> list[tuple[int, int]]:
    """Targets whose status is not yet ok or empty; an absent status is pending, never empty."""
    todo = []
    for x, y in targets:
        status = mmaps / "status" / f"{map_id:04d}_{x:02d}_{y:02d}"
        if not status.is_file() or status.read_text().split()[:1] not in (["ok"], ["empty"]):
            todo.append((x, y))
    return todo


def extract(args, map_id: int, commands: dict, run: Path, log: Path) -> dict:
    env = {"SPF_MAP": str(map_id)}
    if args.rows or args.cols:  # neighbours of the crop feed the edge tiles' collision and liquid
        if args.rows:
            env["SPF_ROWS"] = f"{max(args.rows[0] - 1, 0)},{min(args.rows[1] + 1, 63)}"
        if args.cols:
            env["SPF_COLS"] = f"{max(args.cols[0] - 1, 0)},{min(args.cols[1] + 1, 63)}"
    return {
        name: measured(expand(commands[name], args.wow, run, run, args.bin, args.threads), run, log, env)
        for name in ("mapextractor", "vmap4extractor", "vmap4assembler")
    }


def bake_map(args, map_id: int, build: str) -> None:
    root = args.out
    root.mkdir(parents=True, exist_ok=True)
    output = root / f"trinity{map_id}"
    mmaps = output / "mmaps"
    mmaps.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix=f"extract{map_id}-", dir=root))
    log = root / f"bake{map_id}.log"
    commands = stage_commands(args, map_id)
    digest, body = recipe(args, build, commands)
    metrics = {"map": map_id, "build": build, "scratch": str(run), "stages": extract(args, map_id, commands, run, log)}

    tiles = expected_tiles(run / "maps" / f"{map_id:04d}.expected", map_id)
    targets = [t for t in tiles if inside(t, args.rows, args.cols)]
    if not targets:
        raise ValueError(f"map {map_id}: no expected tile inside rows {args.rows} cols {args.cols}")
    prepare(
        output,
        {
            "schema": 1,
            "map": map_id,
            "build": build,
            "recipe": digest,
            "product": args.product,
            "provenance": body,
            "db2_sha256": {p.name: sha256(p) for p in sorted((run / "dbc" / LOCALE).glob("*.db2"))},
            "skipped_map_sections": metrics["stages"]["mapextractor"]["skipped_map_sections"],
            "skipped_models": metrics["stages"]["vmap4extractor"]["skipped_models"],
            "skipped_model_paths": metrics["stages"]["vmap4extractor"]["skipped_model_paths"],
            "rows": args.rows,
            "cols": args.cols,
            "tiles": [f"{map_id:04d}_{x:02d}_{y:02d}" for x, y in targets],
        },
    )

    todo = pending(mmaps, targets, map_id)
    base = expand(commands["mmaps_generator"], args.wow, run, output, args.bin, args.threads)
    if args.rows or args.cols:
        runs = [[*base, "--tile", f"{x},{y}"] for x, y in todo]
    else:
        runs = [base] if todo else []
    metrics["stages"]["mmaps_generator"] = [measured(argv, run, log) for argv in runs]
    complete(mmaps, map_id)
    atomic_write(root / f"trinity{map_id}.metrics.json", json.dumps(metrics, indent=2, sort_keys=True) + "\n")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--wow", type=Path, required=True)
    parser.add_argument("--product", required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--bin", type=Path, required=True, help="directory holding the four TrinityCore tools")
    parser.add_argument("--maps", type=int, nargs="+", required=True)
    parser.add_argument("--threads", type=int, default=8)
    parser.add_argument("--rows", nargs=2, type=int)
    parser.add_argument("--cols", nargs=2, type=int)
    parser.add_argument("--rev", default=PINNED_REV, help="TrinityCore commit the binaries were built from")
    parser.add_argument("--patch", type=Path, action="append", help="each patch applied to that commit (the pins)")
    args = parser.parse_args()
    args.patch = args.patch or list(PATCHES)
    if args.threads < 1:
        parser.error("--threads must be positive")
    for bounds in (args.rows, args.cols):
        if bounds and not 0 <= bounds[0] <= bounds[1] <= 63:
            parser.error("crop bounds must be ordered within 0..63")
    if len(set(args.maps)) != len(args.maps) or any(not 0 <= m <= 9999 for m in args.maps):
        parser.error("map IDs must be distinct and within 0..9999")
    args.wow, args.out, args.bin = args.wow.resolve(), args.out.resolve(), args.bin.resolve()
    if args.out == args.wow or args.wow in args.out.parents:
        parser.error("--out must be outside the game installation")
    build = active_build(args.wow, args.product)
    for map_id in args.maps:
        bake_map(args, map_id, build)


if __name__ == "__main__":
    main()
