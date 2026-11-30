"""Build a tile's walkable surface from the client's raw triangles (tools/baker/raw_extract.py), without Recast.

Every surface a player can stand on is kept exactly where the player fits on it, by these rules:

  * A floor is a terrain, WMO or doodad face whose upward normal is within the player's slope limits: ground while the
    normal's z is above cos 50 degrees, steep (walked down only) while it is above cos 61.6. A ceiling's underside faces
    down and is no floor. A water or ocean surface is a floor of its own class; magma and slime are not.
  * The body is the upright cylinder of the player's bounding radius and collision height standing on the floor point.
    Below the step height the player steps onto whatever the body meets, so only what crosses the body's own axis there
    displaces it: a surface over the point lower than the collision height covers it (the player stands on the higher
    surface, or cannot fit under it). Above the step the whole body must be clear: a face inside the cylinder between
    the step and the collision height blocks the point.
  * Ground under a liquid surface is the liquid's bed, and a liquid surface under terrain is not there. Only terrain
    between them keeps the ground dry (a cave under a lake). This is TrinityCore's map liquid rule (e3916b2,
    GridMap::GetLiquidStatus): the liquid applies only where both it and the point are above the terrain height, and a
    submerged doodad or outdoor WMO does not change that. Two cases need what the raw triangles do not carry: a WMO
    group's interior flag (TerrainMgr.cpp IsInWMOInterior, mogp flag 0x2000, ignores map liquid over its floor) and
    a WMO's own liquid, which terrain never removes (TerrainBuilder::loadVMap); both are read here as map liquid.

Each rule removes a convex region of a floor triangle, computed exactly in floating point (the cylinder's circle is the
circumscribed regular polygon whose overshoot is under half a lattice step, so the error stays below the format's own
rounding). What remains is welded onto the format's lattice, and a vertex whose whole star is one class and exactly
coplanar on the lattice is removed. The adjacency, joins, pieces, stacking and gates come from tools/baker/mesh_in.py.

    python3 tools/baker/surface_gen.py RAWDIR MAP ROW COL   # one tile's statistics from RAWDIR/<map>/<row>_<col>.rawtri
"""

import math
import struct
import sys
from collections import defaultdict
from itertools import count
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
import mesh_in  # noqa: E402
from mesh_in import GROUND, OCEAN, STEEP, TILE, WATER, XY_BIAS, XY_STEPS, Z_BASE_STEPS, Z_STEPS, TileMesh  # noqa: E402

from tools.baker.raw_extract import SOURCE_LIQUID as LIQUID  # noqa: E402
from tools.baker.raw_extract import SOURCE_TERRAIN as TERRAIN  # noqa: E402
from tools.baker.raw_extract import read_rawtri  # noqa: E402

# The player's limits. Slope: the patch comment in tools/baker/trinitycore-nav.patch (benilla-re
# systems/collision/walking.md; the Forever client's float pool): a face is walkable while its normal's z is above
# cos 50 (the float 0x3f248dbb), and steep, walked down only, while it is above cos 61.6 (the pool's tan 1.8493990).
COS_WALK = struct.unpack("<f", (0x3F248DBB).to_bytes(4, "little"))[0]
TAN_STEEP = 1.8493990
COS_STEEP = 1 / math.sqrt(1 + TAN_STEEP * TAN_STEEP)
STEP = 2.0  # yd, the step up H (the routine at 0x617430 in the 1.12.1 client; the same value in Forever's build)
# Body: TrinityCore at e3916b2, src/server/game/Entities/Object/ObjectDefines.h DEFAULT_PLAYER_BOUNDING_RADIUS and
# Object.h DEFAULT_COLLISION_HEIGHT ("most common value in dbc"; a race's own model can differ).
RADIUS = 0.388999998569489
HEIGHT = 2.03128
# The fewest sides of a polygon circumscribing the body's circle that overshoot it by at most half a lattice step
SIDES = next(n for n in count(3) if RADIUS * (1 / math.cos(math.pi / n) - 1) <= 0.5 / XY_STEPS)
REACH = RADIUS / math.cos(math.pi / SIDES)  # the polygon's corner radius

# rawtri liquid byte: TrinityCore map_liquidHeaderTypeFlags (MapDefines.h)
LIQUID_WATER, LIQUID_OCEAN, LIQUID_MAGMA, LIQUID_SLIME = 0x01, 0x02, 0x04, 0x08
BUCKET = 8.0  # yd, the side of a spatial-index cell


def tile_path(raw_dir, map_id, rc):
    return Path(raw_dir) / str(map_id) / f"{rc[0]:02d}_{rc[1]:02d}.rawtri"


# ------------------------------------------------------------------------------------------------------------------
# Plane and polygon helpers. A polygon is a list of points, counter-clockwise in (x, y).


def normal(tri):
    (ax, ay, az), (bx, by, bz), (cx, cy, cz) = tri
    ux, uy, uz, vx, vy, vz = bx - ax, by - ay, bz - az, cx - ax, cy - ay, cz - az
    return uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx


def plane(tri):
    """(gx, gy, c) with z = gx * x + gy * y + c over a non-vertical triangle."""
    nx, ny, nz = normal(tri)
    gx, gy = -nx / nz, -ny / nz
    return gx, gy, tri[0][2] - gx * tri[0][0] - gy * tri[0][1]


def floor_class(tri, source, liquid):
    """GROUND, STEEP, WATER or OCEAN for a face a player can stand on, else None."""
    if source == LIQUID:
        if liquid & LIQUID_OCEAN:
            return OCEAN
        return WATER if liquid & LIQUID_WATER and not liquid & (LIQUID_MAGMA | LIQUID_SLIME) else None
    nx, ny, nz = normal(tri)
    length = math.sqrt(nx * nx + ny * ny + nz * nz)
    if length == 0:
        return None
    up = nz / length
    return GROUND if up > COS_WALK else STEEP if up > COS_STEEP else None


def clip(poly, f):
    """The part of a polygon (points of any dimension) where the linear function f is at least zero."""
    out = []
    n = len(poly)
    for i in range(n):
        p, q = poly[i], poly[(i + 1) % n]
        fp, fq = f(p), f(q)
        if fp >= 0:
            out.append(p)
        if (fp > 0 > fq) or (fp < 0 < fq):
            t = fp / (fp - fq)
            out.append(tuple(a + t * (b - a) for a, b in zip(p, q, strict=True)))
    return out


def area2(poly):
    return sum(poly[i - 1][0] * poly[i][1] - poly[i][0] * poly[i - 1][1] for i in range(len(poly)))


def left_of(a, b):
    return lambda p: (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0])


def hull(points):
    """Counter-clockwise convex hull of 2D points (monotone chain)."""
    pts = sorted(set(points))
    if len(pts) < 3:
        return pts

    def half(seq):
        out = []
        for p in seq:
            while len(out) >= 2 and left_of(out[-2], out[-1])(p) <= 0:
                out.pop()
            out.append(p)
        return out[:-1]

    return half(pts) + half(reversed(pts))


def intersect(poly, convex):
    for i in range(len(convex)):
        poly = clip(poly, left_of(convex[i], convex[(i + 1) % len(convex)]))
        if len(poly) < 3:
            return []
    return poly


def subtract(poly, hole):
    """A convex polygon less a convex hole, as convex pieces: what lies outside each of the hole's edges in turn."""
    if area2(intersect(poly, hole)) <= 0:
        return [poly]
    out = []
    for i in range(len(hole)):
        edge = left_of(hole[i], hole[(i + 1) % len(hole)])
        outside = clip(poly, lambda p, edge=edge: -edge(p))
        if area2(outside) > 0:
            out.append(outside)
        poly = clip(poly, edge)
    return out


# ------------------------------------------------------------------------------------------------------------------
# What a face takes from a floor


def lifted(tri, floor_plane):
    """A face's corners as (x, y, w), w the height above the floor's plane at the same (x, y)."""
    gx, gy, c = floor_plane
    return [(x, y, z - (gx * x + gy * y + c)) for x, y, z in tri]


def covered(face):
    """Where the face crosses the body's axis: over the floor and lower than the collision height."""
    part = clip(clip(face, lambda p: p[2]), lambda p: HEIGHT - p[2])
    shadow = hull([(p[0], p[1]) for p in part])
    return shadow if len(shadow) >= 3 and area2(shadow) > 0 else None


def blocked(face, floor_plane):
    """Where the face enters the body between the step and the collision height. Over a sloped floor the body's
    bottom and top follow the floor's height at its own point, so in the floor-relative frame the body is a prism with
    a polygon base whose top and bottom tilt by the floor's slope; the blocked points are the section at w = 0 of the
    face less that prism (a Minkowski sum)."""
    gx, gy, _ = floor_plane
    body = []
    for k in range(SIDES):
        dx, dy = REACH * math.cos(2 * math.pi * k / SIDES), REACH * math.sin(2 * math.pi * k / SIDES)
        rise = gx * dx + gy * dy  # the floor's height at the body's edge over its height at the axis
        body.append((dx, dy, STEP - rise))
        body.append((dx, dy, HEIGHT - rise))
    sums = [(px - dx, py - dy, pw - dw) for px, py, pw in face for dx, dy, dw in body]
    above = [p for p in sums if p[2] > 0]
    below = [p for p in sums if p[2] < 0]
    if not above and not below:
        return None
    section = [(p[0], p[1]) for p in sums if p[2] == 0]
    for a in above:
        for b in below:
            t = a[2] / (a[2] - b[2])
            section.append((a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1])))
    shadow = hull(section)
    return shadow if len(shadow) >= 3 and area2(shadow) > 0 else None


def under(face):
    """Where the face lies above the floor at any height."""
    part = clip(face, lambda p: p[2])
    shadow = hull([(p[0], p[1]) for p in part])
    return shadow if len(shadow) >= 3 and area2(shadow) > 0 else None


def bed(liquid, solids):
    """Where a liquid surface lies over the floor: under it, less where a terrain face lies between."""
    shadow = under(liquid)
    if shadow is None:
        return []
    gx, gy, c = plane(liquid)  # the liquid's height over the floor, w = gx * x + gy * y + c
    pieces = [shadow]
    for solid in solids:
        between = clip(clip(solid, lambda p: p[2]), lambda p: gx * p[0] + gy * p[1] + c - p[2])
        shield = hull([(p[0], p[1]) for p in between])
        if len(shield) >= 3 and area2(shield) > 0:
            pieces = [part for piece in pieces for part in subtract(piece, shield)]
    return pieces


# ------------------------------------------------------------------------------------------------------------------
# The tile


class Faces:
    """Raw faces with their bounds and a bucket index over (x, y)."""

    def __init__(self):
        self.tris, self.source, self.liquid, self.box = [], [], [], []
        self.cells = defaultdict(list)
        self.seen = set()

    def add(self, tri, source, liquid):
        key = (tri, source, liquid)
        if key in self.seen:
            return
        self.seen.add(key)
        f = len(self.tris)
        xs, ys, zs = [p[0] for p in tri], [p[1] for p in tri], [p[2] for p in tri]
        box = (min(xs), min(ys), min(zs), max(xs), max(ys), max(zs))
        self.tris.append(tri)
        self.source.append(source)
        self.liquid.append(liquid)
        self.box.append(box)
        for i in range(math.floor(box[0] / BUCKET), math.floor(box[3] / BUCKET) + 1):
            for j in range(math.floor(box[1] / BUCKET), math.floor(box[4] / BUCKET) + 1):
                self.cells[i, j].append(f)

    def near(self, box, reach):
        found = set()
        for i in range(math.floor((box[0] - reach) / BUCKET), math.floor((box[3] + reach) / BUCKET) + 1):
            for j in range(math.floor((box[1] - reach) / BUCKET), math.floor((box[4] + reach) / BUCKET) + 1):
                found.update(self.cells.get((i, j), ()))
        return sorted(found)


def load_faces(raw_dir, map_id, rc):
    """The tile's faces and its eight neighbours' (the body reaches over the border), less exact duplicates."""
    faces = Faces()
    ox, oy = mesh_in.tile_origin(rc)
    lo_x, lo_y, hi_x, hi_y = ox - REACH, oy - REACH, ox + TILE + REACH, oy + TILE + REACH
    own = []
    for dr in (0, -1, 1):
        for dc in (0, -1, 1):
            path = tile_path(raw_dir, map_id, (rc[0] + dr, rc[1] + dc))
            if not path.exists():
                continue
            coords, source, liquid = read_rawtri(path)
            for f in range(len(source)):
                c = coords[f * 9 : f * 9 + 9]
                tri = ((c[0], c[1], c[2]), (c[3], c[4], c[5]), (c[6], c[7], c[8]))
                if (dr, dc) != (0, 0) and (
                    max(c[0], c[3], c[6]) < lo_x
                    or min(c[0], c[3], c[6]) > hi_x
                    or max(c[1], c[4], c[7]) < lo_y
                    or min(c[1], c[4], c[7]) > hi_y
                ):
                    continue
                before = len(faces.tris)
                faces.add(tri, source[f], liquid[f])
                if (dr, dc) == (0, 0) and len(faces.tris) > before:
                    own.append(before)
    return faces, own


def floor_pieces(faces, f, cls):
    """The convex pieces of floor face f the player fits on, in (x, y), with the face's plane."""
    tri, box = faces.tris[f], faces.box[f]
    floor_plane = plane(tri)
    liquid = cls in (WATER, OCEAN)
    pieces = [[(p[0], p[1]) for p in tri]]
    if area2(pieces[0]) < 0:
        pieces[0].reverse()
    nearby = []
    for g in faces.near(box, REACH):
        other = faces.box[g]
        if g == f or (
            other[0] > box[3] + REACH
            or other[3] < box[0] - REACH
            or other[1] > box[4] + REACH
            or other[4] < box[1] - REACH
        ):
            continue
        face = lifted(faces.tris[g], floor_plane)
        nearby.append((g, face, [p[2] for p in face]))
    for g, face, ws in nearby:
        holes = []
        if faces.source[g] == LIQUID:
            if not liquid and max(ws) > 0:  # the floor is the liquid's bed where no terrain lies between them
                holes += bed(face, [h for s, h, hs in nearby if faces.source[s] == TERRAIN and max(hs) > 0])
            elif liquid and min(ws) == max(ws) == 0 and g < f:  # the same liquid surface, emitted twice
                holes.append(hull([(p[0], p[1]) for p in face]))
        else:
            if liquid and faces.source[g] == TERRAIN and max(ws) > 0:  # a liquid under terrain is not there
                holes.append(under(face))
            if max(ws) > 0 and min(ws) < HEIGHT:
                holes.append(covered(face))
            slope = math.hypot(floor_plane[0], floor_plane[1]) * REACH
            if max(ws) > STEP - slope and min(ws) < HEIGHT + slope:
                holes.append(blocked(face, floor_plane))
            if min(ws) == max(ws) == 0 and g < f and floor_class(faces.tris[g], faces.source[g], faces.liquid[g]):
                holes.append(hull([(p[0], p[1]) for p in face]))  # one floor emitted by two models
        for hole in holes:
            if hole is None or len(hole) < 3 or area2(hole) <= 0:
                continue
            pieces = [part for piece in pieces for part in subtract(piece, hole)]
            if not pieces:
                return [], floor_plane
    return pieces, floor_plane


class Lattice:
    """Welds floor pieces onto the format's lattice: x, y in XY_STEPS per yd from the tile origin with XY_BIAS, z in
    Z_STEPS per yd from the tile's height base."""

    def __init__(self, rc, z_base):
        self.origin = mesh_in.tile_origin(rc)
        self.z_base = z_base
        self.index, self.verts = {}, []

    def vertex(self, x, y, z):
        key = (
            round((x - self.origin[0]) * XY_STEPS) + XY_BIAS,
            round((y - self.origin[1]) * XY_STEPS) + XY_BIAS,
            round((z - self.z_base / Z_BASE_STEPS) * Z_STEPS),
        )
        if key not in self.index:
            self.index[key] = len(self.verts)
            self.verts.append(key)
        return self.index[key]


def lattice_area2(verts, tri):
    return mesh_in.cross(*(verts[v] for v in tri))


def coplanar(verts, tri, v):
    """Is lattice vertex v exactly on the plane through triangle tri (integer determinant)."""
    a, b, c = (verts[u] for u in tri)
    p = verts[v]
    m = [[b[k] - a[k] for k in range(3)], [c[k] - a[k] for k in range(3)], [p[k] - a[k] for k in range(3)]]
    return (
        m[0][0] * (m[1][1] * m[2][2] - m[1][2] * m[2][1])
        - m[0][1] * (m[1][0] * m[2][2] - m[1][2] * m[2][0])
        + m[0][2] * (m[1][0] * m[2][1] - m[1][1] * m[2][0])
    ) == 0


def ear_clip(verts, ring):
    """Triangles over a simple counter-clockwise ring of lattice vertices, or None when no ear can be cut."""
    ring, out = list(ring), []
    while len(ring) > 3:
        for i in range(len(ring)):
            a, b, c = ring[i - 1], ring[i], ring[(i + 1) % len(ring)]
            if lattice_area2(verts, (a, b, c)) <= 0:
                continue
            pa, pb, pc = verts[a][:2], verts[b][:2], verts[c][:2]
            if any(mesh_in.contains(verts[u][:2], pa, pb, pc) for u in ring if u not in (a, b, c)):
                continue
            out.append((a, b, c))
            del ring[i]
            break
        else:
            return None
    if lattice_area2(verts, ring) <= 0:
        return None
    return [*out, tuple(ring)]


def merge_coplanar(verts, tris, cls, poly):
    """Remove every vertex whose closed star is one class and exactly coplanar on the lattice, re-triangulating the
    hole it leaves. The footprint and every height on it are unchanged."""
    alive = [True] * len(tris)
    star = defaultdict(set)
    for t, tri in enumerate(tris):
        for v in tri:
            star[v].add(t)
    tris, cls, poly = list(tris), list(cls), list(poly)
    for v in range(len(verts)):
        ts = [t for t in star[v] if alive[t]]
        if len(ts) < 3 or len({cls[t] for t in ts}) > 1:
            continue
        nxt = {}
        for t in ts:
            tri = tris[t]
            k = tri.index(v)
            nxt[tri[(k + 1) % 3]] = tri[(k + 2) % 3]
        if len(nxt) != len(ts):
            continue
        ring, u = [], next(iter(nxt))
        while u in nxt and len(ring) < len(ts):
            ring.append(u)
            u = nxt[u]
        if len(ring) != len(ts) or u != ring[0]:
            continue  # not a closed fan: v is on the surface's boundary
        if not all(coplanar(verts, tris[ts[0]], u) for u in ring):
            continue
        fill = ear_clip(verts, ring)
        if fill is None:
            continue
        for t in ts:
            alive[t] = False
            for u in tris[t]:
                star[u].discard(t)
        for tri in fill:
            t = len(tris)
            tris.append(tri)
            cls.append(cls[ts[0]])
            poly.append(poly[ts[0]])
            alive.append(True)
            for u in tri:
                star[u].add(t)
    keep = [t for t in range(len(tris)) if alive[t]]
    used = sorted({v for t in keep for v in tris[t]})
    renum = {v: i for i, v in enumerate(used)}
    return (
        [verts[v] for v in used],
        [tuple(renum[v] for v in tris[t]) for t in keep],
        [cls[t] for t in keep],
        [poly[t] for t in keep],
    )


def build_surface(faces, own, rc):
    """The tile's walkable triangles on the lattice: (z_base, verts, tris, cls, poly, stats)."""
    floors = [(f, c) for f in own if (c := floor_class(faces.tris[f], faces.source[f], faces.liquid[f])) is not None]
    stats = defaultdict(int)
    stats["faces"], stats["floors"] = len(own), len(floors)
    kept = []
    for f, c in floors:
        pieces, floor_plane = floor_pieces(faces, f, c)
        kept.append((f, c, pieces, floor_plane))
    zs = [gx * x + gy * y + k for _f, _c, pieces, (gx, gy, k) in kept for piece in pieces for x, y in piece]
    z_base = math.floor(min(zs) * Z_BASE_STEPS) if zs else 0
    lattice = Lattice(rc, z_base)
    tris, cls, poly = [], [], []
    for f, c, pieces, (gx, gy, k) in kept:
        for piece in pieces:
            ring = []
            for x, y in piece:
                v = lattice.vertex(x, y, gx * x + gy * y + k)
                if not ring or ring[-1] != v:
                    ring.append(v)
            while len(ring) > 1 and ring[0] == ring[-1]:
                ring.pop()
            for i in range(1, len(ring) - 1):
                tri = (ring[0], ring[i], ring[i + 1])
                a = lattice_area2(lattice.verts, tri)
                if a > 0:
                    tris.append(tri)
                    cls.append(c)
                    poly.append(f)
                else:
                    stats["flat" if a == 0 else "inverted"] += 1
    stats["welded_tris"] = len(tris)
    verts, tris, cls, poly = merge_coplanar(lattice.verts, tris, cls, poly)
    return z_base, verts, tris, cls, poly, dict(stats)


JOIN_CELL = 16  # steps, the side of a cell when pairing open edges: any size gives the same joins


def find_joins(verts, tris, adj):
    """Joins between open edges by mesh_in.overlap, with the longer edge of each pair as the line it measures against,
    so a short edge under a long sliver joins whichever comes first. Each pair is tried once, in the first cell the
    two share, so a mesh with many open edges needs no record of the pairs already tried."""
    open_edges = [
        (t, e)
        for t, tri in enumerate(tris)
        for e in range(3)
        if adj[t][e] < 0 and mesh_in.on_line(verts, tri, e) is None
    ]
    cells, span = defaultdict(list), []
    for k, (t, e) in enumerate(open_edges):
        a, b = verts[tris[t][e]], verts[tris[t][(e + 1) % 3]]
        # widened by the step overlap allows off the line, so two edges it pairs always share a cell
        lo = ((min(a[0], b[0]) - 1) // JOIN_CELL, (min(a[1], b[1]) - 1) // JOIN_CELL)
        hi = ((max(a[0], b[0]) + 1) // JOIN_CELL, (max(a[1], b[1]) + 1) // JOIN_CELL)
        span.append(lo)
        for i in range(lo[0], hi[0] + 1):
            for j in range(lo[1], hi[1] + 1):
                cells[i, j].append(k)
    joins = []
    for (i, j), cell in cells.items():
        for n, k in enumerate(cell):
            for m in cell[n + 1 :]:
                if (max(span[k][0], span[m][0]), max(span[k][1], span[m][1])) != (i, j):
                    continue  # tried in the first cell the two share
                (t, e), (u, f) = open_edges[k], open_edges[m]
                if t == u:
                    continue
                a, b = verts[tris[t][e]], verts[tris[t][(e + 1) % 3]]
                c, d = verts[tris[u][f]], verts[tris[u][(f + 1) % 3]]
                if math.dist(a[:2], b[:2]) < math.dist(c[:2], d[:2]):
                    # overlap measures the second edge's ends against the first's line, and a short edge's lattice
                    # direction drifts off a long partner's far end, so the longer edge is the line
                    (t, e), (u, f), a, b, c, d = (u, f), (t, e), c, d, a, b
                ends = mesh_in.overlap(a, b, c, d)
                if ends is not None:
                    joins.append(mesh_in.Join((t, e), (u, f), ends))
    return joins


def build_tile(raw_dir, map_id, rc):
    """One tile of raw triangles as a mesh_in.TileMesh: no falls, since the raw faces carry no drop connections."""
    faces, own = load_faces(raw_dir, map_id, rc)
    z_base, verts, tris, cls, poly, stats = build_surface(faces, own, rc)
    adj, twice = mesh_in.adjacency(tris)
    joins = find_joins(verts, tris, adj)
    piece = mesh_in.pieces_of(tris, adj, joins)
    layer, above = mesh_in.stacking(verts, tris)
    gates = mesh_in.build_gates(verts, tris, adj, cls, piece)
    stats.update(
        verts=len(verts),
        tris=len(tris),
        open_edges=sum(1 for row in adj for u in row if u < 0),
        shared_by_three=twice,
        joins=len(joins),
        gates=len(gates),
        pieces=len(set(piece)),
        stacked=sum(1 for n in layer if n),
    )
    origin = mesh_in.tile_origin(rc)
    return TileMesh(rc, origin, z_base, verts, tris, cls, poly, piece, layer, above, adj, joins, gates, [], stats)


def main():
    raw_dir, map_id, row, col = sys.argv[1], *(int(v) for v in sys.argv[2:5])
    mesh = build_tile(raw_dir, map_id, (row, col))
    for key, value in mesh.stats.items():
        print(f"{key:16} {value}")


if __name__ == "__main__":
    main()
