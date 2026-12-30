# rule-ignore: file-size-no-growth - one map bake shares one set of globals
"""Build a map's walking-route data (HPA* graph + per-cluster 8 yd grids) as an addon Lua file.

usage: gen_nav.py [<out.lua>] --map <id> [--name "<title>"] [--rows r0 r1 --cols c0 c1] [--jobs n]

Reads our own bake of the local client (TrinityCore mmtile layout <mm>/MMMM_RR_CC.mmtile, one Detour tile
per ADT) from NAV_MM. The tile bounding box comes from the .mmtile files present (optionally cut to --rows/--cols).
Every tile with walkable data becomes a cluster. Poly components a player cannot reach are dropped over the whole
map: those holding none of the map's fixed places (tools/baker/places.lua: flight masters, docks and lift ends, portal
ends, teleport landings) nor reached by a one-way drop from kept ground, those a place stands on with under
MIN_COMPONENT polys (rooftops, treetops, props), and ground no place enters or no walk returns from that the
rasterized grid holds no way out of, such as the sealed terrain under Stormwind.

Streamed so a continent fits in memory: pass 1 finds the poly components over the whole map with a compact
union-find; pass 2 rasterizes each tile from the 3x3 tiles around it (in parallel), then drops the pockets no walk
leaves and rasterizes the tiles around them again; pass 3 builds the HPA graph over
the assembled grid. All iteration is in a canonical (tile, poly) order, so the output is deterministic and a tile's
cells do not depend on which window computed them.

Detour stores vertices as (worldY, worldZ, worldX). Output is in UnitPosition's frame: x grows north (world X),
y grows west (world Y).
"""

import base64
import bisect
import glob
import heapq
import json
import math
import multiprocessing
import os
import pickle
import re
import subprocess
import sys
import time
from array import array
from collections import Counter, defaultdict
from functools import cache, lru_cache
from itertools import chain, pairwise
from pathlib import Path
from textwrap import wrap
from typing import cast

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import baker.step_walks as step_walks  # noqa: E402
from baker.geometry import (
    centroid,
    clip_convex,
    clip_segment,
    downhill_portal,
    height,
    meets_gates,
    nearest_point2,
    plane,
    point_in_convex,
    poly_distance,
    poly_distance2,
    portal_at_level,
)  # noqa: E402
from baker.inputs import arguments, generator_digest, source_label  # noqa: E402
from baker.measure import record, tile_hashes  # noqa: E402
from baker.overhead import RECAST_CELL_HEIGHT, ClusterSurfaces  # noqa: E402
from baker.terrain import encode_sparse as encode_terrain  # noqa: E402
from baker.terrain import sample_cluster  # noqa: E402
from baker.tiles import PLAYER_STEP, load_tile, subtile_links  # noqa: E402
from baker.walk_reach import WalkReach  # noqa: E402
from forever_tools.fsio import atomic_write  # noqa: E402

MM = os.environ.get("NAV_MM", "mm")
MAPS = os.environ.get("NAV_MAPS", "")  # the extractor's maps/ directory; absent for historical bakes without terrain
ROOT = Path(__file__).resolve().parents[2]
T = 1600 / 3
CELLS = 67
CS = T / CELLS
# A swum yard counts as three running ones: beyond the slower pace (4.7 against 7 yd/s), swimming means climbing
# out at a bank that may be a cliff, aggro from things that cannot be outrun, and fatigue far from shore.
SWIM = 3.0
WATER_WALK = 1.0  # walking on water is running
WEIGHTS = (SWIM, WATER_WALK)  # every edge carries one cost per weight, in this order
ENTRANCE_RUN = 20  # longest border run (cells) served by one entrance
# The runtime clamp and settings slider share this limit; do not maintain a separate baker range.
ROAD_FACTOR_MAX = (
    1 + int(re.search(r"^local ROAD_DETOUR_MAX = (\d+)$", (ROOT / "Journey/Hazards.lua").read_text(), re.M)[1]) / 100
)
PRUNE = 1.02  # drop an intra edge when a two-hop path is within 2%
MIN_COMPONENT = 500
DROP_BUCKET = 8.0  # yards: the bucket a drop's ledge and landing find their nearest poly through
DIRS = {(1, 0): 0, (-1, 0): 1, (0, 1): 2, (0, -1): 3, (1, 1): 4, (1, -1): 5, (-1, 1): 6, (-1, -1): 7}
WALK_MARK = 2048  # added to a drop record's cost when the link is a dry walk, not a fall
WALK_SAMPLES = 4  # intervals along each portal the search for a walk's chain of polys tries
MARGIN = 1.0  # a step between cells may use navmesh this far outside the two cells (yd)
CLIMB = 3.0  # two surfaces at one point are the same layer within this height (yd)
ZQ = 2  # base heights are stored to this step (yd)
AREA_GROUND, AREA_GROUND_STEEP, AREA_WATER, AREA_OCEAN = 11, 10, 9, 6
# The player's own limits (benilla-re systems/collision/walking.md, the Forever client's float pool, TrinityCore
# Player::HandleFall): ground from 50 to 61.6 degrees is steep and walked only downhill, a step reaches 2.0 yards, and
# falling hurts past 14.57 yards. A drop's fall costs the time free fall takes, and a slope costs nothing.
GRAVITY = 19.2911  # yards per second squared
RUN = 7.0  # the player's run speed, yards per second
FALL_LIMIT = 14.57  # the longest fall that does not hurt, yards
DROP_COLUMNS = 4  # how far (8-yard cells) from a ledge a baked connection may land
LAYER_MARGIN = DROP_COLUMNS
FLAG_UNDER_HAZARD = 0x80  # Mappster: ground under magma or slime
FLAG_UNDER_LIQUID = 0x40  # Mappster: ground under liquid
SOURCE = source_label(None)
B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

# Set by configure(): the map, its tiles and the global grid.
MAP = 0
TILES = {}  # (rr, cc) -> path
ROWS = COLS = range(0)
CX0 = CY0 = NX = NY = GW = GH = 0
X0 = Y0 = 0.0
ORD = {}  # (rr, cc) -> canonical tile ordinal (rows outer, cols inner)
# Set by components(): each tile's first poly id and each poly's component size.
BASE = {}  # (rr, cc) -> first dense poly id of the tile
HOPS = []  # ((x, y, z) trigger, radius, (x, y, z) landing): Data/Portals.lua ns.Hops on this map
SIZE = array("i")  # dense poly id -> poly count of its navmesh component, 0 where the component is not kept
WALK_LOW, WALK_HIGH = array("d"), array("d")  # dense id -> heights with a return walk / reachable from a place
BLOCKED_DROPS = set()
POCKET = {}  # dense poly id -> group whose exit must be checked on the assembled grid
JOINING = set()  # (cell, poly) of the streets held although they run within CLIMB of another floor: join_parts()
# Nodes are cells (the base surface, ids below GW * GH) and floors (GW * GH + floor index), filled by assemble_floors().
FLOOR_CELL, FLOOR_VAL, FLOOR_Z, FLOOR_LAYER = array("i"), bytearray(), array("f"), bytearray()  # layer: 1 = lowest
BASE_Z = array("f")  # cell -> height of its base surface
LINKS = defaultdict(dict)  # node -> {node it steps to besides the base grid's own: cost in yards, or None for the step}
# (node, node) steps whose direction the navmesh walk decided where the stored heights would not: the runtime takes them
# as written, with no steep test (#1101). A rasterize_tile link marks one with the cost FREE_STEP.
FREE = set()
WALKS = set()  # (u, v) of costed links that are a dry walk, not a fall or a teleport: two-way, never a jump


class Walk(float):
    """A link's cost that prices a dry walk round a corner. A float subclass, so it pickles from the workers."""


FREE_STEP = "free"
NARROW_STEP = "narrow"
WET_STEP = "wet"
STEP_YARDS = defaultdict(dict)  # directed mask steps with a measured running length
TURNS = defaultdict(dict)  # furthest bend outside the cell-wide line, on an 8 by 8 lattice
WET_STEPS = defaultdict(set)  # cluster -> steps without straight dry clearance
NARROW_STEPS = defaultdict(set)  # cluster -> steps with only centre-line dry clearance
LANES = 8  # points across a cell the walk round an obstacle may turn at (fall_points)
STAND_STEPS = 64  # an off-centre standing point is stored to this fraction of a cell on each axis
STANDS = defaultdict(dict)  # cluster -> {node: (x, y) offset in its cell}, for nodes that stand off the cell centre
FLOORS_OF = defaultdict(list)  # cluster -> its floor nodes, by (cell, height)
LINKED_OF = defaultdict(list)  # cluster -> its nodes with LINKS, sorted
FLOORS_AT = {}  # cell -> its floor nodes, lowest first
RASTER_AT = {}  # cell -> its rasterized floor nodes, lowest first: the layers the tiles' links and stands name
# A removed pocket a place can enter, by drop, fall or portal: (value, height) floors by cell mark where it stood,
# with no step or link out, so an endpoint there snaps to it and is unreachable.
SEALED = defaultdict(list)
TERRAIN = {}  # cluster -> its terrain field (tools/baker/terrain.py)
CEILINGS = {}  # cluster -> encoded overhead surfaces
KINDS = defaultdict(int)  # how the encoded links came out: step bits, one-way records, drops
ROAD_CELLS = {}  # global cell -> road coverage (0 to 1) from Data/RoadCells.lua, as the runtime charges it


def configure(map_id, rows=None, cols=None):
    global MAP, TILES, ROWS, COLS, CX0, CY0, NX, NY, GW, GH, X0, Y0, ORD
    KINDS.clear()
    STEP_YARDS.clear()
    TURNS.clear()
    WET_STEPS.clear()
    NARROW_STEPS.clear()
    STANDS.clear()
    MAP = map_id
    TILES = {}
    for path in glob.glob(os.path.join(MM, f"{map_id:04d}_??_??.mmtile")):
        rr, cc = map(int, re.findall(r"_(\d\d)_(\d\d)\.mmtile$", path)[0])
        if (rows is None or rows[0] <= rr <= rows[1]) and (cols is None or cols[0] <= cc <= cols[1]):
            TILES[(rr, cc)] = path
    if not TILES:
        sys.exit(f"no {map_id:04d}_RR_CC.mmtile files in {MM}")
    ROWS = range(min(r for r, _ in TILES), max(r for r, _ in TILES) + 1)
    COLS = range(min(c for _, c in TILES), max(c for _, c in TILES) + 1)
    CX0, CY0 = 31 - max(ROWS), 31 - max(COLS)
    NX, NY = len(ROWS), len(COLS)
    X0, Y0 = CX0 * T, CY0 * T
    GW, GH = NX * CELLS, NY * CELLS
    ORD = {rc: i for i, rc in enumerate(sorted(TILES))}
    global ROAD_CELLS
    ROAD_CELLS = read_roads(map_id)


def enc(v, width):
    assert 0 <= v < 64**width, (v, width)
    return "".join(B64[(v >> (6 * (width - 1 - i))) & 63] for i in range(width))


def encode_ceilings(surfaces):
    """Encode sorted local cell/layer deltas and absolute ceiling heights at 1/8 yd, each with a source bit."""
    symbols = []

    def write(value):
        while value >= 32:
            symbols.append(B64[32 + value % 32])
            value //= 32
        symbols.append(B64[value])

    previous = -1
    for (cell, layer), records in sorted(surfaces.items()):
        node = cell * 64 + layer
        for upper_z, kind in records:
            write(node - previous)
            z = round(upper_z * 8)
            signed = 2 * z if z >= 0 else -2 * z - 1
            write(2 * signed + {"terrain": 0, "structure": 1}[kind])
            previous = node
    return "".join(symbols)


def cluster_of_tile(rr, cc):
    return ((31 - rr) - CX0) * NY + ((31 - cc) - CY0)


def places(map_id):
    """The map's fixed places with a height, as (x, y, z)."""
    run = subprocess.run(
        ["luajit", "tools/baker/places.lua", str(map_id)], cwd=ROOT, check=True, capture_output=True, text=True
    )
    return [tuple(p) for p in json.loads(run.stdout)]


def hops(map_id):
    """The map's hops (Data/Portals.lua ns.Hops): same-map teleports within one walking place, as (trigger, radius,
    landing)."""
    run = subprocess.run(
        ["luajit", "tools/baker/places.lua", str(map_id), "hops"], cwd=ROOT, check=True, capture_output=True, text=True
    )
    return [(tuple(h[:3]), h[3], tuple(h[4:])) for h in json.loads(run.stdout)]


def lifts(map_id):
    """The stops of each of the map's lifts, as lists of (x, y, z)."""
    run = subprocess.run(
        ["luajit", "tools/baker/places.lua", str(map_id), "lifts"], cwd=ROOT, check=True, capture_output=True, text=True
    )
    return [[tuple(stop) for stop in stops] for stops in json.loads(run.stdout)]


def decode_road_runs(s):
    """Positive-painted cells and their coverage (symbol / 63, as Routing/PathGrid.lua reads it): two base64 length
    symbols, then one coverage symbol per run."""
    cells, at = {}, 0
    for pos in range(0, len(s), 3):
        run = B64.index(s[pos]) * 64 + B64.index(s[pos + 1])
        coverage = B64.index(s[pos + 2]) / 63
        if coverage > 0:
            cells.update(dict.fromkeys(range(at, at + run), coverage))
        at += run
    return cells


def off_road(cell, base):
    """The part of a step's cost the road factor scales: Routing/Path.lua charges 1 + (OFFROAD - 1) * (1 - coverage),
    so faint paint is nearly off road and only full coverage is free."""
    return base * (1 - ROAD_CELLS.get(cell, 0.0))


def read_roads(map_id):
    """Data/RoadCells.lua's road cells for a map, as global cell id -> coverage; empty before a road bake."""
    path = ROOT / "Data" / "RoadCells.lua"
    if not path.exists():
        return {}
    found, inside = {}, False
    for line in path.read_text().splitlines():
        if line.strip() == f"[{map_id}] = {{":
            inside = True
            continue
        if inside:
            if line.strip() == "},":
                break
            m = re.match(r'\s*\[(\d+)\] = "([^"]+)"', line)
            if m:
                found[int(m.group(1)) - 1] = decode_road_runs(m.group(2))
    roads = {}
    for k, locals_ in found.items():
        for cell, coverage in locals_.items():
            roads[(k // NY * CELLS + cell // CELLS) * GH + (k % NY * CELLS + cell % CELLS)] = coverage
    return roads


def drop_cost(horizontal, fall):
    """A drop's cost in running yards: the horizontal step plus the time free fall takes at the client's gravity,
    run at the player's speed. Slope never changes how fast ground is crossed, so a fall is the only extra."""
    return horizontal + RUN * math.sqrt(2 * fall / GRAVITY)


def walkable(pts, flags, area, typ):
    # Ground under liquid is a hidden floor, such as the bare terrain about 35 yards under Stormwind. The player's
    # height is unknown when a walk starts, so a route could pick it. The TrinityCore patch bakes it as area 7 with
    # flag 0x40, the flag Mappster gave it, and both are refused here. Steep ground is kept and its steps become
    # downhill-only links.
    return (
        typ == 0
        and area in (AREA_GROUND, AREA_GROUND_STEEP, AREA_WATER, AREA_OCEAN)
        and not flags & (FLAG_UNDER_HAZARD | FLAG_UNDER_LIQUID)
        and pts
    )


def read_tile(rc):
    """One tile's walkable polys as (local index, pts (X, Y, Z), water, steep), its intra-tile links, border edges
    and the one-way drops the local bake emitted as off-mesh connections, as ((start X, Y, Z), (end X, Y, Z))."""
    verts, tile_polys, connections = load_tile(TILES[rc])
    pts_of = [[(verts[v * 3 + 2], verts[v * 3], verts[v * 3 + 1]) for v in pv] for pv, *_ in tile_polys]  # (X, Y, Z)
    ok = [bool(walkable(pts_of[i], flags, area, typ)) for i, (_, _, flags, area, typ) in enumerate(tile_polys)]
    # Detour holds (west, up, north); a connection's ends are in the same frame as the vertices
    drops = [((pos[2], pos[0], pos[1]), (pos[5], pos[3], pos[4])) for pos, _, _, _ in connections]
    polys, links, border, open_edges = [], [], [], []
    for i, (_pv, pn, _flags, area, _typ) in enumerate(tile_polys):
        if not ok[i]:
            continue
        pts = pts_of[i]
        polys.append((i, pts, area in (AREA_WATER, AREA_OCEAN), area == AREA_GROUND_STEEP))
        n = len(pts)
        for e, nb in enumerate(pn):
            p1, p2 = pts[e], pts[(e + 1) % n]
            if nb == 0:
                open_edges.append((i, p1, p2))
                continue
            if nb & 0x8000:  # tile-border edge; detour side 0/4 is an x (= world Y) border
                side = nb & 0xFF
                axis = 1 if side in (0, 4) else 0
                at = p1[axis]
                key = ("y" if axis else "x", round(at, 1))
                lo, hi = sorted((p1[1 - axis], p2[1 - axis]))
                border.append((key, i, lo, hi, (p1[2] + p2[2]) / 2, at))
            elif ok[nb - 1]:
                links.append((i, nb - 1, p1[:2], p2[:2]))
    links.extend(subtile_links(open_edges))
    return polys, links, border, drops


def match_borders(border):
    """Match overlapping edges by their rounded grouping key. Return each side on its own native line."""
    out = []
    for (axis, _), es in border.items():
        es.sort(key=lambda t: (t[1], t[0]))
        for i in range(len(es)):
            for j in range(i + 1, len(es)):
                if es[j][1] >= es[i][2] - 0.01:
                    break
                a, b = es[i][0], es[j][0]
                if a[0] == b[0]:
                    continue
                lo, hi = max(es[i][1], es[j][1]), min(es[i][2], es[j][2])
                if hi - lo > 0.05 and abs(es[i][3] - es[j][3]) < 4:
                    line_a, line_b = es[i][4], es[j][4]
                    if axis == "y":
                        out.append((a, b, ((lo, line_a), (hi, line_a)), ((lo, line_b), (hi, line_b))))
                    else:
                        out.append((a, b, ((line_a, lo), (line_a, hi)), ((line_b, lo), (line_b, hi))))
    return out


def gid(rc, i):
    return ORD[rc] << 16 | i


def blocked_fall(collision, ledge, land):
    """A compact heightfield drop descends at its landing XY. Test that column in the original collision."""
    x, y, z = land
    low, high = z + RECAST_CELL_HEIGHT, ledge[2]
    terrain = collision.terrain_at(x, y)
    return (terrain is not None and low < terrain <= high) or any(
        low < h <= high for h, _ in collision.structure_at(x, y)
    )


def packed_height(z, step):
    # Raster heights pass through the float32 base and floor arrays before quantization.
    return round(array("f", [z])[0] / step) * step


def cell_centre(i):
    gx, gy = divmod(i, GH)
    return X0 + (gx + 0.5) * CS, Y0 + (gy + 0.5) * CS


def nearest_offsets(i, point):
    """The stored offsets around a point of cell i, as (offset, the point it names)."""
    gx, gy = divmod(i, GH)
    step = CS / STAND_STEPS
    x, y = X0 + gx * CS, Y0 + gy * CS
    ox, oy = int((point[0] - x) // step), int((point[1] - y) // step)
    for sx in range(max(0, ox - 1), min(STAND_STEPS, ox + 2)):
        for sy in range(max(0, oy - 1), min(STAND_STEPS, oy + 2)):
            yield (sx, sy), (x + (sx + 0.5) * step, y + (sy + 0.5) * step)


def floor_at(collision, x, y, z):
    """The original collision floor a stored level stands for at a point: the upward face or terrain nearest it
    within CLIMB, the height two surfaces at one point share a layer within; the level itself where none is."""
    floors = [h for h, upward in collision.structure_at(x, y) if upward]
    floors.append(collision.terrain_at(x, y))
    return min((h for h in floors if h is not None and abs(h - z) <= CLIMB), key=lambda h: abs(h - z), default=z)


def clear_packed_fall(a, za, b, zb, collision):
    """Check the represented fall at its stored levels: move out at ledge height, then descend at the landing.
    FALL_LIMIT holds for the real heights: a stored level is one height for its whole cell, so on a slope the two
    levels can be further apart than the real ledge and landing. A level is one rounded height for its cell, so at
    a fall's point it can lie under or over the floor it stands for; each end is tested from that floor, or the test
    runs through the ledge's own slab (Undercity's canal ledges, stored a yard under their floor) or the landing's
    own ground (a Darnassus slope 1.7 yards over the level)."""
    if za <= zb:
        return False
    za, zb = floor_at(collision(*a), *a, za), floor_at(collision(*b), *b, zb)
    if blocked_fall(collision(*b), (*a, za), (*b, zb)):
        return False
    # Split the outward sweep at every crossed cell boundary. Each interval has one original-collision bin,
    # including when the two packed nodes stand in different source tiles.
    cuts = {0.0, 1.0}
    for start, end, origin in ((a[0], b[0], X0), (a[1], b[1], Y0)):
        first, last = sorted(((start - origin) / CS, (end - origin) / CS))
        for line in range(math.floor(first) + 1, math.ceil(last)):
            cuts.add((origin + line * CS - start) / (end - start))
    p = a
    for t in sorted(cuts)[1:]:
        q = a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t
        if p != q:
            source = collision((p[0] + q[0]) / 2, (p[1] + q[1]) / 2)
            if source.blocks_anchor(p, q, za, za) or source.buries_floor(p, q, za, za):
                return False
        p = q
    return True


def blocked_landings(task):
    """Check all resolved drops into one tile against a single index of its original collision."""
    rc, arcs = task
    source = ClusterSurfaces(MAPS, MAP, *rc, CELLS)
    return {(ledge, land) for _, _, ledge, land in arcs if blocked_fall(source, ledge, land)}


def components(spots, joins=(), lift_stops=(), *, jobs=1):
    """Pass 1: union-find over every walkable poly of the map; SIZE records each poly's component size, or 0 for a
    component not kept. A place stands on its nearest walkable poly in its own or a neighbouring tile, whatever that
    poly's component. joins are hops, (trigger, radius, landing): the polys a hop's two ends stand on are one
    component, as the hop's link joins them. A drop (the local bake's off-mesh connection) leads from the poly its
    ledge stands on to the poly nearest its landing, in the landing's tile, so ground entered only by dropping in,
    such as the Caverns of Time floor, is kept with the ground above it (#1211). A supported lift stop also keeps its
    assigned dry landing even when the landing is a small component."""
    global SIZE, WALK_LOW, WALK_HIGH
    walk = WalkReach()
    BLOCKED_DROPS.clear()
    spots = list(spots) + [h[0] for h in joins] + [h[2] for h in joins]
    lift_stops = set(lift_stops)
    approaches = {n: (math.inf, -1) for n, point in enumerate(spots) if point in lift_stops}
    arcs = defaultdict(list)  # landing tile -> (ledge dense id, landing dense id, ledge point, landing point)
    landing = defaultdict(list)  # tile -> drops landing in it, as (ledge dense id, landing point)
    parent = array("i")
    border = defaultdict(list)
    dense = {}  # (tile, local polygon) -> dense id, only while matching borders
    near = defaultdict(list)  # tile -> the places in it or a neighbouring tile
    for n, (x, y, _) in enumerate(spots):
        rr, cc = int(32 - x / T), int(32 - y / T)
        if (rr, cc) in TILES:
            for dr in (-1, 0, 1):
                for dc in (-1, 0, 1):
                    near[(rr + dr, cc + dc)].append(n)
    stand = [(math.inf, -1)] * len(spots)  # place -> (distance, dense id of the poly it stands on)

    def find(x):
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    def nearest(polys, base, points, standing=False):
        """The dense id of the poly of a tile nearest each point, or -1 for a tile with none. Polys are bucketed by
        their horizontal bounds and searched ring by ring outward, as a continent has tens of thousands of drops.
        standing keeps only a poly the point stands on, as pick_surface matches a drop's end on the grid: within
        MARGIN of its outline and CLIMB of its height there. A wall top's ledge stands on no poly, and the street
        nearest it in 3D is no way into the drop's landing (Undercity's canal pocket)."""
        if not points or not polys:
            return [-1] * len(points)
        buckets = defaultdict(list)
        for n, (_, pts, _, _) in enumerate(polys):
            xs, ys = [p[0] for p in pts], [p[1] for p in pts]
            for bx in range(int(min(xs) // DROP_BUCKET), int(max(xs) // DROP_BUCKET) + 1):
                for by in range(int(min(ys) // DROP_BUCKET), int(max(ys) // DROP_BUCKET) + 1):
                    buckets[(bx, by)].append(n)
        found = []
        for point in points:
            cx, cy = int(point[0] // DROP_BUCKET), int(point[1] // DROP_BUCKET)
            best, seen, ring = (math.inf, -1), set(), 0
            # a poly first met in ring k is at least (k - 1) buckets away horizontally
            reach = MARGIN if standing else math.inf
            while (ring - 1) * DROP_BUCKET <= min(best[0], reach):
                for bx in range(cx - ring, cx + ring + 1):
                    for by in range(cy - ring, cy + ring + 1):
                        if max(abs(bx - cx), abs(by - cy)) != ring:
                            continue
                        for n in buckets.get((bx, by), ()):
                            if n not in seen:
                                seen.add(n)
                                pts = polys[n][1]
                                d = poly_distance(point, pts)
                                if d < best[0] and (not standing or stands_on(point, pts)):
                                    best = (d, base + n)
                ring += 1
            found.append(best[1])
        return found

    def tile_of(point):
        return int(32 - point[0] / T), int(32 - point[1] / T)

    def land_drops(rc, ends, polys, base):
        if not ends:
            return
        for (a, ledge, land), b in zip(ends, nearest(polys, base, [e[2] for e in ends]), strict=True):
            if a < 0 or b < 0:
                continue
            arcs[rc].append((a, b, ledge, land))

    for rc in sorted(TILES):
        polys, links, edges, drops = read_tile(rc)
        BASE[rc] = base = len(parent)
        loc = {i: base + n for n, (i, _, _, _) in enumerate(polys)}
        walk.add_tile(polys, links, loc, edges)
        drops = [(ledge, land) for ledge, land in drops if tile_of(land) in TILES]
        ledges = nearest(polys, base, [ledge for ledge, _ in drops], standing=True)
        for (ledge, land), a in zip(drops, ledges, strict=True):
            landing[tile_of(land)].append((a, ledge, land))
        ends = landing.pop(rc, [])
        land_drops(rc, ends, polys, base)
        parent.extend(range(base, base + len(polys)))
        for i, j, _, _ in links:
            parent[find(loc[i])] = find(loc[j])
        for n in near.get(rc, ()):
            point = spots[n]
            x, y, z = point
            for i, pts, water, steep in polys:
                # the gap to the poly's bounding box never exceeds the distance to the poly
                gap = max(max(min(p[a] for p in pts) - point[a], point[a] - max(p[a] for p in pts)) for a in range(3))
                lip_candidate = n in approaches and not (water or steep) and gap <= min(CS, approaches[n][0])
                if gap >= stand[n][0] and not lip_candidate:
                    continue
                d = poly_distance(point, pts)
                if d < stand[n][0]:
                    stand[n] = (d, loc[i])
                # The animation's stop is at the car origin. The lip can be in the next walking cell, but a player
                # must be able to step across. Reject dry ground beyond a cell horizontally or the player's step height.
                if not lip_candidate or d >= approaches[n][0] or poly_distance2(x, y, [p[:2] for p in pts]) > CS:
                    continue
                px, py = nearest_point2(x, y, [p[:2] for p in pts])
                center = tuple(sum(p[axis] for p in pts) / len(pts) for axis in range(3))
                if abs(height({"plane": plane(pts, center)}, px, py) - z) <= PLAYER_STEP:
                    approaches[n] = (d, loc[i])
        for key, i, lo, hi, z, at in edges:
            dense[rc, i] = loc[i]
            border[key].append(((rc, i), lo, hi, z, at))
    for rc in sorted(landing):  # drops landing in a tile read before the ledge's
        ends = landing.pop(rc)
        land_drops(rc, ends, read_tile(rc)[0], BASE[rc])
    for a, b, side_a, side_b in match_borders(border):
        walk.add_border(dense[a], dense[b], side_a, side_b)
        parent[find(dense[a])] = find(dense[b])
    ends = len(spots) - 2 * len(joins)
    for n in range(len(joins)):
        a, b = stand[ends + n][1], stand[ends + len(joins) + n][1]
        if a >= 0 and b >= 0:
            parent[find(a)] = find(b)
    size = defaultdict(int)
    for x in range(len(parent)):
        size[find(x)] += 1
    reached = {find(x) for _, x in stand if x >= 0}
    if not reached:
        sys.exit(f"no fixed place of map {MAP} stands on the selected tiles, so none of their ground is reachable")
    # A place keeps its component unless that is a speck. A lift carries a player to its boarding lip even when the
    # landing is small, and a drop reaches only its landing, so a roof that drops to the ground is not kept by it.
    placed = {r for r in reached if size[r] >= MIN_COMPONENT}
    placed.update(find(x) for _, x in approaches.values() if x >= 0)
    seeds = [(node, spots[n][2]) for n, (_, node) in enumerate(stand) if node >= 0 and find(node) in placed]
    seeds.extend((node, spots[n][2]) for n, (_, node) in approaches.items() if node >= 0)
    if MAPS and arcs:
        for blocked in run_clusters(blocked_landings, arcs.items(), jobs, chunksize=1):
            BLOCKED_DROPS.update(blocked)
    down = defaultdict(set)
    # Release the endpoint batches before the continent-wide height searches allocate their arrays.
    for rc in tuple(arcs):
        for a, b, ledge, land in arcs.pop(rc):
            if (ledge, land) not in BLOCKED_DROPS:
                down[find(a)].add(find(b))
                walk.add_drop(a, ledge[2], b, land[2])
    WALK_HIGH = walk.height_limits(seeds)
    WALK_LOW = walk.height_limits(seeds, reverse=True)
    kept = set(placed)
    todo = list(kept)
    while todo:
        for r in down[todo.pop()] - kept:
            kept.add(r)
            todo.append(r)
    SIZE = array("i", (size[r] if r in kept else 0 for r in map(find, range(len(parent)))))
    # Whether a pocket can be left is the grid's question, asked once it is rasterized (trapped()): the navmesh's own
    # links miss the seams the grid steps across, so a city ledge reads as sealed when the walk leaves it.
    POCKET.clear()
    for node, root in enumerate(map(find, range(len(parent)))):
        if root not in kept:
            continue
        if root not in placed:
            POCKET[node] = root
        elif WALK_HIGH[node] == -math.inf or WALK_LOW[node] == math.inf:
            # A placed component can hold ground no place enters, or a one-way landing with no return walk. The navmesh
            # can show the first a way out the grid refuses, as a drop into a canal from the ground under Stormwind.
            POCKET[node] = walk.ordinary_group(node)
    big = sorted((size[r] for r in kept), reverse=True)
    print(
        f"tiles {len(TILES)}, polys {len(parent)}, components {len(size)}, reached {len(reached)}, kept {len(big)} "
        f"({sum(big)} polys, {len(kept - placed)} by a drop): {big[:12]}{' ...' if len(big) > 12 else ''}",
        flush=True,
    )


def load_window(tiles):
    """Kept polys of some tiles keyed by gid, with their adjacency and portals (world coordinates)."""
    polys, adj, portal, border = {}, defaultdict(set), {}, defaultdict(list)
    for rc in sorted(tiles, key=ORD.__getitem__):
        tp, links, edges, _ = read_tile(rc)
        base = BASE[rc]
        kept = set()
        for n, (i, pts, water, steep) in enumerate(tp):
            if not SIZE[base + n]:
                continue
            kept.add(i)
            nv = len(pts)
            c = tuple(sum(p[a] for p in pts) / nv for a in range(3))
            polys[gid(rc, i)] = dict(
                pocket=POCKET.get(base + n),
                walk_low=WALK_LOW[base + n],
                walk_high=WALK_HIGH[base + n],
                c=c,
                water=water,
                steep=steep,
                size=SIZE[base + n],
                pts=[(p[0], p[1]) for p in pts],
                plane=plane(pts, c),
                zs=(min(q[2] for q in pts), max(q[2] for q in pts)),
            )
        for i, j, p1, p2 in links:
            if i in kept and j in kept:
                adj[gid(rc, i)].add(gid(rc, j))
                portal[(gid(rc, i), gid(rc, j))] = (p1, p2)
        for key, i, lo, hi, z, at in edges:
            if i in kept:
                border[key].append(((rc, i), lo, hi, z, at))
    for a, b, side_a, side_b in match_borders(border):
        u, v = gid(*a), gid(*b)
        adj[u].add(v)
        adj[v].add(u)
        portal[u, v], portal[v, u] = side_a, side_b
    return polys, adj, portal


def append_spaced(samples, pieces, ranked, chosen, taken):
    for n in ranked:
        if pieces[n] not in taken and all(abs(samples[n][1] - samples[c][1]) >= CLIMB for c in chosen):
            chosen.append(n)
            taken.add(pieces[n])


def replace_ledges(samples, pieces, ranked, chosen, taken, entered, ledges):
    """Let ground a player can enter take the place of a ledge only left by a drop, where no anchor fits beside it.

    As the cell's floor the ledge takes every arrival within CLIMB, and nothing walks up to it from the street.
    """
    for n in ranked:
        if n not in entered or any(c in entered and pieces[c] == pieces[n] for c in chosen):
            continue
        near = [c for c in chosen if abs(samples[c][1] - samples[n][1]) < CLIMB]
        if near and all(c in ledges and samples[c][0] <= samples[n][0] for c in near):
            chosen[chosen.index(near[0])] = n
            chosen[:] = [c for c in chosen if c not in near]
            taken.add(pieces[n])


def crowded_streets(samples, pieces, ranked, chosen, taken):
    """The streets a player can enter that have no layer because another floor of the cell runs within CLIMB: the best
    sample of each, at a packed height of its own."""
    levels = {packed_height(samples[c][1], ZQ if c == chosen[0] else 1) for c in chosen}
    streets, seen = [], set(taken)
    for n in ranked:
        level = packed_height(samples[n][1], 1)
        if pieces[n] not in seen and level not in levels:
            seen.add(pieces[n])
            levels.add(level)
            streets.append(n)
    return streets


def shared_anchors(samples, pieces, chosen, polys, portals, box):
    """Choose a single encodable anchor for pieces that share a local walk and standing heights."""
    members = defaultdict(list)
    for n, group in enumerate(pieces):
        members[group].append(n)

    kept = []
    limits = {}
    for index, n in enumerate(chosen):
        group = pieces[n]
        zs = [samples[j][1] for j in members[group]]
        zs.append(packed_height(samples[n][1], ZQ if n == chosen[0] else 1))
        limits[group] = min(zs), max(zs)
        for pos, c in enumerate(kept):
            lo, hi = limits[pieces[c]]
            low, high = min(lo, limits[group][0]), max(hi, limits[group][1])
            if not samples[n][5] or high - low >= 2 * CLIMB:
                continue
            winner = samples[c][3]
            candidate = samples[n][3]
            a, b = polys[winner], polys[candidate]
            if a["steep"] or a["water"] != b["water"]:
                continue
            edge = portals.get((winner, candidate))
            reverse = portals.get((candidate, winner))
            if edge is None or reverse not in (edge, edge[::-1]):
                continue
            # The same point on a reciprocal portal proves a walk from ordinary ground
            # onto the tip and back along its contour, entirely inside this cell.
            ends = clip_segment(*edge, box=box)
            if ends is None or not portal_at_level((a, b), ends, samples[n][1]):
                continue
            # Use a real sample on the same winning polygon. Preserve spacing to every remaining
            # layer as well as all native observations and decoded levels assigned to this winner.
            others = [j for j in kept if j != c] + chosen[index + 1 :]
            other_heights = [packed_height(samples[j][1], ZQ if j == kept[0] else 1) for j in others]
            step = 1 if pos else ZQ
            bottom, top = sorted((packed_height(samples[c][1], step), packed_height(samples[n][1], 1)))
            for j in (c, *members[pieces[c]]):
                if samples[j][3] != winner:
                    continue
                packed = packed_height(samples[j][1], step)
                # The nearest-floor boundary is halfway between adjacent decoded levels.
                # Keep the outside endpoint facing each unrelated floor. A floor between
                # the two levels needs both endpoints to keep its standing interval.
                if not all((h < bottom and packed == bottom) or (h > top and packed == top) for h in other_heights):
                    continue
                if max(high - packed, packed - low) < CLIMB and all(
                    abs(samples[j][1] - samples[k][1]) >= CLIMB for k in others
                ):
                    kept[pos] = j
                    limits[pieces[c]] = low, high
                    break
            else:
                continue
            break
        else:
            kept.append(n)
    return kept


def rasterize_layers(polys, adj, portal, bounds, separation=None, crowded=None):
    """One layer per piece of surface a cell stands on.

    A cell's candidate surfaces that the navmesh joins inside the cell (+ MARGIN) are one piece of surface, so only
    one of them becomes a layer: a slope that spans more than CLIMB across one cell used to arrive several times, as
    its own floors, and each of those cost a node and its links. Surfaces that only meet elsewhere (a bridge over a
    road, a tunnel under ground) stay floors, and so does steep ground, which the player walks down and never across.
    Prefer the largest component, then ground over steep ground, then the highest surface, so roofs cannot displace
    the city below; keep the other pieces at least CLIMB apart as floors. Narrow passages anchor on a point of the
    passage at the poly's height there, because their cells may have no centre inside the mesh.

    A street that another floor crowds out is a floor too where JOINING names it; the rest go to crowded, by cell.
    """
    ax0, ax1, ay0, ay1 = bounds
    surf = defaultdict(list)  # cell -> [(component size, height, value, poly, point, late, alternate, walled)]

    def at(x, y):
        gx, gy = int((x - X0) // CS), int((y - Y0) // CS)
        return gx * GH + gy if ax0 <= gx <= ax1 and ay0 <= gy <= ay1 else -1

    def can_leave(poly, z):
        return poly["walk_low"] - 0.01 <= z

    def accessible(poly, z):
        return can_leave(poly, z) and z <= poly["walk_high"] + 0.01

    def droppable(candidate):
        """Whether layer admission drops a candidate when its cell has a surface that is entered: one nothing leaves."""
        poly = polys[candidate[3]]
        return not can_leave(poly, candidate[1]) and poly.get("pocket") is None

    def entered_cell(i):
        return any(accessible(polys[s[3]], s[1]) for s in surf[i])

    refused = []  # (cell, poly, point, clipped) for samples refused for want of a way in, by a droppable candidate

    def sample(i, pid, point, clipped=False, admitted=False):
        p = polys[pid]
        z = height(p, *point)
        candidates = [c for c in surf.get(i, ()) if not (admitted and droppable(c))]
        ground = not (p["steep"] or p["water"])
        reached = accessible(p, z)
        alternate = duplicate = False
        for candidate in candidates:
            _, h, _, other, _, _, is_alternate, is_walled = candidate
            if pid == other and z == h:
                if not is_walled:
                    return  # same polygon, height, piece and rank: keep its first anchor
                duplicate = True
            if is_alternate or abs(h - z) >= CLIMB or (ground and polys[other]["steep"]):
                continue
            if not reached:
                if droppable(candidate):
                    refused.append((i, pid, point, clipped))
                return
            # Only a chosen layer can occupy this interval. A nearby candidate could itself lose
            # to a third surface, leaving room for this reachable anchor.
            alternate = True
        cover = None if p["water"] or separation is None else separation(i, p, point)
        if cover == "terrain" and (alternate or clipped):
            return  # the centre lies inside a hillside, so this height is no floor there
        walled = cover == "wall"
        if duplicate and walled:
            return
        surf[i].append((p["size"], z, 2 if p["water"] else 1, pid, point, bool(candidates), alternate, walled))

    for pid in sorted(polys):
        p = polys[pid]
        v = 2 if p["water"] else 1
        xs, ys = [q[0] for q in p["pts"]], [q[1] for q in p["pts"]]
        for gx in range(max(ax0, int((min(xs) - X0) // CS)), min(ax1 + 1, int((max(xs) - X0) // CS) + 1)):
            for gy in range(max(ay0, int((min(ys) - Y0) // CS)), min(ay1 + 1, int((max(ys) - Y0) // CS) + 1)):
                c = (X0 + (gx + 0.5) * CS, Y0 + (gy + 0.5) * CS)
                if point_in_convex(c[0], c[1], p["pts"]):
                    surf[gx * GH + gy].append((p["size"], height(p, *c), v, pid, c, False, False, False))
    # Portals per cell: two polys joined by one inside a cell (+ MARGIN) are the same piece of surface there.
    # A directed portal joins its two polys as much as a two-way one does, whichever id is lower.
    seam = {(min(u, w), max(u, w)): portal.get((u, w)) or portal[(w, u)] for u, w in portal}
    edges = defaultdict(list)
    for (u, w), (e1, e2) in seam.items():
        gx0 = max(ax0, int((min(e1[0], e2[0]) - MARGIN - X0) // CS))
        gx1 = min(ax1, int((max(e1[0], e2[0]) + MARGIN - X0) // CS))
        gy0 = max(ay0, int((min(e1[1], e2[1]) - MARGIN - Y0) // CS))
        gy1 = min(ay1, int((max(e1[1], e2[1]) + MARGIN - Y0) // CS))
        for gx in range(gx0, gx1 + 1):
            for gy in range(gy0, gy1 + 1):
                edges[gx * GH + gy].append((u, w))
    # Passages narrower than a cell: centroid -> shared edge midpoint -> centroid stays inside the two convex polygons.
    # These surfaces anchor on the sampled point of that line, since the cell centre may lie off the mesh, and take the
    # poly's own height there. The centroid's height is the poly's height somewhere else: on a ramp it misplaced a cell
    # by several yards, and the step beside it read as a climb past 50 degrees, so the Dun Algaz tunnel walked one way
    # only (#1011). The first passage through an empty cell supplies its base candidate.
    for u, w in sorted({(min(a, b), max(a, b)) for a in adj for b in adj[a]}):
        pu, pw = polys[u], polys[w]
        e1, e2 = seam[(u, w)]
        mid = ((e1[0] + e2[0]) / 2, (e1[1] + e2[1]) / 2)
        for a, b, pid in ((pu["c"], mid, u), (mid, pw["c"], w)):
            steps = int(math.dist(a[:2], b[:2]) / (CS / 4)) + 1
            for t in range(steps + 1):
                q = (a[0] + (b[0] - a[0]) * t / steps, a[1] + (b[1] - a[1]) * t / steps)
                i = at(*q)
                if i >= 0:
                    sample(i, pid, q)
    # A poly covering part of a cell but not its centre is still ground the player stands on in that cell: a stall or
    # a lamp post on a street's cell centre must not leave the cell only the ground under the city (#1046). It anchors
    # on the centroid of its part inside the cell. It can replace a nearby steep layer or add a floor.
    stood = {i for i, ss in surf.items() if ss}
    for pid in sorted(polys):
        p = polys[pid]
        xs, ys = [q[0] for q in p["pts"]], [q[1] for q in p["pts"]]
        for gx in range(max(ax0, int((min(xs) - X0) // CS)), min(ax1 + 1, int((max(xs) - X0) // CS) + 1)):
            for gy in range(max(ay0, int((min(ys) - Y0) // CS)), min(ay1 + 1, int((max(ys) - Y0) // CS) + 1)):
                i = gx * GH + gy
                x0, y0 = X0 + gx * CS, Y0 + gy * CS
                c = centroid(clip_convex(p["pts"], (x0, x0 + CS, y0, y0 + CS)))
                # A reachable clipped polygon supplies its own ground even if the grid removed the floor above it.
                if c is not None and (i in stood or accessible(p, height(p, *c))):
                    sample(i, pid, c, clipped=True)

    # Admission discards the candidates nothing leaves wherever the cell is entered, so they cannot be why a sample
    # lost its way in: try those again against the candidates that stay.
    for i, pid, point, clipped in [r for r in refused if entered_cell(r[0])]:
        sample(i, pid, point, clipped, admitted=True)

    def pieces(ss, i):
        """The piece of surface each of the cell's candidates stands on, as a group number."""
        parent = {}

        def find(x):
            while parent[x] != x:
                parent[x] = parent[parent[x]]
                x = parent[x]
            return x

        for u, w in edges.get(i, ()):
            if polys[u]["steep"] != polys[w]["steep"]:
                continue  # steep ground is walked down, never the same surface as the ground it leads to
            parent.setdefault(u, u)
            parent.setdefault(w, w)
            a, b = find(u), find(w)
            if a != b:
                parent[a] = b
        return [find(parent.setdefault(s[3], s[3])) for s in ss]

    layers = {}  # cell -> [(height, value, (poly, point))], base first, then floors by height
    for i, ss in surf.items():
        reached = [s for s in ss if accessible(polys[s[3]], s[1])]
        if reached:
            # A player already on a ridge can walk off even when erosion has cut the entrance
            # from the map's fixed places. For a landing with no raw exit, trapped() checks the grid.
            ss = [s for s in ss if can_leave(polys[s[3]], s[1]) or polys[s[3]].get("pocket") is not None]
        piece = pieces(ss, i)
        # Ground both ways beats a steep face within a step of it: the face is walked only downhill, so as the base
        # it shut in the ledge Lord Melenas stands on, two yards under a steep sliver of its rock (#1015).
        # Within a component rank, keep the original sampled height when it fits. The alternate
        # anchors remain eligible if that sample loses. A clipped-only cell has no prior anchor.
        # An anchor that original collision walls off from the cell centre yields to one that stands clear.
        rank = [(s[0], not polys[s[3]]["steep"], not s[7], i not in stood or not s[6], s[1]) for s in ss]
        # Without a centre or passage, all the clipped candidates have the same claim to the base.
        first = [n for n, s in enumerate(ss) if i not in stood or not s[5]]
        # If admission removed every original centre/first sample, the first surviving passage
        # owns the base, as it does when sampling a cell without a centre.
        base = max(first, key=rank.__getitem__, default=0)
        ground = [n for n, s in enumerate(ss) if s[2] == 1 and not polys[s[3]]["steep"]]
        size, z, _, pid, *_ = ss[base]
        if polys[pid]["steep"]:
            # Ground within one layer can replace the selected steep base at the same component rank.
            near = (n for n in ground if ss[n][0] == size and abs(ss[n][1] - z) < CLIMB)
            base = max(near, key=rank.__getitem__, default=base)
        chosen, taken = [base], {piece[base]}
        # Lake and sea beds never reach here: the TrinityCore patch bakes ground the water reaches as area 7, which
        # walkable() refuses. Ground further down, behind solid ground, is a tunnel or a cellar and stays: the
        # Apothecarium ramp runs a hundred yards under the water of the ruins above it (#1015).
        ranked = sorted(range(len(ss)), key=rank.__getitem__, reverse=True)
        append_spaced(ss, piece, ranked, chosen, taken)
        # A bank and the water beside it share the same height slot. Either can be
        # the enterable surface displaced by an exit-only ledge or canal pocket.
        level = set(ground)
        level.update(n for n, s in enumerate(ss) if s[2] == 2)
        entered = {n for n in level if accessible(polys[ss[n][3]], ss[n][1])}
        replace_ledges(ss, piece, ranked, chosen, taken, entered, level - entered)
        if len(chosen) > 1 and edges.get(i) and any(ss[c][5] for c in chosen[1:]):
            gx, gy = divmod(i, GH)
            x, y = X0 + gx * CS, Y0 + gy * CS
            shared = shared_anchors(ss, piece, chosen, polys, portal, (x, x + CS, y, y + CS))
            if len(shared) < len(chosen):
                # A discarded anchor cannot reserve its old height. Its own piece is already
                # represented, but another piece that it displaced can now fit.
                chosen = shared
                append_spaced(ss, piece, ranked, chosen, taken)
        for n in crowded_streets(ss, piece, [n for n in ranked if n in entered and ss[n][2] == 1], chosen, taken):
            if (i, ss[n][3]) in JOINING:
                chosen.append(n)
            elif crowded is not None:
                crowded[i].append((ss[n][3], ss[n][4]))
        chosen[1:] = sorted(chosen[1:], key=lambda n: ss[n][1])
        layers[i] = [(ss[n][1], ss[n][2], (ss[n][3], ss[n][4])) for n in chosen]
        # Every layer's height comes from its anchor, so endpoint snapping and terrain matching use the same surface.
        for z, _, (pid, point) in layers[i]:
            if abs(z - height(polys[pid], *point)) > 0.01:
                raise ValueError(f"cell {i}: layer height {z:.2f} is not poly {pid}'s height at its anchor {point}")

    return layers


def endpoint_fit(poly, x, y, z):
    """The vertical and horizontal gaps to the surface under the nearest point of its outline or interior."""
    qx, qy = nearest_point2(x, y, poly["pts"])
    return abs(height(poly, qx, qy) - z), math.hypot(qx - x, qy - y)


def stands_on(point, pts):
    """Whether a point lies on a navmesh poly: within MARGIN of its outline and CLIMB of its height there."""
    x, y, z = point
    flat = [p[:2] for p in pts]
    if poly_distance2(x, y, flat) > MARGIN:
        return False
    center = tuple(sum(p[axis] for p in pts) / len(pts) for axis in range(3))
    gap, _ = endpoint_fit({"pts": flat, "plane": plane(pts, center)}, x, y, z)
    return gap <= CLIMB


def pick_surface(layers, polys, candidates, x, y, z, ends, joined):
    """The (cell, layer) of the poly an endpoint lies on, chosen by the poly's own height at the point rather than
    the nearest cell anchor within CLIMB. candidates is (cell, dx, dy), the endpoint's own cell first. A layer is one
    piece of surface anchored on one of its polys, so the endpoint's poly matches a layer when it is the anchor or
    when joined(cell, pid, anchor) says the navmesh joins it to the anchor inside the cell. ends are the poly ids the
    endpoint may lie on."""
    near = []
    for pid in ends:
        poly = polys[pid]
        # the heightfield samples points the simplified navmesh outline may just miss, so a poly within a step
        # outside the endpoint counts as the same surface
        gap, dist = endpoint_fit(poly, x, y, z)
        if dist <= MARGIN and gap <= CLIMB:
            near.append((gap, dist, pid))
    best, rank = None, None
    for cell, dx, dy in candidates:
        for la, (_h, _v, anchor) in enumerate(layers.get(cell, ())):
            for gap, dist, pid in near:
                if pid == anchor[0] or joined(cell, pid, anchor):
                    r = (gap, dist, 0 if (dx == 0 and dy == 0) else 1, abs(dx) + abs(dy), dx, dy)
                    if rank is None or r < rank:
                        best, rank = (cell, la), r
    return best


def pick_floor(layers, polys, around, x, y, z, radius):
    """The (cell, layer) of the floor a sphere touches: the navmesh poly nearest the centre within radius, as the layer
    at its height in the cell of its nearest point, that cell first, then those around(x, y) gives. A teleport trigger
    is a sphere the player enters anywhere, and its centre can float over a hole in the floor (the portal in the
    Wizard's Sanctum tower, trigger 704) or above the floor by more than CLIMB (the basement, trigger 702), so neither
    pick_surface's match within CLIMB nor the poly under the centre finds it. Every poly counts, not only the layers'
    anchors: a layer is one piece of surface anchored on one of its polys, which can lie yards from the floor's
    nearest point."""
    near = None
    for poly in polys.values():
        if poly_distance2(x, y, poly["pts"]) > radius:
            continue
        qx, qy = nearest_point2(x, y, poly["pts"])
        h = height(poly, qx, qy)
        d = math.hypot(math.hypot(qx - x, qy - y), h - z)
        if d <= radius and (near is None or d < near[0]):
            near = (d, qx, qy, h)
    if near is None:
        return None
    _d, qx, qy, top = near
    best, rank = None, None
    for cell, dx, dy in around(qx, qy):
        for la, (h, _v, _anchor) in enumerate(layers.get(cell, ())):
            gap = abs(h - top)
            r = (0 if (dx == 0 and dy == 0) else 1, gap)
            if gap <= CLIMB and (rank is None or r < rank):
                best, rank = (cell, la), r
    return best


def dry_segment(polys, adj, portals, pa, a, pb, b, flat=False):
    """Follow a straight segment through dry convex polygons in portal order, never steep ones when flat."""
    dx, dy = b[0] - a[0], b[1] - a[1]
    squared = dx * dx + dy * dy
    if pa == pb:
        return not polys[pa]["steep"] or height(polys[pa], *b) <= height(polys[pa], *a) + 0.01
    if squared == 0:
        return False
    eps = 1e-9
    best = {pa: 0.0}
    queue = [(0.0, pa)]
    while queue:
        at, u = heapq.heappop(queue)
        if at != best[u]:
            continue
        poly = polys[u]
        if poly["steep"]:
            gx, gy = poly["plane"][-2:]
            if flat or gx * dx + gy * dy > 0.01:
                continue
        if u == pb:
            return True
        for v in adj.get(u, ()):
            if polys[v]["water"]:
                continue
            p, q = portals[u, v]
            px, py = p[0] - a[0], p[1] - a[1]
            ex, ey = q[0] - p[0], q[1] - p[1]
            cross = dx * ey - dy * ex
            if abs(cross) <= eps:
                if abs(px * dy - py * dx) > eps:
                    continue
                start, end = sorted(
                    (
                        (px * dx + py * dy) / squared,
                        ((q[0] - a[0]) * dx + (q[1] - a[1]) * dy) / squared,
                    )
                )
                crossing = max(at, start)
                if crossing > end + eps:
                    continue
            else:
                portal_at = (px * dy - py * dx) / cross
                crossing = (px * ey - py * ex) / cross
                if not -eps <= portal_at <= 1 + eps or crossing < at - eps:
                    continue
                crossing = max(at, crossing)
            if crossing <= 1 + eps and crossing < best.get(v, math.inf):
                best[v] = crossing
                heapq.heappush(queue, (crossing, v))
    return False


def dry_corridor(polys, adj, portals, pa, a, pb, b):
    """Certify the convex hull of two dry cells. Every interior mesh edge needs a bidirectional portal.

    A chord may start anywhere in the source cell. With no exposed interior edges it can follow the flat,
    dry mesh through to the target cell. The diagonal hull also covers the approaches to the shared corner.
    """
    eps = 1e-8
    radius = CS / 2
    x0, x1 = min(a[0], b[0]) - radius, max(a[0], b[0]) + radius
    y0, y1 = min(a[1], b[1]) - radius, max(a[1], b[1]) + radius
    sx, sy = b[0] - a[0], b[1] - a[1]
    diagonal = sx != 0 and sy != 0

    def band(p):
        return (p[0] - a[0]) * sy / CS - (p[1] - a[1]) * sx / CS

    def interior_span(p, q):
        clipped = clip_segment(p, q, (x0, x1, y0, y1))
        if clipped is None:
            return None
        u, v = clipped
        if diagonal:
            start, end = band(u), band(v)
            lo, hi = sorted((start, end))
            if lo >= CS - eps or hi <= -CS + eps:
                return None
            if lo < -CS or hi > CS:
                first = max(-CS, min(CS, start))
                last = max(-CS, min(CS, end))
                t0, t1 = (first - start) / (end - start), (last - start) / (end - start)
                u, v = tuple((u[0] + t * (v[0] - u[0]), u[1] + t * (v[1] - u[1])) for t in (t0, t1))
        mx, my = (u[0] + v[0]) / 2, (u[1] + v[1]) / 2
        if x0 + eps < mx < x1 - eps and y0 + eps < my < y1 - eps and math.dist(u, v) > eps:
            return u, v
        return None

    reached, pending = {pa}, [pa]
    while pending:
        u = pending.pop()
        poly = polys[u]
        if poly["water"] or poly["steep"]:
            return False
        for i, q in enumerate(poly["pts"]):
            p = poly["pts"][i - 1]
            span = interior_span(p, q)
            if span is None:
                continue
            start, stop = span
            dx, dy = q[0] - p[0], q[1] - p[1]
            length = math.hypot(dx, dy)
            dx, dy = dx / length, dy / length

            def side(point, dx=dx, dy=dy, p=p):
                return dx * (point[1] - p[1]) - dy * (point[0] - p[0])

            def along(point, dx=dx, dy=dy, p=p):
                return dx * (point[0] - p[0]) + dy * (point[1] - p[1])

            lo, hi = along(start), along(stop)
            openings = []
            for v in adj.get(u, ()):
                reciprocal = portals.get((v, u))
                other = polys[v]
                if reciprocal is None or other["water"] or other["steep"] or side(poly["c"]) * side(other["c"]) >= 0:
                    continue
                forward = portals[u, v]
                if any(abs(side(point)) > eps for point in (*forward, *reciprocal)):
                    continue
                left, right = sorted(map(along, forward))
                back_left, back_right = sorted(map(along, reciprocal))
                left, right = max(lo, left, back_left), min(hi, right, back_right)
                if right > left + eps:
                    openings.append((left, right))
                    if v not in reached:
                        reached.add(v)
                        pending.append(v)
            for left, right in sorted(openings):
                if left > lo + eps:
                    break
                lo = max(lo, right)
            if lo < hi - eps:
                return False
    return pb in reached


def rasterize_tile(rc):
    """Rasterize surfaces, outgoing step masks and floor links for one tile.

    The navmesh walk decides each direction independently, including diagonals. Only steps involving floors
    and costed drops need explicit destinations. A dry-clearance exception leaves the step walkable.
    """
    rr, cc = rc
    window = [(rr + dr, cc + dc) for dr in (-1, 0, 1) for dc in (-1, 0, 1) if (rr + dr, cc + dc) in TILES]
    polys, adj, portal = load_window(window)
    k = cluster_of_tile(rr, cc)
    tx0, tx1, ty0, ty1 = cluster_box(k)
    ax0, ax1 = max(0, tx0 - LAYER_MARGIN), min(GW - 1, tx1 + LAYER_MARGIN)
    ay0, ay1 = max(0, ty0 - LAYER_MARGIN), min(GH - 1, ty1 + LAYER_MARGIN)

    owned_collision = ClusterSurfaces(MAPS, MAP, rr, cc, CELLS, keep_walls=True) if MAPS else None

    @lru_cache(maxsize=1)
    def neighbour_collision(row, col):
        return ClusterSurfaces(MAPS, MAP, row, col, CELLS, keep_walls=True)

    def collision_at(x, y):
        row, col = math.floor(32 - x / T), math.floor(32 - y / T)
        return owned_collision if (row, col) == rc else neighbour_collision(row, col)

    def separated(poly, anchor, point):
        """What original collision stands between a surface's anchor and another point of its cell: a model's
        "wall", "terrain" the point lies under, or None."""
        z = height(poly, *anchor)
        return leg(anchor, z, point, z if poly["steep"] else height(poly, *point))

    def leg(a, za, b, zb):
        """What original collision stands between two points of a cell, at the heights a walk has there."""
        sample = collision_at(*b)
        za, zb = sample.standing_level(*a, za), sample.standing_level(*b, zb)
        if sample.blocks_anchor(a, b, za, zb):
            return "wall"
        return "terrain" if sample.buries_floor(a, b, za, zb) else None

    @cache
    def round_about(i, pid, anchor):
        """The points of cell i a walk reaches from a surface's anchor by clear legs, as (point, height): a grid of
        LANES points across the cell, each on a dry or wet polygon like the anchor's within a step of its height,
        joined to the neighbours beside it. A walk round an obstacle is these legs, each tested against collision."""
        poly, z = polys[pid], height(polys[pid], *anchor)
        gx, gy = divmod(i, GH)
        nodes = {}
        for ix in range(LANES):
            for iy in range(LANES):
                point = X0 + (gx + (ix + 0.5) / LANES) * CS, Y0 + (gy + (iy + 0.5) / LANES) * CS
                levels = [
                    height(other, *point)
                    for other in polys.values()
                    if other["water"] == poly["water"] and point_in_convex(*point, other["pts"])
                ]
                near = [h for h in levels if abs(h - z) <= PLAYER_STEP]
                if near:
                    nodes[ix, iy] = point, min(near, key=lambda h: abs(h - z))
        reached = {n for n, (point, h) in nodes.items() if not leg(anchor, z, point, h)}
        todo = list(reached)
        while todo:
            ix, iy = todo.pop()
            for n in ((ix + dx, iy + dy) for dx in (-1, 0, 1) for dy in (-1, 0, 1)):
                if n in nodes and n not in reached and not leg(*nodes[(ix, iy)], *nodes[n]):
                    reached.add(n)
                    todo.append(n)
        return [nodes[n] for n in sorted(reached)]

    def joined(i, pid, anchor, point):
        """Whether a walk through cell i joins a surface's anchor to a point of the cell with no collision between
        its legs: the straight line, or else the legs round whatever stands in it (#1729)."""
        poly = polys[pid]
        if not separated(poly, anchor, point):
            return True
        if poly["steep"]:
            return False  # steep ground is crossed downhill only, along the straight line
        end = height(poly, *point)
        return any(not leg(*node, point, end) for node in round_about(i, pid, anchor))

    def separation(i, poly, anchor):
        return separated(poly, anchor, cell_centre(i))

    crowded = defaultdict(list)  # cell -> [(poly, point)]
    layers = rasterize_layers(polys, adj, portal, (ax0, ax1, ay0, ay1), separation if MAPS else None, crowded)

    def around(x, y):
        gx, gy = int((x - X0) // CS), int((y - Y0) // CS)
        return [
            ((gx + dx) * GH + gy + dy, dx, dy)
            for dx in (-1, 0, 1)
            for dy in (-1, 0, 1)
            if ax0 <= gx + dx <= ax1 and ay0 <= gy + dy <= ay1
        ]

    def clear_fall(source, a, target, b):
        (i, la), (j, lb) = source, target
        za = packed_height(layers[i][la][0], 1 if la else ZQ)
        zb = packed_height(layers[j][lb][0], 1 if lb else ZQ)
        return clear_packed_fall(a, za, b, zb, collision_at)

    def fall_points(node, end, landing):
        """The offsets where a fall's node can stand: the places in its cell nearest the fall's real end, on a
        polygon that end joins, dry or water as the node is, which the cell's walk and no collision connect to the
        surface's anchor. Steep ground is crossed downhill only, from a landing to the anchor or from the anchor to a
        ledge."""
        i, la = node
        _, value, (pid, anchor) = layers[i][la]
        gx, gy = divmod(i, GH)
        cell = X0 + gx * CS, X0 + (gx + 1) * CS, Y0 + gy * CS, Y0 + (gy + 1) * CS
        points = set()
        for p, poly in polys.items():
            if poly["water"] != (value == 2) or poly_distance2(*end[:2], poly["pts"]) > MARGIN:
                continue
            real = nearest_point2(*end[:2], poly["pts"])
            part = clip_convex(poly["pts"], cell)
            if not part or abs(height(poly, *real) - end[2]) > PLAYER_STEP:
                continue
            for offset, point in nearest_offsets(i, nearest_point2(*end[:2], part)):
                if not point_in_convex(*point, poly["pts"]) or not joined(i, pid, anchor, point):
                    continue
                walk = [(p, real), (p, point), (pid, anchor)]
                if not landing:
                    walk.reverse()
                if all(linked(i, a, i, b) for a, b in pairwise(walk)):
                    points.add((math.dist(end[:2], point), offset, point))
        return [(point, offset) for _, offset, point in sorted(points)]

    @cache
    def placed(fall):
        """Where the two nodes of a fall stand so that the fall they represent is as clear as the real one: as they
        are, else with the landing beside the real landing, else the ledge, else both. None when nothing is clear."""
        source, target, ledge, landing = fall
        a, b = resting(*source), resting(*target)
        if clear_fall(source, a[0], target, b[0]):
            return a, b
        targets = fall_points(target, landing, landing=True)
        for sources in ([a], None):
            if sources is None:
                sources, targets = fall_points(source, ledge, landing=False), [b, *targets]
            for start in sources:
                for end in targets:
                    if clear_fall(source, start[0], target, end[0]):
                        return start, end
        return None

    @cache
    def standing(i, la):
        """Where the packed node of a surface stands, with its stored offset: its resting point, unless the node's
        only clear falls need it elsewhere."""
        rest, moved = resting(i, la), None
        if not MAPS:
            return rest
        for fall in sorted(falls_at.get((i, la), ())):
            points = placed(fall)
            if points is None:
                continue
            point = points[0 if fall[0] == (i, la) else 1]
            if point == rest:
                return rest
            moved = moved or point
        return moved or rest

    @cache
    def resting(i, la):
        """Where a surface's node stands for walking, with its stored offset: the cell centre (no offset) unless
        a model's wall separates the centre from the surface's anchor, then the nearest offset to the anchor
        that collision leaves joined to it."""
        _, value, (pid, anchor) = layers[i][la]
        poly, centre = polys[pid], cell_centre(i)
        if not MAPS or value == 2 or anchor == centre or separation(i, poly, anchor) != "wall":
            return centre, None
        points = sorted((math.dist(anchor, point), offset, point) for offset, point in nearest_offsets(i, anchor))
        clear = [p for p in points if not separated(poly, anchor, p[2])]
        # Prefer the surface's own polygon, whose height is the one stored.
        _, offset, point = min(clear or points, key=lambda p: (not point_in_convex(*p[2], poly["pts"]), p))
        return point, offset

    def clip_within(boxes):
        """The part of a portal inside any of boxes, as its two farthest clipped ends (overlapping boxes touch, so the
        parts join into one); None when it reaches none."""

        def inside(p, q):
            clipped = [c for c in (clip_segment(p, q, box=box) for box in boxes) if c is not None]
            if len(clipped) < 2:
                return clipped[0] if clipped else None
            ends = [e for c in clipped for e in c]
            return max(((e, f) for e in ends for f in ends), key=lambda ef: math.dist(*ef))

        return inside

    def step_clip(i, j):
        """A step belongs to its two cells (+ MARGIN), not to the bounding box of the pair: a diagonal's box holds two
        more cells, and a walk round through them is the two orthogonal steps those cells own, not this one, which
        would take the whole detour for one cell's price (#1108)."""
        return clip_within(
            [
                (X0 + gx * CS - MARGIN, X0 + (gx + 1) * CS + MARGIN, Y0 + gy * CS - MARGIN, Y0 + (gy + 1) * CS + MARGIN)
                for gx, gy in (divmod(i, GH), divmod(j, GH))
            ]
        )

    def linked(i, start, j, end):
        """Is there a navmesh path from a (poly, point) of cell i to one of cell j inside the two cells (+ MARGIN)?

        Steep ground is crossed downhill only, so the search carries a ceiling: the highest the walk can be inside the
        poly it reached. Ordinary ground lifts it; on steep ground the walk leaves through a portal no higher than the
        ceiling, and leaves it at most as high as that portal's top. Without it a path could climb a steep face between
        two ordinary surfaces, such as the slope that joins the terrain under Stormwind to its streets."""
        (pa, a), (pb, b) = start, end
        steep = polys[pa]["steep"] or polys[pb]["steep"]
        if pa == pb and (not steep or height(polys[pb], *b) <= height(polys[pa], *a) + 0.01):
            return True
        inside = step_clip(i, j)
        # Steep anchors go through the search below, which holds them to the downhill rule: a shortcut that joined
        # one poly or two neighbours outright let a flat cell climb onto the steep face beside it, and the step was
        # taken as written, up the mountain outside Ironforge's gate (#1011).
        if pb in adj.get(pa, ()) and not steep:
            # An edge shared anywhere is not a path between these two cells: a street and a keep floor that meet
            # only at a doorway far outside the cells must not link every pair of cells facing each other (#890).
            return inside(*portal[(pa, pb)]) is not None
        hb = height(polys[pb], *b)
        best = {pa: height(polys[pa], *a) if polys[pa]["steep"] else math.inf}
        stack = [pa]
        while stack:
            u = stack.pop()
            ceiling = best[u]
            for v in adj.get(u, ()):
                # Only this part of the portal belongs to the step. Remote ends must not supply a higher
                # entry ceiling or a lower exit from steep ground outside the two cells.
                ends = inside(*portal[(u, v)])
                if ends is None:
                    continue
                if polys[u]["steep"]:
                    ends = downhill_portal(polys[u], ends, ceiling)
                    if ends is None:
                        continue
                top = math.inf
                if polys[v]["steep"]:
                    top = max(height(polys[v], *e) for e in ends)
                    if polys[u]["steep"]:
                        top = min(top, ceiling)
                if v == pb or (
                    point_in_convex(b[0], b[1], polys[v]["pts"]) and abs(height(polys[v], *b) - hb) <= PLAYER_STEP
                ):
                    if not polys[v]["steep"] or height(polys[v], *b) <= top + 0.01:
                        return True
                if best.get(v, -math.inf) >= top:
                    continue
                best[v] = top
                stack.append(v)
        return False

    by_cell = defaultdict(list)  # cell -> the polys whose bounds reach it
    for pid, poly in polys.items():
        xs, ys = [q[0] for q in poly["pts"]], [q[1] for q in poly["pts"]]
        for gx in range(int((min(xs) - X0) // CS), int((max(xs) - X0) // CS) + 1):
            for gy in range(int((min(ys) - Y0) // CS), int((max(ys) - Y0) // CS) + 1):
                by_cell[gx * GH + gy].append(pid)

    def surface_at(end, landing):
        """The grid surface (cell, layer) of the navmesh poly a drop's end lies on: the poly that contains the point
        (or is within a step of its simplified outline) and whose own height there is the drop's, not the nearest
        cell anchor. The poly may be rasterized in a neighbouring cell (a narrow ledge, or a landing just across a
        cell boundary), so look one cell out. The poly is the layer's when the cell's walk joins it to the layer's
        anchor, from the landing to the anchor or from the anchor to the ledge, as fall_points walks."""
        x, y, _ = end
        cells = around(x, y)
        ends = {pid for cell, _, _ in cells for pid in by_cell.get(cell, ())}

        def joined(cell, pid, anchor):
            point = pid, nearest_point2(x, y, polys[pid]["pts"])
            return linked(cell, point, cell, anchor) if landing else linked(cell, anchor, cell, point)

        return pick_surface(layers, polys, cells, *end, ends=ends, joined=joined)

    # Ledge drops: the local bake's one-way off-mesh connections, from a ledge to a landing below it, as the surface
    # nodes the local bake's endpoints stand on. A fall can move either node's standing point, and a node's falls can
    # start in a neighbouring tile, so every tile of the window is read.
    falls, falls_at = [], defaultdict(list)
    for tile in window:
        for ledge, landing in read_tile(tile)[3]:
            if (ledge, landing) in BLOCKED_DROPS or not 0 < ledge[2] - landing[2] <= FALL_LIMIT:
                continue
            source, target = surface_at(ledge, landing=False), surface_at(landing, landing=True)
            if source is None or target is None or source == target:
                continue
            fall = source, target, ledge, landing
            falls_at[source].append(fall)
            falls_at[target].append(fall)
            if tile == rc:
                falls.append(fall)

    def dry_walk(start, end, inside):
        """The shortest dry walk in yards from one (poly, point) to another through the portal parts inside() keeps,
        or None when no walk over flat dry ground joins them there."""
        (pa, a), (pb, b) = start, end
        if any(polys[p]["water"] or polys[p]["steep"] for p in (pa, pb)):
            return None
        a, b = a[:2], b[:2]
        # A clear straight line is the shortest walk there is, and most steps have one.
        if pa == pb or dry_segment(polys, adj, portal, pa, a, pb, b, flat=True):
            return math.dist(a, b)
        clipped, samples = {}, {}

        def portal_samples(u, v):
            key = u, v
            if key not in samples:
                ends = inside(*portal[key])
                clipped[key] = ends
                samples[key] = (
                    None
                    if ends is None
                    else [
                        tuple(ends[0][i] + (ends[1][i] - ends[0][i]) * t / WALK_SAMPLES for i in (0, 1))
                        for t in range(WALK_SAMPLES + 1)
                    ]
                )
            return samples[key]

        # Most pairs the cells do not join have no walk at all: a flood over the polys says so without the search.
        reached, frontier = {pa}, [pa]
        while frontier and pb not in reached:
            u = frontier.pop()
            for v in adj.get(u, ()):
                if v not in reached and not (polys[v]["water"] or polys[v]["steep"]) and portal_samples(u, v):
                    reached.add(v)
                    frontier.append(v)
        if pb not in reached:
            return None

        # A search over points along each portal picks the chain; the pull below measures it exactly. A
        # midpoint alone misread a portal clipped to a corner as a cheap crossing and hid the real chain (#1754).
        before = {(pa, a): None}
        best = {(pa, a): 0.0}
        queue = [(math.dist(a, b), 0.0, pa, a)]
        finished = None
        finish_cost = math.inf
        while queue:
            estimate, spent, u, at = heapq.heappop(queue)
            if spent != best.get((u, at)) or estimate >= finish_cost:
                continue
            if u == pb:
                total = spent + math.dist(at, b)
                if total < finish_cost:
                    finish_cost, finished = total, (u, at)
                continue
            for v in adj.get(u, ()):
                if polys[v]["water"] or polys[v]["steep"]:
                    continue
                points = portal_samples(u, v)
                if points is None:
                    continue
                for q in points:
                    reach = spent + math.dist(at, q)
                    key = v, q
                    if reach < best.get(key, math.inf):
                        best[key] = reach
                        before[key] = (u, at)
                        heapq.heappush(queue, (reach + math.dist(q, b), reach, v, q))
        gates, state = [], finished
        while before[state] is not None:
            previous = before[state]
            gates.append(clipped[previous[0], state[0]])
            state = previous
        gates.reverse()

        # The shortest walk through ordered gates bends only at their ends. Shortest path over those ends, a leg
        # joining two when its straight line meets each gate between in turn: unlike a funnel's left and right, that
        # holds for gates in line with each other, doubled at a tile border or on another floor (#1754).
        ends = [(0, a), *((n, end) for n, gate in enumerate(gates, 1) for end in gate), (len(gates) + 1, b)]
        shortest = [0.0]
        for n, at in ends[1:]:
            reach = math.inf
            for spent, (m, bend) in zip(shortest, ends, strict=False):
                total = spent + math.dist(bend, at)
                if m < n and total < reach and meets_gates(bend, at, gates[m : n - 1]):
                    reach = total
            shortest.append(reach)
        return shortest[-1]

    def walk_round(i, la, j, lb):
        """The dry walk between two surfaces that the two cells themselves do not hold, as its length in yards, or
        None: a floor's dock or stair can bend through the cells beside a diagonal, and no orthogonal step of the
        grid describes it. It is priced by the walk itself, through flat dry ground in the pair's bounding box, not
        as one diagonal."""
        (xi, yi), (xj, yj) = divmod(i, GH), divmod(j, GH)
        box = (
            X0 + min(xi, xj) * CS - MARGIN,
            X0 + (max(xi, xj) + 1) * CS + MARGIN,
            Y0 + min(yi, yj) * CS - MARGIN,
            Y0 + (max(yi, yj) + 1) * CS + MARGIN,
        )
        return dry_walk(layers[i][la][2], layers[j][lb][2], clip_within([box]))

    masks = bytearray(CELLS * CELLS)
    floors, links = [], []
    for gx in range(tx0, tx1 + 1):
        for gy in range(ty0, ty1 + 1):
            i = gx * GH + gy
            surfaces = layers.get(i)
            if not surfaces:
                continue
            if len(surfaces) > 1:
                floors.append((i, [(v, z) for z, v, _ in surfaces[1:]]))
            local = (gx - tx0) * CELLS + gy - ty0
            for d, (dx, dy, length) in enumerate(MOVES):
                jx, jy = gx + dx, gy + dy
                if not (0 <= jx < GW and 0 <= jy < GH):
                    continue
                j = jx * GH + jy
                for la in range(len(surfaces)):
                    for lb in range(len(layers.get(j, ()))):
                        land = surfaces[la][1] == 1 and layers[j][lb][1] == 1
                        if not linked(i, surfaces[la][2], j, layers[j][lb][2]):
                            walked = walk_round(i, la, j, lb) if la or lb else None
                            if walked is not None:
                                links.append((i, layers[i][la][0], j, layers[j][lb][0], Walk(walked)))
                            continue
                        if la or lb:
                            # A layered step can climb a ramp that winds inside its two cells: the walk proves the
                            # link, and its detour past the anchors' straight line is what the step costs on top of
                            # the grid's own (#1754). Only a detour of half a cell or more is a ramp. An anchor can
                            # stand that far off the line a walker takes across several cells, so a shorter detour
                            # is the anchor's, and charging it on every step of a stair adds up to yards nobody walks.
                            start, end = surfaces[la][2], layers[j][lb][2]
                            walked = dry_walk(start, end, step_clip(i, j))
                            if walked is not None:
                                detour = walked - math.dist(start[1], end[1])
                                if detour >= CS / 2:
                                    cost = length * CS + detour
                                    links.append((i, layers[i][la][0], j, layers[j][lb][0], Walk(cost)))
                                    continue
                        restriction = None
                        if land:
                            pa, anchor_a = surfaces[la][2]
                            pb, anchor_b = layers[j][lb][2]
                            a, b = standing(i, la)[0], standing(j, lb)[0]
                            # Refinement draws through cell coordinates; a passage sampled off-center may still be
                            # a valid walk, even when the drawn segment's endpoint is outside its polygon.
                            centre_clear = (
                                (a == anchor_a or point_in_convex(*a, polys[pa]["pts"]))
                                and (b == anchor_b or point_in_convex(*b, polys[pb]["pts"]))
                                and dry_segment(polys, adj, portal, pa, a, pb, b)
                            )
                            if not centre_clear:
                                restriction = WET_STEP
                            elif not dry_corridor(polys, adj, portal, pa, a, pb, b):
                                restriction = NARROW_STEP
                        if la or lb or restriction:
                            links.append((i, la, j, lb, restriction))
                        if not (la or lb):
                            masks[local] |= 1 << d

    # The fall costs free fall's time in running yards on top of the horizontal step.
    for (i, la), (j, lb), ledge, landing in falls:
        if MAPS and not clear_fall((i, la), standing(i, la)[0], (j, lb), standing(j, lb)[0]):
            continue
        cost = drop_cost(math.dist(ledge[:2], landing[:2]), ledge[2] - landing[2])
        links.append((i, layers[i][la][0], j, layers[j][lb][0], cost))
    # Hops: a teleport trigger's floor links one way to its landing's. The teleport is near instant, so the link
    # costs its horizontal span, the least the A* heuristic may charge for it. The tile owning the trigger's cell
    # writes it.
    for (x0, y0, z0), radius, (x1, y1, z1) in HOPS:
        if not (tx0 <= int((x0 - X0) // CS) <= tx1 and ty0 <= int((y0 - Y0) // CS) <= ty1):
            continue
        source = pick_floor(layers, polys, around, x0, y0, z0, radius)
        landing = pick_floor(layers, polys, around, x1, y1, z1, CLIMB)
        if source is None or landing is None:
            # raised, not sys.exit: a pool worker that exits leaves its task unfinished and the bake waiting forever
            raise RuntimeError(
                f"hop at {x0:.1f}, {y0:.1f}, {z0:.1f}: no floor under its {'trigger' if source is None else 'landing'}"
            )
        (i, la), (j, lb) = source, landing
        links.append((i, layers[i][la][0], j, layers[j][lb][0], math.hypot(x1 - x0, y1 - y0)))
    cells = [layers.get(gx * GH + gy) for gx in range(tx0, tx1 + 1) for gy in range(ty0, ty1 + 1)]
    vals = bytes(surfaces[0][1] if surfaces else 0 for surfaces in cells)
    zs = [surfaces[0][0] if surfaces else None for surfaces in cells]
    terrain = sample_cluster(MAPS, MAP, rr, cc, CELLS, ZQ) if MAPS else None
    # Surfaces whose grid exits are pending, as (cell, height, group), for trapped().
    pockets = [
        (i, z, polys[pa]["pocket"])
        for gx in range(tx0, tx1 + 1)
        for gy in range(ty0, ty1 + 1)
        for i in (gx * GH + gy,)
        for z, _, (pa, _) in layers.get(i, ())
        if polys[pa].get("pocket") is not None
    ]

    def pocket_of(pid):
        return polys[pid].get("pocket")

    near_cells = defaultdict(list)  # cell -> the polys within MARGIN of it, in id order, for stacked()
    # In id order: anchors that tie are kept in the order their portals are read.
    for pid in sorted(polys) if pockets else ():
        xs, ys = [q[0] for q in polys[pid]["pts"]], [q[1] for q in polys[pid]["pts"]]
        for gx in range(
            max(tx0, math.ceil((min(xs) - MARGIN - X0) / CS) - 1), min(tx1, int((max(xs) + MARGIN - X0) // CS)) + 1
        ):
            for gy in range(
                max(ty0, math.ceil((min(ys) - MARGIN - Y0) / CS) - 1), min(ty1, int((max(ys) + MARGIN - Y0) // CS)) + 1
            ):
                near_cells[gx * GH + gy].append(pid)

    def stacked(i):
        """The pockets a cell would stand on next, wave by wave, if the pockets it stands on now were removed."""
        gx, gy = divmod(i, GH)
        gone = {pocket_of(pid) for _, _, (pid, _) in layers[i] if pocket_of(pid) is not None}
        waves = []
        while True:
            kept = {pid: polys[pid] for pid in near_cells[i] if pocket_of(pid) not in gone}
            joined = {u: sorted(w for w in adj.get(u, ()) if w in kept) for u in kept}
            again = rasterize_layers(
                kept,
                joined,
                {(u, w): portal[(u, w)] for u in kept for w in joined[u]},
                (gx, gx, gy, gy),
                separation if MAPS else None,
            ).get(i, ())
            wave = [(pocket_of(pid), z, v) for z, v, (pid, _) in again if pocket_of(pid) is not None]
            if not wave:
                return waves
            waves.append(wave)
            gone.update(root for root, _, _ in wave)

    # Each cell that stands on a pocket, with its surfaces' groups and heights and what would stand there once gone.
    stack = {
        i: (
            [(pocket_of(pid), z) for z, _, (pid, _) in layers[i] if pocket_of(pid) is not None],
            stacked(i),
        )
        for i in sorted({i for i, _, _ in pockets})
    }
    # Overhead surfaces by (cell, rasterized layer); assemble() encodes them under each floor's final layer.
    overhead = {}
    if owned_collision is not None:
        for i, cell_surfaces in zip(
            (gx * GH + gy for gx in range(tx0, tx1 + 1) for gy in range(ty0, ty1 + 1)), cells, strict=True
        ):
            for layer, (z, value, (_, (x, y))) in enumerate(cell_surfaces or ()):
                records = tuple(owned_collision.above(x, y, z, water=value == 2))
                if records:
                    overhead[i, layer] = records
    # Surfaces that stand off their cell's centre, as (cell, layer, offset).
    stands = [
        (i, la, offset)
        for gx in range(tx0, tx1 + 1)
        for gy in range(ty0, ty1 + 1)
        for i in (gx * GH + gy,)
        for la in range(len(layers.get(i, ())))
        for offset in (standing(i, la)[1],)
        if offset is not None
    ]
    # Each crowded street with what it walks to and from in the cells around it: (cell, layer), or (cell, None, poly)
    # for another crowded street.
    streets = []
    for gx in range(tx0, tx1 + 1):
        for gy in range(ty0, ty1 + 1):
            i = gx * GH + gy
            for street in crowded.get(i, ()):
                beside = []
                for dx, dy, _ in MOVES:
                    if not (ax0 <= gx + dx <= ax1 and ay0 <= gy + dy <= ay1):
                        continue
                    j = (gx + dx) * GH + gy + dy
                    ends = [((j, lb), end) for lb, (_, value, end) in enumerate(layers.get(j, ())) if value == 1]
                    ends += [((j, None, end[0]), end) for end in crowded.get(j, ())]
                    beside += [to for to, end in ends if linked(i, street, j, end) and linked(j, end, i, street)]
                streets.append(((i, None, street[0]), beside))
    return rc, vals, zs, floors, links, masks, terrain, pockets, stands, overhead, streets, stack


def step_ok(grid, cuts, ux, uy, vx, vy):
    """Orthogonal step into a walkable cell. `cuts` holds codes cell * 4 + d on the lower-x (else lower-y) cell:
    d = 0 closes the +x step, 1 closes the +y step, 2 opens the +x+y diagonal, 3 opens the +x-y diagonal.
    `grid(gx, gy)` is the cell value."""
    if not grid(vx, vy):
        return False
    if vx != ux:
        return (min(ux, vx) * GH + uy) * 4 not in cuts
    return (ux * GH + min(uy, vy)) * 4 + 1 not in cuts


def diag_ok(grid, cuts, ux, uy, vx, vy, step=None):
    """Diagonal step: either L-shaped detour open (so it never adds connectivity), or an explicit diagonal link.
    `step(ux, uy, vx, vy)` is the orthogonal test; the bake and the runtime pass one that leaves out a steep step
    with unequal stored heights, exactly as the old one-way record never fed a detour."""
    if not grid(vx, vy):
        return False
    if step is None:
        step = lambda ax, ay, bx, by: step_ok(grid, cuts, ax, ay, bx, by)  # noqa: E731
    if (step(ux, uy, vx, uy) and step(vx, uy, vx, vy)) or (step(ux, uy, ux, vy) and step(ux, vy, vx, vy)):
        return True
    ax, ay, by = (ux, uy, vy) if vx > ux else (vx, vy, uy)
    return (ax * GH + ay) * 4 + (2 if by > ay else 3) in cuts


MOVES = (
    (1, 0, 1.0),
    (-1, 0, 1.0),
    (0, 1, 1.0),
    (0, -1, 1.0),
    (1, 1, math.sqrt(2)),
    (1, -1, math.sqrt(2)),
    (-1, 1, math.sqrt(2)),
    (-1, -1, math.sqrt(2)),
)


def cell_of(n):
    return n if n < GW * GH else FLOOR_CELL[n - GW * GH]


def value_of(grid, n):
    return grid[n] if n < GW * GH else FLOOR_VAL[n - GW * GH]


def z_of(n):
    return BASE_Z[n] if n < GW * GH else FLOOR_Z[n - GW * GH]


def steep_ok(grid, ux, uy, vx, vy):
    """Steep ground (value 3) is walked downhill only, compared on the stored heights the file holds: the runtime's
    own rule, so the graph and the grid it emits cannot disagree about a step."""
    return steep_node_ok(grid, ux * GH + uy, vx * GH + vy)


def link_ok(grid, u, v):
    """May the runtime take the link u -> v? A step the bake's walk decided is taken as written; any other goes
    through the steep test."""
    return (u, v) in FREE or steep_node_ok(grid, u, v)


def steep_node_ok(grid, u, v):
    """The runtime's steep test between two nodes, base cells or floors: a step with a steep end goes downhill only,
    by the stored heights the file holds. Ordinary ground has no height test: the step exists only the ways linked()
    found a navmesh walk, and that navmesh holds the player's slope and step limits (#1011)."""
    return (value_of(grid, u) != 3 and value_of(grid, v) != 3) or stored_z(v) <= stored_z(u)


def bit_step(g, grid, cuts, ux, uy, vx, vy):
    """An orthogonal step a diagonal detour may take: open, and a steep step only with equal stored heights, exactly
    as the decoder leaves a one-way steep step as its own record instead of feeding the detour."""
    if not step_ok(g, cuts, ux, uy, vx, vy):
        return False
    u, v = ux * GH + uy, vx * GH + vy
    if not steep_node_ok(grid, u, v):
        return False
    if grid[u] == 3 or grid[v] == 3:
        return stored_z(u) == stored_z(v)
    return True


def step_walkable(g, grid, cuts, ux, uy, vx, vy):
    """Read a directed base mask, or recover the step from legacy cuts and stored heights during graph refresh."""
    if isinstance(cuts, bytearray):
        return bool(cuts[ux * GH + uy] & (1 << DIRS[(vx - ux, vy - uy)]))
    if not grid[vx * GH + vy]:
        return False
    if ux == vx or uy == vy:
        return step_ok(g, cuts, ux, uy, vx, vy) and steep_ok(grid, ux, uy, vx, vy)
    if not diag_ok(g, cuts, ux, uy, vx, vy, step=lambda ax, ay, bx, by: bit_step(g, grid, cuts, ax, ay, bx, by)):
        return False
    return steep_ok(grid, ux, uy, vx, vy)


def moves(g, grid, cuts, u, box, swim=SWIM):
    """(v, cost in yards) for the moves out of node u that stay in box: the base grid's 8-neighbour steps, then its
    links to and from floors; entering water costs swim. Every step is walked by the rule the runtime decodes from the
    same grid, cuts and links, so the abstract graph cannot take a step the grid refuses or miss one it allows."""
    gx0, gx1, gy0, gy1 = box
    ux, uy = divmod(cell_of(u), GH)
    prices = STEP_YARDS.get(cluster_of_cell(u), {})
    if u < GW * GH:
        for dx, dy, length in MOVES:
            vx, vy = ux + dx, uy + dy
            if not (gx0 <= vx <= gx1 and gy0 <= vy <= gy1):
                continue
            if step_walkable(g, grid, cuts, ux, uy, vx, vy):
                v = vx * GH + vy
                yield v, prices.get((u, v), length * CS * (swim if grid[v] == 2 else 1))
    for v, cost in sorted(LINKS.get(u, {}).items()):
        vx, vy = divmod(cell_of(v), GH)
        if gx0 <= vx <= gx1 and gy0 <= vy <= gy1:
            if not isinstance(cuts, bytearray) and not link_ok(grid, u, v):
                continue
            if cost is not None:
                yield v, cost
            else:
                length = math.sqrt(2) if vx != ux and vy != uy else 1.0
                yield v, prices.get((u, v), length * CS * (swim if value_of(grid, v) == 2 else 1))


def trapped(grid, cuts, pocket):
    """Return the groups with no exit through the runtime grid. A one-way portal or drop can land on a roof
    whose only exit is a grid step across a navmesh seam (#1211). An exit can pass through another pocket."""
    g = lambda gx, gy: grid[gx * GH + gy]  # noqa: E731
    box = (0, GW - 1, 0, GH - 1)
    into, out = defaultdict(list), []
    for u in pocket:
        for v, _ in moves(g, grid, cuts, u, box):
            if v not in pocket:
                out.append(u)
                break
            into[v].append(u)
    left = set(out)
    while out:
        for u in into[out.pop()]:
            if u not in left:
                left.add(u)
                out.append(u)
    return set(pocket.values()) - {pocket[u] for u in left}


def entered_groups(grid, cuts, pocket, gone, entered):
    """The pocket groups a place or a move from ground that stays enters, as a set of group ids.

    pocket maps each pocket node to its group and gone holds the removed groups; entered holds the groups the
    navmesh reaches from a fixed place. A removed group is entered too when a grid node outside the removed groups
    moves into one of its nodes, by a step or a one-way link.
    """
    removed = {node: root for node, root in pocket.items() if root in gone}
    found = set(entered)
    if not removed:
        return found
    g = lambda gx, gy: grid[gx * GH + gy]  # noqa: E731
    box = (0, GW - 1, 0, GH - 1)
    sources = set()
    for v in removed:
        if v >= GW * GH:
            continue
        vx, vy = divmod(v, GH)
        for dx, dy, _ in MOVES:
            ux, uy = vx + dx, vy + dy
            if 0 <= ux < GW and 0 <= uy < GH:
                u = ux * GH + uy
                if u not in removed and grid[u]:
                    sources.add(u)
    for u, targets in LINKS.items():
        if u not in removed and (u >= GW * GH or grid[u]) and any(v in removed for v in targets):
            sources.add(u)
    for u in sources:
        for v, _ in moves(g, grid, cuts, u, box):
            if v in removed:
                found.add(removed[v])
    return found


def hidden_pockets(stacks, visible, gone):
    """The trapped pockets with the hidden ones that go with them, and the sealed markers the hidden surfaces leave, as
    (cell, value, z, group).

    A cell that stands on a pocket may hide others in a stack under it, as one-triangle scraps over each other. One
    within a player's step of what hides it has no exit that lacks: once the group on top is gone, the next is as
    trapped, and finding that out one round at a time cost a rasterization of the tiles round it for each (#1713).
    stacks maps a cell to (the (group, height) surfaces it stands on, the (group, height, value) surfaces each wave of
    removals would reveal there). Whole groups only: one with a pocket on the grid elsewhere, or with a surface further
    under what hides it, can have an exit of its own, so it waits for trapped() to read it on the grid."""
    waits = set(visible)
    for winners, waves in stacks.values():
        for hiders, wave in zip([winners, *waves], waves, strict=False):
            waits.update(root for root, z, _ in wave if all(abs(z - h[1]) > PLAYER_STEP for h in hiders))
    gone, revealed = set(gone), dict.fromkeys(stacks, 0)
    while True:
        fresh = set()
        for cell, k in revealed.items():
            winners, waves = stacks[cell]
            while k < len(waves) and {h[0] for h in (waves[k - 1] if k else winners)} <= gone:
                fresh.update(root for root, _, _ in waves[k] if root not in gone and root not in waits)
                k += 1
            revealed[cell] = k
        if not fresh:
            break
        gone |= fresh
    return gone, [
        (cell, value, z, root)
        for cell, k in revealed.items()
        for wave in stacks[cell][1][:k]
        for root, z, value in wave
        if root in gone
    ]


def sealed_markers(marks, entered):
    """The sealed markers to keep, as (cell, value, z): only markers of groups a place can enter.

    marks are (cell, value, z, group) from removed pocket surfaces and hidden_pockets.
    """
    return [(cell, value, z) for cell, value, z, group in marks if group in entered]


def cluster_parts(k):
    """Cluster k's strongly connected parts as (node, label) pairs, and the steps from a part out of the cluster."""
    assert _HPA is not None
    grid, cuts, _ = _HPA
    g = lambda gx, gy: grid[gx * GH + gy]  # noqa: E731
    gx0, gx1, gy0, gy1 = cluster_box(k)
    cells = [gx * GH + gy for gx in range(gx0, gx1 + 1) for gy in range(gy0, gy1 + 1)]
    inside, outside = {}, []
    for u in cells + FLOORS_OF[k]:
        if not value_of(grid, u):
            continue
        inside[u] = []
        for v, _ in moves(g, grid, cuts, u, (0, GW - 1, 0, GH - 1)):
            if cluster_of_cell(v) == k:
                inside[u].append(v)
            else:
                outside.append((u, v))
    label = strong_components(inside, inside)
    return list(label.items()), {(label[u], v) for u, v in outside}


def join_parts(grid, cuts, streets, jobs):
    """The crowded streets that join ground the grid cannot walk between both ways, as (cell, poly).

    A lane three yards wide between kerbs two yards above it is the only walk round Undercity's outer wall (#1634).
    Holding every crowded street would cost more floors than the maps have room for, and the others only run beside
    a floor the grid already walks.
    """
    global _HPA
    streets = dict(streets)
    _HPA = (grid, cuts, None)
    part, steps = {}, defaultdict(set)
    crossings = []
    for labels, outside in run_clusters(cluster_parts, range(NX * NY), jobs):
        part.update(labels)
        crossings += outside
    _HPA = None
    for a, v in crossings:
        steps[a].add(part[v])
    whole = strong_components(sorted(set(part.values())), steps)
    joining, seen = set(), set()
    for start in streets:
        if start in seen:
            continue
        seen.add(start)
        run, parts, stack = [], set(), [start]
        while stack:
            street = stack.pop()
            run.append((street[0], street[2]))
            for to in streets[street]:
                if len(to) == 2:
                    cell, layer = to
                    parts.add(whole[part[RASTER_AT[cell][layer - 1] if layer else cell]])
                elif to in streets and to not in seen:
                    seen.add(to)
                    stack.append(to)
        if len(parts) > 1:
            joining.update(run)
    return joining


def reset_floors():
    """Empty what assemble_floors fills, so the grid can be assembled again after a tile is rasterized afresh."""
    for a in (FLOOR_CELL, FLOOR_VAL, FLOOR_Z, FLOOR_LAYER):
        del a[:]
    for d in (
        LINKS,
        FREE,
        WALKS,
        FLOORS_OF,
        LINKED_OF,
        FLOORS_AT,
        RASTER_AT,
        STEP_YARDS,
        TURNS,
        WET_STEPS,
        NARROW_STEPS,
        STANDS,
    ):
        d.clear()


def cluster_box(k):
    kx, ky = divmod(k, NY)
    return (kx * CELLS, kx * CELLS + CELLS - 1, ky * CELLS, ky * CELLS + CELLS - 1)


def cluster_of_cell(c):
    gx, gy = divmod(cell_of(c), GH)
    return (gx // CELLS) * NY + gy // CELLS


def local_cell(c):
    """A grid cell's index inside its cluster, as the runtime numbers it."""
    gx, gy = divmod(c, GH)
    return (gx % CELLS) * CELLS + gy % CELLS


def final_ceilings(overhead):
    """Overhead records keyed by (local cell, the runtime's layer): a cell's sealed markers count among its floors,
    so a floor's layer is its place among all of them, not among the rasterized ones a tile saw."""
    return {
        (local_cell(i), FLOOR_LAYER[RASTER_AT[i][la - 1] - GW * GH] if la else 0): records
        for (i, la), records in overhead.items()
    }


def strong_components(order, out):
    """A directed graph's strongly connected components, by Kosaraju. A label is a node of its component, so two
    labels are equal exactly when the nodes can walk to each other inside the cluster."""
    seen, post = set(), []
    for start in order:
        if start in seen:
            continue
        seen.add(start)
        stack = [(start, iter(out.get(start, ())))]
        while stack:
            u, steps = stack[-1]
            for v in steps:
                if v not in seen:
                    seen.add(v)
                    stack.append((v, iter(out.get(v, ()))))
                    break
            else:
                stack.pop()
                post.append(u)
    back = defaultdict(list)
    for u, steps in out.items():
        for v in steps:
            back[v].append(u)
    label = {}
    for start in reversed(post):
        if start in label:
            continue
        label[start] = start
        stack = [start]
        while stack:
            u = stack.pop()
            for v in back.get(u, ()):
                if v not in label:
                    label[v] = start
                    stack.append(v)
    return label


_HPA = None  # (grid, cuts, nodes) for the forked graph workers, set by grid_hpa before each pool starts


def run_clusters(work, keys, jobs, *, chunksize=4):
    """work(k) for each cluster key, in key order: in a forked pool that inherits the map state when jobs > 1."""
    if jobs <= 1:
        yield from map(work, keys)
        return
    with multiprocessing.get_context("fork").Pool(jobs) as pool:
        yield from pool.imap(work, keys, chunksize=chunksize)


def cluster_regions(k):
    """Cluster k's strongly connected parts as (node, label) pairs, under the grid's own directed steps."""
    assert _HPA is not None
    grid, cuts, _ = _HPA
    g = lambda gx, gy: grid[gx * GH + gy]  # noqa: E731
    box = cluster_box(k)
    cells = [gx * GH + gy for gx in range(box[0], box[1] + 1) for gy in range(box[2], box[3] + 1)]
    members = [c for c in cells + FLOORS_OF[k] if value_of(grid, c)]
    out = {u: [v for v, _ in moves(g, grid, cuts, u, box)] for u in members}
    return list(strong_components(members, out).items())


def cluster_edges(k):
    """Prune only with a fixed two-hop path certified over the entire road-factor interval."""
    assert _HPA is not None
    grid, cuts, nodes = _HPA
    assert nodes is not None
    g = lambda gx, gy: grid[gx * GH + gy]  # noqa: E731
    found = {}
    cells = nodes[k]
    box = cluster_box(k)
    dists, slopes = [], []
    adjacency = {}
    gx0, gx1, gy0, gy1 = box
    has_roads = any(gx0 <= c // GH <= gx1 and gy0 <= c % GH <= gy1 for c in ROAD_CELLS)
    modes = [(weight, 1.0) for weight in WEIGHTS]
    if has_roads:
        modes += [(weight, ROAD_FACTOR_MAX) for weight in WEIGHTS]
    for mode, (_weight, factor) in enumerate(modes):
        dist, slope = {}, {}
        for s in cells:
            gd, off, pq, left = {s: 0.0}, {s: 0.0}, [(0.0, s)], len(cells) - 1
            while pq and left:
                du, u = heapq.heappop(pq)
                if du > gd[u]:
                    continue
                if u != s and u in cells:
                    left -= 1
                    dist[(s, u)], slope[(s, u)] = du, off[u]
                if u not in adjacency:
                    adjacency[u] = tuple(
                        (v, tuple(c * (w if value_of(grid, v) == 2 else 1) for w in WEIGHTS))
                        for v, c in moves(g, grid, cuts, u, box, 1)
                    )
                for v, costs in adjacency[u]:
                    base = costs[mode % len(WEIGHTS)]
                    step_off = off_road(cell_of(v), base)
                    candidate = du + base + (factor - 1) * step_off
                    if candidate < gd.get(v, 1e18):
                        gd[v], off[v] = candidate, off[u] + step_off
                        heapq.heappush(pq, (candidate, v))
        dists.append(dist)
        slopes.append(slope)
    el = sorted(cells)

    def shorter(a, x, b, weight):
        # A certificate's two hops must each cost less than the edge it prunes, so every pruned edge rests on shorter
        # ones and the kept graph still holds a walk for it. Without that order, PRUNE's slack lets two entrances a
        # step apart certify each other's long edge, and both are dropped (#1063).
        plain = dists[weight]
        return plain.get((a, x), 1e18) < plain[a, b] and plain.get((x, b), 1e18) < plain[a, b]

    def redundant(a, b, weight, plain=False):
        if plain or not has_roads:
            dist = dists[weight]
            return any(
                dist.get((a, x), 1e18) + dist.get((x, b), 1e18) <= dist[a, b] * PRUNE and shorter(a, x, b, weight)
                for x in el
                if x not in (a, b)
            )
        low, high = dists[weight][a, b], dists[weight + len(WEIGHTS)][a, b]
        # Shortest costs are minima of affine path costs, hence concave and above their endpoint chord.
        # Pick ONE concrete two-hop walk (from either endpoint search). Its affine cost below PRUNE times
        # that chord at both ends stays below it everywhere, certifying all factors, including the default.
        # Independently optimal two-hop walks at the endpoints would NOT provide that certificate (#892).
        for mode in (weight, weight + len(WEIGHTS)):
            dist, slope = dists[mode], slopes[mode]
            factor = modes[mode][1]
            for x in el:
                if x in (a, b) or (a, x) not in dist or (x, b) not in dist or not shorter(a, x, b, weight):
                    continue
                cost, off = dist[a, x] + dist[x, b], slope[a, x] + slope[x, b]
                if cost + (1 - factor) * off <= low * PRUNE and cost + (ROAD_FACTOR_MAX - factor) * off <= high * PRUNE:
                    return True
        return False

    for a in el:
        for b in el:
            if a == b or (a, b) not in dists[0]:
                continue
            if all(redundant(a, b, weight) for weight in range(len(WEIGHTS))):
                continue
            # Runtime RoadEdges reweights these retained edges; stored travel costs stay physical.
            base = not all(redundant(a, b, weight, plain=True) for weight in range(len(WEIGHTS)))
            found[(a, b)] = (*tuple(dist[a, b] for dist in dists[: len(WEIGHTS)]), base)
    return found


def grid_entrances(grid, cuts, jobs=1):
    """HPA* over the grid. Every border crossing (orthogonal or diagonal) is grouped by the strongly connected parts
    of its two clusters it leaves and enters, in the direction it is walked: a crossing into a part the route cannot
    leave, or out of a part the route cannot reach, is of no use to it, so one entrance per such group guarantees a
    route wherever the grid has one. Each border run keeps an entrance every ENTRANCE_RUN crossings: a run is
    crossings a step apart on both sides, so separate doorways, and a bridge over the street it crosses, keep separate
    entrances even when both clusters join them elsewhere. A run split into chunks keeps an entrance for each
    connected opening left in a chunk. Straight dry openings keep an entrance in every direction the grid admits.
    Intra-cluster edges come from Dijkstra under each of WEIGHTS. An edge carries a cost per weight and is
    dropped when a two-hop path is within PRUNE under every weight."""
    global _HPA
    g = lambda gx, gy: grid[gx * GH + gy]  # noqa: E731
    region = array("i", [-1]) * (GW * GH + len(FLOOR_CELL))
    _HPA = (grid, cuts, None)
    for parts in run_clusters(cluster_regions, range(NX * NY), jobs):
        for c, label in parts:
            region[c] = label
    edges = {}  # (a, b) cells -> cost per weight
    nodes = defaultdict(set)  # cluster -> cells

    def step_into(a, b, diagonal):
        """A base step's cost per weight, as the runtime charges it: the cell the step enters pays for its
        water, so the two directions of one pair can differ."""
        length = STEP_YARDS.get(cluster_of_cell(a), {}).get((a, b), CS * (math.sqrt(2) if diagonal else 1))
        return tuple(length * (weight if value_of(grid, b) == 2 else 1) for weight in WEIGHTS)

    def records(groups, k, other, axis):
        """Link records between clusters k and other, each from the cluster that owns its direction. A link keeps its
        own direction and cost: its reverse, where the grid walks it back, is the other cluster's own crossing. A
        record's place along the border orders its entrances; clusters that meet at a corner (axis None) have none."""
        kx, ky = divmod(k, NY)
        for side, across in ((k, other), (other, k)):
            for u in LINKED_OF[side]:
                ux, uy = divmod(cell_of(u), GH)
                for w, cost in sorted(LINKS[u].items()):
                    if cluster_of_cell(w) != across:
                        continue
                    if not isinstance(cuts, bytearray) and not link_ok(grid, u, w):
                        continue
                    wx, wy = divmod(cell_of(w), GH)
                    t = 0 if axis is None else uy - ky * CELLS if axis == 0 else ux - kx * CELLS
                    groups[(region[u], region[w])].append((t, int(wx != ux and wy != uy), u, w, cost))

    near = {}

    def beside(a, b):
        """Whether nodes a and b of one cluster are the same or one step apart, either way. A costed link (a drop, a
        hop, a walk the bake priced round a corner or up a winding ramp) joins two heights, not a step (#1754), unless a
        grid step joins the same two cells too."""

        def grid_step(x, v):
            if x >= GW * GH or v >= GW * GH:
                return False
            (ux, uy), (vx, vy) = divmod(x, GH), divmod(v, GH)
            return (vx - ux, vy - uy) in DIRS and step_walkable(g, grid, cuts, ux, uy, vx, vy)

        if a == b:
            return True
        for x, y in ((a, b), (b, a)):
            if x not in near:
                costed = {v for v, cost in LINKS.get(x, {}).items() if cost is not None}
                box = cluster_box(cluster_of_cell(x))
                near[x] = {v for v, _ in moves(g, grid, cuts, x, box) if v not in costed or grid_step(x, v)}
            if y in near[x]:
                return True
        return False

    def runs(crossings):
        """The sorted crossings split into runs: neighbours along the border join one when both their ends are a step
        apart. A wall between openings ends a run, and so does a height between them: whole-cluster connectivity does
        not make a wall a doorway, nor the street under a bridge the bridge's way across, and one opening for both
        can send a walk round an entire district (#910) or down off the bridge and back up."""
        root = list(range(len(crossings)))

        def find(i):
            while root[i] != i:
                root[i] = root[root[i]]
                i = root[i]
            return i

        first = 0
        for i, (t, _, u, w) in enumerate(crossings):
            while crossings[first][0] < t - 1:
                first += 1
            for j in range(first, i):
                if beside(u, crossings[j][2]) and beside(w, crossings[j][3]):
                    root[find(i)] = find(j)
        out = defaultdict(list)
        for i, crossing in enumerate(crossings):
            out[find(i)].append(crossing)
        return out.values()

    def store(u, v, cost):
        edges[u, v] = cost
        nodes[cluster_of_cell(u)].add(u)
        nodes[cluster_of_cell(v)].add(v)

    def choose(chunk):
        mid = chunk[len(chunk) // 2][0]
        return min(chunk, key=lambda record: (record[1], abs(record[0] - mid)))

    def entrances(groups):
        """Each run's entrances, with the edge the crossing walks."""
        straight = {}
        for crossings in groups.values():
            # A pair may have a grid step and a drop. Keep one entrance candidate and its cheapest cost per mode.
            costs, pairs, steps = {}, {}, set()
            for t, diagonal, u, v, cost in crossings:
                pair = u, v
                price = step_into(u, v, diagonal) if cost is None else (cost,) * len(WEIGHTS)
                costs[pair] = tuple(map(min, zip(costs[pair], price, strict=True))) if pair in costs else price
                pairs[pair] = t, diagonal, u, v
                if cost is None:
                    steps.add(pair)
            crossings = sorted(pairs.values())
            dry = {
                (u, v)
                for u, v in steps
                if value_of(grid, u) == value_of(grid, v) == 1 and (u, v) not in WET_STEPS.get(cluster_of_cell(u), ())
            }
            straight.update((pair, costs[pair]) for pair in dry)

            represented = set()
            for run in runs(crossings):
                for i in range(0, len(run), ENTRANCE_RUN):
                    chunk = run[i : i + ENTRANCE_RUN]
                    # A chunk can cut the only connection between the arms of a run.
                    # Its remaining crossings then lead into distinct local openings.
                    for aperture in runs(chunk) if len(run) > ENTRANCE_RUN else (chunk,):
                        # Retain the midpoint of the opening and of the part a straight dry
                        # approach can reach. They may lie on different crossings.
                        clear = [c for c in aperture if (c[2], c[3]) in dry]
                        for part in (aperture, clear) if 0 < len(clear) < len(aperture) else (aperture,):
                            _, _, u, v = choose(part)
                            represented.add((u, v))
                            store(u, v, costs[u, v])
            # An off-centre crossing can join two distinct straight openings into one run. Each opening
            # must keep a representative that a dry route can reach directly from its own side.
            for run in runs([c for c in crossings if (c[2], c[3]) in dry]):
                if not any((u, v) in edges for _, _, u, v in run):
                    _, _, u, v = choose(run)
                    represented.add((u, v))
                    store(u, v, costs[u, v])
            # Different floors at the same pair of cells can have distinct openings, one with
            # straight clearance and one off-centre. Keep both when they share an endpoint.
            exits, entries = set(), set()
            obscured = {(u, v) for u, v in steps if (u, v) in WET_STEPS.get(cluster_of_cell(u), ())}
            for u, v in represented & (dry | obscured):
                exits.add((u, cell_of(v), (u, v) in dry))
                entries.add((cell_of(u), v, (u, v) in dry))
            # A road crosses a border at a few points, often midway between the grid's entrances. Place an entrance
            # at each road-to-road crossing too, so a road-following walk does not leave the road to reach one
            # (#892). Roads come from Data/RoadCells.lua; without them nothing is added.
            for _, _, u, v in crossings:
                if (u, v) not in steps or (u, v) in edges:
                    continue
                other_clearance = (u, v) in obscured
                sibling = ((u, v) in dry or other_clearance) and (
                    (u, cell_of(v), other_clearance) in exits or (cell_of(u), v, other_clearance) in entries
                )
                if sibling or (u in ROAD_CELLS and v in ROAD_CELLS):
                    store(u, v, costs[u, v])
        # Both endpoint nodes are already in the graph. If this directed grid admits the reverse
        # straight crossing, enter its own cost so it need not detour to another representative.
        for (u, v), cost in straight.items():
            if (v, u) in edges:
                edges.setdefault((u, v), cost)

    for k in range(NX * NY):
        # beside() only asks about cells of the clusters next to k, so its cache need not outlive them: kept for the
        # whole map it held a neighbour set for every border cell at once.
        near.clear()
        kx, ky = divmod(k, NY)
        for axis in (0, 1):
            if (axis == 0 and kx + 1 >= NX) or (axis == 1 and ky + 1 >= NY):
                continue
            groups = defaultdict(list)
            # The grid's steps are directed, so crossings are walked both ways and each direction keeps its own
            # entrances, grouped by the parts of the two clusters it leaves and enters. One pair never stands in for
            # both directions: a one-way step or a drop would then hide the other side's only crossing.
            for t in range(CELLS):
                if axis == 0:
                    a = (kx * CELLS + CELLS - 1, ky * CELLS + t)
                    b = ((kx + 1) * CELLS, ky * CELLS + t)
                else:
                    a = (kx * CELLS + t, ky * CELLS + CELLS - 1)
                    b = (kx * CELLS + t, (ky + 1) * CELLS)
                for (ux, uy), (vx, vy) in ((a, b), (b, a)):
                    if not grid[ux * GH + uy]:
                        continue
                    u = ux * GH + uy
                    for s in (0, -1, 1):
                        wx, wy = (vx, vy + s) if axis == 0 else (vx + s, vy)
                        if not 0 <= t + s < CELLS:
                            continue
                        if step_walkable(g, grid, cuts, ux, uy, wx, wy):
                            w = wx * GH + wy
                            groups[(region[u], region[w])].append((t, abs(s), u, w, None))
            other = k + (NY if axis == 0 else 1)
            records(groups, k, other, axis)
            entrances(groups)
        # Clusters that meet only at a corner: the diagonal step between the two corner cells, and any record that
        # lands across the corner, such as a drop.
        for dy in (1, -1):
            if kx + 1 >= NX or not 0 <= ky + dy < NY:
                continue
            groups = defaultdict(list)
            a = (kx * CELLS + CELLS - 1, ky * CELLS + (CELLS - 1 if dy > 0 else 0))
            b = ((kx + 1) * CELLS, (ky + dy) * CELLS + (0 if dy > 0 else CELLS - 1))
            for (ux, uy), (vx, vy) in ((a, b), (b, a)):
                if grid[ux * GH + uy] and step_walkable(g, grid, cuts, ux, uy, vx, vy):
                    u, w = ux * GH + uy, vx * GH + vy
                    groups[(region[u], region[w])].append((0, 1, u, w, None))
            records(groups, k, (kx + 1) * NY + ky + dy, None)
            entrances(groups)
    _HPA = None
    return nodes, edges


def grid_hpa(grid, cuts, jobs=1):
    """Build the border entrances, then their weighted paths inside each cluster."""
    global _HPA
    nodes, edges = grid_entrances(grid, cuts, jobs)
    inter = len(edges)
    _HPA = (grid, cuts, nodes)
    for found in run_clusters(cluster_edges, sorted(nodes), jobs):
        edges.update(found)
    _HPA = None
    print(f"grid HPA: nodes {sum(map(len, nodes.values()))}, edges {len(edges)} (inter {inter})", flush=True)
    return nodes, edges


def encode_grid_runs(values, *, directed):
    """RLE with 16 repeat symbols. Directed grids reserve symbol 47 for a literal outside the cluster palette."""
    out = []
    if directed:
        palette = [value for value, _ in Counter(values).most_common(47)]
        codes = {value: B64[i] for i, value in enumerate(palette)}
        out = [enc(len(palette), 1), *(enc(value, 2) for value in palette)]
    i = 0
    while i < len(values):
        value = values[i]
        j = i + 1
        while j < len(values) and values[j] == value:
            j += 1
        if directed:
            out.append(codes[value] if value in codes else B64[47] + enc(value, 2))
        else:
            out.append(B64[value])
        repeat = j - i - 1
        while repeat:
            n = min(repeat, 16)
            out.append(B64[47 + n])
            repeat -= n
        i = j
    return "".join(out)


def graph_varint(value):
    out = bytearray()
    while value >= 128:
        out.append(128 + value % 128)
        value //= 128
    out.append(value)
    return out


def graph_read_varint(raw, pos):
    value, scale = 0, 1
    while raw[pos] >= 128:
        value += (raw[pos] - 128) * scale
        pos += 1
        scale *= 128
    return value + raw[pos] * scale, pos + 1


def graph_cell(place, cells):
    if place < 2 * cells:
        return place if place < cells else (cells - 1) * cells + place - cells
    if place < 3 * cells - 2:
        return (place - 2 * cells + 1) * cells
    if place < 4 * cells - 4:
        return (place - 3 * cells + 3) * cells + cells - 1
    return place - (4 * cells - 4)


def graph_directory(raw):
    count, pos = graph_read_varint(raw, 0)
    lengths = []
    for _ in range(12):
        size, pos = graph_read_varint(raw, pos)
        lengths.append(size)
    starts = []
    for size in lengths:
        starts.append(pos)
        pos += size
    return count, starts


def encode_graph(cells, nodes, edges):
    """Indexed graph 1. Count, twelve stream lengths, then the streams in directory order.

    Metadata streams are perimeter positions, layers, components (zero names the cluster mode), degree,
    and the road-only suffix length. Edge streams are cluster direction, target deltas, walking residuals
    and swimming residuals. The last three streams give per-row byte counts beyond the degree.
    Edges carry their exact integer costs and keep the base prefix and full row order.
    """

    if len(nodes) > 4096:
        raise ValueError("An indexed cluster can hold at most 4096 entrances")

    def zig(value):
        return 2 * value if value >= 0 else -2 * value - 1

    streams = [bytearray() for _ in range(12)]
    positions, layers, components, degrees, suffixes, offsets, targets, walking, swimming, *extras = streams
    mode = Counter(node[2] for node in nodes).most_common(1)[0][0]
    components.extend(graph_varint(mode))
    cs, diagonal = T / cells, math.sqrt(2)
    for ordinal, ((cell, layer, comp, degree, base), row) in enumerate(zip(nodes, edges, strict=True)):
        x, y = divmod(cell, cells)
        if x == 0:
            place = y
        elif x == cells - 1:
            place = cells + y
        elif y == 0:
            place = 2 * cells + x - 1
        elif y == cells - 1:
            place = 3 * cells - 2 + x - 1
        else:
            place = 4 * cells - 4 + cell
        for stream, value in zip(
            streams[:5], (place, layer, 0 if comp == mode else comp + 1, degree, degree - base), strict=True
        ):
            stream.extend(graph_varint(value))
        starts = [len(stream) for stream in (targets, walking, swimming)]
        previous = {}
        for index, (offset, target, swim, walk) in enumerate(row):
            if index == base:
                previous.clear()
            if offset == 4:
                tx, ty = divmod(nodes[target][0], cells)
                dx, dy = abs(tx - x), abs(ty - y)
                prediction = math.floor((max(dx, dy) + (diagonal - 1) * min(dx, dy)) * cs + 0.5)
            else:
                corner = offset // 3 != 1 and offset % 3 != 1
                prediction = math.floor(cs * (diagonal if corner else 1) + 0.5)
            offsets.append(offset)
            targets.extend(graph_varint(zig(target - previous.get(offset, ordinal if offset == 4 else 0))))
            previous[offset] = target
            walking.extend(graph_varint(zig(walk - prediction)))
            swimming.extend(graph_varint(zig(swim - walk)))
        for stream, start, extra in zip((targets, walking, swimming), starts, extras, strict=True):
            extra.extend(graph_varint(len(stream) - start - degree))
    return graph_varint(len(nodes)) + b"".join(graph_varint(len(stream)) for stream in streams) + b"".join(streams)


def encode_map(nodes, edges, grid, cuts, *, collision=True):
    cells = sorted(c for cs in nodes.values() for c in cs)
    parent = {c: c for c in cells}

    def find(x):
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    for a, b in sorted(edges):
        parent[find(a)] = find(b)
    roots = {}
    comp = {c: roots.setdefault(find(c), len(roots)) for c in cells}
    local = {}
    order = {k: sorted(cs) for k, cs in nodes.items()}
    for cs in order.values():
        for i, c in enumerate(cs):
            local[c] = i
    nbrs = defaultdict(list)
    for (a, b), d in edges.items():
        nbrs[a].append((b, d))
    flags = defaultdict(int)
    if not isinstance(cuts, bytearray):
        for code in cuts:
            i, d = divmod(code, 4)
            flags[i] |= 1 << d

    floor_index = {}
    for fs in FLOORS_OF.values():
        for i, n in enumerate(fs):
            floor_index[n] = CELLS * CELLS + i

    def lcell(c):
        """A node's index inside its cluster: its local cell, or CELLS * CELLS + its floor index."""
        if c >= GW * GH:
            return floor_index[c]
        gx, gy = divmod(c, GH)
        return (gx % CELLS) * CELLS + gy % CELLS

    graph, grids, heights, floors, terrains = {}, {}, {}, {}, {}
    for k in range(NX * NY):
        kx, ky = divmod(k, NY)
        cs = order.get(k, [])
        if cs:
            records, rows = [], []
            for c in cs:
                layer = FLOOR_LAYER[c - GW * GH] if c >= GW * GH else 0
                neighbours = sorted(
                    nbrs[c], key=lambda edge: (len(edge[1]) > len(WEIGHTS) and not edge[1][-1], edge[0])
                )
                base_count = sum(len(d) == len(WEIGHTS) or d[-1] for _, d in neighbours)
                records.append((lcell(cell_of(c)), layer, comp[c], len(neighbours), base_count))
                row = []
                for m, d in neighbours:
                    km = cluster_of_cell(m)
                    dx, dy = km // NY - kx, km % NY - ky
                    assert abs(dx) <= 1 and abs(dy) <= 1
                    row.append(((dx + 1) * 3 + dy + 1, local[m], round(d[0]), round(d[1])))
                rows.append(row)
            graph[k] = base64.b64encode(encode_graph(CELLS, records, rows)).decode("ascii").rstrip("=")
        if not collision:
            continue
        vals = []
        for i in range(CELLS):
            for j in range(CELLS):
                c = (kx * CELLS + i) * GH + ky * CELLS + j
                if isinstance(cuts, bytearray):
                    vals.append(grid[c] * 256 + cuts[c])
                    continue
                v, f = grid[c], flags.get(c, 0)
                if v == 3:
                    # Steep ground rides the ground value's flag 8: a steep map reads it as value 3, while water
                    # keeps flag 8 for its -x-y diagonal. A ground cell's -x-y diagonal is a record instead.
                    v, f = 1, f | 8
                else:
                    assert v != 1 or not f & 8, f"ground cell {c} uses the steep flag"
                vals.append(v * 16 + f)
        if any(vals):
            grids[k] = encode_grid_runs(vals, directed=isinstance(cuts, bytearray))
            heights[k] = encode_heights(grid, k)
            if TERRAIN.get(k):
                # A cell with no floor has one place to stand, so it never needs an exception; only a ground that is
                # one of its floors does.
                base = [
                    round(BASE_Z[(kx * CELLS + i) * GH + ky * CELLS + j] / ZQ)
                    if grid[(kx * CELLS + i) * GH + ky * CELLS + j]
                    else None
                    for i in range(CELLS)
                    for j in range(CELLS)
                ]
                floor_z = {}
                for n in FLOORS_OF.get(k, ()):
                    floor_z.setdefault(lcell(cell_of(n)), []).append(round(FLOOR_Z[n - GW * GH]))
                text = encode_terrain(TERRAIN[k], base, CELLS, floor_z)
                if text:
                    terrains[k] = text
        if any(held.get(k) for held in (FLOORS_OF, LINKED_OF, WET_STEPS, NARROW_STEPS, STANDS)):
            floors[k] = (
                encode_directed_floors(k, lcell) if isinstance(cuts, bytearray) else encode_floors(grid, k, lcell)
            )
    return graph, grids, heights, floors, terrains, len(roots)


def heights_header():
    """The emitted header's height entry, from encode_heights' docstring so the format is written down once."""
    doc = " ".join(cast(str, encode_heights.__doc__).split())
    first, *rest = wrap("height[k + 1]: " + doc[0].lower() + doc[1:], 110)
    return ["-- " + first, *("--   " + line for line in rest)]


def terrain_header():
    """The emitted header's terrain entry, from tools/baker/terrain.py's encode docstring."""
    doc = " ".join(cast(str, encode_terrain.__doc__).split())
    first, *rest = wrap("terrain[k + 1]: " + doc[0].lower() + doc[1:], 110)
    return ["-- " + first, *("--   " + line for line in rest)]


def graph_axes(edges):
    """Projected cell centres in hundredths of a yard. Each edge pays at least its projected octile span.

    A drop can cost less than the distance between the two grid centres. Limit only the intervals it crosses,
    using the cheaper of the two rounded graph prices. All water prices interpolate between these endpoints.
    """
    unit = math.floor(100 * CS)
    xs, ys = [unit] * GW, [unit] * GH
    for (u, v), costs in edges.items():
        x, y = divmod(cell_of(u), GH)
        a, b = divmod(cell_of(v), GH)
        dx, dy = abs(a - x), abs(b - y)
        span = max(dx, dy) + (math.sqrt(2) - 1) * min(dx, dy)
        if span:
            price = math.floor(100 * round(min(costs[:2])) / span)
            if price < unit:
                for axis, start, end in ((xs, x, a), (ys, y, b)):
                    for i in range(min(start, end) + 1, max(start, end) + 1):
                        axis[i] = min(axis[i], price)
    for axis in (xs, ys):
        axis[0] = 0
        for i in range(1, len(axis)):
            axis[i] += axis[i - 1]
    return xs, ys


def graph_coordinates(edges):
    return [
        f"\tgraph{axis} = {{ {', '.join(map(str, values))} }},"
        for axis, values in zip("XY", graph_axes(edges), strict=True)
    ]


def emit(nodes, edges, grid, masks, out, name):
    graph, grids, heights, floors, terrains, components = encode_map(nodes, edges, grid, masks)
    lines = [
        "-- Generated by tools/baker/gen_nav.py; do not edit.",
        f"-- Source: {SOURCE}.",
        f"-- Generator: {generator_digest()}.",
        f"-- Map {MAP} ({name}), mmtile rows {ROWS.start}-{ROWS.stop - 1} x cols {COLS.start}-{COLS.stop - 1}.",
        "-- UnitPosition's frame (x north, y west). Cluster k (0-based) is the ADT tile x in [(cx0 + k // ny) T, +T),",
        "-- y in [(cy0 + k % ny) T, +T), T = 1600 / 3, cut into cells x cells cells, x-major.",
        "-- Graph format 1 stores indexed entrance records and ordered edges.",
        "-- Format 4 stores outgoing steps selected by the navmesh walk, including diagonals.",
        "-- Collision symbols are Base64 characters in the bake source and byte values in the bundle.",
        "-- grid[k + 1]: palette count(1), then palette entries(2) of value * 256 + outgoing base-to-base mask.",
        "--   Value 0 blocked, 1 ground, 2 water. Cell symbols 0-46 index the palette; 47 precedes a literal(2).",
        "--   Symbols 48-63 repeat the previous cell 1-16 times. Masks use the floor link direction order.",
        *heights_header(),
        *(
            "-- " + line
            for line in wrap("floor[k + 1]: " + " ".join(cast(str, encode_directed_floors.__doc__).split()), 110)
        ),
        *terrain_header(),
        "-- ceiling[k + 1]: cell * 64 + layer deltas, starting at -1, then zigzag height times two plus kind.",
        "--   Heights are in eighths of a yard, kind 0 is terrain and kind 1 is structure. Each integer uses",
        "--   little-endian 5-bit groups with bit 5 marking continuation.",
        "ShortestPathForeverPathData = ShortestPathForeverPathData or {}",
        "",
        "---@type SPFNavData",
        "-- stylua: ignore",
        f"ShortestPathForeverPathData[{MAP}] = {{",
        f"\tcx0 = {CX0},",
        f"\tcy0 = {CY0},",
        f"\tnx = {NX},",
        f"\tny = {NY},",
        f"\tcells = {CELLS},",
        f"\tswim = {SWIM:.6f},",
        f"\tzstep = {ZQ},",
        "\tformat = 4,",
        "\tgraphFormat = 1,",
        *graph_coordinates(edges),
        "\tfloorFormat = 1,",
    ]
    for key, table in (
        ("graph", graph),
        ("grid", grids),
        ("height", heights),
        ("floor", floors),
        ("terrain", terrains),
        ("ceiling", {k: field for k, field in CEILINGS.items() if field}),
    ):
        lines.append(f"\t{key} = {{")
        for k in sorted(table):
            lines.append(f'\t\t[{k + 1}] = "{table[k]}",')
        lines.append("\t},")
    lines.append("}")
    src = "\n".join(lines) + "\n"
    atomic_write(Path(out), src)
    gb, rb = sum(map(len, graph.values())), sum(map(len, grids.values()))
    zb, fb = sum(map(len, heights.values())), sum(map(len, floors.values()))
    tb = sum(map(len, terrains.values()))
    print(f"emit: heights {zb / 1e3:.1f} KB, floors {fb / 1e3:.1f} KB, terrain {tb / 1e3:.1f} KB", flush=True)
    print(f"emit: graph edges {len(edges)}", flush=True)
    print(
        f"emit: components {components}, graph {gb / 1e3:.1f} KB, grids {rb / 1e3:.1f} KB "
        f"({len(grids)} clusters), file {len(src) / 1e3:.1f} KB",
        flush=True,
    )


def cheaper(old, new):
    # an ordinary step (no stored cost) is the base step's own price, so it wins a tie against a drop; among
    # drops, several connections can collapse onto one node pair and the cheapest is the one to keep
    if old is None:
        return False
    return new is None or new < old


def surface_node(c, z):
    """The base or floor node on cell c nearest height z, within CLIMB: a link endpoint's surface."""
    best, gap = c, abs(BASE_Z[c] - z)
    for n in RASTER_AT.get(c, ()):
        if abs(FLOOR_Z[n - GW * GH] - z) < gap:
            best, gap = n, abs(FLOOR_Z[n - GW * GH] - z)
    return best if gap < CLIMB else None


class RawLinks:
    """The tiles' links as they come back from the workers, (i, za, j, zb, cost), held in flat arrays until
    assemble_floors matches them to surfaces. Map 0 returns over six million, and as tuples of boxed floats they
    held gigabytes through the whole graph build. Heights and costs are the workers' own doubles, so every value
    reads back exactly as it was sent."""

    NONE, FREE, COST, WET, NARROW, WALK = range(6)

    def __init__(self):
        self.i, self.j = array("i"), array("i")
        self.za, self.zb, self.cost = array("d"), array("d"), array("d")
        self.kind = bytearray()

    def extend(self, links):
        for i, za, j, zb, cost in links:
            self.i.append(i)
            self.za.append(za)
            self.j.append(j)
            self.zb.append(zb)
            if cost is None:
                self.kind.append(self.NONE)
                self.cost.append(0.0)
            elif cost == FREE_STEP:
                self.kind.append(self.FREE)
                self.cost.append(0.0)
            elif cost == WET_STEP:
                self.kind.append(self.WET)
                self.cost.append(0.0)
            elif cost == NARROW_STEP:
                self.kind.append(self.NARROW)
                self.cost.append(0.0)
            elif isinstance(cost, Walk):
                self.kind.append(self.WALK)
                self.cost.append(cost)
            else:
                self.kind.append(self.COST)
                self.cost.append(cost)

    def __len__(self):
        return len(self.kind)

    def __iter__(self):
        sentinels = (None, FREE_STEP, None, WET_STEP, NARROW_STEP, None)
        for n, kind in enumerate(self.kind):
            cost = self.cost[n] if kind == self.COST else Walk(self.cost[n]) if kind == self.WALK else sentinels[kind]
            yield self.i[n], self.za[n], self.j[n], self.zb[n], cost


def add_floor(c, v, z):
    node = GW * GH + len(FLOOR_CELL)
    FLOORS_AT[c].append(node)
    FLOOR_LAYER.append(len(FLOORS_AT[c]))
    FLOOR_CELL.append(c)
    FLOOR_VAL.append(v)
    FLOOR_Z.append(z)
    return node


def assemble_floors(floors, links, *, directed=False, sealed=None):
    """Build floor nodes and resolve step layers and drop heights to node IDs. Sealed markers take their place by
    height among a cell's floors; links and stands name only the rasterized ones."""
    nb = GW * GH
    cells = dict(floors)
    for c in sealed or ():
        cells.setdefault(c, [])
    for c, fs in sorted(cells.items()):
        marks = sorted((sealed or {}).get(c, ()), key=lambda m: m[1])
        if directed and len(fs) + len(marks) > 62:
            raise ValueError(f"Cell {c} has layer 63, which exceeds the runtime link layer limit")
        FLOORS_AT[c], RASTER_AT[c] = [], []
        for v, z in [*fs, (None, math.inf)]:
            while marks and marks[0][1] < z:
                add_floor(c, *marks.pop(0))
            if v is not None:
                RASTER_AT[c].append(add_floor(c, v, z))
        FLOORS_OF[cluster_of_cell(c)] += FLOORS_AT[c]

    for i, za, j, zb, cost in links:
        if directed and cost in (None, WET_STEP, NARROW_STEP):
            a = RASTER_AT[i][int(za) - 1] if za else i
            b = RASTER_AT[j][int(zb) - 1] if zb else j
        else:
            a, b = surface_node(i, za), surface_node(j, zb)
        if a is None or b is None:
            continue
        if cost in (WET_STEP, NARROW_STEP):
            restrictions = WET_STEPS if cost == WET_STEP else NARROW_STEPS
            restrictions[cluster_of_cell(a)].add((a, b))
            if a < nb and b < nb:
                continue  # the base grid mask already carries this step
            cost = None
        if cost == FREE_STEP:  # links come back pickled from worker processes, so compare by value
            FREE.add((a, b))
            cost = None
        current = LINKS[a]
        if b not in current or cheaper(current[b], cost):
            current[b] = float(cost) if isinstance(cost, Walk) else cost
            # the link kept is the one marked: a drop that is cheaper than a walk between the same cells stays a drop
            if isinstance(cost, Walk):
                WALKS.add((a, b))
            else:
                WALKS.discard((a, b))
    for n in sorted(LINKS):
        LINKED_OF[cluster_of_cell(n)].append(n)
    print(
        f"floors {len(FLOOR_CELL)} on {len(FLOORS_AT)} cells, linked nodes {len(LINKS)}, "
        f"links {sum(map(len, LINKS.values()))}",
        flush=True,
    )


def encode_heights(grid, k):
    """Base heights of a cluster's walkable cells in cell order, in zstep yards, each against its -y neighbour
    (else its -x neighbour, else the previous cell): symbols 0-46 add -23..23, 47 is followed by an absolute value
    + 2048 (2), and a symbol >= 48 repeats the previous difference (symbol - 47) more times."""
    kx, ky = divmod(k, NY)
    q, items, last = {}, [], 0
    for i in range(CELLS):
        for j in range(CELLS):
            c = (kx * CELLS + i) * GH + ky * CELLS + j
            if not grid[c]:
                continue
            v = round(BASE_Z[c] / ZQ)
            pred = q.get((i, j - 1), q.get((i - 1, j), last))
            items.append(("d", v - pred) if abs(v - pred) <= 23 else ("a", v))
            q[(i, j)] = last = v
    out, i = [], 0
    while i < len(items):
        kind, v = items[i]
        if kind == "a":
            out.append(B64[47] + enc(v + 2048, 2))
            i += 1
            continue
        out.append(B64[v + 23])
        j = i + 1
        while j < len(items) and items[j] == items[i]:
            j += 1
        repeat = j - i - 1
        while repeat > 0:
            n = min(repeat, 16)
            out.append(B64[48 + n - 1])
            repeat -= n
        i = j
    return "".join(out)


def stored_z(n):
    """A node's height as the data file stores it, so the runtime's height matching agrees with ours."""
    return round(BASE_Z[n] / ZQ) * ZQ if n < GW * GH else round(FLOOR_Z[n - GW * GH])


def matched(grid, u, d):
    """The surface in direction d from node u nearest u's height (the base surface first on a tie)."""
    ux, uy = divmod(cell_of(u), GH)
    ((dx, dy),) = [move for move, code in DIRS.items() if code == d]
    tx, ty = ux + dx, uy + dy
    if not (0 <= tx < GW and 0 <= ty < GH):
        return None
    c = tx * GH + ty
    cands = ([c] if grid[c] else []) + FLOORS_AT.get(c, [])
    return min(cands, key=lambda v: abs(stored_z(v) - stored_z(u))) if cands else None


def emit_delta(out, delta):
    """A cell or node delta: symbol 0-62 is the delta itself, 63 is followed by the delta - 63 in three characters.
    Both lists this encodes are sorted, so a delta is never negative."""
    assert delta >= 0, delta
    if delta < 63:
        out.append(B64[delta])
    else:
        out.append(B64[63] + enc(delta - 63, 3))


def encode_floors(grid, k, lnode):
    """A cluster's floors: n(3) | n x [cell(1-4) value(1) height + 2048(2) steps(2) landings] | m(3) |
    m x [node(1-4) direction(1) layer(1)] | q(3) | q x [node(3) x(1) y(1) layer(1) cost(2)].

    A cell or node is a delta from the one before it (sorted, so never negative): symbol 0-62 is the delta, 63 is
    followed by the delta - 63 in three characters. n lists the floors in cell order, so at[-(cell + 1)] is the
    first of a cell's run.

    A step bit is a step both ways may take, landing on the layer its node's landings name, one layer per set
    direction in ascending direction order. Layer 0 is the base surface, i the cell's ith floor from the bottom, so
    the decoder resolves the pair the bake linked and never a surface merely near its height. A bit with a steep end
    is allowed downhill only, by stored height. Every other link is one record from the node that owns it, once per
    pair: m's direction + 8 is a one-way step, and + 16 a step the bake's walk decided, taken with no steep test; q's
    is a drop, which lands on the surface (x, y) cells away (stored + 8,
    so (8, 8) is within the cell) at cost whole yards. Value 3 is steep ground."""
    floors = FLOORS_OF[k]
    out, extra, drops = [enc(len(floors), 3)], [], []
    cell = 0

    def offset(u, v):
        (ux, uy), (vx, vy) = divmod(cell_of(u), GH), divmod(cell_of(v), GH)
        return vx - ux, vy - uy

    def layer(v):
        return FLOOR_LAYER[v - GW * GH] if v >= GW * GH else 0

    def both_ways(u, v):
        """u steps to v and back at no cost, both read alike: the pair is symmetric, so one bit or one record carries
        it."""
        return (
            LINKS[u].get(v, 1) is None and LINKS.get(v, {}).get(u, 1) is None and ((u, v) in FREE) == ((v, u) in FREE)
        )

    def steps_of(u):
        """The step pairs out of u by direction: a pair that has a cost, a drop, is no step and is written apart."""
        found = {}
        for v, cost in LINKS.get(u, {}).items():
            if cost is not None:
                continue
            d = DIRS.get(offset(u, v))
            if d is not None:
                found.setdefault(d, []).append(v)
        return found

    dirs = {u: steps_of(u) for u in LINKED_OF[k]}
    carried = {}  # (u, v) -> (carrier, direction on the carrier, the layer it lands on)

    def carry(u, v):
        """One bit carries the pair: a bit is read before any record, so it may only carry a pair both ends would
        resolve first anyway. The carrier is the node whose direction points at the other end."""
        carrier, other = (u, v) if u >= GW * GH else (v, u)
        if carrier < GW * GH:
            return  # neither end is a floor node, so nothing here could carry the bit
        carried[u, v] = carried[v, u] = (carrier, DIRS.get(offset(carrier, other)), layer(other))

    # The bake's own bits come first, exactly as they always have: a floor node's two-way pair whose landing is the
    # surface nearest its height. Its entry, and the mirror it leaves, read where a record-only encoding read them.
    bits = {}
    for n in floors:
        bits[n] = {}
        for v in LINKS[n]:
            d = DIRS.get(offset(n, v))
            if d is None or d in bits[n] or cluster_of_cell(v) != k or not both_ways(n, v) or (n, v) in FREE:
                continue
            if matched(grid, n, d) == v:
                bits[n][d] = v
    # One side of a pair carries it: where both would, the higher node keeps it, so the pair is written once.
    for n in sorted(bits):
        for d, v in list(bits[n].items()):
            back = DIRS.get(offset(v, n))
            if back is not None and bits.get(v, {}).get(back) == n:
                del bits[n][d]
    for n in sorted(bits):
        for _d, v in sorted(bits[n].items()):
            carry(n, v)
    # A pair that is the only step in its direction at both ends may be a bit too: nothing else can land in that
    # direction, so moving it before the records cannot change what either end resolves.
    for u in sorted(dirs):
        for _d, vs in sorted(dirs[u].items()):
            if len(vs) != 1:
                continue
            v = vs[0]
            back = DIRS.get(offset(v, u))
            if back is None or cluster_of_cell(v) != k or not both_ways(u, v) or (u, v) in FREE:
                continue
            if len(dirs.get(v, {}).get(back, ())) != 1 or dirs[v][back][0] != u:
                continue
            if (u, v) in carried or (v, u) in carried:
                continue
            carry(u, v)

    steps = {}
    for pair, (carrier, slot, landing) in carried.items():
        if pair[0] == carrier and slot is not None:
            slots = steps.setdefault(carrier, {})
            assert slots.get(slot, landing) == landing, (pair, slot)
            slots[slot] = landing
    for n in floors:
        c = lnode(FLOOR_CELL[n - GW * GH])
        emit_delta(out, c - cell)
        cell = c
        slots = steps.get(n, {})
        mask = sum(1 << d for d in slots)
        out.append(enc(FLOOR_VAL[n - GW * GH], 1) + enc(stored_z(n) + 2048, 2) + enc(mask, 2))
        out += [enc(slots[d], 1) for d in sorted(slots)]
        KINDS["step bits"] += len(slots)
    for u in LINKED_OF[k]:
        for v, cost in sorted(LINKS[u].items()):
            d = DIRS.get(offset(u, v))
            if cost is not None:
                dx, dy = offset(u, v)
                assert -8 <= dx <= 7 and -8 <= dy <= 7, (dx, dy)
                drops.append((lnode(u), dx + 8, dy + 8, layer(v), drop_symbol(u, v, cost)))
                continue
            assert d is not None, (u, v)
            if (u, v) in carried:
                continue  # a step bit carries both directions
            free = 16 if (u, v) in FREE else 0
            if both_ways(u, v):
                if u > v and cluster_of_cell(v) == k:
                    continue  # one record per pair; the lower node writes the two-way step
                KINDS["two-way records"] += 1
                extra.append((lnode(u), d + free, layer(v)))
            else:
                KINDS["one-way records"] += 1
                extra.append((lnode(u), d + 8 + free, layer(v)))
            KINDS["records taken as written"] += free > 0
    KINDS["drop records"] += len(drops)
    extra.sort()
    out.append(enc(len(extra), 3))
    node = 0
    for n, d, la in extra:
        emit_delta(out, n - node)
        node = n
        out.append(enc(d, 1) + enc(la, 1))
    out.append(enc(len(drops), 3))
    out += [enc(n, 3) + enc(dx, 1) + enc(dy, 1) + enc(la, 1) + enc(cost, 2) for n, dx, dy, la, cost in sorted(drops)]
    return "".join(out)


def drop_symbol(u, v, cost):
    """A drop record's two-symbol cost: whole yards below WALK_MARK, plus WALK_MARK for a dry walk (not a fall)."""
    yards = round(cost)
    assert yards < WALK_MARK, (u, v, cost)
    return yards + WALK_MARK * ((u, v) in WALKS)


def implicit_landing(k, u, dx, dy):
    target = cell_of(u) + dx * GH + dy
    if cluster_of_cell(target) != k:
        return None
    count = len(FLOORS_AT.get(target, ()))
    if u < GW * GH:
        return 1 if count == 1 else None
    return 0 if count == 0 else None


def encode_directed_floors(k, lnode):
    """Floor count(3), then [cell delta, value(1), height(2), mask(2)]. Base-to-floor node count(3), then
    [node delta, mask(2)]. The override stream length(3) precedes [eligible direction delta, landing set].
    Within the cluster, a floor-to-base step implies layer 0 if the target has no extra floors, and a
    base-to-floor step implies layer 1 if the target has one extra floor. A different landing set for an
    eligible direction is an override. All other sets follow the overrides in header order. A landing set
    is a six-bit set of layers 0-5, or zero followed by count(2) and one symbol per layer. Each delta is
    0-62 or 63 followed by
    delta - 63(3). Drops follow as count(3), then [node(3), dx+8(1), dy+8(1), layer(1), cost(2)].
    Nodes that stand off their cell's centre follow as "@", count(3), their deltas, then an x(1) and a y(1)
    for each, in 64ths of a cell, naming the middle of that 64th. The section is left out when there are none.
    When "[" follows the base masks, the next three symbols give the length of the step details.
    First come count(3) base prices, each with a delta of node * 8 + direction. Layered details then follow
    in mask landing order. A detail is 0 for no straight dry line, 1 for narrow, 2 for open, or yards with
    31 escaping to two symbols. Bit 32 adds a turn(1) on an 8 by 8 lattice centred on the cell pair.
    An optional final stream of [node delta, direction(1), layer(1)] marks steps without a straight dry
    segment. A direction plus 8 marks steps with only centre-line clearance. The step stays in its mask.
    """
    floors = FLOORS_OF[k]
    out, landings, overrides, drops = [enc(len(floors), 3)], [], [], []
    ordinal, previous = 0, 0
    prices, turns = STEP_YARDS.get(k, {}), TURNS.get(k, {})
    wet, narrow = WET_STEPS.get(k, ()), NARROW_STEPS.get(k, ())
    details = []

    def detail(pair):
        yards = prices.get(pair)
        if yards is None:
            details.append(enc(0 if pair in wet else 1 if pair in narrow else 2, 1))
            return
        bend = turns.get(pair)
        details.append(enc(min(yards, 31) + (32 if bend is not None else 0), 1))
        if yards >= 31:
            details.append(enc(yards, 2))
        if bend is not None:
            details.append(enc(bend, 1))

    masks = defaultdict(dict)
    for u in LINKED_OF[k]:
        ux, uy = divmod(cell_of(u), GH)
        for v, cost in sorted(LINKS[u].items()):
            vx, vy = divmod(cell_of(v), GH)
            dx, dy = vx - ux, vy - uy
            layer = FLOOR_LAYER[v - GW * GH] if v >= GW * GH else 0
            if cost is not None:
                assert -8 <= dx <= 7 and -8 <= dy <= 7, (dx, dy)
                drops.append((lnode(u), dx + 8, dy + 8, layer, drop_symbol(u, v, cost)))
            else:
                masks[u].setdefault(DIRS[dx, dy], []).append((layer, v))

    def emit_mask(u):
        nonlocal ordinal, previous
        slots = masks[u]
        out.append(enc(sum(1 << d for d in slots), 2))
        for d, targets in sorted(slots.items()):
            layers = [layer for layer, _ in targets]
            if prices:
                for _, v in targets:
                    detail((u, v))
            dx, dy, _ = MOVES[d]
            default = implicit_landing(k, u, dx, dy)
            if default is not None:
                ordinal += 1
                if layers == [default]:
                    continue
            if layers[-1] < 6:
                encoded = enc(sum(1 << layer for layer in layers), 1)
            else:
                encoded = "A" + enc(len(layers), 2) + "".join(enc(layer, 1) for layer in layers)
            if default is None:
                landings.append(encoded)
            else:
                emit_delta(overrides, ordinal - previous)
                overrides.append(encoded)
                previous = ordinal

    cell = 0
    for n in floors:
        local = lnode(cell_of(n))
        emit_delta(out, local - cell)
        cell = local
        out.append(enc(FLOOR_VAL[n - GW * GH], 1) + enc(stored_z(n) + 2048, 2))
        emit_mask(n)
    base = [n for n in masks if n < GW * GH]
    out.append(enc(len(base), 3))
    node = 0
    for n in sorted(base, key=lnode):
        local = lnode(n)
        emit_delta(out, local - node)
        node = local
        emit_mask(n)
    if prices:
        base_steps = []
        for u, v in prices:
            if u == cell_of(u) and v == cell_of(v):
                ux, uy = divmod(u, GH)
                vx, vy = divmod(v, GH)
                base_steps.append((lnode(u) * 8 + DIRS[vx - ux, vy - uy], u, v))
        layers, details = details, [enc(len(base_steps), 3)]
        last = 0
        for index, u, v in sorted(base_steps):
            emit_delta(details, index - last)
            detail((u, v))
            last = index
        details.extend(layers)
        out.append("[" + enc(sum(map(len, details)), 3))
        out.extend(details)
    out.append(enc(sum(map(len, overrides)), 3))
    out.extend(overrides)
    out.extend(landings)
    out.append(enc(len(drops), 3))
    out.extend(
        enc(n, 3) + enc(dx, 1) + enc(dy, 1) + enc(layer, 1) + enc(cost, 2) for n, dx, dy, layer, cost in sorted(drops)
    )
    stands = sorted((lnode(n), offset) for n, offset in STANDS.get(k, {}).items())
    if stands:
        out.append("@" + enc(len(stands), 3))
        node = 0
        for n, _ in stands:
            emit_delta(out, n - node)
            node = n
        out.extend(enc(offset[axis], 1) for axis in (0, 1) for _, offset in stands)
    restrictions = []
    for pairs, flag in ((WET_STEPS, 0), (NARROW_STEPS, 8)):
        for u, v in pairs.get(k, ()):
            if prices and ((u, v) in prices or u != cell_of(u) or v != cell_of(v)):
                continue
            ux, uy = divmod(cell_of(u), GH)
            vx, vy = divmod(cell_of(v), GH)
            layer = FLOOR_LAYER[v - GW * GH] if v >= GW * GH else 0
            restrictions.append((lnode(u), DIRS[vx - ux, vy - uy] + flag, layer))
    node = 0
    for n, direction, layer in sorted(restrictions):
        emit_delta(out, n - node)
        node = n
        out.append(enc(direction, 1) + enc(layer, 1))
    return "".join(out)


def main():
    global SOURCE, LINKS, LINKED_OF
    args, provenance = arguments(Path(MM))
    if provenance:
        vmaps = Path(MAPS).parent / "vmaps"
        map_name = f"{args.map:04d}"
        if not MAPS or not Path(MAPS).is_dir() or not (vmaps / map_name / f"{map_name}.vmtree").is_file():
            raise ValueError("A native bake requires NAV_MAPS and its sibling VMAP extraction")
    SOURCE = source_label(provenance)
    started = time.perf_counter()
    phases = {}
    checkpoint = started
    map_id, jobs = args.map, args.jobs
    name = args.name or f"map {map_id}"
    out = args.out or f"Nav{map_id}.lua"
    configure(map_id, args.rows, args.cols)
    TERRAIN.clear()
    CEILINGS.clear()
    JOINING.clear()
    print(
        f"map {map_id}: {len(TILES)} tiles, rows {ROWS.start}-{ROWS.stop - 1}, cols {COLS.start}-{COLS.stop - 1}, "
        f"grid {GW}x{GH}",
        flush=True,
    )
    inputs = tile_hashes(TILES.values()) if args.metrics else {}
    code = tile_hashes(Path(__file__).parent.glob("*.py")) if args.metrics else {}
    HOPS[:] = hops(map_id)
    components(places(map_id), HOPS, chain.from_iterable(lifts(map_id)), jobs=jobs)
    phases["components"] = time.perf_counter() - checkpoint
    checkpoint = time.perf_counter()
    grid, masks = bytearray(GW * GH), bytearray(GW * GH)
    BASE_Z.frombytes(bytes(4 * GW * GH))
    order = sorted(TILES, key=ORD.__getitem__)
    # rc -> [floors, links, pocket surfaces, stands, crowded streets, overhead, stacks] from rasterize_tile, each
    # pickled: a forked worker's garbage collector touches every live object, so each worker would copy them all.
    tiles = {}

    def raw(part):
        return (pickle.loads(t[part]) for t in tiles.values())

    tile_of = sorted((base, rc) for rc, base in BASE.items())

    def raster(todo):
        with multiprocessing.get_context("fork").Pool(jobs) as pool:  # workers inherit the pass-1 globals
            for n, (rc, vals, zs, tf, tl, tile_masks, terrain, pockets, stands, overhead, streets, stack) in enumerate(
                pool.imap(rasterize_tile, todo, chunksize=2)
            ):
                kx, ky = divmod(cluster_of_tile(*rc), NY)
                for i in range(CELLS):
                    row = (kx * CELLS + i) * GH + ky * CELLS
                    grid[row : row + CELLS] = vals[i * CELLS : (i + 1) * CELLS]
                    masks[row : row + CELLS] = tile_masks[i * CELLS : (i + 1) * CELLS]
                    for j in range(CELLS):
                        z = zs[i * CELLS + j]
                        BASE_Z[row + j] = 0.0 if z is None else z
                if terrain is not None:
                    TERRAIN[cluster_of_tile(*rc)] = terrain
                links = RawLinks()
                links.extend(tl)
                tiles[rc] = [pickle.dumps(x, -1) for x in (tf, links, pockets, stands, streets, overhead, stack)]
                if (n + 1) % 100 == 0:
                    print(f"  rasterized {n + 1}/{len(todo)} tiles", flush=True)

    def assemble():
        reset_floors()
        assemble_floors(
            chain.from_iterable(raw(0)),
            chain.from_iterable(raw(1)),
            directed=True,
            sealed=SEALED,
        )
        for i, la, offset in chain.from_iterable(raw(3)):
            STANDS[cluster_of_cell(i)][RASTER_AT[i][la - 1] if la else i] = offset
        CEILINGS.clear()
        for rc, overhead in zip(tiles, raw(5), strict=True):
            CEILINGS[cluster_of_tile(*rc)] = encode_ceilings(final_ceilings(overhead))

    raster(order)
    while True:
        assemble()
        pocket = {}
        for c, z, root in chain.from_iterable(raw(2)):
            node = surface_node(c, z)
            if node is not None:
                pocket[node] = root
        gone, hidden = hidden_pockets(
            {cell: stack for stacks in raw(6) for cell, stack in stacks.items()},
            set(pocket.values()),
            trapped(grid, masks, pocket),
        )
        print(f"pockets: {len(set(pocket.values()))} on the grid, {len(gone)} that no walk leaves", flush=True)
        touched = set()
        if gone:
            # Remove groups with no exit and rebuild every tile whose window held them. A removed group a place can
            # enter leaves its surfaces as sealed markers, so a player who drops or portals in gets an endpoint there;
            # ground no place enters leaves none.
            entered = entered_groups(
                grid,
                masks,
                pocket,
                gone,
                {root for node, root in POCKET.items() if WALK_HIGH[node] > -math.inf},
            )
            marks = [
                (cell_of(node), value_of(grid, node), z_of(node), root) for node, root in pocket.items() if root in gone
            ]
            marks += [(cell, value, array("f", [z])[0], root) for cell, value, z, root in hidden]
            for cell, value, z in sealed_markers(marks, entered):
                SEALED[cell].append((value, z))
            for x, root in list(POCKET.items()):
                if root in gone:
                    SIZE[x] = 0
                    del POCKET[x]
                    touched.add(tile_of[bisect.bisect_right(tile_of, (x, (math.inf, math.inf))) - 1][1])
        else:
            joining = join_parts(grid, masks, chain.from_iterable(raw(4)), jobs)
            print(f"crowded streets: {len(joining)} more join ground the grid cannot", flush=True)
            if not joining:
                break
            JOINING.update(joining)
            owner = {cluster_of_tile(*rc): rc for rc in TILES}
            touched.update(owner[cluster_of_cell(cell)] for cell, _ in joining)
        redo = sorted(
            {(r + dr, c + dc) for r, c in touched for dr in (-1, 0, 1) for dc in (-1, 0, 1)} & TILES.keys(),
            key=ORD.__getitem__,
        )
        print(f"  rasterizing {len(redo)} tiles again", flush=True)
        del pocket
        reset_floors()  # the workers fork from this process: none of them needs the assembled grid
        raster(redo)
    tiles.clear()  # matched into FLOORS_AT and LINKS; the raw lists are not needed again
    print(f"grid {GW}x{GH}: ground {grid.count(1)}, water {grid.count(2)}", flush=True)
    print(f"standing off centre: {sum(map(len, STANDS.values()))}", flush=True)
    phases["raster"] = time.perf_counter() - checkpoint
    checkpoint = time.perf_counter()
    nav = sys.modules[__name__]
    step_walks.price(nav, grid, masks, step_walks.windows(nav))
    phases["walks"] = time.perf_counter() - checkpoint
    checkpoint = time.perf_counter()
    # The graph is built from the very links and cuts the grid is emitted with, so the two cannot disagree.
    nodes, edges = grid_hpa(grid, masks, jobs)
    phases["graph"] = time.perf_counter() - checkpoint
    checkpoint = time.perf_counter()
    emit(nodes, edges, grid, masks, out, name)
    phases["emit"] = time.perf_counter() - checkpoint
    if args.metrics:
        record(
            args.metrics,
            phases,
            started,
            out,
            {
                "map": map_id,
                "build": args.build,
                "extractor": provenance,
                "source": SOURCE,
                "jobs": jobs,
                "rows": [ROWS.start, ROWS.stop - 1],
                "cols": [COLS.start, COLS.stop - 1],
                "tiles": inputs,
                "code_sha256": code,
                "nodes": sum(map(len, nodes.values())),
                "clusters": len(TILES),
            },
        )


if __name__ == "__main__":
    main()
