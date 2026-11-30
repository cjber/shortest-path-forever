"""Reference walks for the runtime prototype: random point pairs on the crop, walked by tools/nav_reference.py.

    NAV_MM=<extract>/trinity0/mmaps python3 tools/mesh_proto/reference.py OUT.tsv [PAIRS] [SEED]

Writes one line per pair: x1 y1 z1 x2 y2 z2 length polys ("-" for length when the navmesh has no walk). The points are
poly centroids, so a pair is two places a player can stand.
"""

import os
import random
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import nav_reference  # noqa: E402


def main():
    out, pairs = sys.argv[1], int(sys.argv[2]) if len(sys.argv) > 2 else 40
    rng = random.Random(int(sys.argv[3]) if len(sys.argv) > 3 else 1)
    graph = nav_reference.load(0, [(r, c) for r in range(52, 56) for c in range(31, 36)])
    keys = sorted(k for k, p in graph.polys.items() if not p["steep"])
    lines = []
    while len(lines) < pairs:
        ka, kb = rng.choice(keys), rng.choice(keys)
        a = tuple(sum(q[i] for q in graph.polys[ka]["pts"]) / len(graph.polys[ka]["pts"]) for i in range(3))
        b = tuple(sum(q[i] for q in graph.polys[kb]["pts"]) / len(graph.polys[kb]["pts"]) for i in range(3))
        if not 150 < ((a[0] - b[0]) ** 2 + (a[1] - b[1]) ** 2) ** 0.5 < 1800:
            continue
        walk = graph.walk(a, b)
        lines.append(" ".join(f"{v:.3f}" for v in (*a, *b)) + (f" {walk.length:.3f} {len(walk.polys)}" if walk else " - 0"))
    Path(out).write_text("\n".join(lines) + "\n")


if __name__ == "__main__":
    main()
