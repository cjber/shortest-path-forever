#!/usr/bin/env python3
"""Imports a finished mesh pack into the checkout and regenerates what is baked from it.

    python3 tools/baker/mesh_import.py PACK [--offline]    # PACK holds Mesh/ and Data/MeshIndex.lua (mesh_bake --root)

Replaces Mesh/ and Data/MeshIndex.lua with the pack's and rewrites .pkgmeta's move-folders (mesh_blocks.import_pack),
then, from the checkout's own copy, so the data matches the pack that ships: Data/Walks.lua (tools/bake_mesh_walks.lua),
Data/WalkZones.lua (tools/bake_walk_zones.lua, which reads the walks' keys), and Data/Heights.lua and
Data/IdleSpawns.lua (tools/gen_heights.py).
"""

import argparse
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import mesh_blocks  # noqa: E402
from forever_tools.fsio import atomic_write  # noqa: E402

REPO = Path(__file__).resolve().parents[2]


def lua(root, script, *args):
    return subprocess.run(["luajit", script, *args], cwd=root, check=True, capture_output=True).stdout


def regenerate(root, offline):
    """Data/Walks.lua, then Data/WalkZones.lua (which reads it), then the heights, from the pack in `root`."""
    atomic_write(root / "Data" / "Walks.lua", lua(root, "tools/bake_mesh_walks.lua", "."))
    atomic_write(root / "Data" / "WalkZones.lua", lua(root, "tools/bake_walk_zones.lua"))
    command = [sys.executable, "tools/gen_heights.py", "."] + (["--offline"] if offline else [])
    subprocess.run(command, cwd=root, check=True)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("pack", type=Path)
    ap.add_argument("--root", type=Path, default=REPO, help="the checkout; default this one")
    ap.add_argument("--offline", action="store_true", help="gen_heights.py from its cache")
    args = ap.parse_args()
    names = mesh_blocks.import_pack(args.pack, args.root)
    print(f"{args.root}: {len(names)} blocks imported")
    regenerate(args.root, args.offline)


if __name__ == "__main__":
    main()
