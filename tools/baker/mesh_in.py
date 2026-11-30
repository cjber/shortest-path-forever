"""Read a Detour tile as the triangle mesh docs/nav-format.md describes.

A tile's walkable polygons are triangulated by the tile's own detail mesh, which carries the true surface heights,
welded into one vertex list on the format's integer lattice, and annotated with what the baker and the runtime need:
the steep and water classes, stacked floors, tile-border gates, joins across subtile seams, and the baked ledge drops.
Everything here is derived from the tile; falls beyond 14.57 yd and jumps need the extractor patch (the spec says what).

    NAV_MM=<extract>/trinity<MAP>/mmaps python3 tools/baker/mesh_in.py MAP ROW COL    # one tile's statistics

From Python (after gen_nav.configure(map_id)): mesh = read_mesh((row, col)); mesh.tris, mesh.gates, mesh.joins, ...
"""

import math
import struct
import sys
from collections import defaultdict
from dataclasses import dataclass, field
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import gen_nav  # noqa: E402
from baker.tiles import load_tile  # noqa: E402

TILE = 1600 / 3  # yards, one ADT tile
XY_STEPS = 15  # lattice steps per yard: Recast's 0.2667 yd cell is 4 steps, so polygon corners are exact
TILE_STEPS = 8000  # steps across a tile (TILE * XY_STEPS)
XY_BIAS = (
    16  # coordinates are stored this many steps past the tile's minimum corner: a border corner may sit a hair out
)
Z_STEPS = 2  # height steps per yard: Recast's 0.5 yd voxel; heights are exact multiples from the tile's own base
Z_BASE_STEPS = 256  # the tile's height base is stored in this many steps per yard
STEP_UP = 2.0  # yd, the player's step: two edges whose ends differ by no more than this are one walkable seam
BORDER_TOLERANCE = 1  # steps: a vertex this near a tile line is on it
SEAM_OVERLAP = 2  # steps: two open edges must overlap this much to be joined or counted as stacked
FALL_SAFE = 14.57  # yd, Player::HandleFall ignores a fall below this
FALL_PERCENT = (0.018, 0.2426)  # damage as a share of maximum health: 0.018 * fall - 0.2426, from FALL_SAFE up
BUCKET = 128  # steps (8.5 yd), the side of a spatial-index cell

GROUND, STEEP, WATER, OCEAN = 0, 1, 2, 3
CLASS_OF_AREA = {
    gen_nav.AREA_GROUND: GROUND,
    gen_nav.AREA_GROUND_STEEP: STEEP,
    gen_nav.AREA_WATER: WATER,
    gen_nav.AREA_OCEAN: OCEAN,
}
SIDES = ("-X", "+X", "-Y", "+Y")  # a tile's four borders; X is the world's north axis, Y its west axis
SAFE, DAMAGING, LETHAL = 0, 1, 2  # fall classes
WALK, FALL, JUMP = 0, 1, 2  # edge kinds


def fall_fraction(fall):
    """The share of a full-health player's maximum health a fall of this many yards takes (0 below FALL_SAFE)."""
    return max(0.0, FALL_PERCENT[0] * fall - FALL_PERCENT[1]) if fall >= FALL_SAFE else 0.0


def fall_class(fall):
    """SAFE below FALL_SAFE, LETHAL once a full-health player loses all of it, DAMAGING between."""
    fraction = fall_fraction(fall)
    return SAFE if fraction == 0.0 else LETHAL if fraction >= 1.0 else DAMAGING


def tile_origin(rc):
    """World (X, Y) of a tile's minimum corner: gen_nav's row and column layout."""
    return (31 - rc[0]) * TILE, (31 - rc[1]) * TILE


def neighbour(rc, side):
    """The tile across a side: -X is the next row, +X the previous row; -Y the next column, +Y the previous."""
    return {0: (rc[0] + 1, rc[1]), 1: (rc[0] - 1, rc[1]), 2: (rc[0], rc[1] + 1), 3: (rc[0], rc[1] - 1)}[side]


@dataclass
class Detail:
    """The tile's polygon detail: per polygon (first extra vertex, first triangle, extra vertices, triangles)."""

    meshes: list
    verts: list  # (x, y, z) in Detour's frame
    tris: list  # (a, b, c, flags)
    base: int  # polygons from here on are off-mesh connections and have no detail


def read_detail(path):
    """The detail section of a Detour tile: the part gen_nav.read_tile leaves out. Links are 16 bytes at this layout."""
    data = Path(path).read_bytes()
    header = struct.unpack_from("<4s14i10f", data, 20)
    polys, verts, links, meshes, vertices, triangles, nodes, connections, base = header[6:15]
    offset = 120 + verts * 12 + polys * 32 + links * 16
    end = offset + meshes * 12 + vertices * 12 + triangles * 4 + nodes * 16 + connections * 36
    if end != len(data) or meshes != base:
        raise ValueError(f"Unexpected Detour section layout: {path}")
    detail = [struct.unpack_from("<IIBB", data, offset + i * 12) for i in range(meshes)]
    offset += meshes * 12
    detail_verts = [struct.unpack_from("<3f", data, offset + i * 12) for i in range(vertices)]
    offset += vertices * 12
    detail_tris = [struct.unpack_from("<4B", data, offset + i * 4) for i in range(triangles)]
    return Detail(detail, detail_verts, detail_tris, base), header[-7:-4]


@dataclass
class Gate:
    """A run of border edges on one side of a tile, on one floor of one piece, with the neighbour gates it meets."""

    side: int
    lo: int  # steps along the border (Y for the X sides, X for the Y sides), tile-local with XY_BIAS
    hi: int
    z0: int  # height steps at lo and hi
    z1: int
    floor: int  # rank among the stacked surfaces over this stretch of the border, lowest 0
    piece: int
    cls: int
    edges: list  # (triangle, edge) pairs in order along the border
    peers: list = field(default_factory=list)  # (gate index in the neighbour tile, overlap lo, overlap hi)


@dataclass
class Join:
    """Two triangle edges that overlap without sharing vertices (a subtile seam or a split edge): walkable across."""

    a: tuple  # (triangle, edge)
    b: tuple
    ends: tuple  # ((x, y), (x, y)) of the overlap, in steps


@dataclass
class Fall:
    """A baked one-way edge from a ledge to a landing: a drop, or (with a patch that bakes them) a jump."""

    kind: int
    start: tuple  # world (X, Y, Z)
    end: tuple
    start_tri: int  # -1 when no triangle of its tile lies within the connection's radius and one climb
    end_tile: tuple  # (row, col) holding the landing, or None when its tile is not loaded
    end_tri: int
    height: float  # yd fallen
    cost: float  # running yards, the walk plus the fall's time at the player's speed
    cls: int
    radius: float  # yd, how far sideways Detour may attach either end to the mesh


@dataclass
class TileMesh:
    rc: tuple
    origin: tuple  # world (X, Y) of the minimum corner
    z_base: int  # height steps of 1/Z_BASE_STEPS yd: a vertex's height is z_base / 256 + z * 0.5
    verts: list  # (x, y, z): x, y in XY_STEPS per yd from the origin less XY_BIAS, z in Z_STEPS per yd from z_base
    tris: list  # (a, b, c) counter-clockwise in (x, y)
    cls: list  # per triangle: GROUND, STEEP, WATER or OCEAN
    poly: list  # per triangle: the Detour polygon it came from
    piece: list  # per triangle: its connected piece of walkable surface within the tile
    layer: list  # per triangle: how many surfaces lie under its centre
    above: list  # per triangle: height step of the next surface over its centre, or None
    adj: list  # per triangle: its three neighbours across shared edges, -1 where open
    joins: list
    gates: list
    falls: list
    stats: dict

    def world(self, v):
        x, y, z = self.verts[v]
        return (
            self.origin[0] + (x - XY_BIAS) / XY_STEPS,
            self.origin[1] + (y - XY_BIAS) / XY_STEPS,
            self.z_base / Z_BASE_STEPS + z / Z_STEPS,
        )

    def height_at(self, tri, x, y):
        """The surface height (yd) of a triangle at a tile-local point in steps, by its plane."""
        (ax, ay, az), (bx, by, bz), (cx, cy, cz) = (self.verts[v] for v in self.tris[tri])
        det = (by - ay) * (cx - ax) - (bx - ax) * (cy - ay)
        u = ((by - ay) * (x - ax) - (bx - ax) * (y - ay)) / det
        w = ((x - ax) * (cy - ay) - (y - ay) * (cx - ax)) / det
        return self.z_base / Z_BASE_STEPS + (az + u * (cz - az) + w * (bz - az)) / Z_STEPS

    def local(self, x, y):
        """World X, Y to tile-local steps (with the bias)."""
        return (x - self.origin[0]) * XY_STEPS + XY_BIAS, (y - self.origin[1]) * XY_STEPS + XY_BIAS


def cross(o, a, b):
    return (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0])


def contains(p, a, b, c):
    """Is p inside or on the boundary of a counter-clockwise triangle."""
    return cross(a, b, p) >= 0 and cross(b, c, p) >= 0 and cross(c, a, p) >= 0


class Index:
    """A bucket grid over a tile's triangles for point queries."""

    def __init__(self, verts, tris):
        self.verts, self.tris = verts, tris
        self.cells = defaultdict(list)
        for t, tri in enumerate(tris):
            xs, ys = [verts[v][0] for v in tri], [verts[v][1] for v in tri]
            for i in range(min(xs) // BUCKET, max(xs) // BUCKET + 1):
                for j in range(min(ys) // BUCKET, max(ys) // BUCKET + 1):
                    self.cells[i, j].append(t)

    def at(self, x, y):
        """Every triangle containing the point (steps)."""
        for t in self.cells.get((int(x) // BUCKET, int(y) // BUCKET), ()):
            a, b, c = (self.verts[v][:2] for v in self.tris[t])
            if contains((x, y), a, b, c):
                yield t


def build_triangles(path, raw, polys, origin):
    """Weld the detail triangles of the walkable polygons on the lattice. Returns the raw lists and the counts lost."""
    detail, bmin = read_detail(path)
    z_base = round(bmin[1] * Z_BASE_STEPS)
    xy_error = z_error = 0.0
    index, verts, tris, cls, poly, flats = {}, [], [], [], [], defaultdict(int)

    def vertex(point):
        nonlocal xy_error, z_error
        # Detour's frame is (west, up, north); the world's is (north, west, up)
        x, y = (point[2] - origin[0]) * XY_STEPS + XY_BIAS, (point[0] - origin[1]) * XY_STEPS + XY_BIAS
        z = (point[1] - z_base / Z_BASE_STEPS) * Z_STEPS
        key = (round(x), round(y), round(z))
        xy_error = max(xy_error, abs(x - key[0]), abs(y - key[1]))
        z_error = max(z_error, abs(z - key[2]))
        if key not in index:
            index[key] = len(verts)
            verts.append(key)
        return index[key]

    raw_verts, raw_polys, _ = raw
    walkable = {i: (area, water) for i, _pts, water, _steep in polys for area in [raw_polys[i][3]]}
    for i in sorted(walkable):
        first_vertex, first_tri, extra, count = detail.meshes[i]
        corners = [tuple(raw_verts[v * 3 : v * 3 + 3]) for v in raw_polys[i][0]]
        ring = corners + detail.verts[first_vertex : first_vertex + extra]
        for k in range(first_tri, first_tri + count):
            a, b, c = (vertex(ring[v]) for v in detail.tris[k][:3])
            if len({a, b, c}) < 3:
                flats["collapsed"] += 1
                continue
            area = cross(*(verts[v] for v in (a, b, c)))
            if area == 0:
                flats["flat"] += 1
                continue
            if area < 0:
                b, c = c, b
            tris.append((a, b, c))
            cls.append(CLASS_OF_AREA[walkable[i][0]])
            poly.append(i)
    return z_base, verts, tris, cls, poly, {"xy_error": xy_error / XY_STEPS, "z_error": z_error / Z_STEPS, **flats}


def adjacency(tris):
    """Neighbours across shared directed edges: adj[t][e] is the triangle across edge e (v[e] to v[e+1]), or -1."""
    edge_of = {}
    for t, tri in enumerate(tris):
        for e in range(3):
            edge_of[tri[e], tri[(e + 1) % 3]] = (t, e)
    adj, twice = [[-1, -1, -1] for _ in tris], 0
    for t, tri in enumerate(tris):
        for e in range(3):
            other = edge_of.get((tri[(e + 1) % 3], tri[e]))
            if other:
                adj[t][e] = other[0]
    for t, tri in enumerate(tris):
        for e in range(3):
            twice += edge_of[tri[e], tri[(e + 1) % 3]] != (t, e)
    return adj, twice


def on_line(verts, tri, e):
    """The tile side an edge lies on, or None: both ends within BORDER_TOLERANCE of one border line."""
    a, b = verts[tri[e]], verts[tri[(e + 1) % 3]]
    for axis, side in ((0, 0), (1, 2)):
        for low, line in ((0, XY_BIAS), (1, XY_BIAS + TILE_STEPS)):
            if abs(a[axis] - line) <= BORDER_TOLERANCE and abs(b[axis] - line) <= BORDER_TOLERANCE:
                return side + low
    return None


def find_joins(verts, tris, adj):
    """Pairs of open edges that run along each other in opposite directions at a walkable height: the seams Recast's
    subtile merge leaves where one side has an extra vertex. Not tile borders, which the gates handle."""
    open_edges = [
        (t, e) for t, tri in enumerate(tris) for e in range(3) if adj[t][e] < 0 and on_line(verts, tri, e) is None
    ]
    cells = defaultdict(list)
    for t, e in open_edges:
        a, b = verts[tris[t][e]], verts[tris[t][(e + 1) % 3]]
        for i in range(min(a[0], b[0]) // BUCKET, max(a[0], b[0]) // BUCKET + 1):
            for j in range(min(a[1], b[1]) // BUCKET, max(a[1], b[1]) // BUCKET + 1):
                cells[i, j].append((t, e))
    seen, joins = set(), []
    for cell in cells.values():
        for i, (t, e) in enumerate(cell):
            for u, f in cell[i + 1 :]:
                if t == u or ((t, e), (u, f)) in seen:
                    continue
                seen.add(((t, e), (u, f)))
                a, b = verts[tris[t][e]], verts[tris[t][(e + 1) % 3]]
                c, d = verts[tris[u][f]], verts[tris[u][(f + 1) % 3]]
                ends = overlap(a, b, c, d)
                if ends is not None:
                    joins.append(Join((t, e), (u, f), ends))
    return joins


def overlap(a, b, c, d):
    """The shared stretch of edges a->b and c->d when they run opposite ways along one line, else None."""
    ux, uy = b[0] - a[0], b[1] - a[1]
    length = math.hypot(ux, uy)
    if length == 0:
        return None
    ux, uy = ux / length, uy / length
    # c and d must lie within a step of the line through a and b, and run against it
    if (
        any(abs((p[0] - a[0]) * uy - (p[1] - a[1]) * ux) > 1.0 for p in (c, d))
        or (d[0] - c[0]) * ux + (d[1] - c[1]) * uy >= 0
    ):
        return None
    s0, s1 = max(0.0, (d[0] - a[0]) * ux + (d[1] - a[1]) * uy), min(length, (c[0] - a[0]) * ux + (c[1] - a[1]) * uy)
    if s1 - s0 < SEAM_OVERLAP:
        return None

    def at(s):
        return round(a[0] + ux * s), round(a[1] + uy * s)

    def z_at(p, q, point):  # the height along an edge at a point, steps
        span = (q[0] - p[0]) ** 2 + (q[1] - p[1]) ** 2
        k = ((point[0] - p[0]) * (q[0] - p[0]) + (point[1] - p[1]) * (q[1] - p[1])) / span
        return p[2] + k * (q[2] - p[2])

    for s in (s0, s1):
        p = at(s)
        if abs(z_at(a, b, p) - z_at(c, d, p)) > STEP_UP * Z_STEPS:
            return None
    return at(s0), at(s1)


def pieces_of(tris, adj, joins):
    """Connected pieces of surface within the tile: triangles joined by shared edges and by joins."""
    parent = list(range(len(tris)))

    def root(x):
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    for t, row in enumerate(adj):
        for u in row:
            if u >= 0:
                parent[root(t)] = root(u)
    for j in joins:
        parent[root(j.a[0])] = root(j.b[0])
    names = {}
    return [names.setdefault(root(t), len(names)) for t in range(len(tris))]


def stacking(verts, tris):
    """Per triangle, how many surfaces lie under its centre and the height step of the nearest one over it."""
    index = Index(verts, tris)
    layer, above = [], []
    for t, tri in enumerate(tris):
        pts = [verts[v] for v in tri]
        cx, cy = sum(p[0] for p in pts) / 3, sum(p[1] for p in pts) / 3
        z = sum(p[2] for p in pts) / 3
        under, over = 0, None
        for u in index.at(cx, cy):
            if u == t:
                continue
            q = [verts[v] for v in tris[u]]
            zu = plane_z(q, cx, cy)
            if zu < z - 1:
                under += 1
            elif zu > z + 1 and (over is None or zu < over):
                over = zu
        layer.append(under)
        above.append(None if over is None else round(over))
    return layer, above


def plane_z(pts, x, y):
    (ax, ay, az), (bx, by, bz), (cx, cy, cz) = pts
    det = (by - ay) * (cx - ax) - (bx - ax) * (cy - ay)
    u = ((by - ay) * (x - ax) - (bx - ax) * (y - ay)) / det
    w = ((x - ax) * (cy - ay) - (y - ay) * (cx - ax)) / det
    return az + u * (cz - az) + w * (bz - az)


def build_gates(verts, tris, adj, cls, piece):
    """Group a tile's border edges into gates. Edges on one side overlapping along the border are on different
    stacked surfaces; a floor is the edge's rank by height among those, lowest first, so the rule needs no threshold."""
    by_side = defaultdict(list)
    for t, tri in enumerate(tris):
        for e in range(3):
            if adj[t][e] < 0 and (side := on_line(verts, tri, e)) is not None:
                a, b = verts[tri[e]], verts[tri[(e + 1) % 3]]
                axis = 1 if side < 2 else 0  # the coordinate running along the border
                lo, hi = (a, b) if a[axis] <= b[axis] else (b, a)
                if hi[axis] - lo[axis] >= 1:
                    by_side[side].append((lo[axis], hi[axis], lo[2], hi[2], t, e))
    gates = []
    for side in sorted(by_side):
        edges = sorted(by_side[side])
        rank = []
        for lo, hi, z0, z1, *_ in edges:
            below = sum(
                1
                for lo2, hi2, a0, a1, *_ in edges
                if min(hi, hi2) - max(lo, lo2) >= SEAM_OVERLAP and (a0 + a1) / 2 < (z0 + z1) / 2 - 0.5
            )
            rank.append(below)
        runs = {}
        for (lo, hi, z0, z1, t, e), floor in zip(edges, rank, strict=True):
            key = (floor, piece[t], cls[t])
            run = runs.get(key)
            if run is not None and abs(lo - run.hi) <= BORDER_TOLERANCE + 1:
                run.hi, run.z1 = hi, z1
                run.edges.append((t, e))
            else:
                run = Gate(side, lo, hi, z0, z1, floor, piece[t], cls[t], [(t, e)])
                runs[key] = run
                gates.append(run)
    gates.sort(key=lambda g: (g.side, g.floor, g.lo))
    return gates


def match_gates(meshes):
    """Fill every gate's peers: the gates across the border, by overlap along it and a step's height difference."""
    for rc, mesh in meshes.items():
        for gate in mesh.gates:
            other = meshes.get(neighbour(rc, gate.side))
            if other is None:
                continue
            for index, peer in enumerate(other.gates):
                if peer.side != gate.side ^ 1:
                    continue
                lo, hi = max(gate.lo, peer.lo), min(gate.hi, peer.hi)
                if hi - lo < SEAM_OVERLAP:
                    continue
                mid = (lo + hi) / 2
                # the tiles' height bases differ, so compare in yards
                if (
                    abs(
                        gate_z(gate, mid) / Z_STEPS
                        - gate_z(peer, mid) / Z_STEPS
                        + (mesh.z_base - other.z_base) / Z_BASE_STEPS
                    )
                    <= STEP_UP
                ):
                    gate.peers.append((index, lo, hi))


def gate_z(gate, s):
    if gate.hi == gate.lo:
        return gate.z0
    return gate.z0 + (s - gate.lo) / (gate.hi - gate.lo) * (gate.z1 - gate.z0)


def build_falls(mesh, index, connections):
    """The tile's baked off-mesh connections as costed one-way edges, each start resolved to the triangle under it.
    The patch sets flag bit 0 on a jump; a fall has no flags."""
    falls = []
    for pos, radius, _poly, flags in connections:
        # a connection's ends are in Detour's (west, up, north) frame, as the vertices are
        start, end = (pos[2], pos[0], pos[1]), (pos[5], pos[3], pos[4])
        sx, sy = mesh.local(start[0], start[1])
        height = start[2] - end[2]
        horizontal = math.hypot(end[0] - start[0], end[1] - start[1])
        falls.append(
            Fall(
                JUMP if flags & 1 else FALL,
                start,
                end,
                snap(mesh, index, sx, sy, start[2], radius)[0],
                None,
                -1,
                height,
                gen_nav.drop_cost(horizontal, max(height, 0.0)),
                fall_class(height),
                radius,
            )
        )
    return falls


def closest(p, a, b, c):
    """The point of a counter-clockwise triangle nearest p, in the plane."""
    if contains(p, a, b, c):
        return p
    best = None
    for u, v in ((a, b), (b, c), (c, a)):
        ex, ey = v[0] - u[0], v[1] - u[1]
        k = max(0.0, min(1.0, ((p[0] - u[0]) * ex + (p[1] - u[1]) * ey) / (ex * ex + ey * ey)))
        q = (u[0] + k * ex, u[1] + k * ey)
        if best is None or math.dist(p, q) < math.dist(p, best):
            best = q
    return best


def snap(mesh, index, x, y, z, radius):
    """The triangle Detour attaches an off-mesh end to: the nearest in the plane within radius yd sideways and one
    walkable climb (STEP_UP) up or down. Returns (triangle, plane distance in yd), or (-1, None)."""
    span = int(radius * XY_STEPS) // BUCKET + 1
    best, best_d = -1, None
    for i in range(int(x) // BUCKET - span, int(x) // BUCKET + span + 1):
        for j in range(int(y) // BUCKET - span, int(y) // BUCKET + span + 1):
            for t in index.cells.get((i, j), ()):
                q = closest((x, y), *(mesh.verts[v][:2] for v in mesh.tris[t]))
                d = math.dist((x, y), q) / XY_STEPS
                if d <= radius and abs(mesh.height_at(t, q[0], q[1]) - z) <= STEP_UP and (best_d is None or d < best_d):
                    best, best_d = t, d
    return best, best_d


def resolve_landings(meshes):
    """Point every fall at the tile and triangle its landing lies on, among the loaded tiles."""
    indexes = {rc: Index(m.verts, m.tris) for rc, m in meshes.items()}
    for mesh in meshes.values():
        for fall in mesh.falls:
            best = None
            for rc, other in meshes.items():
                x, y = other.local(fall.end[0], fall.end[1])
                t, d = snap(other, indexes[rc], x, y, fall.end[2], fall.radius)
                if t >= 0 and (best is None or d < best[0]):
                    best = (d, rc, t)
            if best:
                fall.end_tile, fall.end_tri = best[1], best[2]


def read_mesh(rc):
    """One tile of the map gen_nav is configured for, as a TileMesh."""
    path = gen_nav.TILES[rc]
    polys, _links, _border, _drops = gen_nav.read_tile(rc)
    origin = tile_origin(rc)
    raw = load_tile(path)
    z_base, verts, tris, cls, poly, lost = build_triangles(path, raw, polys, origin)
    adj, twice = adjacency(tris)
    joins = find_joins(verts, tris, adj)
    piece = pieces_of(tris, adj, joins)
    layer, above = stacking(verts, tris)
    gates = build_gates(verts, tris, adj, cls, piece)
    mesh = TileMesh(rc, origin, z_base, verts, tris, cls, poly, piece, layer, above, adj, joins, gates, [], {})
    mesh.falls = build_falls(mesh, Index(verts, tris), raw[2])
    mesh.stats = {
        "polys": len(polys),
        "verts": len(verts),
        "tris": len(tris),
        "open_edges": sum(1 for row in adj for u in row if u < 0),
        "shared_by_three": twice,
        "joins": len(joins),
        "gates": len(gates),
        "pieces": len(set(piece)),
        "stacked": sum(1 for n in layer if n),
        **lost,
    }
    return mesh


def main():
    map_id, row, col = (int(v) for v in sys.argv[1:4])
    gen_nav.configure(map_id)
    mesh = read_mesh((row, col))
    for key, value in mesh.stats.items():
        print(f"{key:14} {value}")
    print(f"falls          {len(mesh.falls)}  classes {sorted({f.cls for f in mesh.falls})}")


if __name__ == "__main__":
    main()
