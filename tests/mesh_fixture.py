"""Reference walks for the mesh crop fixture: tools/nav_reference.py's Detour walks over the crop, written as
OUT/pairs.tsv for tests/mesh_crop_spec.lua to score the runtime on. The tiles themselves come from the baker:

    NAV_MM=<extract>/trinity0/mmaps python3 tools/baker/mesh_gen.py bake OUT --rows 52 55 --cols 31 35   # OUT/lua
    NAV_MM=<extract>/trinity0/mmaps python3 tests/mesh_fixture.py OUT                                  # OUT/pairs.tsv
    MESH_CROP=OUT luajit tests/mesh_crop_spec.lua
"""

import argparse
import math
import random
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import nav_reference  # noqa: E402

MAP = 0
CROP = [(r, c) for r in range(52, 56) for c in range(31, 36)]


def pairs(out, count=40, seed=1):
    """Reference walks between poly centroids 150 to 1800 yd apart, and two long ones near 1500 and 2400 yd, tagged
    with whether the walk crosses steep ground or follows a drop."""
    graph = nav_reference.load(MAP, CROP)
    rng = random.Random(seed)
    keys = sorted(k for k, p in graph.polys.items() if not p["steep"])

    def centroid(k):
        pts = graph.polys[k]["pts"]
        return tuple(sum(q[i] for q in pts) / len(pts) for i in range(3))

    def line(a, b, tag=""):
        walk = graph.walk(a, b)
        if not walk:
            return " ".join(f"{v:.3f}" for v in (*a, *b)) + " - 0 -" + tag
        steep = any(graph.polys[u]["steep"] for u in walk.polys)
        drop = any(w not in graph.adj.get(u, ()) for u, w in zip(walk.polys, walk.polys[1:], strict=False))
        tags = ",".join(t for t, on in (("steep", steep), ("drop", drop)) if on) or "-"
        return " ".join(f"{v:.3f}" for v in (*a, *b)) + f" {walk.length:.3f} {len(walk.polys)} {tags}{tag}"

    lines = []
    while len(lines) < count:
        a, b = centroid(rng.choice(keys)), centroid(rng.choice(keys))
        if 150 < math.dist(a[:2], b[:2]) < 1800:
            lines.append(line(a, b))
    for want in (1500, 2400):
        while True:
            a, b = centroid(rng.choice(keys)), centroid(rng.choice(keys))
            d = math.dist(a[:2], b[:2])
            if want - 50 < d < want + 50:
                walked = line(a, b, f",long{want}")
                if " - 0 " not in walked:
                    lines.append(walked)
                    break
    (out / "pairs.tsv").write_text("\n".join(lines) + "\n")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("out")
    out = Path(ap.parse_args().out)
    out.mkdir(parents=True, exist_ok=True)
    pairs(out)


if __name__ == "__main__":
    main()
