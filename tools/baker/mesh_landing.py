"""Where a step or fall within its tile lands, from its ledge edge and landing triangle alone (docs/nav-format.md 4.4).

The falls stage's contact rule: the contact is the point of the landing triangle, cut to its part past the ledge
edge's line, nearest the edge's midpoint in plan; the landing is the triangle's lattice point nearest the contact. The
runtime (Routing/MeshGraph.lua landingPoint) runs it in doubles with the operations of `contact` below, in the same
order. S3 marks a record's landing derived only where this module's result is the stored landing and holds a margin no
rounding difference can cross (`derived`), so a runtime whose doubles differ in the last bits still reads every landing
exactly; any other landing is stored.
"""

import math

# The contact's coordinates are below 2^14 steps and come from a few correctly rounded operations, so two runtimes
# that order them alike agree exactly, and one that does not (a fused multiply-add) differs in the contact's squared
# distance from the midpoint by under 1e-9 steps^2 while that distance is under REACH steps. A convex polygon's point
# whose squared distance from a point is within e of the least lies within sqrt(e) of the nearest point, so the two
# contacts differ by under 4e-5 steps: a lattice point nearer the contact than every other by GAP steps is nearest for
# both.
REACH = 1024
GAP = 1e-3


def contact(a, b, corners):
    """The point of the triangle `corners` (plan lattice points, counter-clockwise) past the line a -> b, nearest the
    midpoint of a and b in plan, in doubles; None when no corner lies past the line."""
    ax, ay, bx, by = a[0], a[1], b[0], b[1]
    mx, my = (ax + bx) / 2, (ay + by) / 2
    out = [(by - ay) * (x - ax) - (bx - ax) * (y - ay) for x, y in corners]
    if max(out) <= 0:
        return None
    poly = []
    for k in range(3):
        j = (k + 1) % 3
        (px, py), (qx, qy) = corners[k], corners[j]
        if out[k] >= 0:
            poly.append((px, py))
        if out[k] > 0 > out[j] or out[k] < 0 < out[j]:
            f = out[k] / (out[k] - out[j])
            poly.append((px + f * (qx - px), py + f * (qy - py)))
    n = len(poly)
    best = None
    inside = True
    for i in range(n):
        ux, uy = poly[i]
        vx, vy = poly[(i + 1) % n]
        ex, ey = vx - ux, vy - uy
        if ex * (my - uy) - ey * (mx - ux) < 0:
            inside = False
        l2 = ex * ex + ey * ey
        k = ((mx - ux) * ex + (my - uy) * ey) / l2 if l2 > 0 else 0.0
        k = min(max(k, 0.0), 1.0)
        qx, qy = ux + k * ex, uy + k * ey
        d = (qx - mx) * (qx - mx) + (qy - my) * (qy - my)
        if best is None or d < best[0]:
            best = (d, qx, qy)
    return (mx, my, 0.0) if inside else best[1:] + (best[0],)


def nearest_two(corners, nx, ny):
    """The lattice point of the closed triangle nearest (nx, ny) in doubles, ties to the smaller (x, y), its distance
    and the next nearest's (inf when none): squares of growing radius about the nearest lattice point, until a point
    outside the last square (at least r - 0.5 away) is beyond the second distance plus GAP."""
    (ax, ay), (bx, by), (cx, cy) = corners
    ox, oy = math.floor(nx + 0.5), math.floor(ny + 0.5)
    found, r = [], 0
    while len(found) < 2 or r - 0.5 <= sorted(found)[1][0] + GAP:
        for i in range(ox - r, ox + r + 1):
            for j in range(oy - r, oy + r + 1) if i in (ox - r, ox + r) else (oy - r, oy + r) if r else (oy,):
                if (
                    (bx - ax) * (j - ay) - (by - ay) * (i - ax) >= 0
                    and (cx - bx) * (j - by) - (cy - by) * (i - bx) >= 0
                    and (ax - cx) * (j - cy) - (ay - cy) * (i - cx) >= 0
                ):
                    found.append((math.sqrt((i - nx) * (i - nx) + (j - ny) * (j - ny)), i, j))
        r += 1
        if r > 2 * REACH and found:
            break
    found.sort()
    second = found[1][0] if len(found) > 1 else math.inf
    return (found[0][1], found[0][2]), found[0][0], second


def derived(ledge, e, land, landing):
    """Is `landing` the landing the runtime derives for the ledge edge e of the stored triangle `ledge` onto the stored
    triangle `land` (corners as plan lattice points, in stored order), with a margin no rounding difference crosses."""
    got = contact(ledge[e], ledge[(e + 1) % 3], land)
    if got is None or got[2] >= REACH * REACH:
        return False
    point, d1, d2 = nearest_two(land, got[0], got[1])
    return point == tuple(landing) and d2 - d1 > GAP
