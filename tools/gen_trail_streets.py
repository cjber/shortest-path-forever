"""List the streets at every Polestar trail record in the capitals, for tools/check_trail_coverage.lua.

Run from the repository root with the complete bake OUT as the argument. Polestar records where players were, not how
high: a record's height is its own grid node's, so it is never read. See "Capital trail coverage" in
tools/baker/README.md.
"""

import argparse
import hashlib
import math
import subprocess
from collections import defaultdict
from dataclasses import dataclass
from itertools import permutations, product
from pathlib import Path

if __package__:
    from . import gen_roads
    from .baker import gen_nav as nav
else:
    import gen_roads
    from baker import gen_nav as nav

from baker.geometry import centroid, clip_convex, height, nearest_point2, plane, point_in_convex
from baker.inputs import complete
from baker.tiles import PLAYER_STEP
from baker.walk_reach import WalkReach
from forever_tools.fsio import atomic_write

TABLE = Path("tools/trail_streets.tsv")
# A Polestar cell is a square this wide, so a recorded centre stands for the ground this far to each side.
SIDE = nav.T / gen_roads.TRAIL_CELLS
RECORDS = """
local trail = assert(loadfile("tools/trail_records.lua"))()
for map = 0, 1 do
    assert(loadfile("tools/load_nav.lua"))(map, nil, nil, true)
    local records = trail.records(map, ShortestPathForeverPathData[map])
    for _, c in ipairs(trail.cities) do
        if c.map == map then
            print(("%s\t%d\t%d\t%d\t%d"):format(c.name, map, c.x, c.y, c.r))
            for _, r in ipairs(records) do
                if (r.x - c.x)^2 + (r.y - c.y)^2 <= c.r^2 then
                    print(("\t%d\t%s\t%.17g\t%.17g"):format(r.k, r.key, r.x, r.y))
                end
            end
        end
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


@dataclass
class Surface:
    node: int
    outline: list
    shape: dict
    water: bool
    steep: bool

    @property
    def ground(self):
        return not (self.water or self.steep)


def buckets(x0, x1, y0, y1):
    width = nav.DROP_BUCKET
    return product(
        range(math.floor(x0 / width), math.floor(x1 / width) + 1),
        range(math.floor(y0 / width), math.floor(y1 / width) + 1),
    )


class CityMesh:
    """The navmesh of a window of tiles, as the ground and water a player can be on and the ways between."""

    def __init__(self, window):
        self.walk = WalkReach()
        self.surfaces = []
        self.bins = defaultdict(list)
        borders = defaultdict(list)
        for rc in sorted(window & nav.TILES.keys()):
            polys, links, edges, _ = nav.read_tile(rc)
            loc = {i: len(self.surfaces) + n for n, (i, *_) in enumerate(polys)}
            self.walk.add_tile(polys, links, loc, edges)
            for key, i, lo, hi, z0, z1, at in edges:
                borders[key].append(((rc, loc[i]), lo, hi, z0, z1, at))
            for i, pts, water, steep in polys:
                xs, ys, zs = zip(*pts, strict=True)
                shape = {"plane": plane(pts, tuple(sum(c) / len(pts) for c in (xs, ys, zs))), "zs": (min(zs), max(zs))}
                surface = Surface(loc[i], [p[:2] for p in pts], shape, water, steep)
                self.surfaces.append(surface)
                for key in buckets(min(xs), max(xs), min(ys), max(ys)):
                    self.bins[key].append(surface)
        for (_, u), (_, v), side_u, side_v in nav.match_borders(borders):
            self.walk.add_border(u, v, side_u, side_v)

    def stand(self, point):
        """The ground a player can step onto from a lift's car or a teleport's end, nearest first: all within a walking
        cell and a step of its height, as gen_nav.components() looks for a lift's lip."""
        x, y, z = point
        near = {}
        for key in buckets(x - nav.CS, x + nav.CS, y - nav.CS, y + nav.CS):
            for s in self.bins.get(key, ()):
                if s.ground:
                    at = nearest_point2(x, y, s.outline)
                    rise = abs(height(s.shape, *at) - z)
                    if math.dist((x, y), at) <= nav.CS and rise <= PLAYER_STEP:
                        near[s.node] = math.hypot(math.dist((x, y), at), rise)
        return sorted(near, key=near.get)

    def add_transport(self, lifts, hops):
        """Join what the city's own transport joins: the ground at each of a lift's stops with the ground at the
        others, and a hop's trigger to its landing."""
        for stops in lifts:
            for a, b in permutations([self.stand(stop) for stop in stops], 2):
                for u, v in product(a, b):
                    self.walk.add_drop(u, 0, v, 0)
        for trigger, _, landing in hops:
            for u, v in zip(self.stand(trigger)[:1], self.stand(landing)[:1], strict=False):
                self.walk.add_drop(u, 0, v, 0)

    def reach(self, places, disc):
        """Settle which ground and water can be reached from the city and left for it. The city is the largest
        ordinary group that holds one of its fixed places."""
        seeds = []
        for x, y, z in places:
            if math.dist((x, y), disc[:2]) <= disc[2]:
                for s in self.bins.get(next(buckets(x, x, y, y)), ()):
                    if s.ground and point_in_convex(x, y, s.outline) and abs(height(s.shape, x, y) - z) <= PLAYER_STEP:
                        seeds.append((self.walk.parent[self.walk.ordinary_group(s.node)], z, s.node))
        if not seeds:
            raise ValueError("no native ordinary city component anchored at a fixed place")
        _, z, main = min(seeds)
        out = self.walk.height_limits([(main, z)])
        back = self.walk.height_limits([(main, z)], reverse=True)
        self.streets = {
            s.node for s in self.surfaces if not s.steep and out[s.node] == math.inf and back[s.node] == -math.inf
        }

    def floors(self, x, y):
        """The streets inside the Polestar cell centred here, as {Nav cell: [(water, low, high), ...]} with overlapping
        heights joined. The maps hold floors by Nav cell, so a street counts in the one it lies in."""
        west, east, south, north = x - SIDE / 2, x + SIDE / 2, y - SIDE / 2, y + SIDE / 2
        near = {s.node: s for key in buckets(west, east, south, north) for s in self.bins.get(key, ())}
        found = {}
        for cx, cy in product(
            *(range(math.floor(lo / nav.CS), math.floor(hi / nav.CS) + 1) for lo, hi in ((west, east), (south, north)))
        ):
            box = (
                max(west, cx * nav.CS),
                min(east, (cx + 1) * nav.CS),
                max(south, cy * nav.CS),
                min(north, (cy + 1) * nav.CS),
            )
            ranges = []
            for node in near.keys() & self.streets:
                piece = clip_convex(near[node].outline, box)
                if centroid(piece) is not None:
                    zs = [height(near[node].shape, *p) for p in piece]
                    ranges.append((near[node].water, min(zs), max(zs)))
            joined = []
            for water, low, high in sorted(ranges):
                if joined and water == joined[-1][0] and low <= joined[-1][2]:
                    joined[-1] = water, joined[-1][1], max(joined[-1][2], high)
                else:
                    joined.append((water, low, high))
            if joined:
                found[cx, cy] = joined
        return found


def original_centres(rc, entries):
    """The Polestar centres behind each encoded record of a tile."""
    groups = defaultdict(list)
    for entry in entries:
        i, j = divmod(entry[0], gen_roads.TRAIL_CELLS)
        x, y = ((32 - n - (k + 0.5) / gen_roads.TRAIL_CELLS) * nav.T for n, k in zip(rc, (i, j), strict=True))
        groups[gen_roads.encode_trails([entry], nav.CELLS)].append((x, y))
    return groups


def encode(own, found):
    """A centre's streets, as a digit for their Nav cell (4 the record's own, 3 (dx + 1) + dy + 1 for its neighbours)
    and their height ranges, water marked w."""
    return (
        ";".join(
            f"{3 * (cx - own[0] + 1) + cy - own[1] + 1}="
            + ",".join(f"{'w' * water}{low:.2f}:{high:.2f}" for water, low, high in ranges)
            for (cx, cy), ranges in sorted(found.items())
        )
        or "-"
    )


def require_continent(manifest):
    # A crop's own inventory can be complete even when missing tiles would hide the only path into a city.
    if manifest["rows"] is not None or manifest["cols"] is not None:
        raise ValueError("capital trails require an uncropped continent extraction")


def report(map_id, trails, name, disc, records):
    """One capital's rows: each record's streets, one column per Polestar centre behind it."""
    groups = defaultdict(list)
    for row in records:
        groups[tile(row.x, row.y)].append(row)
    # Include neighbouring tiles to follow paths leaving and re-entering a capital.
    mesh = CityMesh({(r + dr, c + dc) for r, c in groups for dr, dc in product((-1, 0, 1), repeat=2)})
    mesh.add_transport(nav.lifts(map_id), nav.hops(map_id))
    mesh.reach(nav.places(map_id), disc)
    rows, bare = [], 0
    for rc, local in sorted(groups.items()):
        centres = original_centres(rc, trails[rc])
        for row in local:
            if not centres[row.key]:
                raise ValueError(f"missing Polestar input for {row.cluster} {row.key}")
            floors = [mesh.floors(*centre) for centre in centres[row.key]]
            bare += not all(floors)
            own = math.floor(row.x / nav.CS), math.floor(row.y / nav.CS)
            rows.append("\t".join((str(map_id), str(row.cluster), row.key, *(encode(own, found) for found in floors))))
    print(f"{name}: {len(records)} records, {bare} with no street at a recorded place", flush=True)
    return rows


def generate(out):
    stdout = subprocess.check_output(["luajit", "-e", RECORDS], text=True)
    cities = {}
    for line in stdout.splitlines():
        first, *rest = line.split("\t")
        if first:
            records = []
            cities[first] = int(rest[0]), tuple(map(float, rest[1:])), records
        else:
            k, key, x, y = rest
            records.append(Record(int(k), key, float(x), float(y)))
    digest = hashlib.sha256(Path("tools/RoadTrails.lua").read_bytes()).hexdigest()
    lines = [
        f"# Generated by tools/gen_trail_streets.py from RoadTrails.lua sha256 {digest}",
        "# map\tcluster(0-based)\tencoded record\tthe streets in each Polestar cell behind it (encode), - for none",
    ]
    polestar = gen_roads.polestar(False)
    for map_id in (0, 1):
        mmaps = out / f"trinity{map_id}" / "mmaps"
        manifest = complete(mmaps, map_id)
        require_continent(manifest)
        lines.append(f"# map {map_id} build {manifest['build']} recipe {manifest['recipe']}")
        nav.MM = str(mmaps)
        nav.configure(map_id)
        for name, (m, disc, records) in cities.items():
            if m == map_id:
                lines += report(map_id, polestar[map_id], name, disc, records)
    return "\n".join(lines) + "\n"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path, help="complete native bake OUT directory")
    atomic_write(TABLE, generate(parser.parse_args().out))
