#!/usr/bin/env python3
"""Times the ingame bench for this tree and for a base tree on one machine, alternating runs, and reports medians.

    python3 tools/bench_compare.py --base DIR [--runs 5]

Each pair's time to a followable route (client seconds) and worst moving frame (real ms) are the median of the runs.
The run fails when this tree misses the bar (followable under 3.5 client seconds, worst moving frame under 3 ms) or
takes longer to a followable route than the base by more than REGRESSION. Both trees run here, so a slow host moves
both; no number is fitted to one machine. The bench's own strict assertions stay off: one noisy run must not decide.
"""

import argparse
import os
import re
import statistics
import subprocess
import sys

FOLLOWABLE_BAR = 3.5
FRAME_BAR = 3.0
REGRESSION = 1.10

PAIR = re.compile(r"^(?P<pair>\S.*?): \d+ searches .*?(?P<moving>[\d.]+) ms worst moving frame")
CLIENT = re.compile(r"^\s+client seconds: .*?(?P<followable>[\d.]+) to first followable")


def run(root: str) -> dict[str, tuple[float, float]]:
    """One bench run's (followable, worst moving frame) per pair, with the bench run from this tree on `root`."""
    env = {k: v for k, v in os.environ.items() if k != "SPF_BENCH_STRICT"}
    done = subprocess.run(
        ["luajit", "-joff", "tests/journey_bench.lua", root, "ingame"], capture_output=True, text=True, env=env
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
    args = parser.parse_args()
    head_runs, base_runs = [], []
    for _ in range(args.runs):
        base_runs.append(run(args.base))
        head_runs.append(run("."))
    head, base = median(head_runs), median(base_runs)
    lines = [
        f"### Ingame bench, median of {args.runs} runs each on this runner",
        "",
        f"Bar: followable under {FOLLOWABLE_BAR} client s, worst moving frame under {FRAME_BAR} ms.",
        "",
        "| pair | base followable s | this followable s | base moving frame ms | this moving frame ms |",
        "|---|---|---|---|---|",
    ]
    failures = []
    for pair, (follow, frame) in head.items():
        base_follow, base_frame = base.get(pair, (float("nan"), float("nan")))
        lines.append(f"| {pair} | {base_follow:.1f} | {follow:.1f} | {base_frame:.2f} | {frame:.2f} |")
        if follow >= FOLLOWABLE_BAR:
            failures.append(f"{pair}: followable {follow:.1f} s is over {FOLLOWABLE_BAR}")
        if frame >= FRAME_BAR:
            failures.append(f"{pair}: worst moving frame {frame:.2f} ms is over {FRAME_BAR}")
        if follow > base_follow * REGRESSION:
            failures.append(f"{pair}: followable {follow:.1f} s against {base_follow:.1f} s on the base")
    lines += ["", *(f"- FAIL {f}" for f in failures)] if failures else ["", "Bar met, no regression against the base."]
    text = "\n".join(lines)
    print(text)
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(summary, "a", encoding="utf-8") as handle:
            handle.write(text + "\n")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
