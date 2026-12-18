"""Generate tests/fixtures/caves_cities.lua: the caves and cities suite's places and reference walks (#1015).

Spawns are classic-db's stationary creatures on the two continents that live on the ground (InhabitType's ground bit)
and are not spawned only by a game event: each a player can select must stand on the walking map. City walks join
every service (trainer, banker, auctioneer, innkeeper, flight master, battlemaster, stable master) in each capital
Data/Zones.lua bounds to and from each of the capital's hubs: its flight masters, bankers, auctioneers, innkeepers and
the lift landings Data/Transports.lua lists inside it. Each car centre remains a diagnostic endpoint, and lifts with
a distinct static boarding point also exercise the position used by the planner.
Cave walks go into and out of every cave an underground spawn
lies in (cave_walks), and CASES adds walks #1011 measured. Each walk carries its reference: the shortest walk on the
raw navmesh the walking map is baked from (tools/nav_reference.py), in running yards, including time spent falling and
the walking map's swimming cost. Areas load a few tiles at a time, so each process stays under 1 GB.

    python3 tools/gen_caves_cities.py --mmaps '<bake>/trinity{map}/mmaps' --terrain '<bake>/extract{map}-*/maps'
"""

import argparse
import csv
import gc
import glob
import gzip
import json
import math
import os
import re
import subprocess
import sys
from collections import Counter
from functools import partial
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
sys.path.insert(0, str(ROOT / "tools" / "baker"))

import gen_nav  # noqa: E402
from forked import workers  # noqa: E402
from gen_transit import CACHE, DB_REV, classicdb  # noqa: E402

OUTPUT = ROOT / "tests" / "fixtures" / "caves_cities.lua"
MAPS = (0, 1)
TUPLES = re.compile(r"\(((?:'(?:\\.|[^'\\])*'|[^()'])*)\)")
INHABIT_GROUND = 1  # creature_template.InhabitType bit (cmangos InhabitTypeValues)
UNINTERACTIBLE = 0x02000000  # creature_template.UnitFlags bit (cmangos UnitFlags): a script's trigger or a prop
# creature_template.NpcFlags bits (cmangos NPCFlags) that make a creature a city service, and the hubs among them.
SERVICES = {8: "flight", 16: "trainer", 128: "inn", 256: "bank", 2048: "battlemaster", 4096: "auction", 8192: "stable"}
HUBS = {"flight", "bank", "auction", "inn", "lift"}
INTERACTION = 5.0  # yards a player talks to a creature from (INTERACTION_DISTANCE, TrinityCore ObjectDefines.h)


def rows(line):
    for m in TUPLES.finditer(line):
        yield next(csv.reader([m[1]], quotechar="'", escapechar="\\"))


def creatures(path):
    """(entry, name, subname, npc flags, map, x, y, z, selectable) of each ground creature that stands still and is
    always there."""
    templates, spawns, event = {}, [], set()
    with gzip.open(path, "rt", encoding="utf-8") as stream:
        for line in stream:
            if line.startswith("INSERT INTO `creature_template` VALUES "):
                for r in rows(line):
                    templates[int(r[0])] = (r[1], "" if r[2] == "NULL" else r[2], int(r[13]), int(r[16]), int(r[17]))
            elif line.startswith("INSERT INTO `creature` VALUES "):
                for r in rows(line):
                    if int(r[2]) in MAPS and r[11] == "0":
                        spawns.append((int(r[0]), int(r[1]), int(r[2]), float(r[4]), float(r[5]), float(r[6])))
            elif line.startswith("INSERT INTO `game_event_creature` VALUES "):
                for r in rows(line):
                    if int(r[1]) > 0:
                        event.add(int(r[0]))
    out = []
    for guid, entry, m, x, y, z in spawns:
        t = templates.get(entry)
        if t and guid not in event and t[2] & INHABIT_GROUND:
            out.append((entry, t[0], t[1], t[3], m, x, y, z, not t[4] & UNINTERACTIBLE))
    return out


def lua_json(script):
    run = subprocess.run(["luajit", "-e", script], cwd=ROOT, check=True, capture_output=True, text=True)
    return json.loads(run.stdout)


JSON = """local function enc(v)
  if type(v) == "table" then
    local o = {}
    for k, x in pairs(v) do o[#o + 1] = string.format("%q:%s", tostring(k), enc(x)) end
    return "{" .. table.concat(o, ",") .. "}"
  elseif type(v) == "string" then return string.format("%q", v) end
  return tostring(v)
end
"""


def capitals():
    """{zone id: (name, map, minX, minY, maxX, maxY)} of the capitals Data/Zones.lua bounds."""
    zones = lua_json(
        JSON + 'local ns = {} assert(loadfile("Data/Zones.lua"))("x", ns) local o = {} '
        "for id, z in pairs(ns.Zones) do if z.city then o[id] = z end end print(enc(o))"
    )
    return {int(k): (v.get("name", k), v["map"], v["minX"], v["minY"], v["maxX"], v["maxY"]) for k, v in zones.items()}


def lifts():
    """The car centre, label and optional static boarding point of every lift landing."""
    docks = lua_json(
        JSON + 'local ns = { Docks = {}, Routes = {} } assert(loadfile("Data/Transports.lua"))("x", ns) '
        "local o = {} for id, d in pairs(ns.Docks) do if d.site then o[id] = d end end print(enc(o))"
    )
    labels = {dock_id: f"{d['site']} {d['name']}" for dock_id, d in docks.items()}
    counts = Counter(labels.values())
    landings = []
    for dock_id in sorted(docks, key=int):
        dock, label = docks[dock_id], labels[dock_id]
        if counts[label] > 1:
            label = f"{label} (dock {dock_id})"
        centre = (dock["x"], dock["y"], dock["z"])
        walk = dock.get("walk")
        boarding = None
        if walk:
            point = (walk["x"], walk["y"], walk["z"])
            if any(round(a, 1) != round(b, 1) for a, b in zip(centre, point, strict=True)):
                boarding = point
        landings.append((dock["map"], *centre, label, boarding))
    return landings


def clip_half_plane(pts, slope, level, above):
    """The part of convex outline pts (x, y) where slope(x, y) is at least (above) or at most level."""
    out = []
    for i, b in enumerate(pts):
        a = pts[i - 1]
        ga, gb = slope(*a) - level, slope(*b) - level
        if not above:
            ga, gb = -ga, -gb
        if gb >= 0:
            if ga < 0:
                t = ga / (ga - gb)
                out.append((a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1])))
            out.append(b)
        elif ga >= 0:
            t = ga / (ga - gb)
            out.append((a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1])))
    return out


def nearest_on_piece(corners, p):
    """(distance, point): the nearest point of a convex planar polygon in 3D, its plane's projection when that lies
    inside, else the nearest point of its outline."""
    if not corners:
        return math.inf, None
    if len(corners) > 2:
        e1 = [corners[1][k] - corners[0][k] for k in range(3)]
        e2 = [corners[2][k] - corners[0][k] for k in range(3)]
        normal = [e1[1] * e2[2] - e1[2] * e2[1], e1[2] * e2[0] - e1[0] * e2[2], e1[0] * e2[1] - e1[1] * e2[0]]
        size = sum(v * v for v in normal)
        if size > 1e-18:
            lift = sum((p[k] - corners[0][k]) * normal[k] for k in range(3)) / size
            foot = tuple(p[k] - lift * normal[k] for k in range(3))
            from baker.geometry import point_in_convex

            if point_in_convex(foot[0], foot[1], [c[:2] for c in corners]):
                return math.dist(p, foot), foot
    best = (math.inf, None)
    for i, a in enumerate(corners):
        b = corners[(i + 1) % len(corners)]
        d = [b[k] - a[k] for k in range(3)]
        n = sum(v * v for v in d)
        t = 0.0 if n == 0 else max(0.0, min(1.0, sum((p[k] - a[k]) * d[k] for k in range(3)) / n))
        q = tuple(a[k] + t * d[k] for k in range(3))
        best = min(best, (math.dist(p, q), q))
    return best


def surface_nearest(poly, p):
    """(distance, point): the nearest point of a native polygon's surface, its Newell plane clamped to the heights of
    its vertices. That surface is the planar part between the two heights and a flat part at each; the nearest point of
    each convex piece is its projection when inside it, else a point of its outline."""
    cx, cy, cz, gx, gy = poly["plane"]
    low, high = poly["zs"]

    def plane_z(x, y):
        return cz + gx * (x - cx) + gy * (y - cy)

    footprint = poly["xy"]
    aloft = clip_half_plane(footprint, plane_z, high, True)
    inland = clip_half_plane(clip_half_plane(footprint, plane_z, low, True), plane_z, high, False)
    below = clip_half_plane(footprint, plane_z, low, False)
    pieces = (
        [(x, y, plane_z(x, y)) for x, y in inland],
        [(x, y, high) for x, y in aloft],
        [(x, y, low) for x, y in below],
    )
    return min(nearest_on_piece(corners, p) for corners in pieces)


def closest(graph, key, p):
    """(distance, point): a poly's nearest point to p in 3D. A poly under the point's own horizontal position can have
    standable ground nearer than the one directly below on a slope."""
    from baker.geometry import point_in_convex

    poly = graph.polys[key]
    x, y, z = p
    if point_in_convex(x, y, poly["xy"]):
        return surface_nearest(poly, p)
    best = (math.inf, None)
    pts = poly["pts"]
    for i in range(len(pts)):
        a, b = pts[i], pts[(i + 1) % len(pts)]
        d = [b[k] - a[k] for k in range(3)]
        n = sum(v * v for v in d)
        t = 0.0 if n == 0 else max(0.0, min(1.0, sum((p[k] - a[k]) * d[k] for k in range(3)) / n))
        q = tuple(a[k] + t * d[k] for k in range(3))
        best = min(best, (math.dist(p, q), q))
    return best


class Graph:
    """nav_reference over one area's tiles, with a bounding-box index so locating many points stays quick."""

    def __init__(self, ref, map_id, tiles):
        self.g = ref.load(map_id, tiles)
        self.index = {}
        for key, p in self.g.polys.items():
            xs, ys = [q[0] for q in p["pts"]], [q[1] for q in p["pts"]]
            for i in range(math.floor(min(xs) / 8), math.floor(max(xs) / 8) + 1):
                for j in range(math.floor(min(ys) / 8), math.floor(max(ys) / 8) + 1):
                    self.index.setdefault((i, j), []).append(key)
        polys = self.g.polys

        def locate(point, tile=None):
            x, y, z = point
            from baker.geometry import point_in_convex, poly_distance

            best = None
            for di in (0, -1, 1):
                for dj in (0, -1, 1):
                    for key in self.index.get((math.floor(x / 8) + di, math.floor(y / 8) + dj), ()):
                        p = polys[key]
                        if point_in_convex(x, y, p["xy"]):
                            d = abs(self.g.height(key, x, y) - z)
                        else:
                            d = poly_distance(point, p["pts"]) + 50
                        if best is None or d < best[0]:
                            best = (d, key)
            return best and best[1]

        self.g.locate = locate
        # Weakly connected parts (a drop joins its ledge and landing): a walk between two parts has no reference,
        # known without searching the whole area.
        self.part = self.g.weak_components()

    def reach(self, p):
        """The nearest interaction point on each polygon within talking distance."""
        x, y, _ = p
        cells = math.ceil(INTERACTION / 8)
        keys = {
            key
            for di in range(-cells, cells + 1)
            for dj in range(-cells, cells + 1)
            for key in self.index.get((math.floor(x / 8) + di, math.floor(y / 8) + dj), ())
        }
        return {key: hit for key in keys if (hit := closest(self.g, key, p))[0] <= INTERACTION}

    def length(self, a, b):
        """Walk between the nearest reachable interaction points. A one-way drop can make a closer pair unusable."""
        # The fixture writes positions to a tenth of a yard. Measure the coordinates the planner will receive.
        ra, rb = (self.reach(tuple(round(v, 1) for v in point)) for point in (a, b))
        pairs = sorted(
            (da + db, ka, kb)
            for ka, (da, _) in ra.items()
            for kb, (db, _) in rb.items()
            if self.part[ka] == self.part[kb]
        )
        for reach, ka, kb in pairs:
            walk = self.g.walk(ra[ka][1], rb[kb][1], (ka, kb), running=True)
            if walk is not None:
                return round(walk.cost, 1), round(reach, 1)
        return None


def tiles(x0, y0, x1, y1, pad=1):
    r = sorted(int(32 - x / gen_nav.T) for x in (x0, x1))
    c = sorted(int(32 - y / gen_nav.T) for y in (y0, y1))
    return [(i, j) for i in range(r[0] - pad, r[1] + pad + 1) for j in range(c[0] - pad, c[1] + pad + 1)]


def city_walks(ref, spawns, mmaps, terrain, jobs):
    walks = []
    landings = lifts()
    for zone, (_, m, x0, y0, x1, y1) in sorted(capitals().items()):
        places, seen = [], set()
        for entry, who, sub, flags, sm, x, y, z, _ in spawns:
            kind = next((v for k, v in SERVICES.items() if flags & k), None)
            if kind and sm == m and x0 <= x <= x1 and y0 <= y <= y1 and entry not in seen:
                seen.add(entry)
                places.append((kind, f"{who} <{sub}>" if sub else who, x, y, z))
        boarding = {}
        for lm, x, y, z, label, lip in landings:
            if lm == m and x0 <= x <= x1 and y0 <= y <= y1:
                place = ("lift", label, x, y, z)
                places.append(place)
                if lip is not None:
                    boarding[place] = ("lift", f"{label} boarding point", *lip)
        os.environ["NAV_MM"] = mmaps.format(map=m)
        os.environ["NAV_MAPS"] = terrain[m]
        graph = None  # one capital's graph in memory at a time
        gc.collect()
        graph = Graph(ref, m, tiles(x0, y0, x1, y1))
        pairs = []
        for a in places:
            for b in places:
                if a is not b and (a[0] in HUBS or b[0] in HUBS):
                    pairs.append((a, b))
                    if a in boarding or b in boarding:
                        pairs.append((boarding.get(a, a), boarding.get(b, b)))
        with workers(jobs, graph.length) as each:
            lengths = each((start[2:], end[2:]) for start, end in pairs)
            for (start, end), length in zip(pairs, lengths, strict=True):
                walks.append((f"{zone} {start[1]} -> {end[1]}", m, start[2:], end[2:], length or (None, None)))
        hubs = sum(p[0] in HUBS for p in places)
        print(f"{zone}: {len(places)} places, {hubs} hubs", file=sys.stderr)
    return walks


def terrain_heights(directory, map_id):
    """height(x, y) over a map's extracted terrain; None over a hole or off the map. Callers go tile by tile, so only
    the last few tiles read are kept."""
    from functools import lru_cache

    from terrain import TILE, Tile

    @lru_cache(maxsize=16)
    def tile_at(row, col):
        path = Path(directory) / f"{map_id:04d}_{row:02d}_{col:02d}.map"
        return Tile(path.read_bytes(), path.name) if path.is_file() else None

    def height(x, y):
        row, col = int(32 - x / TILE), int(32 - y / TILE)
        tile = tile_at(row, col)
        return tile and tile.height((32 - row) - x / TILE, (32 - col) - y / TILE)

    return height


def tile_caves(ref, m, height, tile, under):
    """{mouth poly: (depth, spawn, mouth centre, walks in and out)} of the caves the spawns under one tile lie in."""
    import heapq

    gc.collect()
    r, cl = tile
    graph = Graph(ref, m, [(r + dr, cl + dc) for dr in (-1, 0, 1) for dc in (-1, 0, 1)])
    g = graph.g

    def centre(key):
        pts = g.polys[key]["pts"]
        return tuple(sum(p[a] for p in pts) / len(pts) for a in range(3))

    dist, mouth, heap = {}, {}, []
    for key in g.polys:
        c = centre(key)
        h = height(c[0], c[1])
        if h is None or c[2] >= h - gen_nav.CLIMB:
            dist[key], mouth[key] = 0.0, key
            heap.append((0.0, key))
    heapq.heapify(heap)
    while heap:
        d, u = heapq.heappop(heap)
        if d > dist[u]:
            continue
        cu = centre(u)
        for w in g.adj.get(u, ()):
            if w in g.polys:
                nd = d + math.dist(cu, centre(w))
                if nd < dist.get(w, math.inf):
                    dist[w], mouth[w] = nd, mouth[u]
                    heapq.heappush(heap, (nd, w))
    deepest = {}
    for s in under:
        reach = graph.reach(s[5:8])
        if not reach:
            continue  # the spawn stands on nothing: the coverage check reports it
        key = min(reach, key=lambda k: (reach[k], k))
        if dist.get(key, 0) > deepest.get(mouth.get(key), (0,))[0]:
            deepest[mouth[key]] = (dist[key], s)
    caves = {}
    for key, (depth, s) in deepest.items():
        a = centre(key)
        caves[key] = (depth, s, a, (graph.length(a, s[5:8]), graph.length(s[5:8], a)))
    return caves


def cave_walks(ref, spawns, mmaps, terrain, jobs):
    """Into and out of every cave: a spawn more than gen_nav.CLIMB below the terrain over it is underground. Each
    underground spawn's tile is loaded with its eight neighbours, one window per process to keep memory to nine tiles.
    Every underground poly is joined to its nearest open poly (one not under the terrain) by one search out from all
    the open ones; the open poly reached is the cave's mouth. Each mouth's cave is walked to and from the spawn
    farthest inside it."""
    walks = []
    for m in MAPS:
        height = terrain_heights(terrain[m], m)
        os.environ["NAV_MM"] = mmaps.format(map=m)
        os.environ["NAV_MAPS"] = terrain[m]
        by_tile = {}
        tile_of = lambda s: (int(32 - s[5] / gen_nav.T), int(32 - s[6] / gen_nav.T))  # noqa: E731
        for s in sorted(spawns, key=tile_of):
            if s[4] == m and (h := height(s[5], s[6])) is not None and s[7] < h - gen_nav.CLIMB:
                by_tile.setdefault(tile_of(s), []).append(s)
        caves = {}  # mouth poly -> tile_caves' entry for the deepest spawn of any tile
        with workers(jobs, partial(tile_caves, ref, m, height)) as each:
            for found in each(sorted(by_tile.items())):
                for key, cave in found.items():
                    if key not in caves or cave[0] > caves[key][0]:
                        caves[key] = cave
        for _, s, a, (into, out) in sorted(caves.values(), key=lambda v: v[2]):
            name = f"cave {m} {a[0]:.0f},{a[1]:.0f} {s[1]}"
            walks.append((name + " in", m, a, s[5:8], into or (None, None)))
            walks.append((name + " out", m, s[5:8], a, out or (None, None)))
        print(f"map {m}: {len(by_tile)} tiles with underground spawns, {len(caves)} caves", file=sys.stderr)
    return walks


# Walks other issues settled (#1011): the Dun Algaz pass both ways, the Wetlands to Thelsamar through the tunnel, and an
# Ironforge ramp past 50 degrees.
CASES = [
    ("Dun Algaz pass up", 0, (-4350.2, -2463.7, 216), (-4668.7, -2694.5, 323)),
    ("Dun Algaz pass down", 0, (-4668.7, -2694.5, 323), (-4350.2, -2463.7, 216)),
    ("Wetlands to Thelsamar", 0, (-3900, -2500, 108), (-5378, -2973, 324)),
    ("Ironforge ramp up", 0, (-4971.1, -991.0, 718), (-4963.2, -991.0, 728)),
    ("Ironforge ramp down", 0, (-4963.2, -991.0, 728), (-4971.1, -991.0, 718)),
]


def case_walk(ref, mmaps, terrain, name, m, a, b):
    os.environ["NAV_MM"] = mmaps.format(map=m)
    os.environ["NAV_MAPS"] = terrain[m]
    graph = Graph(ref, m, tiles(a[0], a[1], b[0], b[1], pad=0))  # pad 0 gives the lengths #1011 measured with pad 2
    return name, m, a, b, graph.length(a, b) or (None, None)


def case_walks(ref, mmaps, terrain, jobs):
    with workers(jobs, partial(case_walk, ref, mmaps, terrain)) as each:
        return list(each(CASES))


def check_walk_names(walks):
    """Fail generation if two walks share a label: the spec's failure keys would merge them."""
    counts = Counter(walk[0] for walk in walks)
    duplicates = sorted(name for name, count in counts.items() if count > 1)
    if duplicates:
        raise SystemExit(f"{len(duplicates)} duplicate walk names: {duplicates[:5]}")


def lua(v):
    if v is None:
        return "nil"
    if isinstance(v, str):
        return json.dumps(v, ensure_ascii=False)
    return f"{v:.1f}".rstrip("0").rstrip(".") if isinstance(v, float) else str(v)


def only(found):
    if len(found) != 1:
        raise SystemExit(f"--terrain matches {len(found)} directories: {found}")
    return found[0]


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--mmaps", required=True, help="the raw navmesh tiles per map, a format string with {map}")
    ap.add_argument("--terrain", required=True, help="the extracted terrain maps per map, a glob with {map}")
    ap.add_argument("--offline", action="store_true")
    ap.add_argument(
        "--jobs", type=int, default=1, help="walks and cave tiles measured at once, each in its own process"
    )
    args = ap.parse_args()
    import nav_reference as ref

    classicdb(offline=args.offline)  # fetches the pinned dump once
    spawns = creatures(CACHE / f"classicdb-{DB_REV[:8]}.sql.gz")
    terrain = {m: only(glob.glob(args.terrain.format(map=m))) for m in MAPS}
    walks = city_walks(ref, spawns, args.mmaps, terrain, args.jobs)
    walks += cave_walks(ref, spawns, args.mmaps, terrain, args.jobs)
    walks = case_walks(ref, args.mmaps, terrain, args.jobs) + walks
    check_walk_names(walks)
    source = json.loads((Path(args.mmaps.format(map=0)) / "source.json").read_text())
    out = [
        "-- Generated by tools/gen_caves_cities.py - do not edit.",
        "-- rule-ignore: file-size-no-growth - generated data, one row per walk",
        f"-- Spawns: https://github.com/cmangos/classic-db/tree/{DB_REV}",
        f"-- References: tools/nav_reference.py over the raw navmesh tiles of build {source.get('build')}.",
        "-- spawns[map] = { x, y, z, ... }; walks = { { name, map, x1, y1, z1, x2, y2, z2, reference, reach }, ... }",
        "-- stylua: ignore",
        "return {",
        "\tspawns = {",
    ]
    for m in MAPS:
        pts = sorted({tuple(round(v, 1) for v in s[5:8]) for s in spawns if s[4] == m and s[8]})
        out.append(f"\t\t[{m}] = {{")
        out += ["\t\t\t" + ", ".join(lua(c) for p in pts[i : i + 6] for c in p) + "," for i in range(0, len(pts), 6)]
        out.append("\t\t},")
    out += ["\t},", "\twalks = {"]
    for name, m, a, b, (length, reach) in walks:
        out.append("\t\t{ " + ", ".join(lua(v) for v in (name, m, *a, *b, length, reach)) + " },")
    out += ["\t},", "}", ""]
    OUTPUT.write_text("\n".join(out))
    print(f"{OUTPUT.relative_to(ROOT)}: {len(spawns)} spawns, {len(walks)} walks", file=sys.stderr)


if __name__ == "__main__":
    main()
