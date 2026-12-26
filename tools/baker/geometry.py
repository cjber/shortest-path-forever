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
    if sign == 0:  # in line with an outline of no width: inside only between its ends
        return all(min(q[a] for q in pts) - 1e-9 <= v <= max(q[a] for q in pts) + 1e-9 for a, v in ((0, px), (1, py)))
    return True


def clip_segment(a, b, box):
    """The part of segment a-b inside (x0, x1, y0, y1), or None (Liang-Barsky clip)."""
    x0, x1, y0, y1 = box
    t0, t1 = 0.0, 1.0
    dx, dy = b[0] - a[0], b[1] - a[1]
    for p, q in ((-dx, a[0] - x0), (dx, x1 - a[0]), (-dy, a[1] - y0), (dy, y1 - a[1])):
        if p == 0:
            if q < 0:
                return None
            continue
        r = q / p
        if p < 0:
            t0 = max(t0, r)
        else:
            t1 = min(t1, r)
        if t0 > t1:
            return None
    return ((a[0] + t0 * dx, a[1] + t0 * dy), (a[0] + t1 * dx, a[1] + t1 * dy))


def meets_gates(a, b, gates, slack=0.01):
    """Whether the straight way from a to b meets every segment in gates in their order. A mesh rounds the two sides of
    a shared edge apart, hence the slack in yards."""
    reached = 0.0
    for p, q in gates:
        length = math.dist(p, q)
        ux, uy = ((q[0] - p[0]) / length, (q[1] - p[1]) / length) if length else (1.0, 0.0)
        last = 1.0
        # Along the gate and across it: the part of the way within slack of the gate, no earlier than the last one met.
        for x, y, far in ((ux, uy, length), (-uy, ux, 0.0)):
            at = (a[0] - p[0]) * x + (a[1] - p[1]) * y
            step = (b[0] - a[0]) * x + (b[1] - a[1]) * y
            if abs(step) < 1e-12:
                if not -slack <= at <= far + slack:
                    return False
                continue
            t0, t1 = sorted(((-slack - at) / step, (far + slack - at) / step))
            reached, last = max(reached, t0), min(last, t1)
        if reached > last:
            return False
    return True


def lerp(p, q, t):
    return p if t == 0 else q if t == 1 else (p[0] + t * (q[0] - p[0]), p[1] + t * (q[1] - p[1]))


def height_interval(p, q, lo, hi, face, threshold, above):
    """The representable parameters in a monotone portal height half-space. Keep the
    last feasible endpoint even when its exact intersection rounds onto the other side."""

    def fits(t):
        z = height(face, *lerp(p, q, t))
        return z + 0.01 >= threshold if above else z <= threshold

    a, b = fits(lo), fits(hi)
    if a and b:
        return lo, hi
    if not a and not b:
        return None
    good, bad = (lo, hi) if a else (hi, lo)
    cx, cy, cz, gx, gy = face["plane"]
    rise = (q[0] - p[0]) * gx + (q[1] - p[1]) * gy
    boundary = threshold - 0.01 if above else threshold
    # On a level portal independently rounded XY can put its ends on opposite sides.
    # In that case the two represented endpoints still bracket the feasibility change.
    cut = max(lo, min(hi, (boundary - cz - (p[0] - cx) * gx - (p[1] - cy) * gy) / rise)) if rise else bad
    if fits(cut):
        return (lo, cut) if a else (cut, hi)
    bad = cut
    # The exact threshold can lie between adjacent world-coordinate floats.
    for i in (0, 1):
        delta = q[i] - p[i]
        if delta:
            x = lerp(p, q, cut)[i]
            nearer = (math.nextafter(x, lerp(p, q, good)[i]) - p[i]) / delta
            if min(cut, good) < nearer < max(cut, good) and fits(nearer):
                return (lo, nearer) if a else (nearer, hi)
    while True:
        mid = (good + bad) / 2
        if mid == good or mid == bad:
            break
        if fits(mid):
            good = mid
        else:
            bad = mid
    return (lo, good) if a else (good, hi)


def downhill_portal(poly, ends, ceiling):
    """The representable portion a walker can exit below its steep-face arrival height."""
    p, q = ends
    interval = height_interval(p, q, 0, 1, poly, ceiling + 0.01, False)
    return tuple(lerp(p, q, t) for t in interval) if interval is not None else None


def portal_at_level(polys, ends, z):
    """Whether both clamped polygon planes reach z at the same point on a clipped portal."""
    t0, t1 = 0.0, 1.0
    for poly in polys:
        # The same 0.01 yd used by the native downhill walk at a portal.
        low, high = z - 0.01, z + 0.01
        zmin, zmax = poly.get("zs", (-math.inf, math.inf))
        if zmin > high or zmax < low:
            return False
        # On a clamped plateau the underlying plane can extend beyond the band.
        low = -math.inf if zmin >= low else low
        high = math.inf if zmax <= high else high
        unbounded = {"plane": poly["plane"]}
        h0, h1 = (height(unbounded, *point) for point in ends)
        span = clip_segment((0, h0), (1, h1), (t0, t1, low, high))
        if span is None:
            return False
        t0, t1 = span[0][0], span[1][0]
    return True


def clip_convex(pts, box):
    """The part of convex outline pts inside the box (x0, x1, y0, y1), as an outline (Sutherland-Hodgman)."""
    x0, x1, y0, y1 = box
    out = list(pts)
    for inside, cut in (
        (lambda p: p[0] >= x0, lambda a, b: (x0, a[1] + (b[1] - a[1]) * (x0 - a[0]) / (b[0] - a[0]))),
        (lambda p: p[0] <= x1, lambda a, b: (x1, a[1] + (b[1] - a[1]) * (x1 - a[0]) / (b[0] - a[0]))),
        (lambda p: p[1] >= y0, lambda a, b: (a[0] + (b[0] - a[0]) * (y0 - a[1]) / (b[1] - a[1]), y0)),
        (lambda p: p[1] <= y1, lambda a, b: (a[0] + (b[0] - a[0]) * (y1 - a[1]) / (b[1] - a[1]), y1)),
    ):
        src, out = out, []
        for i, b in enumerate(src):
            a = src[i - 1]
            if inside(b):
                if not inside(a):
                    out.append(cut(a, b))
                out.append(b)
            elif inside(a):
                out.append(cut(a, b))
    return out


def centroid(pts):
    """The area centroid of a simple outline in the horizontal plane, or None when it has no area. The sums run
    relative to the first vertex: on world coordinates (thousands of yards) a thin piece's cross products cancel, and
    a clipped corner of a sliver put its centroid 16 yards outside the outline."""
    if not pts:
        return None
    ox, oy = pts[0]
    a = cx = cy = 0.0
    for i, (x2, y2) in enumerate(pts):
        x1, y1 = pts[i - 1]
        x1, y1, x2, y2 = x1 - ox, y1 - oy, x2 - ox, y2 - oy
        w = x1 * y2 - x2 * y1
        a += w
        cx += (x1 + x2) * w
        cy += (y1 + y2) * w
    if abs(a) < 1e-12:
        return None
    return (ox + cx / (3 * a), oy + cy / (3 * a))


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
