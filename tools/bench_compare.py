#!/usr/bin/env python3
"""Times the ingame bench for this tree and for a base tree on one machine, alternating runs, and reports medians.

    python3 tools/bench_compare.py --base DIR [--runs 5]

Each pair's time to a followable route (client seconds) and worst moving frame (real ms) are the median of the runs.
The run fails when this tree is more than TOLERANCE slower than the base to a followable route, or, with
--strict-frames, when its worst moving frame is over 3 ms. The client-second model follows the host's speed, so the
followable bar is relative to the base run on the same host. A shared runner is too noisy to hold a real-millisecond
frame budget, so CI reports the frames and a quiet local run enforces them.
The bench's own strict assertions stay off: one noisy run must not decide.
Each tree runs its own bench and driver from its own checkout, so a module this tree adds to the driver is not looked
for in a base without it. A pair the base's bench does not time has no base to be slower than, and is reported only.
"""

import argparse
import os
import re
import statistics
import subprocess
import sys

# The runner's measured run-to-run noise on the followable time.
TOLERANCE = 0.10
FRAME_BAR = 3.0

PAIR = re.compile(r"^(?P<pair>\S.*?): \d+ searches .*?(?P<moving>[\d.]+) ms worst moving frame")
CLIENT = re.compile(r"^\s+client seconds: .*?(?P<followable>[\d.]+) to first followable")


def run(root: str) -> dict[str, tuple[float, float]]:
    """One bench run's (followable, worst moving frame) per pair, with `root`'s own bench run in `root`."""
    env = {k: v for k, v in os.environ.items() if k != "SPF_BENCH_STRICT"}
    # The ForeverCore checkout is named from the caller's directory, and the bench runs in `root`.
    if core := env.get("FOREVER_CORE"):
        env["FOREVER_CORE"] = os.path.abspath(core)
    done = subprocess.run(
        ["luajit", "-joff", "tests/journey_bench.lua", ".", "ingame"], capture_output=True, text=True, env=env, cwd=root
    )
    if done.returncode:
        sys.exit(f"the bench failed on {root}:\n{done.stdout}{done.stderr}")
    out = done.stdout
    results, pair, moving = {}, None, 0.0
    for line in out.splitlines():
        if m := PAIR.match(line):
            pair, moving = m["pair"], float(m["moving"])
        elif (m := CLIENT.match(line)) and pair:
            results[pair] = (float(m["followable"]), moving)
    if not results:
        sys.exit(f"no pair timed for {root}:\n{out}")
    return results


def median(runs: list[dict[str, tuple[float, float]]]) -> dict[str, tuple[float, float]]:
    return {
        pair: (
            statistics.median(r[pair][0] for r in runs),
            statistics.median(r[pair][1] for r in runs),
        )
        for pair in runs[0]
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--base", required=True, help="a checkout of the base branch")
    parser.add_argument("--runs", type=int, default=5)
    parser.add_argument("--strict-frames", action="store_true", help="fail on a worst moving frame over 3 ms")
    args = parser.parse_args()
    head_runs, base_runs = [], []
    for _ in range(args.runs):
        base_runs.append(run(args.base))
        head_runs.append(run("."))
    head, base = median(head_runs), median(base_runs)
    lines = [
        f"### Ingame bench, median of {args.runs} runs each on this runner",
        "",
        f"Bar: followable no more than {TOLERANCE:.0%} slower than the base, "
        f"worst moving frame under {FRAME_BAR} ms with --strict-frames.",
        "",
        "| pair | base followable s | this followable s | base moving frame ms | this moving frame ms |",
        "|---|---|---|---|---|",
    ]
    failures = []
    for pair, (follow, frame) in head.items():
        base_follow, base_frame = base.get(pair, (float("nan"), float("nan")))
        lines.append(f"| {pair} | {base_follow:.1f} | {follow:.1f} | {base_frame:.2f} | {frame:.2f} |")
        if args.strict_frames and frame >= FRAME_BAR:
            failures.append(f"{pair}: worst moving frame {frame:.2f} ms is over {FRAME_BAR}")
        if pair in base and not follow <= base_follow * (1 + TOLERANCE):
            failures.append(
                f"{pair}: followable {follow:.1f} s is over {TOLERANCE:.0%} slower than the base's {base_follow:.1f} s"
            )
    lines += ["", *(f"- FAIL {f}" for f in failures)] if failures else ["", "Bar met."]
    text = "\n".join(lines)
    print(text)
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(summary, "a", encoding="utf-8") as handle:
            handle.write(text + "\n")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
