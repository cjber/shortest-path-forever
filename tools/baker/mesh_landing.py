"""Where a step or fall within its tile lands, from its ledge edge alone (docs/nav-format.md 4.4).

The falls stage's contact rule (surface_falls.cpp): a candidate is a triangle with a corner strictly past the ledge
edge's line, cut to its part past the line; its contact is that part's point nearest the edge in plan, of equally near
points the one nearest the edge's midpoint. A contact farther than the body's reach, or higher than a step above the
edge's midpoint, is no landing; within a step below it is a step, lower a fall. Of each kind the highest contact wins,
then the nearest the edge's midpoint (where the record stores its ledge and from which it measures its cost), then the
smaller triangle. The landing is the winning triangle's lattice point nearest its contact.

The runtime (Routing/MeshGraph.lua landingTriangle, contactOn, landingPoint) runs this in doubles with the operations
below, in the same order, on stored triangles and tile-local steps, heights in yards over the tile's base. Two values
within EPS of each other count as equal, and a tie goes to the smaller stored triangle, so the choice does not depend
on the order candidates are met. S3 marks a record's landing triangle or point derived only where this module's
result is the stored one and no decisive comparison lies near the window's edge (`fragile`), so a runtime whose
doubles differ in the last bits still reads every landing exactly; any other landing is stored.
"""

import math

import mesh_in
import surface_gen

# Every value compared is a few correctly rounded operations on integers below 2^14 (steps) and half yards below
# 2^14, so two runtimes that order them alike agree exactly, and one that does not (a fused multiply-add) differs by
# under 1e-9. EPS sits far above that: a comparison whose two sides differ by more than EPS / 2 and at most 2 EPS is
# one a rounding difference could decide either way across the window, and S3 then stores the landing.
EPS = 1e-6
# A lattice point nearer the contact than every other by GAP steps is nearest for any two runtimes: their contacts
# differ by under sqrt(EPS) steps.
GAP = 1e-3
# The falls stage's reach in plan, squared steps (surface_falls.cpp radius): the body polygon's corner radius, plus
# half a step on each axis for each end's rounding onto the lattice. Routing/MeshGraph.lua holds it as a literal.
REACH2 = ((surface_gen.REACH + math.sqrt(2) / mesh_in.XY_STEPS) * mesh_in.XY_STEPS) ** 2
STEP_UP = mesh_in.STEP_UP


class Fragile:
    """Collects whether any comparison fell where a rounding difference could decide it."""

    def __init__(self):
        self.hit = False

    def gap(self, d):
        """d: how far a value lies past the window's base (d >= 0)."""
        if EPS / 2 < d <= 2 * EPS:
            self.hit = True

    def cut(self, a, b):
        """A strict test a > b at the window's scale."""
        if abs(a - b) <= 2 * EPS:
            self.hit = True


def least(v, fr):
    """The first index of v within EPS of its least value."""
    lo = v[0]
    for x in v[1:]:
        if x < lo:
            lo = x
    for x in v:
        fr.gap(x - lo)
    for i, x in enumerate(v):
        if x <= lo + EPS:
            return i
    raise AssertionError("no least")


def past(ax, ay, bx, by, corners):
    """The part of the triangle `corners` (plan lattice points, counter-clockwise) strictly past the line a -> b, as a
    counter-clockwise polygon; None when no corner lies past it. The sides are integers, so the test is exact."""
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
    return poly


def nearest_in_plan(poly, x, y, fr):
    """The point of the convex polygon nearest (x, y) and its squared distance."""
    n = len(poly)
    inside = True
    for i in range(n):
        ux, uy = poly[i]
        vx, vy = poly[(i + 1) % n]
        if (vx - ux) * (y - uy) - (vy - uy) * (x - ux) < 0:
            inside = False
    if inside:
        return x, y, 0.0
    qs, ds = [], []
    for i in range(n):
        ux, uy = poly[i]
        vx, vy = poly[(i + 1) % n]
        ex, ey = vx - ux, vy - uy
        l2 = ex * ex + ey * ey
        k = ((x - ux) * ex + (y - uy) * ey) / l2 if l2 > 0 else 0.0
        k = min(max(k, 0.0), 1.0)
        qx, qy = ux + k * ex, uy + k * ey
        qs.append((qx, qy))
        ds.append((qx - x) * (qx - x) + (qy - y) * (qy - y))
    i = least(ds, fr)
    return qs[i][0], qs[i][1], ds[i]


def on_segment(px, py, ax, ay, bx, by):
    """The point of the segment a b nearest (px, py)."""
    sx, sy = bx - ax, by - ay
    l2 = sx * sx + sy * sy
    k = ((px - ax) * sx + (py - ay) * sy) / l2 if l2 > 0 else 0.0
    k = min(max(k, 0.0), 1.0)
    return ax + k * sx, ay + k * sy


def contact(a, b, corners, fr):
    """The contact on the triangle `corners` of a body leaving the edge a -> b: (x, y, d), d the squared distance from
    the edge; None when no corner lies past the edge's line. The equally near points are one stretch of one side of the
    part (distance to a segment is convex); its point nearest the midpoint is an end of the stretch or that side's point
    nearest the midpoint, so both are offered."""
    ax, ay, bx, by = a[0], a[1], b[0], b[1]
    poly = past(ax, ay, bx, by, corners)
    if poly is None:
        return None
    mx, my = (ax + bx) / 2, (ay + by) / 2
    ns, ds = [], []
    for ex, ey in ((ax, ay), (bx, by)):
        nx, ny, d = nearest_in_plan(poly, ex, ey, fr)
        ns.append((nx, ny))
        ds.append(d)
    n = len(poly)
    sides = [on_segment(mx, my, *poly[k], *poly[(k + 1) % n]) for k in range(n)]
    for vx, vy in poly + sides:
        qx, qy = on_segment(vx, vy, ax, ay, bx, by)
        ns.append((vx, vy))
        ds.append((vx - qx) * (vx - qx) + (vy - qy) * (vy - qy))
    lo = ds[least(ds, fr)]
    near = [i for i, d in enumerate(ds) if d <= lo + EPS]
    tm = [(ns[i][0] - mx) * (ns[i][0] - mx) + (ns[i][1] - my) * (ns[i][1] - my) for i in near]
    i = near[least(tm, fr)]
    return ns[i][0], ns[i][1], ds[i]


def height(corners, x, y):
    """The height of the plane through `corners` ((x, y, z), z in yards) at (x, y) (MeshTile.Height's operations)."""
    (ax, ay, az), (bx, by, bz), (cx, cy, cz) = corners
    det = (bx - ax) * (cy - ay) - (cx - ax) * (by - ay)
    u = ((x - ax) * (cy - ay) - (cx - ax) * (y - ay)) / det
    w = ((bx - ax) * (y - ay) - (x - ax) * (by - ay)) / det
    return az + u * (bz - az) + w * (cz - az)


def landing_triangle(ledge, e, candidates, step):
    """The triangle a step (step True) or fall leaving edge e of the triangle `ledge` lands on, of `candidates`
    ((index, corners) pairs, every stored triangle that may lie within reach of the edge, corners as (x, y, z) in
    tile-local steps and yards), and whether the choice is fragile; None when no candidate is a landing of the kind."""
    fr = Fragile()
    a, b = ledge[e], ledge[(e + 1) % 3]
    mx, my, mz = (a[0] + b[0]) / 2, (a[1] + b[1]) / 2, (a[2] + b[2]) / 2
    found = []
    for u, corners in candidates:
        got = contact(a[:2], b[:2], [c[:2] for c in corners], fr)
        if got is None:
            continue
        nx, ny, d = got
        fr.cut(d, REACH2)
        if d > REACH2:
            continue
        z = height(corners, nx, ny)
        fr.cut(z, mz + STEP_UP)
        if z > mz + STEP_UP:
            continue
        fr.cut(mz - STEP_UP, z)
        if (z >= mz - STEP_UP) != step:
            continue
        found.append((u, z, (nx - mx) * (nx - mx) + (ny - my) * (ny - my)))
    if not found:
        return None, fr.hit
    hi = max(z for _, z, _ in found)
    for _, z, _ in found:
        fr.gap(hi - z)
    top = [(u, mid) for u, z, mid in found if z >= hi - EPS]
    lo = min(d for _, d in top)
    for _, d in top:
        fr.gap(d - lo)
    return min(u for u, d in top if d <= lo + EPS), fr.hit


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
        if r > 64 and found:  # a contact lies on the triangle, so its nearest lattice points lie within its extent
            break
    found.sort()
    second = found[1][0] if len(found) > 1 else math.inf
    return (found[0][1], found[0][2]), found[0][0], second


def derived(ledge, e, land, landing):
    """Is `landing` the landing the runtime derives for the ledge edge e of the stored triangle `ledge` onto the stored
    triangle `land` (corners as plan lattice points, in stored order), with a margin no rounding difference crosses."""
    fr = Fragile()
    got = contact(ledge[e], ledge[(e + 1) % 3], land, fr)
    if got is None or fr.hit:
        return False
    point, d1, d2 = nearest_two(land, got[0], got[1])
    return point == tuple(landing) and d2 - d1 > GAP
