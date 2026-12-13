"""Classify Polestar levels at coverage cell centres using native polygons and original collision.

Run from the repository root with the complete bake OUT as the argument. Exposed window borders
and incoming drops are possible entrances when testing for a sealed layer.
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

if __package__:
    from . import gen_roads
    from .baker import gen_nav as nav
else:
    import gen_roads
    from baker import gen_nav as nav

from baker.geometry import height, nearest_point2, plane, point_in_convex
from baker.inputs import complete
from baker.overhead import ClusterSurfaces
from baker.tiles import PLAYER_STEP, border_links, load_tile
from baker.walk_reach import WalkReach
from forever_tools.fsio import atomic_write

TABLE = Path("tools/trail_provenance.tsv")
RECORDS = """
local trail = assert(loadfile("tools/trail_records.lua"))()
for _, c in ipairs(trail.cities) do
    print(("disc\t%s\t%d\t%d\t%d"):format(c.name, c.x, c.y, c.r))
end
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


def inside_window(point, radius, window):
    # The box enclosing the native attachment disc must fit. At a corner either adjacent tile can supply a floor.
    return all(tile(point[0] + dx, point[1] + dy) in window for dx, dy in product((-radius, radius), repeat=2))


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


class CityMesh:
    def __init__(self, rc_set):
        self.walk = WalkReach()
        self.bins = defaultdict(list)
        self.drops = []
        self.rim = []
        self.window = rc_set
        self.borders = defaultdict(list)
        self.tile_of = []
        for rc in sorted(rc_set):
            if rc not in nav.TILES:
                continue
            polys, links, edges, _ = nav.read_tile(rc)
            _, raw, drops = load_tile(nav.TILES[rc])
            offset = len(self.walk.parent)
            loc = {i: offset + n for n, (i, *_) in enumerate(polys)}
            self.walk.add_tile(polys, links, loc, edges)
            self.tile_of.extend([rc] * len(polys))
            for key, i, *edge in edges:
                self.borders[key].append((loc[i], *edge))
                across = list(rc)
                axis = 1 if key[0] == "y" else 0
                boundary = round(key[1] / nav.T)
                across[axis] = 32 - boundary if rc[axis] == 31 - boundary else 31 - boundary
                if tuple(across) not in rc_set:
                    self.rim.append((loc[i], math.inf))
            for i, pts, _, _ in polys:
                xy = [p[:2] for p in pts]
                xs, ys, zs = zip(*pts, strict=True)
                center = tuple(sum(c) / len(pts) for c in (xs, ys, zs))
                shape = {"plane": plane(pts, center), "zs": (min(zs), max(zs))}
                _, _, flags, area, _ = raw[i]
                surf = Surface(i, loc[i], xy, shape, flags, area)
                for key in buckets(min(xs), max(xs), min(ys), max(ys)):
                    self.bins[key].append(surf)
            self.add_drops(drops)
        # Detour stores a drop in the launch tile. A neighbour can still have an endpoint in our window.
        neighbors = {(r + dr, c + dc) for r, c in rc_set for dr, dc in nav.DIRS} - rc_set
        for rc in sorted(neighbors & nav.TILES.keys()):
            self.add_drops(load_tile(nav.TILES[rc])[2])
        for u, v, portal in border_links(self.borders, self.tile_of.__getitem__):
            self.walk.add_border(u, v, portal)

    def add_drops(self, drops):
        for pos, radius, _, _ in drops:
            self.drops.append(((pos[2], pos[0], pos[1]), (pos[5], pos[3], pos[4]), radius))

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

    def reach(self, places, disc):
        # The main component is the largest reciprocal ordinary group containing a known city place.
        fixed = []
        city_seeds = []
        for point in places:
            for s in self.attachments(point, nav.CS):
                fixed.append((s.node, point[2]))
            if disc is None or math.dist(point[:2], disc[:2]) <= disc[2]:
                for s, h in self.at(*point[:2]):
                    if s.area == nav.AREA_GROUND and abs(h - point[2]) <= PLAYER_STEP:
                        root = self.walk.ordinary_group(s.node)
                        city_seeds.append((self.walk.parent[root], point, s.raw, s.node))
        if disc is None:
            # Non-capital trails can prove ordinary access from a local fixed place. There is no
            # associated capital component to certify a replacement street.
            self.out = self.walk.height_limits([(node, pt[2]) for _, pt, _, node in city_seeds])
            return
        if not city_seeds:
            raise ValueError("no native ordinary city component anchored at a fixed place")
        _, point, raw, main = min(city_seeds)
        self.anchor = (*tile(*point[:2]), raw)
        self.out = self.walk.height_limits([(main, point[2])])
        self.back = self.walk.height_limits([(main, point[2])], reverse=True)
        # For exclusion, admit *every* possible endpoint inside the native radius and step,
        # even an ambiguous or obstructed drop. This cannot certify a one-way arrival as sealed.
        # For exclusion even a positive sliver of a border is a possible entry.
        for u, v, portal in border_links(self.borders, self.tile_of.__getitem__, min_width=0):
            self.walk.add_border(u, v, portal)
        entrances = list(self.rim)
        exits = [(n, -math.inf) for n, _ in self.rim]
        for ledge, land, radius in self.drops:
            launches = list(self.attachments(ledge, radius))
            landings = list(self.attachments(land, radius))
            if landings and not inside_window(ledge, radius, self.window):
                entrances.extend((s.node, land[2]) for s in landings)
            if launches and not inside_window(land, radius, self.window):
                exits.extend((s.node, ledge[2]) for s in launches)
            for a, b in product(launches, landings):
                self.walk.add_drop(a.node, ledge[2], b.node, land[2])
        fixed.append((main, point[2]))
        self.possible = self.walk.height_limits(entrances + fixed)
        # Also protect floors with an exit via another drop or beyond this window.
        self.possible_back = self.walk.height_limits(exits + fixed, reverse=True)

    def classify(self, row, collision, capital=True):
        hits = self.at(row.x, row.y)
        near = [(s, h) for s, h in hits if abs(row.z - h) < nav.CLIMB]
        adt = collision.terrain_at(row.x, row.y)
        supports = [(v, "model") for v, up in collision.structure_at(row.x, row.y) if up]
        if adt is not None:
            supports.append((adt, "ADT"))
        for s, h in near:
            solid = any(abs(v - h) <= PLAYER_STEP for v, _ in supports)
            if h <= self.out[s.node] + 0.01 and (solid or s.area in (nav.AREA_WATER, nav.AREA_OCEAN)):
                return "reachable"
        # A missing, one-way, wet, steep or ambiguous matched surface supplies insufficient evidence.
        if not capital or len(near) != 1:
            return "other"
        matched, z = near[0]
        if (
            matched.area != nav.AREA_GROUND
            or self.possible[matched.node] + 0.01 >= z
            or self.possible_back[matched.node] <= z + 0.01
        ):
            return "other"
        matched_face = min(supports, key=lambda face: abs(face[0] - z), default=None)
        if matched_face is None or abs(matched_face[0] - z) > PLAYER_STEP:
            return "other"
        street = [
            (s, h)
            for s, h in hits
            if s.area == nav.AREA_GROUND
            and abs(h - z) >= nav.CLIMB
            and self.back[s.node] <= h + 0.01
            and h <= self.out[s.node] + 0.01
        ]
        if len(street) != 1:
            return "other"
        street_poly, h = street[0]
        face = min(supports, key=lambda surface: abs(surface[0] - h))
        if abs(face[0] - h) > PLAYER_STEP or abs(face[0] - matched_face[0]) <= PLAYER_STEP:
            return "other"
        r, c = tile(row.x, row.y)
        anchor = ",".join(map(str, self.anchor))
        return (
            f"sealed\t{h:.17g}\t{row.x:.17g}\t{row.y:.17g}\t{r},{c}\t{matched.raw},{matched.flags},{z:.6f}"
            f"\t{matched_face[1]},{matched_face[0]:.6f}"
            f"\t{street_poly.raw},{street_poly.flags}\t{face[1]},{face[0]:.6f}\t{anchor}"
        )


def original_cells(tiles):
    groups = defaultdict(list)
    for rc, entries in tiles.items():
        for entry in entries:
            key = gen_roads.encode_trails([entry], nav.CELLS)
            groups[rc, key].append(entry[0])
    return groups


def classify_record(mesh, row, collision, capital, cells):
    result = mesh.classify(row, collision, capital)
    if not cells:
        raise ValueError(f"missing Polestar input for {row.cluster} {row.key}")
    if result == "other":
        return result
    # RoadTrails can merge distinct Polestar centres into one key. A single substitution must
    # also describe every contributor under the coverage check's existing same-layer rule.
    street = None if result == "reachable" else float(result.split("\t", 2)[1])
    r, c = tile(row.x, row.y)
    evidence = []
    for cell in cells:
        i, j = divmod(cell, gen_roads.TRAIL_CELLS)
        x = (32 - r - (i + 0.5) / gen_roads.TRAIL_CELLS) * nav.T
        y = (32 - c - (j + 0.5) / gen_roads.TRAIL_CELLS) * nav.T
        sub = mesh.classify(Record(row.cluster, row.key, x, y, row.z), collision, capital).split("\t")
        if street is None:
            if sub[0] != "reachable":
                return "other"
            continue
        if sub[0] != "sealed" or abs(float(sub[1]) - street) >= nav.CLIMB:
            return "other"
        evidence.append("|".join([str(cell), *sub[1:]]))
    return "\t".join([result, *evidence])


def require_continent(manifest):
    # A crop's own inventory can be complete even when missing tiles would hide the only path into a city.
    if manifest["rows"] is not None or manifest["cols"] is not None:
        raise ValueError("capital provenance requires an uncropped continent extraction")


def generate(out):
    stdout = subprocess.check_output(["luajit", "-e", RECORDS], text=True)
    cities = defaultdict(list)
    discs = {}
    for line in stdout.splitlines():
        if line.startswith("disc\t"):
            _, name, *coords = line.split("\t")
            discs[name] = tuple(map(float, coords))
            continue
        city, map_id, cluster, key, x, y, z = line.split("\t")
        cities[int(map_id), city].append(Record(int(cluster), key, float(x), float(y), float(z)))
    digest = hashlib.sha256(Path("tools/RoadTrails.lua").read_bytes()).hexdigest()
    lines = [
        f"# Generated by tools/gen_trail_provenance.py from RoadTrails.lua sha256 {digest}",
        "# rule-ignore: file-size-no-growth - one generated evidence row per pinned trail identity",
        f"# Original Polestar Trails.lua sha256 {gen_roads.POLESTAR_SHA256}",
        "# map\tcluster(0-based)\tencoded record\tstatus\tstreet z\tx\ty\ttile"
        "\trecorded poly,flags,z\trecorded source,z\tstreet poly,flags\tstreet source,z\tmain tile,poly"
        "\toriginal cell|same evidence (per contributor)",
    ]
    polestar = gen_roads.polestar(False)
    for map_id in (0, 1):
        original = original_cells(polestar[map_id])
        mm = out / f"trinity{map_id}" / "mmaps"
        manifest = complete(mm, map_id)
        require_continent(manifest)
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
            capital = city != "other"
            # Include neighbouring tiles to follow paths leaving and re-entering a capital.
            window = (
                {(r + dr, c + dc) for r, c in groups for dr, dc in product((-1, 0, 1), repeat=2)}
                if capital
                else set(groups)
            )
            mesh = CityMesh(window)
            mesh.reach(places, discs.get(city))
            for rc, local in sorted(groups.items()):
                collision = ClusterSurfaces(maps, map_id, *rc, nav.CELLS)
                for row in local:
                    result = classify_record(mesh, row, collision, capital, original[rc, row.key])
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
