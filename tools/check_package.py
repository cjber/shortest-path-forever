#!/usr/bin/env python3
"""Check the packager's output before an upload (forever_tools.package): every file the TOC and XML load ships,
nothing from development does, a licence file and THIRD_PARTY.md do (with README's `## Credits` and THIRD_PARTY's
`## Players`, WFA-10 and WFA-31), and the smoke and core dependency specs pass on the packaged
files.

    printf 'Package check\\n' > .release-notes.md
    <BigWigs packager release.sh> -d -z    # CI: the package job, with the release workflow's pinned packager
    python3 tools/check_package.py
"""

import sys
from pathlib import Path

try:
    from tools.forever_tools import embed, package
except ModuleNotFoundError:
    from forever_tools import embed, package

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools" / "baker"))
import mesh_blocks  # noqa: E402


def validate_mesh(root):
    """Validate the main addon's generated mesh and its TOC load order before packaging."""
    index = root / mesh_blocks.INDEX
    if not index.is_file():
        return
    data = index.read_bytes()
    if data.startswith(embed.HEADER) and data.endswith(embed.FOOTER):
        data = data[len(embed.HEADER) : -len(embed.FOOTER)]
    try:
        mesh_blocks.validate_pack(root, data.decode())
    except ValueError as error:
        raise SystemExit(str(error)) from error
    toc = (root / "ShortestPathForever.toc").read_text().replace("\\", "/").splitlines()
    if toc.count(mesh_blocks.MANIFEST) != 1 or toc.count(mesh_blocks.INDEX) != 1:
        raise SystemExit("ShortestPathForever.toc: list the mesh index and manifest once each")
    if toc.index(mesh_blocks.MANIFEST) != toc.index(mesh_blocks.INDEX) + 1:
        raise SystemExit("ShortestPathForever.toc: the mesh manifest must immediately follow the index")


# The smoke spec fetches the pinned Blizzard UI fixture with tools/fetch_blizzard_ui.sh on first run.
POLICY = package.Policy(
    addons=("ShortestPathForever",),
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
    validate_mesh(ROOT)
    sys.exit(package.main(ROOT, POLICY))
