"""Regenerate every generated file in a tree from the pinned inputs.

The one list of generators: `check_generated.py` runs it in scratch copies to prove the committed files current, and
the refresh workflow runs it in the checkout to write them.
"""

import argparse
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DATA = (
    "Data/Routes.lua",
    "Data/Transports.lua",
    "Data/Taxi.lua",
    "Data/Portals.lua",
    "Data/Retail/Portals.lua",
    "Data/Retail/Conditions.lua",
    "Data/Retail/FlightRegions.lua",
    "Data/Retail/Teleports.lua",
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


def regenerate(root, offline):
    for name in DATA:
        (root / name).unlink()
    mode = ["--offline"] if offline else []
    run(root, sys.executable, "tools/gen_routes.py", *mode)
    run(root, sys.executable, "tools/gen_transit.py", *mode)
    run(root, sys.executable, "tools/gen_retail.py", *mode)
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


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--offline", action="store_true", help="require existing tools/.cache inputs")
    regenerate(ROOT, parser.parse_args().offline)
