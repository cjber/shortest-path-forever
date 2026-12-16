"""Compile and exercise the actual patched ledge-drop helper without needing client data."""

import argparse
import os
import subprocess
import tempfile
from pathlib import Path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("build", type=Path)
    args = parser.parse_args()
    code = (args.source / "src/common/mmaps_common/Generator/TileBuilder.cpp").read_text()
    helper = code.split("// SPF-DROP-BEGIN", 1)[1].split("// SPF-DROP-END", 1)[0]
    includes = [
        "src/common",
        "src/common/Collision",
        "src/common/Collision/Models",
        "src/common/Utilities",
        "src/common/mmaps_common",
        "src/common/mmaps_common/Generator",
        "dep/g3dlite/include",
        "dep/recastnavigation/Detour/Include",
        "dep/recastnavigation/Recast/Include",
    ]
    with tempfile.TemporaryDirectory(prefix="spf-drops-") as directory:
        root = Path(directory)
        (root / "drops.inc").write_text(helper)
        binary = root / "ledge-test"
        subprocess.run(
            [
                os.environ.get("CXX", "c++"),
                "-std=c++20",
                "-O2",
                *(f"-I{args.source / path}" for path in includes),
                "-I",
                str(root),
                str(Path(__file__).with_name("ledge_test.cpp")),
                str(args.build / "dep/recastnavigation/Recast/libRecast.a"),
                str(args.build / "dep/g3dlite/libg3dlib.a"),
                "-lz",
                "-o",
                str(binary),
            ],
            check=True,
        )
        subprocess.run([str(binary)], check=True)


if __name__ == "__main__":
    main()
