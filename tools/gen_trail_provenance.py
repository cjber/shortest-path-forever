"""List the Polestar trail records whose matched height lies on ground no player can enter.

Run from the repository root with the complete bake OUT as the argument. Polestar records players' XY only; a
record's height is its own grid node's, so a grid that holds sealed ground can put a street walk on it. See "Capital
trail coverage" in tools/baker/README.md for what a dropped record has to prove.
"""

import argparse
import hashlib
import json
import math
import subprocess
from collections import Counter, defaultdict
from dataclasses import dataclass
from itertools import pairwise, product
from multiprocessing import get_context
from pathlib import Path

if __package__:
    from . import gen_roads
    from .baker import gen_nav as nav
else:
    import gen_roads
    from baker import gen_nav as nav

from baker.geometry import height, nearest_point2, plane, point_in_convex
from baker.inputs import complete
from baker.overhead import RECAST_CELL_HEIGHT, ClusterSurfaces
from baker.tiles import PLAYER_STEP, load_tile
from baker.walk_reach import WalkReach
from forever_tools.fsio import atomic_write

TABLE = Path("tools/trail_provenance.tsv")
# A sweep over original collision looks for a floor this often: finer than the player is wide.
STRIDE = 0.5
# Close enough to read one face's slope on either side of a point.
PROBE = 0.01
# NAV_PLAYER_SLOPE and NAV_PLAYER_STEEP_SLOPE in tools/baker/trinitycore-nav.patch. The first limits the face itself,
# however gently a path crosses it.
GENTLE, DOWNHILL = (math.tan(math.radians(slope)) for slope in (50, 61.6))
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
                    print(("\t%d\t%d\t%s\t%.17g\t%.17g\t%.2f"):format(r.k, r.cell, r.key, r.x, r.y, r.h))
                end
            end
        end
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
    cell: int
    key: str
    x: float
    y: float
    z: float


@dataclass
class Surface:
    raw: int
    node: int
    pts: list
    shape: dict
    ground: bool


def buckets(x0, x1, y0, y1):
    width = nav.DROP_BUCKET
    return product(
        range(math.floor(x0 / width), math.floor(x1 / width) + 1),
        range(math.floor(y0 / width), math.floor(y1 / width) + 1),
    )


class Collision:
    """Original terrain and model faces, by tile. Every doubt is settled for the player: a sweep that is wrongly
    walkable keeps a record counted, and one that is wrongly blocked would drop it."""

    def __init__(self, maps, map_id):
        self.maps, self.map_id, self.tiles = maps, map_id, {}

    def at(self, x, y):
        rc = tile(x, y)
        if rc not in self.tiles:
            self.tiles[rc] = ClusterSurfaces(self.maps, self.map_id, *rc, nav.CELLS, keep_walls=True)
        return self.tiles[rc]

    def floors(self, x, y):
        surfaces = self.at(x, y)
        floors = [h for h, up in surfaces.structure_at(x, y) if up]
        terrain = surfaces.terrain_at(x, y)
        return floors if terrain is None else [*floors, terrain]

    def gentle(self, x, y, z):
        """Whether the face at this height is one a player can climb. An edge takes its gentlest side."""
        slopes = []
        for sx, sy in product((-PROBE, PROBE), repeat=2):
            rises = [
                min((h - z for h in self.floors(*at)), key=abs, default=math.inf) for at in ((x + sx, y), (x, y + sy))
            ]
            slopes.append(math.hypot(*rises) / PROBE)
        return min(slopes) <= GENTLE

    def walks(self, a, b):
        """Whether a player can walk straight from a to b: every stride is a slope the mesh walks, up or down, or part
        of one step, with headroom and no wall. Falls are the mesh's drops, not a walk."""
        count = math.ceil(math.dist(a[:2], b[:2]) / STRIDE)
        if abs(a[2] - b[2]) > (count + 2) * PLAYER_STEP:
            return False
        line = [tuple(a[k] + (b[k] - a[k]) * n / count for k in (0, 1)) for n in range(count + 1)]
        # Each level carries the range its current step can end in. A steep face is walked down only: it is no footing
        # to step up from, and a step that rises onto one has to carry on to ground a player can climb.
        start, end = self.stand(a), self.stand(b)
        levels = {(start, *self.steps(start, self.gentle(*a[:2], start)))}
        for p, q in pairwise(line):
            run = math.dist(p, q)
            floors = {*self.floors(*q), end} if q == line[-1] else self.floors(*q)
            # Reading a face's slope is the slow part, so ask only of floors some level could reach.
            reach = max(PLAYER_STEP, DOWNHILL * run)
            faces = [
                (h, self.gentle(*q, h))
                for h in floors
                if any(min(low, z - reach) <= h <= max(high, z + reach) for z, low, high in levels)
            ]
            after = set()
            for (z, low, high), (h, gentle) in product(levels, faces):
                slope = z <= low + PLAYER_STEP and z - DOWNHILL * run <= h <= (z + GENTLE * run if gentle else z)
                if (slope or low <= h <= high) and not self.wall(p, q, z, h):
                    after.add((h, *(self.steps(h, gentle) if slope or gentle else (low, high))))
            levels = after
            if not levels:
                return False
        return any(h == end and h <= low + PLAYER_STEP for h, low, _ in levels)

    def steps(self, z, gentle):
        return z - PLAYER_STEP, z + PLAYER_STEP if gentle else z

    def stand(self, point):
        """The original floor a mesh point stands on, or the point's own height when none is within a step."""
        near = min(self.floors(*point[:2]), key=lambda h: abs(h - point[2]), default=point[2])
        return near if abs(near - point[2]) <= PLAYER_STEP else point[2]

    def wall(self, p, q, z, h):
        """Whether a face stops the player, taking three voxels of headroom over the higher floor as Recast does."""
        top = max(z, h)
        # A riser up to the higher floor is a step, so only faces above that floor are a wall.
        if self.covered(p, z, top) or self.covered(q, h, top):
            return True
        # Model faces are indexed by raster cell, and a stride can touch three.
        cuts = {0.0, 1.0}
        for a, b in zip(p, q, strict=True):
            lo, hi = sorted((a / nav.CS, b / nav.CS))
            cuts.update((line * nav.CS - a) / (b - a) for line in range(math.floor(lo) + 1, math.ceil(hi)))
        points = [tuple(a + (b - a) * t for a, b in zip(p, q, strict=True)) for t in sorted(cuts)]
        return any(
            self.at(*((a + b) / 2 for a, b in zip(u, v, strict=True))).blocks_anchor(u, v, top, top)
            for u, v in pairwise(points)
        )

    def covered(self, point, z, top):
        surfaces = self.at(*point)
        return any(z + RECAST_CELL_HEIGHT < v <= top + 3 * RECAST_CELL_HEIGHT for v, _ in surfaces.structure_at(*point))


class CityMesh:
    def __init__(self, window, collision):
        self.walk = WalkReach()
        self.collision = collision
        self.window = window
        self.surfaces = []
        self.bins = defaultdict(list)
        self.drops = []
        self.rim = []
        self.mates = defaultdict(list)
        self.borders = defaultdict(list)
        for rc in sorted(window & nav.TILES.keys()):
            polys, links, edges, _ = nav.read_tile(rc)
            _, raw, drops = load_tile(nav.TILES[rc])
            offset = len(self.surfaces)
            loc = {i: offset + n for n, (i, *_) in enumerate(polys)}
            self.walk.add_tile(polys, links, loc, edges)
            for i, j, p, q in links:
                self.mates[loc[i]].append((p, q))
                self.mates[loc[j]].append((p, q))
            for (axis, _), i, lo, hi, z, at in edges:
                line = round(at / nav.T)
                self.borders[axis, line].append(((rc, loc[i]), lo, hi, z, at))
                across = list(rc)
                side = 1 if axis == "y" else 0
                across[side] = 32 - line if rc[side] == 31 - line else 31 - line
                if tuple(across) not in window:
                    self.rim.append((loc[i], math.inf))
            for i, pts, _, _ in polys:
                xs, ys, zs = zip(*pts, strict=True)
                center = tuple(sum(c) / len(pts) for c in (xs, ys, zs))
                shape = {"plane": plane(pts, center), "zs": (min(zs), max(zs))}
                surface = Surface(i, loc[i], pts, shape, raw[i][3] == nav.AREA_GROUND)
                self.surfaces.append(surface)
                for key in buckets(min(xs), max(xs), min(ys), max(ys)):
                    self.bins[key].append(surface)
            self.add_drops(drops)
        # Detour stores a drop in the launch tile. A neighbour can still have an endpoint in our window.
        neighbors = {(r + dr, c + dc) for r, c in window for dr, dc in nav.DIRS} - window
        for rc in sorted(neighbors & nav.TILES.keys()):
            self.add_drops(load_tile(nav.TILES[rc])[2])
        for (_, u), (_, v), side_u, side_v in nav.match_borders(self.borders):
            self.walk.add_border(u, v, side_u, side_v)

    def add_drops(self, drops):
        for pos, radius, _, _ in drops:
            self.drops.append(((pos[2], pos[0], pos[1]), (pos[5], pos[3], pos[4]), radius))

    def near(self, x, y, radius):
        """Every surface within the radius, with its nearest point."""
        seen = set()
        for key in buckets(x - radius, x + radius, y - radius, y + radius):
            for s in self.bins.get(key, ()):
                if s.node in seen:
                    continue
                seen.add(s.node)
                px, py = nearest_point2(x, y, [p[:2] for p in s.pts])
                if math.hypot(x - px, y - py) <= radius:
                    yield s, (px, py, height(s.shape, px, py))

    def at(self, x, y):
        key = next(buckets(x, x, y, y))
        return [
            (s, height(s.shape, x, y)) for s in self.bins.get(key, ()) if point_in_convex(x, y, [p[:2] for p in s.pts])
        ]

    def attachments(self, point, radius):
        return [s for s, p in self.near(*point[:2], radius) if abs(p[2] - point[2]) <= PLAYER_STEP]

    def reach(self, places, disc):
        # The main component is the largest reciprocal ordinary group containing a known city place.
        fixed, seeds = [], []
        for point in places:
            fixed.extend((s.node, point[2]) for s in self.attachments(point, nav.CS))
            if math.dist(point[:2], disc[:2]) <= disc[2]:
                for s, h in self.at(*point[:2]):
                    if s.ground and abs(h - point[2]) <= PLAYER_STEP:
                        seeds.append((self.walk.parent[self.walk.ordinary_group(s.node)], point, s.node))
        if not seeds:
            raise ValueError("no native ordinary city component anchored at a fixed place")
        _, point, main = min(seeds)
        self.out = self.walk.height_limits([(main, point[2])])
        self.back = self.walk.height_limits([(main, point[2])], reverse=True)
        # Exclusion admits every conceivable way in or out: a border the two polygons merely touch, a drop end anywhere
        # in its radius whatever stands between, any fixed place near by, and the edge of the window.
        self.join_borders()
        entrances, exits = list(self.rim), [(n, -math.inf) for n, _ in self.rim]
        for ledge, land, radius in self.drops:
            launches, landings = self.attachments(ledge, radius), self.attachments(land, radius)
            if not inside_window(ledge, radius, self.window):
                entrances.extend((s.node, land[2]) for s in landings)
            if not inside_window(land, radius, self.window):
                exits.extend((s.node, ledge[2]) for s in launches)
            for a, b in product(launches, landings):
                self.walk.add_drop(a.node, ledge[2], b.node, land[2])
        fixed.append((main, point[2]))
        self.entrances, self.exits = entrances + fixed, exits + fixed
        self.limits()

    def limits(self):
        self.possible = self.walk.height_limits(self.entrances)
        self.possible_back = self.walk.height_limits(self.exits, reverse=True)

    def join_borders(self):
        """Join every two border edges that touch within a player step, however narrow the place."""
        for (axis, _), edges in self.borders.items():
            edges.sort(key=lambda edge: edge[1])
            for n, ((rc, u), _, stop, _, at) in enumerate(edges):
                for (other, v), left, right, _, line in edges[n + 1 :]:
                    if left > stop:
                        break
                    if rc == other:
                        continue
                    ends = left, min(stop, right)
                    sides = [tuple((t, x) if axis == "y" else (x, t) for t in ends) for x in (at, line)]
                    # Heights run straight along an edge, so the gap is least at an end unless it changes sign.
                    low, high = sorted(
                        self.edge_height(u, p) - self.edge_height(v, q) for p, q in zip(*sides, strict=True)
                    )
                    if low <= PLAYER_STEP and high >= -PLAYER_STEP:
                        self.walk.add_border(u, v, *sides)

    def edge_height(self, node, point):
        """The height of a polygon's own outline at a point on it."""
        pts = self.surfaces[node].pts
        a, b = min(
            zip(pts, [*pts[1:], pts[0]], strict=True),
            key=lambda e: math.dist(e[0][:2], point) + math.dist(point, e[1][:2]) - math.dist(e[0][:2], e[1][:2]),
        )
        length = math.dist(a[:2], b[:2])
        return a[2] + (b[2] - a[2]) * (math.dist(a[:2], point) / length if length else 0)

    def enclosed(self, node):
        """Whether the links so far hold no way into or out of this polygon."""
        return self.possible[node] == -math.inf and self.possible_back[node] == math.inf

    def outline(self, s):
        """Points two strides apart along the edges this polygon shares with no other."""
        for a, b in zip(s.pts, [*s.pts[1:], s.pts[0]], strict=True):
            count = max(1, math.ceil(math.dist(a[:2], b[:2]) / (2 * STRIDE)))
            for n in range(count):
                p = tuple(a[k] + (b[k] - a[k]) * (n + 0.5) / count for k in range(3))
                if not any(
                    math.dist(u, p[:2]) + math.dist(p[:2], v) < math.dist(u, v) + 0.001 for u, v in self.mates[s.node]
                ):
                    yield p

    def join_walks(self, nodes, jobs):
        """Add the walks of at most one grid cell that original collision allows out of and into the ground these
        polygons are on, and out of and into all further ground those reach that the mesh does not hold open."""
        members, links = defaultdict(list), defaultdict(set)
        for s in self.surfaces:
            members[self.walk.ordinary_group(s.node)].append(s)
        for a, b in zip(self.walk.source, self.walk.target, strict=True):
            a, b = self.walk.ordinary_group(a), self.walk.ordinary_group(b)
            links[a].add(b)
            links[b].add(a)
        found = {self.walk.ordinary_group(node) for node in nodes}
        layer, joined = sorted(found), defaultdict(list)
        # A worker reads only the mesh and the collision, which never change here, so each one takes a copy of both.
        with get_context("fork").Pool(jobs, initializer=share, initargs=(self,)) as pool:
            while layer:
                beyond = set().union(*(links[group] for group in layer))
                parts = [
                    (group, [s.node for s in members[group][n : n + 25]])
                    for group in layer
                    for n in range(0, len(members[group]), 25)
                ]
                for walks in pool.imap(walks_of, parts):
                    for a, b, p, q in walks:
                        beyond |= {a, b}
                        if self.adds(joined, a, b, p, q):
                            self.walk.add_drop(a, p[2], b, q[2])
                layer = sorted(g for g in beyond - found if not self.open(g))
                found |= beyond
        self.limits()

    def open(self, group):
        """Whether the mesh alone might hold a way to this ground and a way back, so there is nothing left to find."""
        return self.possible[group] == math.inf and self.possible_back[group] == -math.inf

    def walks(self, group, nodes):
        """The walks original collision allows between these polygons of a group and the ground around them."""
        joined = defaultdict(list)
        for p in (p for node in nodes for p in self.outline(self.surfaces[node])):
            for other, q in self.near(*p[:2], nav.CS):
                to = self.walk.ordinary_group(other.node)
                if to != group and math.dist(p[:2], q[:2]) > 1e-6:
                    for walk in ((group, to, p, q), (to, group, q, p)):
                        if self.adds(joined, *walk, self.collision.walks):
                            yield walk

    def adds(self, joined, a, b, p, q, allowed=lambda p, q: True):
        """Record an allowed walk from a to b unless one already found does as much."""
        # Only a steep face's height matters, and a lower start or a higher end there includes the others.
        ends = p[2] if self.walk.steep[a] else 0, q[2] if self.walk.steep[b] else 0
        if any(start <= ends[0] and stop >= ends[1] for start, stop in joined[a, b]) or not allowed(p, q):
            return False
        joined[a, b].append(ends)
        return True

    def street(self, x, y):
        """Whether the capital's own two-way ground, on an original floor, lies at this XY."""
        floors = self.collision.floors(x, y)
        return any(
            s.ground
            and self.back[s.node] <= h + 0.01
            and h <= self.out[s.node] + 0.01
            and any(abs(v - h) <= PLAYER_STEP for v in floors)
            for s, h in self.at(x, y)
        )

    def hits(self, z, own):
        """The surfaces at a record's height over each Polestar centre it was made from, or none if one lacks any."""
        near = [[(s, h) for s, h in self.at(x, y) if abs(z - h) < nav.CLIMB] for x, y in own]
        return [hit for hits in near for hit in hits] if all(near) else []

    def classify(self, hits, recorded):
        """What becomes of a record the mesh alone encloses, given every Polestar centre recorded in its Nav cell."""
        if not all(self.enclosed(s.node) for s, _ in hits):
            return "counted", "ground original collision leaves open"
        if not any(self.street(x, y) for x, y in recorded):
            return "counted", "sealed, with no street where the players were"
        s, h = hits[0]
        return "dropped", f"{s.raw},{h:.2f}"


def share(mesh):
    global shared
    shared = mesh


def walks_of(part):
    return list(shared.walks(*part))


def original_centres(rc, entries):
    """The Polestar centres behind each encoded record of a tile."""
    groups = defaultdict(list)
    for entry in entries:
        i, j = divmod(entry[0], gen_roads.TRAIL_CELLS)
        x, y = ((32 - n - (k + 0.5) / gen_roads.TRAIL_CELLS) * nav.T for n, k in zip(rc, (i, j), strict=True))
        groups[gen_roads.encode_trails([entry], nav.CELLS)].append((x, y))
    return groups


def require_continent(manifest):
    # A crop's own inventory can be complete even when missing tiles would hide the only path into a city.
    if manifest["rows"] is not None or manifest["cols"] is not None:
        raise ValueError("capital provenance requires an uncropped continent extraction")


def capital(records, disc, places, collision, trails, jobs):
    groups = defaultdict(list)
    for row in records:
        groups[tile(row.x, row.y)].append(row)
    # Include neighbouring tiles to follow paths leaving and re-entering a capital.
    mesh = CityMesh({(r + dr, c + dc) for r, c in groups for dr, dc in product((-1, 0, 1), repeat=2)}, collision)
    mesh.reach(places, disc)
    enclosed = []
    for rc, local in sorted(groups.items()):
        centres = original_centres(rc, trails[rc])
        recorded = defaultdict(set)
        for row in local:
            recorded[row.cell].update(centres[row.key])
        for row in local:
            if not centres[row.key]:
                raise ValueError(f"missing Polestar input for {row.cluster} {row.key}")
            hits = mesh.hits(row.z, centres[row.key])
            if not hits:
                yield row, rc, "counted", "no surface at the matched height"
            elif not all(mesh.enclosed(s.node) for s, _ in hits):
                yield row, rc, "counted", "ground the mesh can enter or leave"
            else:
                enclosed.append((row, rc, hits, recorded[row.cell]))
    mesh.join_walks([s.node for _, _, hits, _ in enclosed for s, _ in hits], jobs)
    for row, rc, hits, recorded in enclosed:
        yield row, rc, *mesh.classify(hits, recorded)


def report(out, map_id, maps, trails, jobs, name, disc, records):
    """One capital's counts, then its dropped records."""
    nav.MM = str(out / f"trinity{map_id}" / "mmaps")
    nav.configure(map_id)
    places = nav.places(map_id) + [p for start, _, stop in nav.hops(map_id) for p in (start, stop)]
    counts, rows = Counter(), []
    for row, rc, status, evidence in capital(records, disc, places, Collision(maps, map_id), trails, jobs):
        counts["dropped" if status == "dropped" else evidence] += 1
        if status == "dropped":
            where = f"{row.x:.2f}\t{row.y:.2f}\t{row.z:.2f}\t{rc[0]},{rc[1]}"
            rows.append(f"{map_id}\t{row.cluster}\t{row.key}\t{where}\t{evidence}")
    summary = "; ".join(f"{n} {why}" for why, n in sorted(counts.items()))
    return [f"# {name}: {len(records)} records: {summary}", *rows]


def generate(out, jobs):
    stdout = subprocess.check_output(["luajit", "-e", RECORDS], text=True)
    cities = {}
    for line in stdout.splitlines():
        first, *rest = line.split("\t")
        if first:
            records = []
            cities[first] = int(rest[0]), tuple(map(float, rest[1:])), records
        else:
            k, cell, key, *point = rest
            records.append(Record(int(k), int(cell), key, *map(float, point)))
    digest = hashlib.sha256(Path("tools/RoadTrails.lua").read_bytes()).hexdigest()
    lines = [
        f"# Generated by tools/gen_trail_provenance.py from RoadTrails.lua sha256 {digest}",
        "# The records tools/check_trail_coverage.lua drops: their matched height is on ground no player can enter.",
        "# map\tcluster(0-based)\tencoded record\tx\ty\tmatched z\ttile\tsealed polygon,z",
    ]
    polestar = gen_roads.polestar(False)
    for map_id in (0, 1):
        manifest = complete(out / f"trinity{map_id}" / "mmaps", map_id)
        require_continent(manifest)
        metrics = json.loads((out / f"trinity{map_id}.metrics.json").read_text())
        maps = Path(metrics["scratch"]) / "maps"
        if metrics["build"] != manifest["build"] or metrics["map"] != map_id or not (maps.parent / "vmaps").is_dir():
            raise ValueError("native mesh and original collision must come from the same complete extraction")
        lines.append(f"# map {map_id} build {manifest['build']} recipe {manifest['recipe']}")
        for name, (m, disc, records) in cities.items():
            if m == map_id:
                section = report(out, map_id, maps, polestar[map_id], jobs, name, disc, records)
                print(section[0], flush=True)
                lines += section
    return "\n".join(lines) + "\n"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path, help="complete native bake OUT directory")
    parser.add_argument("--jobs", type=int, default=4, help="worker processes (default %(default)s)")
    args = parser.parse_args()
    atomic_write(TABLE, generate(args.out, args.jobs))
