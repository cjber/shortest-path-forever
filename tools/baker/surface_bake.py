"""Bake every raw tile of the given maps into compiled surface builds, one process per tile, in parallel.

A tile starts only while the machine can hold it: every running tile may grow to the per-tile address-space cap, and
MemAvailable must stay above the floor even if they all do. Tiles already written are skipped, so a stopped bake
resumes where it was; each tile's own output goes to OUTDIR/MAP/RR_CC.log and one line per tile, with its seconds and
peak resident memory, to OUTDIR/bake.log.

    python3 tools/baker/surface_bake.py RAWDIR OUTDIR --maps 0 1 2991 [--lanes 4] [--floor-gb 6] [--cap-mb 2930]
"""

import argparse
import os
import resource
import signal
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import surface_build  # noqa: E402

GB = 1 << 30
MB = 1 << 20
POLL_S = 2  # how often a full machine is looked at again while no tile of ours has finished


def mem_available():
    """Bytes the kernel reports as available for new work."""
    for line in Path("/proc/meminfo").read_text().splitlines():
        if line.startswith("MemAvailable:"):
            return int(line.split()[1]) * 1024
    raise RuntimeError("/proc/meminfo has no MemAvailable")


def resident(pid):
    """Bytes a running tile holds now (0 once it has exited)."""
    try:
        for line in Path(f"/proc/{pid}/status").read_text().splitlines():
            if line.startswith("VmRSS:"):
                return int(line.split()[1]) * 1024
    except FileNotFoundError:
        pass
    return 0


def pending_tiles(raw_dir, out_dir, maps):
    """(map, row, col, output) for every raw tile without an output yet, largest first so the long ones start early."""
    tiles = []
    for map_id in maps:
        for path in (Path(raw_dir) / str(map_id)).glob("*.rawtri"):
            row, col = (int(v) for v in path.stem.split("_"))
            out = Path(out_dir) / str(map_id) / f"{path.stem}.surf"
            if not out.exists():
                tiles.append((path.stat().st_size, map_id, row, col, out))
    tiles.sort(key=lambda tile: -tile[0])
    return [tile[1:] for tile in tiles]


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("raw_dir")
    parser.add_argument("out_dir")
    parser.add_argument("--maps", type=int, nargs="+", required=True)
    parser.add_argument("--lanes", type=int, default=os.cpu_count(), help="most tiles at once")
    parser.add_argument(
        "--floor-gb", type=float, default=6.0, help="MemAvailable kept free if every tile grows to its cap"
    )
    parser.add_argument("--cap-mb", type=int, default=2930, help="address-space cap per tile (ulimit -v)")
    args = parser.parse_args()
    cap, floor = args.cap_mb * MB, int(args.floor_gb * GB)
    binary = surface_build.binary()  # compiled once, before any lane starts
    tiles = pending_tiles(args.raw_dir, args.out_dir, args.maps)
    total = len(tiles)
    print(f"{total} tiles to build", flush=True)
    Path(args.out_dir).mkdir(parents=True, exist_ok=True)
    log = open(Path(args.out_dir) / "bake.log", "a")

    def limit():
        resource.setrlimit(resource.RLIMIT_AS, (cap, cap))

    running = {}  # pid: (Popen, map, row, col, output, start)
    failed, done = [], 0
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(128 + signal.SIGTERM))
    try:
        while tiles or running:
            growth = sum(cap - resident(pid) for pid in running)
            if tiles and len(running) < args.lanes and mem_available() - floor >= growth + cap:
                map_id, row, col, out = tiles.pop(0)
                out.parent.mkdir(parents=True, exist_ok=True)
                with open(out.with_suffix(".log"), "w") as tile_log:
                    proc = subprocess.Popen(
                        [binary, args.raw_dir, str(map_id), str(row), str(col), out],
                        stdout=tile_log,
                        stderr=subprocess.STDOUT,
                        preexec_fn=limit,
                    )
                running[proc.pid] = (proc, map_id, row, col, out, time.monotonic())
                continue
            if not running:  # the memory is held by others: look again until it frees
                print(f"waiting for {(cap + floor - mem_available()) / GB:.1f} GB more MemAvailable", flush=True)
                time.sleep(POLL_S)
                continue
            pid, status, usage = os.wait4(-1, 0 if not tiles or len(running) >= args.lanes else os.WNOHANG)
            if pid == 0:
                time.sleep(POLL_S)
                continue
            proc, map_id, row, col, _, start = running.pop(pid)
            proc.returncode = os.waitstatus_to_exitcode(status)
            seconds, peak_mb = time.monotonic() - start, usage.ru_maxrss / 1024
            done += 1
            if proc.returncode:
                failed.append((map_id, row, col))
            line = f"{map_id}\t{row:02d}_{col:02d}\texit {proc.returncode}\t{seconds:.1f} s\tpeak {peak_mb:.0f} MB"
            print(f"[{done}/{total}] {line}", flush=True)
            log.write(line + "\n")
            log.flush()
    finally:
        for proc, _, _, _, out, _ in running.values():
            proc.kill()
            proc.wait()
            Path(f"{out}.tmp").unlink(missing_ok=True)  # the partial output a stopped tile leaves
        log.close()
    if failed:
        print(f"{len(failed)} tiles failed: {failed}; run again to retry them", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
