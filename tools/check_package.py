#!/usr/bin/env python3
"""Check the packager's output before an upload (forever_tools.package): every file the TOC and XML load ships,
nothing from development does, a licence file and THIRD_PARTY.md do (with README's `## Credits` and THIRD_PARTY's
`## Players`, WFA-10 and WFA-31), and the smoke and core dependency specs pass on the packaged
files.

    printf 'Package check\\n' > .release-notes.md
    <BigWigs packager release.sh> -d -z    # CI: the package job, with the release workflow's pinned packager
    python3 tools/check_package.py
"""

import re
import sys
from pathlib import Path

try:
    from tools.forever_tools import embed, package
except ModuleNotFoundError:
    from forever_tools import embed, package

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools" / "baker"))
import mesh_blocks  # noqa: E402

BLOCKS = re.compile(r"^  ShortestPathForever/Mesh/(\S+): (\S+)$", re.MULTILINE)


def mesh_blocks_of(root):
    """The block addons Data/MeshIndex.lua lists, after checking it (mesh_blocks.read_index), each with its TOC and
    Tiles.lua in the checkout's Mesh/ and moved to the top level by .pkgmeta, and no other folder in Mesh/. A checkout
    without a pack has no index, so the TOC's reference to it fails the package."""
    index = root / "Data" / "MeshIndex.lua"
    if not index.is_file():
        return ()
    # The package step wraps every Lua file the TOC loads in ForeverCore's deferred chunk (forever_tools.embed) first.
    data = index.read_bytes()
    if data.startswith(embed.HEADER) and data.endswith(embed.FOOTER):
        data = data[len(embed.HEADER) : -len(embed.FOOTER)]
    names = mesh_blocks.read_index(data.decode())
    moved = dict(BLOCKS.findall((root / ".pkgmeta").read_text()))
    if moved != {n: n for n in names}:
        raise SystemExit(f".pkgmeta: move-folders must list exactly the indexed blocks, top level: {sorted(names)}")
    for name in names:
        for child in (f"{name}.toc", "Tiles.lua", "LICENSE"):
            if not (root / "Mesh" / name / child).is_file():
                raise SystemExit(f"Mesh/{name}/{child}: missing; the index lists the block")
    extra = sorted(p.name for p in (root / "Mesh").iterdir() if p.name not in names)
    if extra:
        raise SystemExit(f"Mesh/: folders the index does not list: {extra}")
    return tuple(names)


# The smoke spec fetches the pinned Blizzard UI fixture with tools/fetch_blizzard_ui.sh on first run.
POLICY = package.Policy(
    addons=("ShortestPathForever", *mesh_blocks_of(ROOT)),
    specs=(
        "tests/smoke_spec.lua",
        "tests/core_dependency_spec.lua",
        "tests/sim/exercise_scenario.lua",
        "tests/embedded_scenario.lua",
    ),
    support=(
        "tests",
        "tools/fetch_blizzard_ui.sh",
        "tools/forever_sim",
        # The core dependency spec checks the bundled pin against these two.
        "tools/forever-core.txt",
        ".pkgmeta",
    ),
)

if __name__ == "__main__":
    sys.exit(package.main(ROOT, POLICY))
