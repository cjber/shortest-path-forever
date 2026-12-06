#!/usr/bin/env python3
"""Imports a finished mesh pack into the checkout and regenerates what is baked from it.

    python3 tools/baker/mesh_import.py PACK [--offline] [--jobs N]  # PACK: Mesh/, Data/MeshIndex.lua (mesh_bake --root)

Replaces Mesh/ and Data/MeshIndex.lua with the pack's and rewrites .pkgmeta's move-folders (mesh_blocks.import_pack),
then, from the checkout's own copy, so the data matches the pack that ships: Data/Walks.lua (tools/bake_mesh_walks.lua),
Data/WalkZones.lua (tools/bake_walk_zones.lua, which reads the walks' keys), Data/MeshCoarse.lua (coarse below), and
Data/Heights.lua and Data/IdleSpawns.lua (tools/gen_heights.py).
"""

import argparse
import re
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import mesh_blocks  # noqa: E402
import mesh_finish  # noqa: E402
from forever_tools.fsio import atomic_write  # noqa: E402

REPO = Path(__file__).resolve().parents[2]


def lua(root, script, *args):
    return subprocess.run(["luajit", script, *args], cwd=root, check=True, stdout=subprocess.PIPE).stdout


def coarse(baked):
    """Data/MeshCoarse.lua from tools/bake_mesh_coarse.lua's output: each map's layer as one zlib stream, a map with no
    entrances left out (nothing to search)."""
    out, at = [b"ShortestPathForeverMeshCoarse = {\n"], 0
    while at < len(baked):
        m = re.compile(rb"map (\d+) (\d+)\n").match(baked, at)
        size, at = int(m[2]), m.end()
        blob, at = baked[at : at + size], at + size
        squares = int.from_bytes(blob[:2], "little")
        if any(blob[4 + 4 * i : 6 + 4 * i] != b"\0\0" for i in range(squares)):
            out.append(b'\t[%s] = "%s",\n' % (m[1], mesh_blocks.literal(mesh_finish.pack(blob))))
    return b"".join(out) + b"}\n"


def regenerate(root, offline, jobs=1):
    """From the pack in `root`: Data/Walks.lua (its batches over `jobs` processes), then Data/WalkZones.lua (which
    reads it), the long-range layer, and the heights."""
    atomic_write(root / "Data" / "Walks.lua", lua(root, "tools/bake_mesh_walks.lua", ".", str(jobs)))
    atomic_write(root / "Data" / "WalkZones.lua", lua(root, "tools/bake_walk_zones.lua"))
    atomic_write(root / "Data" / "MeshCoarse.lua", coarse(lua(root, "tools/bake_mesh_coarse.lua", ".")))
    command = [sys.executable, "tools/gen_heights.py", "."] + (["--offline"] if offline else [])
    subprocess.run(command, cwd=root, check=True)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("pack", type=Path)
    ap.add_argument("--root", type=Path, default=REPO, help="the checkout; default this one")
    ap.add_argument("--offline", action="store_true", help="gen_heights.py from its cache")
    ap.add_argument("--jobs", type=int, default=1, help="processes for the walks' batches")
    args = ap.parse_args()
    names = mesh_blocks.import_pack(args.pack, args.root)
    print(f"{args.root}: {len(names)} blocks imported")
    regenerate(args.root, args.offline, args.jobs)


if __name__ == "__main__":
    main()
