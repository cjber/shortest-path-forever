"""Replay the Stockade, auction wall and Jasperlode connectors on the original extracted geometry.

Run with NAV_MM and NAV_MAPS set: python3 tests/ordinary_geometry.py
NAV_MM holds the #1727 map 0 mmtiles, NAV_MAPS the corresponding maps directory beside vmaps.
"""

import math
import os
import struct
import sys
from fractions import Fraction
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from baker import gen_nav  # noqa: E402
from baker.geometry import point_in_convex  # noqa: E402
from baker.overhead import model_triangles  # noqa: E402
from baker.terrain import RESOLUTION, TILE, Terrain  # noqa: E402
from baker.tiles import PLAYER_STEP  # noqa: E402

RADIUS = Fraction(8, 15)  # Two horizontal voxels in TileBuilder.
HEIGHT = Fraction(3, 2)  # Three 0.5 yd vertical voxels.
STREET = (-8811.232, 801.8599999999999)
APPROACH = (-8807.960199004976, 799.9999999999999)
DIAGONAL = (-8807.960199004976, 807.9601990049752)
EXIT = (-8800.0, 815.9203980099502)
WALL = (-8813.6638, 654.8252)
NORTH = (-8810.4214, 654.4776)
AUCTION_ANCHOR = (-8807.960199004976, 656.7164179104478)


def cross(a, b, p):
    return (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0])


def hull(points):
    points = sorted(set(points))

    def half(order):
        stack = []
        for p in order:
            while len(stack) >= 2 and cross(stack[-2], stack[-1], p) <= 0:
                stack.pop()
            stack.append(p)
        return stack[:-1]

    return half(points) + half(reversed(points))


def edges(poly):
    return zip(poly, poly[1:] + poly[:1], strict=True)


def clip(poly, a, b):
    """Half-plane clip retaining height, including vertical faces and contact at one point."""
    out = []
    for p, q in edges(poly):
        s, t = cross(a, b, p), cross(a, b, q)
        if s * t < 0:
            f = s / (s - t)
            out.append(tuple(x + (y - x) * f for x, y in zip(p, q, strict=True)))
        if t >= 0:
            out.append(q)
    return out


def subtract(poly, cover):
    """Disjoint interiors left when a convex support face is removed from the required footprint."""
    for a, b in edges(cover):
        outside = hull(clip(poly, b, a))
        if len(outside) >= 3:
            yield outside
        poly = hull(clip(poly, a, b))
        if len(poly) < 3:
            break


def footprint(a, b, start_slack=0):
    return hull(
        (Fraction(x) + dx * radius, Fraction(y) + dy * radius)
        for (x, y), radius in ((a, RADIUS + start_slack), (b, RADIUS))
        for dx in (-1, 1)
        for dy in (-1, 1)
    )


def source(maps, rc, box, zmin, zmax):
    """Load only faces meeting this box. Bound all ADT triangles with their corner and centre heights."""
    x0, x1, y0, y1 = box
    row, col = rc
    terrain = Terrain(maps, 0).tile(row, col)
    assert terrain and (maps.parent / "vmaps" / "0000" / f"0000_{row:02}_{col:02}.vmtile").is_file()

    def cells(lo, hi, tile):
        return range(
            math.floor((32 - tile - hi / TILE) * RESOLUTION), math.floor((32 - tile - lo / TILE) * RESOLUTION) + 1
        )

    for i in cells(x0, x1, row):
        for j in cells(y0, y1, col):
            assert 0 <= i < RESOLUTION and 0 <= j < RESOLUTION
            if terrain.is_hole(i, j):
                continue
            heights = (
                [terrain.grid_height]
                if terrain.v9 is None
                else [
                    terrain.v8[i * 128 + j],
                    *(terrain.v9[(i + di) * 129 + j + dj] for di in (0, 1) for dj in (0, 1)),
                ]
            )
            assert max(heights) < zmin or min(heights) > zmax
    faces = []
    for tri in model_triangles(maps.parent / "vmaps", 0, row, col):
        if all(
            min(p[k] for p in tri) <= hi and max(p[k] for p in tri) >= lo
            for k, (lo, hi) in enumerate(((x0, x1), (y0, y1), (zmin, zmax)))
        ):
            faces.append(tri)
    assert faces
    return faces


def bounds(faces, region, level, zmin, zmax):
    """Find an empty horizontal slab over the WHOLE convex region and the ordinary support beneath it."""
    bottom, roof = zmin, zmax
    supports = []
    for tri in faces:
        shape = [tuple(map(Fraction, p)) for p in tri]
        for a, b in edges(region):
            shape = clip(shape, a, b)
            if not shape:
                break
        if not shape:
            continue
        lo, hi = min(p[2] for p in shape), max(p[2] for p in shape)
        if lo <= level <= hi:
            return None
        if lo > level:
            roof = min(roof, lo)
            continue
        bottom = max(bottom, hi)
        (ax, ay, az), (bx, by, bz), (cx, cy, cz) = tri
        nx = (by - ay) * (cz - az) - (bz - az) * (cy - ay)
        ny = (bz - az) * (cx - ax) - (bx - ax) * (cz - az)
        if math.atan2(math.hypot(nx, ny), cross(*tri)) <= math.radians(50):
            cover = hull(p[:2] for p in shape)
            if len(cover) >= 3:
                supports.append((lo, cover))
    remaining = [region]
    for lo, cover in supports:
        if lo >= bottom - Fraction(PLAYER_STEP):
            remaining = [piece for p in remaining for piece in subtract(p, cover)]
    return bottom, roof, remaining


def through_portals(start, end, corridor, polys, portals):
    """The line crosses these directed gates in order. Convexity covers each intervening leg."""
    a, b = tuple(map(Fraction, start)), tuple(map(Fraction, end))
    assert point_in_convex(*a, polys[corridor[0]])
    assert point_in_convex(*b, polys[corridor[-1]])
    previous = 0
    for i, j in zip(corridor, corridor[1:], strict=False):
        p, q = (tuple(map(Fraction, xy)) for xy in portals[i, j])
        s, t = cross(p, q, a), cross(p, q, b)
        assert s != t and cross(a, b, p) * cross(a, b, q) <= 0
        at = s / (s - t)
        assert previous <= at <= 1
        previous = at


def street_fan(ordinary, portals):
    # Cut the entire start square on native polygon boundaries. As seen from the fixed anchor,
    # each portal spans an angular interval. If the extreme rays cross it, so do all rays
    # between them. The directed corridor's successive gates have disjoint interiors.
    start = hull(
        (Fraction(STREET[0]) + dx, Fraction(STREET[1]) + dy)
        for dx in (Fraction(-1, 4), Fraction(1, 4))
        for dy in (Fraction(-1, 4), Fraction(1, 4))
    )
    corridor = [6812, 6814, 7484, 7485]
    remaining = [start]
    for index, poly_id in enumerate(corridor):
        outline = hull(tuple(map(Fraction, p)) for p in ordinary[poly_id])
        piece = start
        for a, b in edges(outline):
            piece = clip(piece, a, b)
        for point in piece:
            through_portals(point, APPROACH, corridor[index:], ordinary, portals)
        remaining = [part for p in remaining for part in subtract(p, outline)]
    assert not remaining


def chord_hits(faces, a, b):
    """Intersect the open 3D chord with interiors of model triangles (one hit suffices)."""
    # Use the dominant horizontal axis, including a north/south or east/west chord.
    axis = int(abs(b[1] - a[1]) > abs(b[0] - a[0]))

    def along(v):
        return (v[axis] - a[axis]) / (b[axis] - a[axis])

    for tri in faces:
        cuts = []
        for p, q in edges(tri):
            s, t = cross(a, b, p), cross(a, b, q)
            if s * t < 0:
                cuts.append(tuple(x + (y - x) * s / (s - t) for x, y in zip(p, q, strict=True)))
        if len(cuts) != 2:
            continue
        p, q = cuts
        s, t = (v[2] - a[2] - (b[2] - a[2]) * along(v) for v in cuts)
        if s * t < 0:
            hit = tuple(x + (y - x) * s / (s - t) for x, y in zip(p, q, strict=True))
            if 0 < along(hit) < 1:
                yield hit


def standing_contact(faces, point):
    """Distance to a collision face at one yard above the original standing floor."""
    floors = []
    for tri in faces:
        det = cross(*tri)
        if det > 0 and point_in_convex(*point, [p[:2] for p in tri]):
            floors.append(
                sum(p[2] * cross(a, b, point) for p, (a, b) in zip(tri, edges(tri[1:] + tri[:1]), strict=True)) / det
            )
    floor = min(floors, key=lambda z: abs(z - 97))
    level = floor + 1
    distances = []
    for tri in faces:
        cuts = []
        for p, q in edges(tri):
            if p[2] == level:
                cuts.append(p[:2])
            if (p[2] - level) * (q[2] - level) < 0:
                f = (level - p[2]) / (q[2] - p[2])
                cuts.append(tuple(p[k] + f * (q[k] - p[k]) for k in (0, 1)))
        for a, b in edges(cuts):
            dx, dy = b[0] - a[0], b[1] - a[1]
            n = dx * dx + dy * dy
            t = min(1, max(0, ((point[0] - a[0]) * dx + (point[1] - a[1]) * dy) / n)) if n else 0
            distances.append(math.hypot(point[0] - a[0] - t * dx, point[1] - a[1] - t * dy))
    return floor, min(distances)


def main():
    maps = Path(os.environ["NAV_MAPS"])
    gen_nav.MM = os.environ["NAV_MM"]
    gen_nav.configure(0, rows=(47, 49), cols=(30, 32))
    polys, links, _, _ = gen_nav.read_tile((48, 30))
    ordinary = {i: [p[:2] for p in pts] for i, pts, water, steep in polys if not water and not steep}
    portals = {(i, j): (a, b) for i, j, a, b in links if i in ordinary and j in ordinary}
    corridor = [7492, 7519, 7523, 7524, 7522, 7521]
    gates = [portals[i, j] for i, j in zip(corridor, corridor[1:], strict=False)]
    bends = (gates[2][0], gates[3][0])
    assert bends == ((-8806.666015625, 812.2666015625), (-8804.265625, 814.13323974609375))
    payload = struct.pack("<4f", *bends[0], *bends[1])
    x, y, u, v = struct.unpack("<4f", payload)
    assert ((x, y), (u, v)) == bends
    street_fan(ordinary, portals)
    through_portals(DIAGONAL, (x, y), corridor[:4], ordinary, portals)
    through_portals((x, y), (u, v), corridor[3:5], ordinary, portals)
    through_portals((u, v), EXIT, corridor[4:], ordinary, portals)
    # The two native tangent lines meet inside the cell with the start's X and the target's Y.
    # Test the decoded bend itself: it crosses the same portals inside ordinary polygon 7524.
    gx = math.floor((DIAGONAL[0] - gen_nav.X0) / gen_nav.CS)
    gy = math.floor((EXIT[1] - gen_nav.Y0) / gen_nav.CS)
    sx, sy = divmod(2826, 64)  # The two 6-bit offset symbols, 44 and 10.
    bend = (gen_nav.X0 + (gx + (sx + 0.5) / 64) * gen_nav.CS, gen_nav.Y0 + (gy + (sy + 0.5) / 64) * gen_nav.CS)
    through_portals(DIAGONAL, bend, corridor[:4], ordinary, portals)
    through_portals(bend, EXIT, corridor[3:], ordinary, portals)
    city = source(maps, (48, 30), (-8814, -8798, 798, 818), 90, 112)
    for a, b, slack in (
        (STREET, APPROACH, Fraction(1, 4)),
        (DIAGONAL, (x, y), 0),
        ((x, y), (u, v), 0),
        ((u, v), EXIT, 0),
        (DIAGONAL, bend, 0),
        (bend, EXIT, 0),
    ):
        result = bounds(city, footprint(a, b, slack), 101, 90, 112)
        assert result, (a, b)
        floor, ceiling, uncovered = result
        assert not uncovered and ceiling - floor >= HEIGHT, (a, b, uncovered)
        print("supported footprint", a, b, "headroom >=", round(float(ceiling - floor), 6))
    # The upstream approach runs over a bevel. Its native taut bend fails the same
    # ordinary-support rule that the diagonal passes, even though it has headroom.
    approach_gate = portals[7484, 6814]
    first_bend = max(approach_gate, key=lambda p: p[1])
    result = bounds(city, footprint(APPROACH, first_bend), 101.5, 90, 112)
    assert result
    floor, ceiling, uncovered = result
    assert ceiling - floor >= HEIGHT and uncovered
    missing_area = (
        sum(cross(piece[0], p, q) for piece in uncovered for p, q in zip(piece[1:], piece[2:], strict=False)) / 2
    )
    print("approach ordinary support shortfall (square yd)", round(float(missing_area), 6))
    for a, b, end_level in ((APPROACH, DIAGONAL, 101.5), (DIAGONAL, EXIT, 99.5)):
        assert next(chord_hits(city, (*a, 101.5), (*b, end_level)), None)
        assert bounds(city, footprint(a, b), 101, 90, 112) is None

    auction = source(maps, (48, 30), (-8821, -8805, 652, 662), 89, 112)
    for start, target in ((WALL, (-8818.84328358209, 660.1368159203979)), (NORTH, AUCTION_ANCHOR)):
        assert next(chord_hits(auction, (*start, 98.5), (*target, 98.5)), None)
    for p in (WALL, NORTH, AUCTION_ANCHOR):
        floor, distance = standing_contact(auction, p)
        assert distance < RADIUS
        print("standing contact", p, "floor", round(floor, 6), "distance", round(distance, 6))

    # The known Jasperlode hit lies on the interior of this chord, independent of footprint width.
    a, b = (-9086.567164, -561.194030, 62), (-9078.606965, -553.233831, 60)
    mine = source(maps, (49, 33), (-9088, -9077, -563, -551), 55, 70)
    hits = chord_hits(mine, (*a[:2], a[2] + 1.5), (*b[:2], b[2] + 1.5))
    hit = next((p for p in hits if math.dist(p, (-9079.794, -554.420, 61.798)) < 0.002), None)
    assert hit, "missing Jasperlode positive control"
    print("Jasperlode", hit)


if __name__ == "__main__":
    main()
