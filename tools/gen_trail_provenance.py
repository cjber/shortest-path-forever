"""Classify Polestar levels at coverage cell centres using native polygons and original collision.

Run from the repository root with the complete bake OUT as the argument. Only capital windows
are loaded. Their exposed borders and incoming drops are possible entrances when testing for a sealed layer.
"""

import argparse
import hashlib
import json
import math
import subprocess
from collections import Counter, defaultdict
from dataclasses import dataclass
from itertools import product
from pathlib import Path

from baker import gen_nav as nav
from baker.geometry import height, nearest_point2, plane, point_in_convex
from baker.inputs import complete
from baker.overhead import ClusterSurfaces
from baker.tiles import PLAYER_STEP, load_tile
from baker.walk_reach import WalkReach
from forever_tools.fsio import atomic_write

TABLE = Path("tools/trail_provenance.tsv")
RECORDS = """
local trail = assert(loadfile("tools/trail_records.lua"))()
for map = 0, 1 do
    assert(loadfile("tools/load_nav.lua"))(map, nil, nil, true)
    for _, r in ipairs(trail.records(map, ShortestPathForeverPathData[map])) do
        local city = "other"
        for _, c in ipairs(trail.cities) do
            if c.map == map and (r.x - c.x)^2 + (r.y - c.y)^2 <= c.r^2 then city = c.name end
        end
        print(("%s\t%d\t%d\t%s\t%.17g\t%.17g\t%.2f"):format(city, map, r.k, r.key, r.x, r.y, r.h))
    end
end
"""


def tile(x, y):
    return math.floor(32 - x / nav.T), math.floor(32 - y / nav.T)


@dataclass
class Record:
    cluster: int
    key: str
    x: float
    y: float
    z: float


@dataclass
class Surface:
    raw: int
    node: int
    xy: list
    shape: dict
    flags: int
    area: int


def buckets(x0, x1, y0, y1):
    width = nav.DROP_BUCKET
    return product(
        range(math.floor(x0 / width), math.floor(x1 / width) + 1),
        range(math.floor(y0 / width), math.floor(y1 / width) + 1),
    )


def seam(a, b, axis):
    """Clip the shared edge to positions where the two actual Detour edge heights meet within a step."""
    (p, q), (s, t) = [sorted(edge, key=lambda v: v[axis]) for edge in (a, b)]
    lo, hi = max(p[axis], s[axis]), min(q[axis], t[axis])
    if hi <= lo:
        return None

    def at(p, q, x):
        f = (x - p[axis]) / (q[axis] - p[axis])
        return tuple(v + f * (w - v) for v, w in zip(p, q, strict=True))

    d, e = (at(p, q, x)[2] - at(s, t, x)[2] for x in (lo, hi))
    if min(d, e) > PLAYER_STEP or max(d, e) < -PLAYER_STEP:
        return None
    if d != e:
        bounds = sorted(lo + (hi - lo) * (z - d) / (e - d) for z in (-PLAYER_STEP, PLAYER_STEP))
        lo, hi = max(lo, bounds[0]), min(hi, bounds[1])
    return (at(p, q, lo)[:2], at(p, q, hi)[:2]) if lo < hi else None


class CityMesh:
    def __init__(self, rc_set):
        self.walk = WalkReach()
        self.bins = defaultdict(list)
        self.drops = []
        self.rim = []
        borders = defaultdict(list)
        for rc in sorted(rc_set):
            if rc not in nav.TILES:
                continue
            polys, links, edges, _ = nav.read_tile(rc)
            _, raw, drops = load_tile(nav.TILES[rc])
            offset = len(self.walk.parent)
            loc = {i: offset + n for n, (i, *_) in enumerate(polys)}
            self.walk.add_tile(polys, links, loc, edges)
            for i, pts, _, _ in polys:
                xy = [p[:2] for p in pts]
                xs, ys, zs = zip(*pts, strict=True)
                center = tuple(sum(c) / len(pts) for c in (xs, ys, zs))
                shape = {"plane": plane(pts, center), "zs": (min(zs), max(zs))}
                _, neighbors, flags, area, _ = raw[i]
                surf = Surface(i, loc[i], xy, shape, flags, area)
                for key in buckets(min(xs), max(xs), min(ys), max(ys)):
                    self.bins[key].append(surf)
                for edge, nb in enumerate(neighbors):
                    if nb & 0x8000:
                        p, q = pts[edge], pts[(edge + 1) % len(pts)]
                        axis = 0 if nb & 255 in (0, 4) else 1
                        boundary = round(p[1 - axis] / nav.T)
                        across = list(rc)
                        across[1 - axis] = (32 - boundary) if rc[1 - axis] == 31 - boundary else (31 - boundary)
                        if tuple(across) not in rc_set:
                            self.rim.append((loc[i], max(zs)))
                        borders[axis, boundary].append((rc, loc[i], p, q))
            for pos, radius, _, _ in drops:
                self.drops.append(((pos[2], pos[0], pos[1]), (pos[5], pos[3], pos[4]), radius))
        # An off-mesh landing can cross the window edge without a walking portal.
        # The native generator emits it in the launch tile and bounds the span by its tile border.
        neighbors = {(r + dr, c + dc) for r, c in rc_set for dr, dc in nav.DIRS} - rc_set
        for rc in sorted(neighbors & nav.TILES.keys()):
            for pos, radius, _, _ in load_tile(nav.TILES[rc])[2]:
                land = pos[5], pos[3], pos[4]
                if tile(*land[:2]) in rc_set:
                    self.rim.extend((s.node, land[2]) for s in self.attachments(land, radius))
        for (axis, _), edges in borders.items():
            ordered = sorted(edges, key=lambda e: min(e[2][axis], e[3][axis]))
            for n, (rc, u, p, q) in enumerate(ordered):
                for m in range(n + 1, len(ordered)):
                    other, v, s, t = ordered[m]
                    if min(s[axis], t[axis]) >= max(p[axis], q[axis]):
                        break
                    if rc == other:
                        continue
                    portal = seam((p, q), (s, t), axis)
                    if portal:
                        self.walk.add_border(u, v, portal)

    def at(self, x, y):
        key = next(buckets(x, x, y, y))
        return [(s, height(s.shape, x, y)) for s in self.bins.get(key, ()) if point_in_convex(x, y, s.xy)]

    def attachments(self, point, radius):
        x, y, z = point
        visited = set()
        for key in buckets(x - radius, x + radius, y - radius, y + radius):
            for s in self.bins.get(key, ()):
                if s.node in visited:
                    continue
                visited.add(s.node)
                px, py = nearest_point2(x, y, s.xy)
                if math.hypot(x - px, y - py) <= radius and abs(height(s.shape, px, py) - z) <= PLAYER_STEP:
                    yield s

    def reach(self, records, places):
        # The main component is the largest reciprocal ordinary group containing a known city place.
        fixed = []
        city_seeds = []
        core_tiles = {tile(r.x, r.y) for r in records}
        for point in places:
            for s in self.attachments(point, nav.CS):
                fixed.append((s.node, point[2]))
            if tile(*point[:2]) in core_tiles:
                for s, h in self.at(*point[:2]):
                    if s.area == nav.AREA_GROUND and abs(h - point[2]) <= PLAYER_STEP:
                        root = self.walk.ordinary_group(s.node)
                        city_seeds.append((self.walk.parent[root], point, s.raw, s.node))
        if not city_seeds:
            raise ValueError("no native ordinary city component anchored at a fixed place")
        _, point, raw, main = min(city_seeds)
        self.anchor = (*tile(*point[:2]), raw)
        self.out = self.walk.height_limits([(main, point[2])])
        self.back = self.walk.height_limits([(main, point[2])], reverse=True)
        # For exclusion, admit *every* possible endpoint inside the native radius and step,
        # even an ambiguous or obstructed drop. This cannot certify a one-way arrival as sealed.
        for ledge, land, radius in self.drops:
            for a, b in product(self.attachments(ledge, radius), self.attachments(land, radius)):
                self.walk.add_drop(a.node, ledge[2], b.node, land[2])
        self.possible = self.walk.height_limits(self.rim + fixed + [(main, point[2])])

    def classify(self, row, collision):
        hits = self.at(row.x, row.y)
        near = [(s, h) for s, h in hits if abs(row.z - h) < nav.CLIMB]
        if any(h <= self.out[s.node] + 0.01 for s, h in near):
            return "reachable"
        # A missing, one-way, wet, steep or ambiguous lower surface supplies insufficient evidence.
        if len(near) != 1:
            return "other"
        low, z = near[0]
        if low.area != nav.AREA_GROUND or self.possible[low.node] + 0.01 >= z or self.back[low.node] <= z + 0.01:
            return "other"
        adt = collision.terrain_at(row.x, row.y)
        if adt is None or abs(adt - z) > PLAYER_STEP:
            return "other"
        street = [
            (s, h)
            for s, h in hits
            if s.area == nav.AREA_GROUND
            and h > z + nav.CLIMB
            and self.back[s.node] <= h + 0.01
            and h <= self.out[s.node] + 0.01
        ]
        if len(street) != 1:
            return "other"
        upper, h = street[0]
        faces = [v for v, up in collision.structure_at(row.x, row.y) if up and abs(v - h) <= PLAYER_STEP]
        if not faces:
            return "other"
        face = min(faces, key=lambda v: abs(v - h))
        r, c = tile(row.x, row.y)
        anchor = ",".join(map(str, self.anchor))
        return (
            f"sealed\t{h:.17g}\t{r},{c}\t{low.raw},{low.flags},{z:.6f}\t{adt:.6f}"
            f"\t{upper.raw},{upper.flags}\t{face:.6f}\t{anchor}"
        )


def generate(out):
    stdout = subprocess.check_output(["luajit", "-e", RECORDS], text=True)
    cities = defaultdict(list)
    for line in stdout.splitlines():
        city, map_id, cluster, key, x, y, z = line.split("\t")
        cities[int(map_id), city].append(Record(int(cluster), key, float(x), float(y), float(z)))
    digest = hashlib.sha256(Path("tools/RoadTrails.lua").read_bytes()).hexdigest()
    lines = [
        f"# Generated by tools/gen_trail_provenance.py from RoadTrails.lua sha256 {digest}",
        "# map\tcluster(0-based)\tencoded record\tstatus\tstreet z\ttile"
        "\tlower poly,flags,z\tADT z\tstreet poly,flags\tmodel z\tmain tile,poly",
    ]
    for map_id in (0, 1):
        mm = out / f"trinity{map_id}" / "mmaps"
        manifest = complete(mm, map_id)
        metrics = json.loads((out / f"trinity{map_id}.metrics.json").read_text())
        maps = Path(metrics["scratch"]) / "maps"
        if metrics["build"] != manifest["build"] or metrics["map"] != map_id or not (maps.parent / "vmaps").is_dir():
            raise ValueError("native mesh and original collision must come from the same complete extraction")
        nav.MM = str(mm)
        nav.configure(map_id)
        places = nav.places(map_id) + [p for start, _, stop in nav.hops(map_id) for p in (start, stop)]
        lines.append(f"# map {map_id} build {manifest['build']} recipe {manifest['recipe']}")
        for (m, city), records in sorted(cities.items()):
            if m != map_id:
                continue
            counts = Counter()
            groups = defaultdict(list)
            for row in records:
                groups[tile(row.x, row.y)].append(row)
            if city != "other":
                # Use the surrounding tiles to follow paths leaving and re-entering the capital.
                window = {(r + dr, c + dc) for r, c in groups for dr, dc in product((-1, 0, 1), repeat=2)}
                mesh = CityMesh(window)
                mesh.reach(records, places)
            for rc, local in sorted(groups.items()):
                collision = ClusterSurfaces(maps, map_id, *rc, nav.CELLS) if city != "other" else None
                for row in local:
                    result = mesh.classify(row, collision) if city != "other" else "other"
                    lines.append(f"{map_id}\t{row.cluster}\t{row.key}\t{result}")
                    counts[result.split("\t")[0]] += 1
            print(city, counts, flush=True)
    return "\n".join(lines) + "\n"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path, help="complete native bake OUT directory")
    parser.add_argument("--output", type=Path, default=TABLE)
    args = parser.parse_args()
    atomic_write(args.output, generate(args.out))
