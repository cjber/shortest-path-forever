"""Regenerate pinned data in a scratch tree and reject stale or unstable output."""

import argparse
import subprocess
import sys
from pathlib import Path

try:
    from tools.forever_tools.generated import check_generated
except ModuleNotFoundError:
    from forever_tools.generated import check_generated

ROOT = Path(__file__).resolve().parent.parent
DATA = (
    "Data/Routes.lua",
    "Data/Transports.lua",
    "Data/Taxi.lua",
    "Data/Portals.lua",
    "Data/Teleports.lua",
    "Data/Zones.lua",
    "Data/TownAreas.lua",
    "Data/Services.lua",
    "Data/Walks.lua",
    "Data/WalkZones.lua",
    "Data/RoadEdges.lua",
    "Data/Heights.lua",
    "Data/IdleSpawns.lua",
    "Data/SpellTargets.lua",
    "Data/TravelSpeeds.lua",
    "Locales/phrases.txt",
)


def run(root, *command, output=None):
    if output is None:
        subprocess.run(command, cwd=root, check=True)
    else:
        with (root / output).open("wb") as stream:
            subprocess.run(command, cwd=root, stdout=stream, check=True)


def outputs(root):
    files = {*DATA, ".pkgmeta", "Nav/Nav.xml"}
    files.update(str(path.relative_to(root)) for path in (root / "Data").glob("*.lua"))
    files.update(str(path.relative_to(root)) for path in root.glob("Nav/*.lua"))
    files.update(str(path.relative_to(root)) for path in root.glob("**/*.toc"))
    return {name: (root / name).read_bytes() for name in sorted(files)}


def regenerate(root, offline):
    for name in DATA:
        (root / name).unlink()
    mode = ["--offline"] if offline else []
    run(root, sys.executable, "tools/gen_routes.py", *mode)
    run(root, sys.executable, "tools/gen_transit.py", *mode)
    run(root, sys.executable, "tools/gen_towns.py", *mode)
    run(root, sys.executable, "tools/gen_services.py", *mode)
    run(root, sys.executable, "tools/gen_targets.py", *mode)
    run(root, sys.executable, "tools/gen_speeds.py", *mode)
    run(root, "luajit", "tools/bake_walks.lua", output="Data/Walks.lua")
    run(root, "luajit", "tools/bake_walk_zones.lua", output="Data/WalkZones.lua")
    run(root, "luajit", "tools/bake_roads.lua", output="Data/RoadEdges.lua")
    run(root, sys.executable, "tools/pack_nav.py")
    run(root, sys.executable, "tools/gen_heights.py", *mode)
    run(root, sys.executable, "tools/phrases.py", output="Locales/phrases.txt")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--offline", action="store_true", help="require existing tools/.cache inputs")
    args = parser.parse_args()
    check_generated(
        ROOT,
        outputs=outputs,
        regenerate=regenerate,
        offline=args.offline,
        success="Generated data, walking costs, nav packing and phrases are current and reproducible.",
        prefix="spf-regenerate-",
    )


if __name__ == "__main__":
    main()
