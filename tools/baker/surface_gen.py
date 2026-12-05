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
  * Ground under a liquid surface is the liquid's bed, and a map liquid surface under terrain is not there. Only
    terrain between them keeps the ground dry (a cave under a lake). This is TrinityCore's map liquid rule (e3916b2,
    GridMap::GetLiquidStatus): the liquid applies only where both it and the point are above the terrain height, and a
    submerged doodad or outdoor WMO does not change that. A WMO's own liquid is never removed by terrain
    (TerrainBuilder::loadVMap), and the floor of a WMO interior group ignores map liquid over it (TerrainMgr.cpp
    IsInWMOInterior, mogp flag 0x2000; rawtri's SOURCE_INTERIOR bit).

Each rule removes a convex region of a floor triangle, computed exactly in floating point (the cylinder's circle is the
circumscribed regular polygon whose overshoot is under half a lattice step, so the error stays below the format's own
rounding). What remains is snap rounded onto the format's lattice so every split edge has the same vertices on both
sides (`weld`), then simplified by mesh_in.simplify within nav-format 2.1's bounds. The adjacency, joins, pieces
and gates come from tools/baker/mesh_in.py.

    python3 tools/baker/surface_gen.py RAWDIR MAP ROW COL   # one tile's statistics from RAWDIR/<map>/<row>_<col>.rawtri
"""

import math
import struct
import sys
from collections import defaultdict
from fractions import Fraction
from itertools import count
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
import mesh_in  # noqa: E402
from mesh_in import (  # noqa: E402
    GROUND,
    OCEAN,
    STEEP,
    STEP_UP,
    TILE,
    WATER,
    XY_BIAS,
    XY_STEPS,
    Z_BASE_STEPS,
    Z_STEPS,
    TileMesh,
)

from tools.baker.raw_extract import SOURCE_INTERIOR as INTERIOR  # noqa: E402
from tools.baker.raw_extract import SOURCE_LIQUID as LIQUID  # noqa: E402
from tools.baker.raw_extract import SOURCE_TERRAIN as TERRAIN  # noqa: E402
from tools.baker.raw_extract import SOURCE_WMO_LIQUID as WMO_LIQUID  # noqa: E402
from tools.baker.raw_extract import read_rawtri  # noqa: E402

# The player's limits. Slope: benilla-re systems/collision/walking.md and the Forever client's float pool (see
# tools/baker/player.py): a face is walkable while its normal's z is above
# cos 50 (the float 0x3f248dbb), and steep, walked down only, while it is above cos 61.6 (the pool's tan 1.8493990).
# The compiled build's copy is in surface_build_geometry.h (tools/surface_build_test.py holds the two builds equal);
# the downhill rule itself is Mesh.Descends in Routing/Mesh.lua.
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


def simplify_bound(gradient2, ceiling):
    """How far, in z steps, simplification may move the height of a floor whose gradient squared is at most gradient2
    when a stored height must stay strictly within ceiling yd of the client's surface (nav-format 2.1). Lattice
    rounding spends h + |g| r of the ceiling (nav-format 2.2: h half a z step, r = sqrt(2) / 30 yd the largest plan
    move of a rounded point). The bound is the largest multiple of the height base's unit (1 / Z_BASE_STEPS yd) under
    the rest, compared exactly on squares since r is irrational."""
    rest = ceiling - Fraction(1, 2 * Z_STEPS)
    rise2 = gradient2 * Fraction(2, (2 * XY_STEPS) ** 2)  # (|g| r)^2
    n = 0
    while (left := rest - Fraction(n + 1, Z_BASE_STEPS)) > 0 and left * left > rise2:
        n += 1
    return Fraction(n * Z_STEPS, Z_BASE_STEPS)


# The readers of a stored height away from open edges set each ceiling (nav-format 2.1). Floors over one point are at
# least HEIGHT apart (covered) and the runtime picks among them by height, so two errors must stay under HEIGHT: half
# of it each. Steep ground is left only where the stored surface falls (nav-format 8.1), and no source says the client
# climbs any rise across steep ground, so its surface must not rise there by more than lattice rounding makes it:
# steep floors, like liquid floors, which carry no slope limit, keep the coplanar merge only (a bound of 0).
SIMPLIFY_BOUND = {GROUND: simplify_bound((1 - Fraction(COS_WALK) ** 2) / Fraction(COS_WALK) ** 2, Fraction(HEIGHT) / 2)}


def rounding_error(gradient2):
    """Lattice rounding's error on a floor whose gradient squared is at most gradient2, in yd (nav-format 2.2): half a
    z step plus |g| r, r = sqrt(2) / (2 XY_STEPS) yd the largest plan move of a rounded point."""
    return 1 / (2 * Z_STEPS) + math.sqrt(gradient2 * 2) / (2 * XY_STEPS)


# The combined bound E (nav-format 2.2): a stored height on a ground or steep floor face is within E of the client's
# surface, the rounding error plus the simplify bound. Liquid floors carry no slope limit, so E is not derived there.
HEIGHT_ERROR = {
    GROUND: rounding_error((1 - COS_WALK**2) / COS_WALK**2) + SIMPLIFY_BOUND[GROUND] / Z_STEPS,
    STEEP: rounding_error(TAN_STEEP**2),
}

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
    """GROUND, STEEP, WATER or OCEAN for a face a player can stand on, else None. source is the rawtri kind, without
    the interior bit."""
    if source in (LIQUID, WMO_LIQUID):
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
    """The part of a polygon (points of any dimension) where the linear function f is at least zero, with no vertex
    repeated: a crossing near an end rounds onto that end, and a repeat is an edge of no length, which bounds no
    half-plane (subtract would take all of a polygon as outside it)."""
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
    return [p for i, p in enumerate(out) if p != out[i - 1]] if len(out) > 1 else out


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


# float64's unit roundoff and orient3d's first error bound: Shewchuk, "Adaptive Precision Floating-Point Arithmetic
# and Fast Robust Geometric Predicates" (1997), predicates.c o3derrboundA
EPSILON = 2.0**-53
O3D_ERRBOUND = (7 + 56 * EPSILON) * EPSILON


def orient3d(a, b, c, d):
    """Six times the signed volume of a, b, c, d: positive when d lies below the plane of a, b, c seen counter-clockwise
    from above, and exactly 0 when the four are coplanar. In floats when the error bound proves the sign, else exact."""
    if d in (a, b, c):
        return 0.0

    def det(a, b, c, d):
        adx, ady, adz = a[0] - d[0], a[1] - d[1], a[2] - d[2]
        bdx, bdy, bdz = b[0] - d[0], b[1] - d[1], b[2] - d[2]
        cdx, cdy, cdz = c[0] - d[0], c[1] - d[1], c[2] - d[2]
        terms = (
            (adz, bdx * cdy, cdx * bdy),
            (bdz, cdx * ady, adx * cdy),
            (cdz, adx * bdy, bdx * ady),
        )
        value = sum(z * (p - q) for z, p, q in terms)
        return value, sum(abs(z) * (abs(p) + abs(q)) for z, p, q in terms)

    value, permanent = det(a, b, c, d)
    if abs(value) > O3D_ERRBOUND * permanent:
        return value
    return float(det(*([Fraction(v) for v in p] for p in (a, b, c, d)))[0])


def lifted(tri, floor):
    """A face's corners as (x, y, w), w the height above the floor triangle's plane at the same (x, y). The sign of w,
    and whether it is 0, is exact (orient3d), so a face on the floor's plane lifts to 0 and one a hair off it lifts to
    that hair's side, whichever floor of the two is lifted against."""
    a, b, c = floor
    area = (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])  # twice the floor's signed area in (x, y)
    return [(x, y, -orient3d(a, b, c, (x, y, z)) / area) for x, y, z in tri]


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
    """Raw faces with their bounds and a bucket index over (x, y). source is the rawtri kind (TERRAIN, LIQUID, WMO,
    DOODAD or WMO_LIQUID) and interior its WMO group's interior bit."""

    def __init__(self):
        self.tris, self.source, self.interior, self.liquid, self.box = [], [], [], [], []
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
        self.source.append(source & ~INTERIOR)
        self.interior.append(bool(source & INTERIOR))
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
        face = lifted(faces.tris[g], tri)
        nearby.append((g, face, [p[2] for p in face]))
    map_liquid = faces.source[f] == LIQUID
    for g, face, ws in nearby:
        holes = []
        if faces.source[g] in (LIQUID, WMO_LIQUID):
            # the floor is the liquid's bed where no terrain lies between them; a WMO interior ignores map liquid
            if not liquid and max(ws) > 0 and not (faces.interior[f] and faces.source[g] == LIQUID):
                holes += bed(face, [h for s, h, hs in nearby if faces.source[s] == TERRAIN and max(hs) > 0])
            elif liquid and min(ws) == max(ws) == 0 and g < f:  # the same liquid surface, emitted twice
                holes.append(hull([(p[0], p[1]) for p in face]))
        else:
            if map_liquid and faces.source[g] == TERRAIN and max(ws) > 0:  # map liquid under terrain is not there
                holes.append(under(face))
            if max(ws) > 0 and min(ws) < HEIGHT:
                holes.append(covered(face))
            slope = math.hypot(floor_plane[0], floor_plane[1]) * REACH
            if max(ws) > STEP - slope and min(ws) < HEIGHT + slope:
                holes.append(blocked(face, floor_plane))
            if (
                min(ws) == max(ws) == 0
                and g < f
                and floor_class(faces.tris[g], faces.source[g], faces.liquid[g]) is not None
            ):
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
        self.exact = {}  # (vertex, face) -> the height (yd) the face's plane has at the vertex's lattice point

    def steps(self, x, y):
        """World (x, y) in lattice steps, unrounded."""
        return (x - self.origin[0]) * XY_STEPS + XY_BIAS, (y - self.origin[1]) * XY_STEPS + XY_BIAS

    def cell(self, x, y):
        """The lattice cell world (x, y) rounds to."""
        sx, sy = self.steps(x, y)
        return round(sx), round(sy)

    def height(self, z):
        """World height z in lattice steps, rounded."""
        return round((z - self.z_base / Z_BASE_STEPS) * Z_STEPS)

    def lower_base(self):
        """Moves the height base down to the lowest stored height when one lies below it, keeping every vertex's world
        height: the format stores heights from 0 up. The base is first taken from the faces' corners, but a vertex can
        sit lower, rounded down from its face's plane at a lattice point beyond them (round_seams_apart)."""
        low = min((z for _x, _y, z in self.verts), default=0)
        if low < 0:
            self.z_base += low * Z_BASE_STEPS // Z_STEPS
            self.verts[:] = [(x, y, z - low) for x, y, z in self.verts]
            self.index = {key: v for v, key in enumerate(self.verts)}

    def vertex(self, cell, z):
        """The vertex at a lattice cell and world height z."""
        key = (*cell, self.height(z))
        if key not in self.index:
            self.index[key] = len(self.verts)
            self.verts.append(key)
        return self.index[key]


def stored_class(c, verts, tri):
    """A steep face's triangle whose stored corners round to one height is level ground as stored (4.2)."""
    return GROUND if c == STEEP and len({verts[v][2] for v in tri}) == 1 else c


def class_again(verts, tris, cls, poly, floor_of, moved):
    """Classes again, on its stored corners, each triangle with a vertex in moved (round_seams_apart): a level steep
    triangle a rounding tilts is steep again, a tilted one it levels is ground. floor_of maps a face to its class."""
    for t, tri in enumerate(tris):
        if moved.intersection(tri):
            cls[t] = stored_class(floor_of[poly[t]], verts, tri)


def pixel_span(p, q, h):
    """(entry, exit) parameters of segment p-q through lattice cell h, or None. The cell holds the points that round
    to h, as a corner's own cell does (Lattice.cell): a segment along the side between two cells, or touching a
    cell at one point, is in the cell that side or point rounds to only. Both sides of an edge draw it in the same
    order of its ends, so they decide every such tie alike."""
    if (q[0], q[1]) < (p[0], p[1]):
        span = pixel_span(q, p, h)
        return None if span is None else (1 - span[1], 1 - span[0])
    t0, t1 = 0.0, 1.0
    for k in (0, 1):
        d = q[k] - p[k]
        if d == 0:
            if round(p[k]) != h[k]:
                return None
            continue
        a, b = (h[k] - 0.5 - p[k]) / d, (h[k] + 0.5 - p[k]) / d
        if a > b:
            a, b = b, a
        t0, t1 = max(t0, a), min(t1, b)
        if t0 > t1:
            return None
    if t0 == t1 and any(round(p[k] + t0 * (q[k] - p[k])) != h[k] for k in (0, 1)):
        return None
    return t0, t1


def simple_rings(ring):
    """A closed ring of vertices cut at every repeated vertex into rings that visit each vertex once."""
    out, stack, at = [], [], {}
    for v in ring:
        if v in at:
            k = at[v]
            out.append(stack[k:])
            for u in stack[k + 1 :]:
                del at[u]
            del stack[k + 1 :]
        else:
            at[v] = len(stack)
            stack.append(v)
    return [r for r in [*out, stack] if len(r) >= 3]


def cells_near(p, q):
    """Every lattice cell within one cell of segment p-q (steps): a superset of the cells it crosses, one column at a
    time."""
    if q[0] < p[0]:
        p, q = q, p
    dx, dy = q[0] - p[0], q[1] - p[1]
    for cx in range(math.floor(p[0] - 0.5), math.ceil(q[0] + 0.5) + 1):
        lo, hi = max(p[0], cx - 1), min(q[0], cx + 1)
        if lo > hi:
            continue
        ys = (p[1], q[1]) if dx == 0 else (p[1] + (lo - p[0]) / dx * dy, p[1] + (hi - p[0]) / dx * dy)
        for cy in range(math.floor(min(ys)) - 1, math.ceil(max(ys)) + 2):
            yield cx, cy


def weld(kept, lattice, stats):
    """Triangles of the kept floor pieces on the lattice, conforming: every edge is drawn through the same lattice
    points on all of its sides.

    A floor face is cut into convex pieces, and faces are cut by their own holes, so two faces along one line put
    their corners in different places, and rounding each piece alone leaves T-junctions and thin wedges. This is snap
    rounding onto the format's lattice: a lattice cell holding a piece corner of any kept face is a hot cell, and every
    piece edge is drawn through the centre of each hot cell its exact segment crosses, in order (pixel_span). Two
    edges that run along one line cross the same hot cells along their common stretch, whose ends are corners and so
    hot, so both are drawn through the same lattice points there.
    A face's vertex in a hot cell is at that cell's xy and at the height of the face's own plane over the cell's
    anchor, its least corner (x, y). The anchor is within the cell, so a vertex is off its face's plane by at most
    the height rounding plus the plane's gradient times the cell's half-diagonal; faces at different heights in one
    cell keep different vertices. Two faces along one raw edge evaluate their planes at the same anchor and so
    share a vertex wherever their heights there round alike; elsewhere their edges meet by an exact join
    (find_joins). The cell is the lattice's own rounding cell (half a step either way), so no edge moves further than
    rounding already moves a corner, and a sliver narrower than a cell closes up.
    A cell is hot only at the heights a seam can join there: a corner's height, and every height within STEP_UP of
    one that an edge crossing the cell is drawn at, grown until no crossing adds one. An edge passing a cell hot only
    for floors more than STEP_UP above or below it can share no vertex and form no seam there, so it is drawn
    straight past: a vertex there would only be a kink, one lattice step off the exact edge, that simplify cannot
    take out without moving the outline."""
    anchor = {}
    for _f, _c, pieces, _plane in kept:
        for piece in pieces:
            for x, y in piece:
                h = lattice.cell(x, y)
                anchor[h] = min(anchor.get(h, (x, y)), (x, y))

    def height(h, plane):
        gx, gy, k = plane
        return lattice.height(gx * anchor[h][0] + gy * anchor[h][1] + k)

    hot = defaultdict(set)
    for _f, _c, pieces, plane in kept:
        for piece in pieces:
            for x, y in piece:
                h = lattice.cell(x, y)
                hot[h].add(height(h, plane))
    reach = round(STEP_UP * Z_STEPS)

    def joinable(h, z):
        return any(abs(z - u) <= reach for u in hot.get(h, ()))

    grew = True
    while grew:
        grew = False
        for _f, _c, pieces, plane in kept:
            for piece in pieces:
                corners = [lattice.steps(x, y) for x, y in piece]
                for n, p in enumerate(corners):
                    q = corners[(n + 1) % len(corners)]
                    for h in set(cells_near(p, q)):
                        if h in anchor and (z := height(h, plane)) not in hot[h] and joinable(h, z):
                            if pixel_span(p, q, h) is not None:
                                hot[h].add(z)
                                grew = True
    tris, cls, poly = [], [], []
    for f, c, pieces, (gx, gy, k) in kept:
        for piece in pieces:
            corners = [lattice.steps(x, y) for x, y in piece]
            ring = []
            for n, p in enumerate(corners):
                q = corners[(n + 1) % len(corners)]
                crossed = sorted(
                    (span, h)
                    for h in set(cells_near(p, q))
                    if h in anchor and joinable(h, height(h, (gx, gy, k))) and (span := pixel_span(p, q, h)) is not None
                )
                for _span, h in crossed:
                    ring.append(lattice.vertex(h, gx * anchor[h][0] + gy * anchor[h][1] + k))
                    x, y = (lattice.origin[n] + (h[n] - XY_BIAS) / XY_STEPS for n in (0, 1))
                    lattice.exact[ring[-1], f] = gx * x + gy * y + k
            ring = [v for n, v in enumerate(ring) if v != ring[n - 1]]
            for loop in simple_rings(ring):
                if area2([lattice.verts[v] for v in loop]) <= 0:
                    stats["collapsed"] += 1
                    continue
                fill = mesh_in.ear_clip(lattice.verts, loop)
                if fill is None:
                    stats["unfilled"] += 1
                    continue
                tris += fill
                cls += [stored_class(c, lattice.verts, t) for t in fill]
                poly += [f] * len(fill)
    return tris, cls, poly


def build_surface(faces, own, rc):
    """The tile's walkable triangles on the lattice, simplified: (z_base, verts, tris, cls, poly, stats)."""
    floor_of = {f: c for f in own if (c := floor_class(faces.tris[f], faces.source[f], faces.liquid[f])) is not None}
    stats = defaultdict(int)
    stats["faces"], stats["floors"] = len(own), len(floor_of)
    kept = [(f, c, *floor_pieces(faces, f, c)) for f, c in floor_of.items()]
    zs = [gx * x + gy * y + k for _f, _c, pieces, (gx, gy, k) in kept for piece in pieces for x, y in piece]
    z_base = math.floor(min(zs) * Z_BASE_STEPS) if zs else 0
    lattice = Lattice(rc, z_base)
    tris, cls, poly = weld(kept, lattice, stats)
    stats["welded_tris"] = len(tris)
    moved = round_seams_apart(lattice, tris, poly)
    stats["rounded_apart"] = len(moved)
    lattice.lower_base()
    z_base = lattice.z_base
    class_again(lattice.verts, tris, cls, poly, floor_of, moved)
    bound = [SIMPLIFY_BOUND.get(c, 0) for c in cls]
    # gate and join vertices keep their place on the outline: gates line up across tile sides, joins across pieces,
    # and a vertex rounded apart keeps a seam apart. A join's two ends at one point are twins, which simplify removes
    # together
    adj, _walls = mesh_in.adjacency(tris)
    frozen = {
        tri[(e + k) % 3]
        for t, tri in enumerate(tris)
        for e in range(3)
        if adj[t][e] == mesh_in.OPEN and mesh_in.on_line(lattice.verts, tri, e) is not None
        for k in (0, 1)
    }
    gate, twins = set(frozen), []
    for j in find_joins(lattice.verts, tris, adj):
        (t, e), (u, f) = j.a, j.b
        a, b, c, d = tris[t][e], tris[t][(e + 1) % 3], tris[u][f], tris[u][(f + 1) % 3]
        for p, q in ((a, d), (b, c)):
            if p != q and lattice.verts[p][:2] == lattice.verts[q][:2] and p not in gate and q not in gate:
                twins.append((p, q))
        frozen |= {a, b, c, d}
    frozen |= moved

    def classify(points, p):
        yards = [(x / XY_STEPS, y / XY_STEPS, z / Z_STEPS) for x, y, z in points]
        return floor_class(yards, faces.source[p], faces.liquid[p])

    verts, tris, cls, poly, simplified = mesh_in.simplify(
        lattice.verts, tris, cls, poly, bound, frozen, classify, twins
    )
    stats["simplified_away"] = simplified["removed"]
    stats["outline_simplified_away"] = simplified["outline_removed"]
    stats["joins_simplified_away"] = simplified["paired"]
    stats["simplify_error_yd"] = float(simplified["max_error"]) / Z_STEPS
    return z_base, verts, tris, cls, poly, dict(stats)


JOIN_CELL = 16  # steps, the side of a cell when pairing open edges: any size gives the same joins


def seam(a, b, c, d):
    """The shared stretch of open edges a->b and c->d as its two ends in the order a->b runs, or None. A seam's edges
    lie on one lattice line (exactly: weld draws every edge along a line through the same lattice points), run
    opposite ways, overlap for a positive length, and differ in height by at most STEP_UP at both ends of the
    overlap. The ends are lattice points, ends of the two edges; heights compare exactly."""
    ux, uy = b[0] - a[0], b[1] - a[1]
    if any(ux * (p[1] - a[1]) - uy * (p[0] - a[0]) for p in (c, d)):
        return None
    m = 0 if abs(ux) >= abs(uy) else 1  # the axis the line runs further along
    if (b[m] - a[m]) * (d[m] - c[m]) >= 0:
        return None
    lo, hi = max(min(a[m], b[m]), min(c[m], d[m])), min(max(a[m], b[m]), max(c[m], d[m]))
    if lo >= hi:
        return None
    ends = [next(p[:2] for p in (a, b, c, d) if p[m] == s) for s in (lo, hi)]
    for s in ends:
        # edge p->q's height at s is h / l, l its run along m; the two heights compare cross-multiplied
        (h1, l1), (h2, l2) = (
            (p[2] * (q[m] - p[m]) + (s[m] - p[m]) * (q[2] - p[2]), q[m] - p[m]) for p, q in ((a, b), (c, d))
        )
        if abs(h1 * l2 - h2 * l1) > STEP_UP * Z_STEPS * abs(l1 * l2):
            return None
    return tuple(ends) if b[m] > a[m] else tuple(reversed(ends))


def find_joins(verts, tris, adj):
    """Joins between open edges, off the tile's sides, that form a seam. Each pair is tried once, in the first cell
    the two share, so a mesh with many open edges needs no record of the pairs already tried."""
    open_edges = [
        (t, e)
        for t, tri in enumerate(tris)
        for e in range(3)
        if adj[t][e] == mesh_in.OPEN and mesh_in.on_line(verts, tri, e) is None
    ]
    cells, span = defaultdict(list), []
    for k, (t, e) in enumerate(open_edges):
        a, b = verts[tris[t][e]], verts[tris[t][(e + 1) % 3]]
        lo = (min(a[0], b[0]) // JOIN_CELL, min(a[1], b[1]) // JOIN_CELL)
        hi = (max(a[0], b[0]) // JOIN_CELL, max(a[1], b[1]) // JOIN_CELL)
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
                ends = seam(
                    verts[tris[t][e]], verts[tris[t][(e + 1) % 3]], verts[tris[u][f]], verts[tris[u][(f + 1) % 3]]
                )
                if ends is not None:
                    joins.append(mesh_in.Join((t, e), (u, f), ends))
    return joins


def round_seams_apart(lattice, tris, poly):
    """Rounds apart every seam whose stored heights pass the step up but whose faces' heights at an end do not, each
    face's plane at the end's lattice point (Lattice.exact): the higher edge's vertices there round up and the lower
    edge's down, so the stored step at that end exceeds the step up as the faces' does and no reader of the stored
    heights (seam) finds it. Repeats until a pass changes no height; the vertices moved."""
    verts, exact = lattice.verts, lattice.exact
    zb = lattice.z_base / Z_BASE_STEPS
    moved, changed = set(), True
    while changed:
        changed = False
        adj, _walls = mesh_in.adjacency(tris)
        for j in find_joins(verts, tris, adj):
            (t, e), (u, f) = j.a, j.b
            a, b, c, d = tris[t][e], tris[t][(e + 1) % 3], tris[u][f], tris[u][(f + 1) % 3]
            m = 0 if abs(verts[b][0] - verts[a][0]) >= abs(verts[b][1] - verts[a][1]) else 1
            for s in (end[m] for end in j.ends):

                def height(p, q, face, s=s, m=m):
                    """Edge p->q's height at s on face, and the vertices it comes from."""
                    zp, zq = exact[p, face], exact[q, face]
                    if verts[p][m] == s:
                        return zp, (p,)
                    if verts[q][m] == s:
                        return zq, (q,)
                    return zp + (s - verts[p][m]) * (zq - zp) / (verts[q][m] - verts[p][m]), (p, q)

                (h1, one), (h2, two) = height(a, b, poly[t]), height(c, d, poly[u])
                if abs(h1 - h2) <= STEP_UP:
                    continue
                for vs, face, up in ((one, poly[t], h1 > h2), (two, poly[u], h2 > h1)):
                    for v in vs:
                        x, y, z = verts[v]
                        r = (exact[v, face] - zb) * Z_STEPS
                        r = max(z, math.ceil(r)) if up else min(z, math.floor(r))
                        if r != z:
                            verts[v] = (x, y, r)
                            moved.add(v)
                            changed = True
    return moved


def build_tile(raw_dir, map_id, rc):
    """One tile of raw triangles as a mesh_in.TileMesh: no falls, since the raw faces carry no drop connections."""
    faces, own = load_faces(raw_dir, map_id, rc)
    z_base, verts, tris, cls, poly, stats = build_surface(faces, own, rc)
    adj, walls = mesh_in.adjacency(tris)
    joins = find_joins(verts, tris, adj)
    piece = mesh_in.pieces_of(tris, adj, joins)
    gates = mesh_in.build_gates(verts, tris, adj, cls, piece)
    stats.update(
        verts=len(verts),
        tris=len(tris),
        open_edges=sum(1 for row in adj for u in row if u == mesh_in.OPEN),
        walls=walls,
        joins=len(joins),
        gates=len(gates),
        pieces=len(set(piece)),
    )
    origin = mesh_in.tile_origin(rc)
    return TileMesh(rc, origin, z_base, verts, tris, cls, poly, piece, adj, joins, gates, [], stats)


def main():
    raw_dir, map_id, row, col = sys.argv[1], *(int(v) for v in sys.argv[2:5])
    mesh = build_tile(raw_dir, map_id, (row, col))
    for key, value in mesh.stats.items():
        print(f"{key:16} {value}")


if __name__ == "__main__":
    main()
