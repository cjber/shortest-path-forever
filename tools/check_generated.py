"""Regenerate pinned data in a scratch tree and reject stale or unstable output."""

import argparse
from pathlib import Path

try:
    from tools.forever_tools.generated import check_generated
    from tools.regenerate import DATA, regenerate
except ModuleNotFoundError:
    from forever_tools.generated import check_generated
    from regenerate import DATA, regenerate

ROOT = Path(__file__).resolve().parent.parent


def outputs(root):
    files = {*DATA, ".pkgmeta", "Nav/Nav.xml"}
    files.update(str(path.relative_to(root)) for path in (root / "Data").glob("*.lua"))
    files.update(str(path.relative_to(root)) for path in root.glob("Nav/*.lua"))
    files.update(str(path.relative_to(root)) for path in root.glob("**/*.toc"))
    return {name: (root / name).read_bytes() for name in sorted(files)}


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
