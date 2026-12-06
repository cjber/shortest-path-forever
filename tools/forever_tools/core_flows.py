"""The core-flows check (WFA-41): an addon's AGENTS.md names the flows players rely on, each with its scenario.

`## Core flows` holds one bullet per flow; each bullet ends in one backticked path to an existing
`tests/sim/<name>_scenario.lua`, the forever_sim scenario that walks the flow through the player's normal entry
point. The list ends at the first line that is neither a bullet, its indented continuation nor blank. The check fails
when the section is missing or holds fewer than 3 or more than 8 flows, or a bullet does not end in exactly one
backticked path, names a path outside `tests/sim/*_scenario.lua`, or names a file that does not exist or resolves
outside the addon.

    python3 -m tools.forever_tools.core_flows
    python3 -m tools.forever_tools.core_flows --root . --addon addon/KilnForever   # AGENTS.md here, tests/sim there
"""

import argparse
import re
from pathlib import Path

SECTION = "## Core flows"
SCENARIO = re.compile(r"tests/sim/[A-Za-z0-9_.-]+_scenario\.lua")
BACKTICKED = re.compile(r"`([^`]*)`")
MIN_FLOWS, MAX_FLOWS = 3, 8


def bullets(text: str) -> list[str] | None:
    """The section's bullets, each with its wrapped lines joined; None when the section is missing."""
    lines = text.splitlines()
    try:
        start = lines.index(SECTION) + 1
    except ValueError:
        return None
    found: list[str] = []
    for line in lines[start:]:
        if line.startswith("- "):
            found.append(line[2:].strip())
        elif not line.strip():
            continue
        elif found and line[0] in " \t":
            found[-1] += " " + line.strip()
        elif found or line.startswith("#"):
            break
    return found


def check(root: Path, addon: Path | None = None) -> list[str]:
    """Problems with `root`'s AGENTS.md; the scenarios are looked up under `addon` (default `root`)."""
    addon = (addon or root).resolve()
    path = root / "AGENTS.md"
    if not path.is_file():
        return ["AGENTS.md: missing, so there is no `## Core flows` section (WFA-41)"]
    flows = bullets(path.read_text(encoding="utf-8"))
    if flows is None:
        return [f"AGENTS.md: no `{SECTION}` section (WFA-41)"]
    if not MIN_FLOWS <= len(flows) <= MAX_FLOWS:
        return [f"AGENTS.md: `{SECTION}` lists {len(flows)} flows; WFA-41 asks for {MIN_FLOWS} to {MAX_FLOWS}"]
    problems = []
    for flow in flows:
        # Earlier spans are the flow's own inline code (`/fg`, a setting name); the last one is its scenario.
        spans = BACKTICKED.findall(flow)
        label = flow[:60]
        if not spans or not flow.endswith(f"`{spans[-1]}`") or any("tests/sim/" in span for span in spans[:-1]):
            problems.append(f"AGENTS.md core flow {label!r}: end the bullet with exactly one backticked scenario path")
        elif not SCENARIO.fullmatch(spans[-1]):
            problems.append(f"AGENTS.md core flow {label!r}: {spans[-1]!r} is not a tests/sim/*_scenario.lua path")
        else:
            scenario = (addon / spans[-1]).resolve()
            if not scenario.is_relative_to(addon):
                problems.append(f"AGENTS.md core flow {label!r}: {spans[-1]} resolves outside the addon")
            elif not scenario.is_file():
                problems.append(f"AGENTS.md core flow {label!r}: {spans[-1]} does not exist")
    return problems


def run(root: Path, addon: Path | None = None) -> int:
    root = root.resolve()
    problems = check(root, addon)
    for problem in problems:
        print(problem)
    if not problems:
        count = len(bullets((root / "AGENTS.md").read_text(encoding="utf-8")) or [])
        print(f"Core flows check: {count} flows, each with its scenario")
    return int(bool(problems))


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--root", type=Path, default=Path.cwd(), help="the folder holding AGENTS.md (default: here)")
    parser.add_argument("--addon", type=Path, help="the folder holding tests/sim (default: the root)")
    options = parser.parse_args(argv)
    return run(options.root, options.addon)


if __name__ == "__main__":
    raise SystemExit(main())
