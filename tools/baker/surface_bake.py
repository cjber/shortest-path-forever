"""Bake every raw tile of the given maps into compiled surface builds, one process per tile, in parallel.

A tile starts only while the machine can hold it: every running tile may grow to the per-tile address-space cap, and
MemAvailable must stay above the floor even if they all do. Tiles already written are skipped, so a stopped bake
resumes where it was if the raw inputs and the compiled builder match. Each tile's own output goes to
OUTDIR/MAP/RR_CC.log and one line per tile, with its seconds and peak resident memory, to OUTDIR/bake.log.

    python3 tools/baker/surface_bake.py RAWDIR OUTDIR --maps 0 1 2991 [--lanes 4] [--floor-gb 6] [--cap-mb 2930]
"""

import argparse
import hashlib
import os
import resource
import signal
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
import surface_build  # noqa: E402
from forever_tools.fsio import atomic_write  # noqa: E402

from tools.baker import raw_extract  # noqa: E402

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


def verify_inputs(raw_dir, out_dir, maps, binary):
    """Bind each map's surfaces to the builder and every raw tile its neighbours can read."""
    with binary.open("rb") as stream:
        builder = hashlib.file_digest(stream, "sha256")
    for map_id in sorted(set(maps)):
        source = Path(raw_dir) / str(map_id)
        target = Path(out_dir) / str(map_id)
        sources = sorted(source.glob("*.rawtri"))
        if not sources:
            sys.exit(f"{source} has no raw tiles")
        digest = builder.copy()
        for path in sources:
            try:
                raw_extract.check_grid(path)
            except ValueError as error:
                sys.exit(str(error))
            with path.open("rb") as stream:
                digest.update(path.name.encode() + b"\0")
                digest.update(hashlib.file_digest(stream, "sha256").digest())
        stamp, value = target / ".raw-inputs", digest.hexdigest().encode()
        if stamp.exists():
            if stamp.read_bytes() != value:
                sys.exit(f"{target} has different surface inputs. Use a fresh surface directory.")
        elif any(target.glob("*.surf")):
            sys.exit(f"{target} has unstamped surfaces. Use a fresh surface directory.")
        else:
            target.mkdir(parents=True, exist_ok=True)
            atomic_write(stamp, value)


def pending_tiles(raw_dir, out_dir, maps):
    """(map, row, col, output) for every raw tile without an output yet, largest first so the long ones start early."""
    tiles = []
    for map_id in dict.fromkeys(maps):
        for path in (Path(raw_dir) / str(map_id)).glob("*.rawtri"):
            row, col = (int(v) for v in path.stem.split("_"))
            out = Path(out_dir) / str(map_id) / f"{path.stem}.surf"
            if not surface_build.current(out):
                tiles.append((path.stat().st_size, map_id, row, col, out))
    tiles.sort(key=lambda tile: -tile[0])
    return [tile[1:] for tile in tiles]


def run(jobs, lanes, floor, cap, log_path, reserve=0):
    """Run each job (label, argv, out) as its own process under the address-space cap, its output to out's .log, at
    most `lanes` at once, and start one only while MemAvailable would stay above `floor` even if every running job grew
    to cap + reserve (reserve: what a job's own children may add). One line per finished job, with its seconds and peak
    resident memory, goes to stdout and log_path. A stopped run kills its jobs and removes their out.tmp. Returns the
    labels of the jobs that failed."""
    total, need = len(jobs), cap + reserve
    log = open(log_path, "a")

    def limit():
        resource.setrlimit(resource.RLIMIT_AS, (cap, cap))

    running = {}  # pid: (Popen, label, output, start)
    failed, done = [], 0
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(128 + signal.SIGTERM))
    try:
        while jobs or running:
            growth = sum(need - resident(pid) for pid in running)
            if jobs and len(running) < lanes and mem_available() - floor >= growth + need:
                label, argv, out = jobs.pop(0)
                out.parent.mkdir(parents=True, exist_ok=True)
                with open(out.with_suffix(".log"), "w") as job_log:
                    proc = subprocess.Popen(argv, stdout=job_log, stderr=subprocess.STDOUT, preexec_fn=limit)
                running[proc.pid] = (proc, label, out, time.monotonic())
                continue
            if not running:  # the memory is held by others: look again until it frees
                print(f"waiting for {(need + floor - mem_available()) / GB:.1f} GB more MemAvailable", flush=True)
                time.sleep(POLL_S)
                continue
            pid, status, usage = os.wait4(-1, 0 if not jobs or len(running) >= lanes else os.WNOHANG)
            if pid == 0:
                time.sleep(POLL_S)
                continue
            proc, label, _, start = running.pop(pid)
            proc.returncode = os.waitstatus_to_exitcode(status)
            seconds, peak_mb = time.monotonic() - start, usage.ru_maxrss / 1024
            done += 1
            if proc.returncode:
                failed.append(label)
            line = f"{label}\texit {proc.returncode}\t{seconds:.1f} s\tpeak {peak_mb:.0f} MB"
            print(f"[{done}/{total}] {line}", flush=True)
            log.write(line + "\n")
            log.flush()
    finally:
        for proc, _, out, _ in running.values():
            proc.kill()
            proc.wait()
            Path(f"{out}.tmp").unlink(missing_ok=True)  # the partial output a stopped job leaves
        log.close()
    return failed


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
    binary = surface_build.binary()  # compiled once, before any lane starts
    verify_inputs(args.raw_dir, args.out_dir, args.maps, binary)
    jobs = [
        (f"{map_id}\t{row:02d}_{col:02d}", [binary, args.raw_dir, str(map_id), str(row), str(col), out], out)
        for map_id, row, col, out in pending_tiles(args.raw_dir, args.out_dir, args.maps)
    ]
    print(f"{len(jobs)} tiles to build", flush=True)
    Path(args.out_dir).mkdir(parents=True, exist_ok=True)
    failed = run(jobs, args.lanes, int(args.floor_gb * GB), args.cap_mb * MB, Path(args.out_dir) / "bake.log")
    if failed:
        print(f"{len(failed)} tiles failed: {failed}; run again to retry them", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
