"""Reject art drawn outside the Art helpers, where nothing keeps its shape (forever_tools.art)."""

import argparse
import sys
from pathlib import Path

try:
    from tools.forever_tools import art
    from tools.typecheck_coverage import runtime_files
except ModuleNotFoundError:
    from forever_tools import art
    from typecheck_coverage import runtime_files

# The one file that may set art: every helper in it is under spec (tests/art_spec.lua).
HELPERS = frozenset({"UI/Art.lua"})
check = art.check
__all__ = ["HELPERS", "check", "main"]


def main() -> int:
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument("files", nargs="*", type=Path)
    root = Path(__file__).resolve().parent.parent
    # The Mesh child addons and the long-range layer hold only deflated blobs: their bytes are data, never art calls,
    # and a blob can spell a markup pattern by chance.
    mesh, coarse = root / "Mesh", (root / "Data" / "MeshCoarse.lua").resolve()
    code = [f for f in runtime_files(root) if not f.resolve().is_relative_to(mesh) and f.resolve() != coarse]
    files = args.parse_args().files or [*code, *(root / "UI").rglob("*.xml")]
    # art.run skips every path in `helpers`; the vendored files are skipped for the same reason, not exempted as art
    # helpers, so its existence check still finds every one listed.
    return art.run(root, files, HELPERS)


if __name__ == "__main__":
    sys.exit(main())
