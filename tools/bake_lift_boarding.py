"""Read static boarding lips for lift cars from the native tiles used by the bundled maps.

python3 tools/bake_lift_boarding.py /path/to/extractor/output
"""

import argparse
import csv
import io
import math
from itertools import chain
from pathlib import Path

from baker import gen_nav
from baker.geometry import height, nearest_point2, plane, poly_distance
from baker.inputs import complete
from forever_tools.fsio import atomic_write

ROOT = Path(__file__).resolve().parents[1]


def landing(stop, polys):
    x, y, z = stop
    best = math.inf
    point = None
    for vertices, water, steep in polys:
        if water or steep:
            continue
        xy = nearest_point2(x, y, [v[:2] for v in vertices])
        if math.dist((x, y), xy) > gen_nav.CS:
            continue
        center = tuple(sum(v[i] for v in vertices) / len(vertices) for i in range(3))
        h = height({"plane": plane(vertices, center)}, *xy)
        distance = poly_distance(stop, vertices)
        if abs(h - z) <= gen_nav.PLAYER_STEP and distance < best:
            best, point = distance, (*xy, h)
    return point


def boardings(bake):
    output = io.StringIO()
    writer = csv.writer(output, lineterminator="\n")
    writer.writerow(("map", "x", "y", "z", "lip_x", "lip_y", "lip_z", "build", "recipe"))
    for map_id in (0, 1):
        directory = bake / f"trinity{map_id}" / "mmaps"
        manifest = complete(directory, map_id)
        with (ROOT / f"Nav/Nav{map_id}.lua").open() as stream:
            header = stream.read(600)
        if manifest["recipe"] not in header or manifest["build"] not in header or manifest["rows"] or manifest["cols"]:
            raise ValueError(f"Expected the full shipped native bake for map {map_id}")
        gen_nav.MM = str(directory)
        gen_nav.configure(map_id)
        cache = {}
        for stop in sorted(set(chain.from_iterable(gen_nav.lifts(map_id)))):
            x, y, _ = stop
            # The same one-cell boarding reach as components(). Only tiles in that box can supply the lip.
            tiles = (
                (r, c)
                for r in range(int(32 - (x + gen_nav.CS) / gen_nav.T), int(32 - (x - gen_nav.CS) / gen_nav.T) + 1)
                for c in range(int(32 - (y + gen_nav.CS) / gen_nav.T), int(32 - (y - gen_nav.CS) / gen_nav.T) + 1)
                if (r, c) in gen_nav.TILES
            )
            nearby = []
            for tile in tiles:
                if tile not in cache:
                    cache[tile] = [p[1:] for p in gen_nav.read_tile(tile)[0]]
                nearby.extend(cache[tile])
            lip = landing(stop, nearby)
            # A car already over standable ground boards in place.
            if lip is not None and lip[:2] != stop[:2]:
                writer.writerow((map_id, *stop, *(round(v, 3) for v in lip), manifest["build"], manifest["recipe"]))
    return output.getvalue()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bake", type=Path)
    args = parser.parse_args()
    atomic_write(ROOT / "tools/lift_boarding.csv", boardings(args.bake))
