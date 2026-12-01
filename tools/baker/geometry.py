"""Convex Detour polygons in world coordinates (X north, Y west, Z up): containment, planes and distances."""

import math


def plane(pts, c):
    """(cx, cy, cz, gx, gy): height at (x, y) is cz + gx (x - cx) + gy (y - cy), from the Newell normal."""
    nx = ny = nz = 0.0
    for i in range(len(pts)):
        (x1, y1, z1), (x2, y2, z2) = pts[i], pts[(i + 1) % len(pts)]
        nx += (y1 - y2) * (z1 + z2)
        ny += (z1 - z2) * (x1 + x2)
        nz += (x1 - x2) * (y1 + y2)
    if abs(nz) < 1e-9:
        return (*c, 0.0, 0.0)
    return (*c, -nx / nz, -ny / nz)


def height(p, x, y):
    """The poly's height at (x, y) on its plane, kept within its vertices' heights when it has them ("zs"). Every point
    of a convex flat poly lies within that range, and a near-vertical sliver's plane rises tens of thousands of yards
    per yard, so a rounding error in the point moved its height by thousands of yards."""
    cx, cy, cz, gx, gy = p["plane"]
    z = cz + gx * (x - cx) + gy * (y - cy)
    zs = p.get("zs")
    return min(max(z, zs[0]), zs[1]) if zs else z


def point_in_convex(px, py, pts):
    sign = 0
    n = len(pts)
    for i in range(n):
        (x1, y1), (x2, y2) = pts[i], pts[(i + 1) % n]
        c = (x2 - x1) * (py - y1) - (y2 - y1) * (px - x1)
        if abs(c) < 1e-9:
            continue
        s = 1 if c > 0 else -1
        if sign == 0:
            sign = s
        elif s != sign:
            return False
    return True


def nearest_point2(px, py, pts):
    """The point of a convex polygon nearest a point in the horizontal plane: the point itself inside its outline,
    else the nearest point of its edges."""
    if point_in_convex(px, py, pts):
        return px, py
    best, near = math.inf, None
    for i in range(len(pts)):
        (ax, ay), (bx, by) = pts[i], pts[(i + 1) % len(pts)]
        dx, dy = bx - ax, by - ay
        length = dx * dx + dy * dy
        t = 0.0 if length == 0 else max(0.0, min(1.0, ((px - ax) * dx + (py - ay) * dy) / length))
        q = (ax + t * dx, ay + t * dy)
        d = math.hypot(px - q[0], py - q[1])
        if d < best:
            best, near = d, q
    return near


def poly_distance2(px, py, pts):
    """Distance from a point to a convex polygon in the horizontal plane: zero inside its outline, else to its
    nearest edge."""
    qx, qy = nearest_point2(px, py, pts)
    return math.hypot(px - qx, py - qy)


def poly_distance(point, pts):
    """Distance from a point to a convex polygon in 3D: to its plane inside its outline, else to its nearest edge."""
    x, y, z = point
    if point_in_convex(x, y, [p[:2] for p in pts]):
        c = tuple(sum(p[a] for p in pts) / len(pts) for a in range(3))
        return abs(z - height({"plane": plane(pts, c)}, x, y))
    best = math.inf
    for i in range(len(pts)):
        a, b = pts[i], pts[(i + 1) % len(pts)]
        d = [b[k] - a[k] for k in range(3)]
        length = sum(v * v for v in d)
        t = 0.0 if length == 0 else max(0.0, min(1.0, sum((point[k] - a[k]) * d[k] for k in range(3)) / length))
        best = min(best, math.dist(point, [a[k] + t * d[k] for k in range(3)]))
    return best
