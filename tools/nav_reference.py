"""Reference walks on the raw navmesh a walking map is baked from, to check the planner's costs against.

Search compares the taut lengths through continuous intervals on native portals and follows directed drops.
Polys gen_nav.walkable refuses are left out. Steep ground
(50 to 61.6 degrees) is left by a portal no higher than where the walk entered it, as gen_nav's linked() does, so it
is walked down only; the local bake's one-way ledge drops are followed in their own direction. Lengths are
reported in horizontal, three-dimensional and running yards.

    python3 tools/nav_reference.py MAP x1 y1 z1 x2 y2 z2 [...]   # one line per pair of points
    NAV_MM=<extract>/trinity<MAP>/mmaps, the tiles the map was baked from (their source.json names the build)
    NAV_MAPS=<extract>/maps, beside vmaps/<MAP>/<MAP>.vmtree for fall-column checks

From Python, one load answers many walks: graph = load(map_id, tiles); path(graph, a, b) -> Walk or None;
locate(graph, x, y, z) -> poly; graph.adj[poly] -> neighbouring polys, graph.drops[poly] -> one-way drops.
"""

import heapq
import json
import math
import os
import sys
from bisect import bisect_left, bisect_right, insort
from dataclasses import dataclass
from itertools import count
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "baker"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import gen_nav  # noqa: E402
from baker.geometry import (  # noqa: E402
    height,
    height_interval,
    lerp,
    nearest_point2,
    plane,
    point_in_convex,
    poly_distance,
)


def tri2(a, b, c):
    return (c[0] - a[0]) * (b[1] - a[1]) - (b[0] - a[0]) * (c[1] - a[1])


def crossing(a, b, p, q, w1=1.0, w2=1.0):
    """Minimize w1 * |a-x| + w2 * |x-b| for x on portal pq. The derivative is monotone."""
    dx, dy = q[0] - p[0], q[1] - p[1]
    length = math.hypot(dx, dy)
    if length == 0:
        return p
    dx, dy = dx / length, dy / length

    def offsets(v):
        x, y = v[0] - p[0], v[1] - p[1]
        return x * dx + y * dy, abs(x * dy - y * dx)

    x1, h1 = offsets(a)
    x2, h2 = offsets(b)
    if w1 == w2:
        if h1 + h2:
            x = (x1 * h2 + x2 * h1) / (h1 + h2)
        else:
            x = x1
    else:
        lo, hi = min(x1, x2), max(x1, x2)
        while lo < hi:
            x = (lo + hi) / 2
            if x == lo or x == hi:
                break
            d1, d2 = math.hypot(x - x1, h1), math.hypot(x - x2, h2)
            slope = w1 * ((x - x1) / d1 if d1 else 0) + w2 * ((x - x2) / d2 if d2 else 0)
            if slope > 0:
                hi = x
            else:
                lo = x
        x = lo
    return p if x <= 0 else q if x >= length else (p[0] + x * dx, p[1] + x * dy)


def intersection(a, b, p, q):
    ux, uy = b[0] - a[0], b[1] - a[1]
    vx, vy = q[0] - p[0], q[1] - p[1]
    det = ux * vy - uy * vx
    if det == 0:
        return None
    x, y = p[0] - a[0], p[1] - a[1]
    t, f = (x * vy - y * vx) / det, (x * uy - y * ux) / det
    return lerp(p, q, f) if 0 <= t <= 1 and 0 <= f <= 1 else None


@dataclass(slots=True)
class PointSource:
    point: tuple
    paid: float
    weight: float

    def sample(self, q):
        dx, dy = q[0] - self.point[0], q[1] - self.point[1]
        length = math.hypot(dx, dy)
        dx, dy = (dx / length, dy / length) if length else (0, 0)
        h = self.weight / length if length else 0
        if not math.isfinite(h):
            h = 0
        return (
            self.paid + self.weight * length,
            (self.weight * dx, self.weight * dy),
            self.point,
            (h * dy * dy, -h * dx * dy, h * dx * dx),
        )


class Interface:
    """Continuous travel through a shore or a steep face. An arrival's cost along the segment
    is convex. Its tangential derivative determines the cheapest crossing to each destination."""

    def __init__(self, before, p, q, weight, face, exit_limit=None):
        self.before, self.p, self.q, self.weight, self.face = before, p, q, weight, face
        self.exit_limit = exit_limit
        self.dx, self.dy = q[0] - p[0], q[1] - p[1]
        self.before_at = {}
        self.fractions = []
        self.samples = {}
        self.required = -math.inf
        self.coupled = isinstance(before, Interface) and (
            before.coupled or (before.face is not None and face is not None)
        )

    def sample(self, dest):
        return self.conditioned(dest, -math.inf)[:4]

    def conditioned(self, dest, suffix):
        """Return the ordinary arrival sample and its marginal cost per yard of required
        downstream height. All contiguous steep faces must support that same ceiling."""
        key = dest if suffix == -math.inf else (dest, suffix)
        cached = self.samples.get(key)
        if cached is not None:
            return cached
        p, q, w = self.p, self.q, self.weight
        lo, hi, active = 0.0, 1.0, None
        required = -math.inf
        if self.face is not None:
            local = height(self.face, *dest)
            required = max(suffix, local)
            gx, gy = self.face["plane"][3:]
            cap = gx * self.dx + gy * self.dy
            allowed = height_interval(p, q, lo, hi, self.face, required, True)
            if allowed is None:
                return math.inf, (0, 0), p, (0, 0, 0), 0
            lo, hi = allowed
            active = lo if lo > 0 else hi if hi < 1 else None

        def allowed_entry(xy):
            return self.face is None or height(self.face, *xy) + 0.01 >= required

        def allowed_exit(xy):
            return self.exit_limit is None or height(self.exit_limit[0], *xy) <= self.exit_limit[1]

        if not isinstance(self.before, PointSource) and self.before.weight == w and self.before.face is None:
            straight = self.before.sample(dest)
            if math.isfinite(straight[0]):
                hit = intersection(straight[2], dest, lerp(p, q, lo), lerp(p, q, hi))
                if hit is not None and allowed_entry(hit) and allowed_exit(hit):
                    sample = straight[0], straight[1], hit, straight[3], 0
                    if len(self.samples) >= 32:
                        self.samples.clear()
                    self.samples[key] = sample
                    return sample

        def rounded_crossing(f, lo, hi, fits):
            xy = lerp(p, q, f)
            ends = [t for t in (lo, hi) if fits(lerp(p, q, t))]
            if not ends:
                return None
            good = min(ends, key=lambda t: abs(t - f))
            # Try the immediately adjacent world coordinates first. This keeps the
            # crossing local even when rounded heights alternate on a level portal.
            for axis, delta in enumerate((self.dx, self.dy)):
                if delta:
                    for direction in (-math.inf, math.inf):
                        x = math.nextafter(xy[axis], direction)
                        near = (x - p[axis]) / delta
                        if lo <= near <= hi and abs(near - f) < abs(good - f) and fits(lerp(p, q, near)):
                            good = near
            bad = f
            while True:
                mid = (bad + good) / 2
                if mid == good or mid == bad:
                    break
                if fits(lerp(p, q, mid)):
                    good = mid
                else:
                    bad = mid
            return good

        carry = self.face is not None and isinstance(self.before, Interface) and self.before.face is not None
        if carry and self.required != required:
            self.before_at.clear()
            self.fractions.clear()
            self.required = required

        def at(f):
            xy = lerp(p, q, f)
            if self.exit_limit is not None and not allowed_exit(xy):
                f = rounded_crossing(f, domain_lo, domain_hi, allowed_exit)
                if f is None:
                    return 0, 0, 0, 0, (math.inf, (0, 0), xy, (0, 0, 0)), 0
                xy = lerp(p, q, f)
            before = self.before_at.get(f)
            if before is None:
                if len(self.before_at) >= 128:
                    if self.fractions:
                        # Retain both ends and alternating interior samples so a bounded cache
                        # still brackets roots across the whole portal.
                        for old in self.fractions[1:-1:2]:
                            del self.before_at[old]
                        self.fractions = sorted(self.before_at)
                    else:
                        self.before_at.clear()
                before = self.before.conditioned(xy, required) if carry else (*self.before.sample(xy), 0)
                self.before_at[f] = before
                if not isinstance(self.before, PointSource):
                    insort(self.fractions, f)
            cost, (sx, sy), _, (bxx, bxy, byy), marginal = before
            dx, dy = dest[0] - xy[0], dest[1] - xy[1]
            length = math.hypot(dx, dy)
            if length:
                dx, dy = dx / length, dy / length
                gx, gy = w * dx, w * dy
                k = w / length
                if not math.isfinite(k):
                    k = 0
                xx, xy2, yy = k * dy * dy, -k * dx * dy, k * dx * dx
            else:
                norm = math.hypot(self.dx, self.dy)
                along = max(-w, min(w, (sx * self.dx + sy * self.dy) / norm)) if norm else 0
                gx, gy = (along * self.dx / norm, along * self.dy / norm) if norm else (0, 0)
                xx = xy2 = yy = 0
            slope = (sx - gx) * self.dx + (sy - gy) * self.dy
            hx, hy = -(xx * self.dx + xy2 * self.dy), -(xy2 * self.dx + yy * self.dy)
            second = self.dx * (bxx * self.dx + bxy * self.dy - hx) + self.dy * (bxy * self.dx + byy * self.dy - hy)
            return slope, second, hx, hy, (cost + w * length, (gx, gy), xy, (xx, xy2, yy)), marginal

        domain_lo, domain_hi = lo, hi
        known = None
        if self.fractions:
            # For a new destination the prefix cost and gradient at each cached
            # crossing are unchanged. Their monotone directional derivatives bracket
            # the new minimizer before any recursive function evaluation.
            first = bisect_left(self.fractions, lo)
            stop = bisect_right(self.fractions, hi)
            while first < stop:
                i = (first + stop) // 2
                knot = self.fractions[i]
                trial = at(knot)
                if trial[0] < 0:
                    lo = knot
                    first = i + 1
                elif trial[0] > 0:
                    hi = knot
                    stop = i
                else:
                    known = knot, trial
                    break
        if known is not None:
            f, result = known
        elif isinstance(self.before, PointSource) and lo < hi:
            left, right = lerp(p, q, lo), lerp(p, q, hi)
            point = crossing(self.before.point, dest, left, right, self.before.weight, w)
            size = self.dx * self.dx + self.dy * self.dy
            if point == left or not size:
                f = lo
            elif point == right:
                f = hi
            else:
                f = max(lo, min(hi, ((point[0] - p[0]) * self.dx + (point[1] - p[1]) * self.dy) / size))
            result = at(f)
        else:
            f = lo
            result = at(lo)
            if result[0] < 0 and lo < hi:
                f = hi
                high = at(hi)
                if high[0] <= 0:
                    result = high
                else:
                    low = result
                    left, right = lo, hi
                    previous_width = math.inf
                    f = left - low[0] * (right - left) / (high[0] - low[0])
                    while True:
                        result = at(f)
                        slope, second = result[:2]
                        if slope == 0:
                            break
                        if slope < 0:
                            left, low = f, result
                        else:
                            right, high = f, result
                        width = right - left
                        nxt = f - slope / second if second > 0 else math.inf
                        # A coupled run can have missing second derivatives at a switch
                        # of binding face. Bisect unless the last Newton step halved the bracket.
                        if self.coupled and width > previous_width / 2:
                            nxt = math.inf
                        previous_width = width
                        if not left < nxt < right:
                            nxt = (left + right) / 2
                        if lerp(p, q, nxt) == lerp(p, q, f):
                            break
                        f = nxt
        if self.face is not None and not allowed_entry(result[4][2]):
            # Test the displayed world coordinates on both sides of the portal.
            f = rounded_crossing(f, domain_lo, domain_hi, lambda xy: allowed_entry(xy) and allowed_exit(xy))
            if f is None:
                return math.inf, (0, 0), p, (0, 0, 0), 0
            result = at(f)
        slope, second, hx, hy, sample, marginal = result
        cost, (x, y), anchor, (xx, xy2, yy) = sample
        # At a portal endpoint the crossing can also be pinned by the end of the
        # segment. Only the derivative pointing into the excluded part prices the
        # height constraint. A clamped destination plateau has zero height gradient.
        local_limit = self.face is not None and local >= suffix
        zs = self.face.get("zs") if local_limit else None
        local_gradient = local_limit and (not zs or zs[0] < local < zs[1])
        inherited = marginal
        if active is not None and f == active and slope * cap > 0:
            marginal += slope / cap
            if local_gradient:
                ax, ay = gx / cap, gy / cap
                xx += 2 * hx * ax + second * ax * ax
                xy2 += hx * ay + hy * ax + second * ax * ay
                yy += 2 * hy * ay + second * ay * ay
        elif domain_lo < f < domain_hi and second > 0:
            xx -= hx * hx / second
            xy2 -= hx * hy / second
            yy -= hy * hy / second
        if local_gradient:
            x, y = x + marginal * gx, y + marginal * gy
        if local_limit:
            marginal = 0
        if inherited and local_gradient:
            # The downstream ceiling can switch its binding face. The outer scalar
            # solve remains bracketed by the exact convex directional derivative.
            xx = xy2 = yy = 0
        sample = cost, (x, y), anchor, (xx, xy2, yy), marginal
        if len(self.samples) >= 32:
            self.samples.clear()
        self.samples[key] = sample
        return sample


@dataclass(slots=True)
class Window:
    """A convex arrival function on the visible part of one directed portal."""

    poly: object
    source: object
    gate: tuple | None
    lo: float
    hi: float
    previous: object
    drop: tuple | None
    interface: bool = False
    endpoint_costs: tuple | None = None
    radial: tuple | None = None
    ceiling: float = math.inf
    bank_shore: tuple | None = None

    def radial_coordinates(self):
        """Location of this point source parallel and perpendicular to its fixed portal."""
        if self.radial is None:
            p, q = self.gate
            dx, dy = q[0] - p[0], q[1] - p[1]
            extent = math.hypot(dx, dy)
            if extent:
                x, y = self.source.point[0] - p[0], self.source.point[1] - p[1]
                self.radial = ((x * dx + y * dy) / extent, abs(x * dy - y * dx) / extent, extent)
            else:
                self.radial = (0, math.dist(p, self.source.point), 0)
        return self.radial

    def crossing(self, q, suffix=-math.inf):
        last = self.source.point if isinstance(self.source, PointSource) else self.source.conditioned(q, suffix)[2]
        if self.gate is None or self.interface:
            return last
        p, r = self.gate
        return crossing(last, q, lerp(p, r, self.lo), lerp(p, r, self.hi))

    def price(self, q):
        if self.gate is None or self.interface:
            return self.source.sample(q)[0]
        xy = self.crossing(q)
        return self.source.sample(xy)[0] + self.source.weight * math.dist(xy, q)

    def project(self, p, q):
        if self.gate is None or self.interface:
            yield 0.0, 1.0, None
            return
        a, b = self.gate
        ends = lerp(a, b, self.lo), lerp(a, b, self.hi)
        cuts = [0.0, 1.0]
        for v in ends:
            last = self.source.point if isinstance(self.source, PointSource) else self.source.sample(v)[2]
            s, t = tri2(last, v, p), tri2(last, v, q)
            if s * t < 0:
                cuts.append(s / (s - t))
        cuts.sort()
        for lo, hi in zip(cuts, cuts[1:], strict=False):
            if lo < hi:
                at = lerp(p, q, (lo + hi) / 2)
                hit = self.crossing(at)
                if hit not in ends:
                    yield lo, hi, None
                elif hit == a or hit == b:
                    # An open portal has no corner in its interior. A visibility ray clipped there
                    # continues from its original root; only an actual portal end can turn the string.
                    yield lo, hi, hit


def bank_landings(dry, bank, gate):
    """Native points where a swimmer can reset the ceiling between uphill dry pieces."""
    # The height difference is affine between clamps. At a clamp breakpoint
    # or a materialized landing, both faces must be within the player step.
    p, q = gate
    fractions = {0.0, 1.0}
    for poly in (dry, bank):
        cx, cy, cz, gx, gy = poly["plane"]
        z0, z1 = (cz + gx * (x - cx) + gy * (y - cy) for x, y in gate)
        if z0 != z1:
            fractions.update((z - z0) / (z1 - z0) for z in poly.get("zs", ()) if min(z0, z1) < z < max(z0, z1))

    def within_step(xy):
        return abs(height(dry, *xy) - height(bank, *xy)) <= gen_nav.PLAYER_STEP

    if not all(within_step(lerp(p, q, t)) for t in fractions):
        return None
    cuts = [p]
    stack = [(0.0, 1.0, p, q)]
    while stack:
        lo, hi, left, right = stack.pop()
        low, high = sorted((height(dry, *left), height(dry, *right)))
        if high <= low + 0.01:
            cuts.append(right)
            continue
        mid = (lo + hi) / 2
        point = lerp(p, q, mid)
        if mid == lo or mid == hi or not within_step(point):
            return None
        stack.extend(((mid, hi, point, right), (lo, mid, left, point)))
    return tuple(cuts)


def dominates(old, new, weight):
    """Compare distance functions on a shared interval at both ends and the only possible interior extremum."""
    if old.lo > new.lo or old.hi < new.hi or old.ceiling < new.ceiling:
        return False
    p, q = new.gate
    if old.source is new.source:
        return True
    if old.ceiling < math.inf and old.previous.ceiling < math.inf:
        # A cheaper arrival may have crossed an earlier steep portal too low for the suffix.
        return False
    if not isinstance(old.source, PointSource) or not isinstance(new.source, PointSource):
        # A chord bounds a convex cost above. A supporting tangent bounds it below. Either
        # endpoint may certify the whole interval, including when two different shores feed it.
        left, right = lerp(p, q, new.lo), lerp(p, q, new.hi)
        width = old.hi - old.lo
        if old.endpoint_costs is not None:
            ((ox, _), (oy, _)) = old.endpoint_costs
        else:
            ox = old.source.sample(lerp(p, q, old.lo))[0]
            oy = old.source.sample(lerp(p, q, old.hi))[0]
        span = oy - ox
        ox, oy = (ox + span * (new.lo - old.lo) / width, ox + span * (new.hi - old.lo) / width) if width else (ox, oy)
        if new.endpoint_costs is None:
            nx, gx, *_ = new.source.sample(left)
            ny, gy, *_ = new.source.sample(right)
        else:
            (nx, gx), (ny, gy) = new.endpoint_costs
        dx, dy = right[0] - left[0], right[1] - left[1]
        return (ox <= nx and oy <= nx + gx[0] * dx + gx[1] * dy) or (oy <= ny and ox <= ny - gy[0] * dx - gy[1] * dy)
    if old.source.point == new.source.point:
        return old.source.paid <= new.source.paid
    xo, ho, extent = old.radial_coordinates()
    xn, hn, _ = new.radial_coordinates()
    xs = [extent * new.lo, extent * new.hi]
    if ho != hn:
        critical = (ho * xn - hn * xo) / (ho - hn)
        if xs[0] < critical < xs[1]:
            xs.append(critical)
    return all(
        old.source.paid + weight * math.hypot(x - xo, ho) <= new.source.paid + weight * math.hypot(x - xn, hn)
        for x in xs
    )


@dataclass
class Walk:
    length: float  # horizontal yards
    length3d: float
    cost: float  # running yards including swimming and falls
    points: list  # the straight path, (x, y, z)
    polys: list  # the corridor, (tile, poly index)


class Reference:
    def __init__(self, map_id, tiles=None):
        gen_nav.MM = os.environ.get("NAV_MM", gen_nav.MM)
        gen_nav.configure(map_id)
        manifest = Path(gen_nav.MM) / "source.json"
        source = json.loads(manifest.read_text()) if manifest.is_file() else {}
        maps = os.environ.get("NAV_MAPS")
        if source.get("provenance") and (
            not maps
            or not Path(maps).is_dir()
            or not (Path(maps).parent / "vmaps" / f"{map_id:04}" / f"{map_id:04}.vmtree").is_file()
        ):
            raise ValueError("A native reference requires NAV_MAPS and its map-specific sibling VMAP extraction")
        self.source = {k: source.get(k) for k in ("map", "build", "recipe", "product")}
        self.polys, self.adj, self.portal, self.drops = {}, {}, {}, {}
        self.cells = {}  # 8 yd bucket -> the polys over it, so a point is located without a scan of the map
        self._bank_landings = {}
        border, drops = {}, []
        for rc in sorted(tiles or gen_nav.TILES):
            if rc in gen_nav.TILES:
                for ledge, landing, radius in self._tile(rc, border):
                    tile = tuple(int(32 - coordinate / gen_nav.T) for coordinate in landing[:2])
                    drops.append((tile, rc, ledge, landing, radius))
        collision_tile, collision = None, None
        for tile, owner, ledge, landing, radius in sorted(drops):
            if not 0 < ledge[2] - landing[2] <= gen_nav.FALL_LIMIT:
                continue
            a = self.nearest(ledge, radius, owner)
            b = self.nearest(landing, radius, tile)
            if a is None or b is None or a == b:
                continue
            if maps:
                if tile != collision_tile:
                    collision_tile = tile
                    collision = gen_nav.ClusterSurfaces(maps, map_id, *tile, gen_nav.CELLS)
                if gen_nav.blocked_fall(collision, ledge, landing):
                    continue
            self.drops.setdefault(a, []).append((b, ledge, landing))
        for u, w, outgoing, incoming in gen_nav.match_borders(border):
            self.adj.setdefault(u, set()).add(w)
            self.adj.setdefault(w, set()).add(u)
            self.portal[u, w] = outgoing
            self.portal[w, u] = incoming

        # Search and reverse reachability use exactly the same clipped native portals.
        self._clipped = {(u, v): self._crossings(u, v) for u, v in self.portal}
        self._index_reachability()

    def _tile(self, rc, border):
        tp, links, edges, drops = gen_nav.read_tile(rc)
        for i, pts, water, s in tp:
            c = tuple(sum(p[a] for p in pts) / len(pts) for a in range(3))
            self.polys[(rc, i)] = {
                "pts": pts,
                "xy": [p[:2] for p in pts],
                "plane": plane(pts, c),
                "steep": s,
                "water": water,
                "zs": (min(q[2] for q in pts), max(q[2] for q in pts)),
            }
            xs, ys = [p[0] for p in pts], [p[1] for p in pts]
            for bx in range(int(min(xs) // 8), int(max(xs) // 8) + 1):
                for by in range(int(min(ys) // 8), int(max(ys) // 8) + 1):
                    self.cells.setdefault((bx, by), []).append((rc, i))
        for i, j, p1, p2 in links:
            self.adj.setdefault((rc, i), set()).add((rc, j))
            self.portal[((rc, i), (rc, j))] = (p1, p2)
        for key, i, lo, hi, z, at in edges:
            border.setdefault(key, []).append(((rc, i), lo, hi, z, at))
        # read_tile exposes the endpoints used by the baker. Detour also records an individual
        # horizontal attachment radius for each connection.
        _, _, records = gen_nav.load_tile(gen_nav.TILES[rc])
        return [(ledge, land, raw[1]) for (ledge, land), raw in zip(drops, records, strict=True)]

    def weak_components(self):
        """Group polygons joined by any portal or drop. Direction is enforced when searching for a walk."""
        parents = {key: key for key in self.polys}

        def root(key):
            while parents[key] != key:
                parents[key] = parents[parents[key]]
                key = parents[key]
            return key

        for key in self.polys:
            for other in (*self.adj.get(key, ()), *(landing for landing, _, _ in self.drops.get(key, ()))):
                if other in parents:
                    first, second = root(key), root(other)
                    if first != second:
                        parents[max(first, second)] = min(first, second)
        return {key: root(key) for key in self.polys}

    def height(self, key, x, y):
        return height(self.polys[key], x, y)

    def locate(self, point):
        """The poly a point stands on: one containing it at the nearest height, else the nearest poly within 24 yd."""
        x, y, z = point
        best = None
        near = {
            k
            for dx in range(-3, 4)
            for dy in range(-3, 4)
            for k in self.cells.get((int(x // 8) + dx, int(y // 8) + dy), ())
        }
        for key in sorted(near):
            p = self.polys[key]
            if point_in_convex(x, y, p["xy"]):
                d = abs(self.height(key, x, y) - z)
            else:
                d = poly_distance(point, p["pts"]) + 50
            if best is None or d < best[0]:
                best = (d, key)
        if best is None or best[0] > 50 + 24:
            return None
        return best[1]

    def nearest(self, point, radius, tile):
        """Resolve an off-mesh endpoint in its native tile, within the record's radius and a player step."""
        x, y, z = point
        candidates = {
            k
            for bx in range(math.floor((x - radius) / 8), math.floor((x + radius) / 8) + 1)
            for by in range(math.floor((y - radius) / 8), math.floor((y + radius) / 8) + 1)
            for k in self.cells.get((bx, by), ())
            if k[0] == tile
        }
        best = None
        for k in candidates:
            xy = nearest_point2(x, y, self.polys[k]["xy"])
            gap = math.dist((x, y), xy)
            dz = abs(self.height(k, *xy) - z)
            if gap <= radius and dz <= gen_nav.PLAYER_STEP:
                hit = math.hypot(gap, dz), k
                if best is None or hit < best:
                    best = hit
        return best and best[1]

    def _crossings(self, u, w):
        """Clip the shared portal to where the two native surfaces are within a player step."""
        p, q = (v[:2] for v in self.portal[u, w])
        dp, dq = (self.height(u, *v) - self.height(w, *v) for v in (p, q))
        step = gen_nav.PLAYER_STEP
        if min(dp, dq) > step or max(dp, dq) < -step:
            return None
        if abs(dp) > step or abs(dq) > step:
            ends = sorted(((step - dp) / (dq - dp), (-step - dp) / (dq - dp)))
            p, q = (
                tuple(x + f * (y - x) for x, y in zip(p, q, strict=True)) for f in (max(0, ends[0]), min(1, ends[1]))
            )
        return p, q

    def _index_reachability(self):
        """Contract reciprocal nonsteep portals. Directional drops and steep polygons remain directed."""
        roots = {k: k for k in self.polys}

        def root(k):
            while roots[k] != k:
                roots[k] = roots[roots[k]]
                k = roots[k]
            return k

        for (u, v), gate in self._clipped.items():
            if gate is not None and self._clipped.get((v, u)) is not None:
                if not self.polys[u]["steep"] and not self.polys[v]["steep"]:
                    a, b = root(u), root(v)
                    roots[max(a, b)] = min(a, b)
        self._parts = {k: root(k) for k in roots}
        reverse = {}
        for (u, v), gate in self._clipped.items():
            a, b = self._parts[u], self._parts[v]
            if a == b or gate is None:
                continue
            heights = tuple((self.height(u, *point), self.height(v, *point)) for point in gate)
            reverse.setdefault(b, []).append((a, *heights, True))
        for u, arcs in self.drops.items():
            for v, ledge, land in arcs:
                a, b = self._parts[u], self._parts[v]
                if a != b:
                    # Reachability follows the attached faces. Only the fall charge uses record Z.
                    pair = self.height(u, *ledge[:2]), self.height(v, *land[:2])
                    reverse.setdefault(b, []).append((a, pair, pair, False))
        self._reverse = reverse
        self._goal = self._required = None

    def _goal_heights(self, target, point):
        """Minimum entry height from which a steep polygon can reach the target. A convex face can
        descend directly to any lower exit. On an ordinary connected component every entry can reach it."""
        part = self._parts[target]
        level = self.height(target, *point) - 0.01 if self.polys[target]["steep"] else -math.inf
        if self._goal != (part, level):
            required = {part: level}
            seq = count()
            frontier = [(level, next(seq), part)]
            while frontier:
                limit, _, v = heapq.heappop(frontier)
                if limit != required[v]:
                    continue
                for u, (uz, vz), (uy, vy), portal in self._reverse.get(v, ()):
                    if max(vz, vy) < limit or required.get(u) == -math.inf:
                        continue
                    need = -math.inf
                    if self.polys[u]["steep"]:
                        # Clamped face heights need not interpolate linearly between portal ends.
                        # The low end bounds every crossing; the forward search checks its exact position.
                        need = min(uz, uy) - 0.01
                        if portal and self.polys[v]["steep"]:
                            # A run of steep ground shares one ceiling, including across a native seam.
                            # A fall starts a new run at the attached landing.
                            need = max(need, limit)
                    if need < required.get(u, math.inf):
                        required[u] = need
                        heapq.heappush(frontier, (need, next(seq), u))
            self._goal, self._required = (part, level), required
        return self._required

    def walk(self, a, b, polys=None, *, running=False):
        """Generate only constraints that affect the optimum. Ignoring a steep rise or a swim premium
        gives a lower bound. A cheapest relaxed walk obeying every actual constraint certifies the result."""
        s, t = polys or (self.locate(a), self.locate(b))
        if s is None or t is None:
            return None
        slopes = set()
        swimming = False
        corridor = None
        while True:
            incumbent = None
            if corridor:
                incumbent = self._search(a, b, s, t, slopes, swimming, running, corridor)
                if incumbent[0] is None:
                    incumbent = None
            walk, rises, wet, _ = self._search(a, b, s, t, slopes, swimming, running, incumbent=incumbent)
            if walk:
                corridor = set(zip(walk.polys, walk.polys[1:], strict=False))
            if walk is None or (not rises and (swimming or not running or not wet)):
                return walk
            slopes.update(rises)
            swimming = swimming or (wet and running)

    def _bank_shore(self, cur, v):
        """Certify representable bank landings on a shared side that can be travelled dry."""
        u = cur.poly
        if cur.previous is None or cur.previous.poly != v or cur.drop is not None or not cur.interface:
            return None
        a, b = self.polys[u], self.polys[v]
        if not (
            (a["water"] and not a["steep"] and b["steep"] and not b["water"])
            or (b["water"] and not b["steep"] and a["steep"] and not a["water"])
        ):
            return None
        gate = self._clipped[u, v] if hasattr(self, "_clipped") else self._crossings(u, v)
        if gate is None or (gate != cur.gate and gate != cur.gate[::-1]):
            return None
        # A directed cross-tile portal can lie on a different native line than its reverse.
        forward, reverse = self.portal[u, v], self.portal[v, u]
        if forward != reverse and forward != reverse[::-1]:
            return None
        cache = self._bank_landings
        if (u, v) not in cache:
            dry, bank = (u, v) if a["steep"] else (v, u)
            cache[u, v] = cache[v, u] = bank_landings(self.polys[dry], self.polys[bank], gate)
        return cache[u, v]

    def _bank_steps(self, window, first, last):
        u, v = window.poly, window.previous.poly
        dry, bank = (u, v) if self.polys[u]["steep"] else (v, u)

        def leg(poly, source, begin, end):
            return poly, source, (*begin, self.height(poly, *begin)), (*end, self.height(poly, *end)), False

        begin, end = first[:2], last[:2]
        if u == bank:
            yield leg(bank, dry, begin, begin)
        if self.height(dry, *end) > self.height(dry, *begin) + 0.01:
            landings = window.bank_shore
            p, q = landings[0], landings[-1]
            axis = 0 if abs(q[0] - p[0]) >= abs(q[1] - p[1]) else 1
            sign = 1 if end[axis] >= begin[axis] else -1
            if sign * (q[axis] - p[axis]) < 0:
                landings = reversed(landings)
            for point in landings:
                if sign * begin[axis] < sign * point[axis] < sign * end[axis]:
                    yield leg(dry, bank, begin, point)
                    yield leg(bank, dry, point, point)
                    begin = point
        yield leg(dry, bank, begin, end)
        if u == bank:
            yield leg(bank, dry, end, end)

    def _search(self, a, b, s, t, slopes, swimming, running, corridor=None, incumbent=None):
        goal = tuple(b[:2])
        required = self._goal_heights(t, goal) if hasattr(self, "_parts") else None
        if required is not None and self.height(s, *a[:2]) < required.get(self._parts[s], math.inf):
            return None, set(), False, math.inf

        def weight(k):
            return gen_nav.SWIM if swimming and self.polys[k]["water"] else 1.0

        start = Window(s, PointSource(tuple(a[:2]), 0, weight(s)), None, 0, 1, None, None)
        if (None, s) in slopes:
            start.ceiling = self.height(s, *a[:2])
        seq = count()
        heap, entries, fixed = [(math.dist(a[:2], goal), next(seq), start)], {}, {}
        best, end = incumbent[3] if incumbent else math.inf, None

        def put(child):
            if required is not None and self._parts[child.poly] not in required:
                return
            if (child.previous.poly, child.poly) in slopes:
                if child.gate is None:
                    child.ceiling = self.height(child.poly, *child.source.point)
                else:
                    highest = max(self.height(child.poly, *lerp(*child.gate, t)) for t in (child.lo, child.hi))
                    child.ceiling = min(highest, child.previous.ceiling)
            w = weight(child.poly)
            if child.gate is None:
                key = child.poly, child.source.point
                if child.source.paid >= fixed.get(key, math.inf):
                    return
                fixed[key] = child.source.paid
                bound = child.source.paid + math.dist(child.source.point, goal)
            else:
                p, q = child.gate
                ends = lerp(p, q, child.lo), lerp(p, q, child.hi)
                if isinstance(child.source, PointSource):
                    xy = crossing(child.source.point, goal, *ends, w, 1.0)
                    bound = child.source.paid + w * math.dist(child.source.point, xy) + math.dist(xy, goal)
                else:
                    # The actual closest point on the segment to the destination and the minimum
                    # arrival are independent lower bounds. Convex endpoint tangents bound the latter.
                    left, right = ends
                    dx, dy = right[0] - left[0], right[1] - left[1]
                    # Arriving on a steep face can step up before descending. The prefix
                    # up to the gate is the lower bound independent of that face's exit.
                    prefix = child.source.before if child.interface and child.source.face is not None else child.source
                    ca, ga, _, _ = prefix.sample(left)
                    cb, gb, _, _ = prefix.sample(right)
                    child.endpoint_costs = ((ca, ga), (cb, gb))
                    slope_a, slope_b = ga[0] * dx + ga[1] * dy, gb[0] * dx + gb[1] * dy
                    low = max(ca + min(0, slope_a), cb - max(0, slope_b))
                    along = dx * dx + dy * dy
                    f = max(0, min(1, ((goal[0] - left[0]) * dx + (goal[1] - left[1]) * dy) / along)) if along else 0
                    bound = low + math.dist(lerp(left, right, f), goal)
                if bound >= best:
                    return
                key = child.previous.poly, child.poly
                competitors = entries.setdefault(key, [])
                if any(dominates(old, child, w) for old in competitors):
                    return
                entries[key] = [old for old in competitors if not dominates(child, old, w)] + [child]
            if bound < best:
                heapq.heappush(heap, (bound, next(seq), child))

        def can_reach(window, point):
            poly = window.poly
            if (window.previous.poly if window.previous else None, poly) not in slopes:
                return True
            exit_z = self.height(poly, *point)
            return exit_z <= min(window.ceiling, self.height(poly, *window.crossing(point))) + 0.01

        while heap:
            bound, _, cur = heapq.heappop(heap)
            if bound >= best:
                break
            u = cur.poly
            if cur.gate is None:
                if cur.source.paid > fixed.get((u, cur.source.point), math.inf):
                    continue
            elif not any(c is cur for c in entries[cur.previous.poly, u]):
                continue
            w = weight(u)
            steep = (cur.previous.poly if cur.previous else None, u) in slopes

            if u == t and can_reach(cur, goal):
                total = cur.price(goal)
                if total < best:
                    best, end = total, cur
                if w == 1 and not self.polys[u]["steep"]:
                    # Within a convex goal polygon, this cheapest straight suffix dominates
                    # every detour from any point of the incoming portal.
                    continue
            for v in self.adj.get(u, ()):
                if (corridor is not None and (u, v) not in corridor) or v not in self.polys:
                    continue
                if w != weight(v) and (landings := self._bank_shore(cur, v)) is not None:
                    # Along a common shore the dry chord attains the minimum weight. A wet
                    # landing resets the ceiling whenever a dry uphill piece would exceed it.
                    # Further consecutive excursions can be combined by triangle inequality.
                    if cur.previous.bank_shore is not None and cur.previous.previous.bank_shore is not None:
                        continue
                    gate = self._clipped[u, v] if required is not None else self._crossings(u, v)
                    entry = cur.source
                    coast = Interface(entry.before, entry.p, entry.q, min(w, weight(v)), None, entry.exit_limit)
                    bank = Window(u, coast, cur.gate, cur.lo, cur.hi, cur.previous, None, True, bank_shore=landings)
                    face = self.polys[v] if (u, v) in slopes else None
                    put(Window(v, Interface(coast, *gate, weight(v), face), gate, 0, 1, bank, None, True))
                    continue
                # A chord in v dominates going out and back across this portal unless
                # u is cheaper or the earlier entry to v forbids that uphill chord.
                if cur.previous is not None and cur.drop is None and v == cur.previous.poly and w >= weight(v):
                    earlier = cur.previous.previous
                    # Adjacent steep faces keep the entry ceiling (gen_nav.linked). Only an
                    # ordinary bank can restore height before re-entering the original face.
                    if self.polys[u]["steep"] or (earlier.poly if earlier else None, v) not in slopes:
                        continue
                # A straight chord in a convex face travelled at the minimum weight
                # is at least as cheap as leaving it and returning. Skip such loops
                # before solving the more expensive shore and slope arrival functions.
                if isinstance(cur.source, Interface) and weight(v) == 1:
                    prev = cur
                    while prev is not None and prev.poly != v:
                        if self.polys[v]["steep"] and (prev.drop is not None or not self.polys[prev.poly]["steep"]):
                            break  # A bank or landing may restore the earlier face's ceiling.
                        prev = prev.previous
                    if prev is not None and prev.poly == v:
                        continue
                gate = self._clipped[u, v] if required is not None else self._crossings(u, v)
                if gate is None:
                    continue
                p, q = gate
                vweight = weight(v)
                for lo, hi, turn in cur.project(p, q):
                    source = cur.source if turn is None else PointSource(turn, cur.source.sample(turn)[0], w)
                    if steep:
                        zmax = cur.ceiling
                        allowed = height_interval(p, q, lo, hi, self.polys[u], zmax + 0.01, False)
                        if allowed is None:
                            continue
                        lo, hi = allowed
                    special = w != vweight or steep or (u, v) in slopes
                    if special:
                        left, right = lerp(p, q, lo), lerp(p, q, hi)
                        source = Interface(
                            source,
                            left,
                            right,
                            vweight,
                            self.polys[v] if (u, v) in slopes else None,
                            (self.polys[u], zmax + 0.01) if steep else None,
                        )
                    put(Window(v, source, gate, lo, hi, cur, None, special))
            for v, ledge, landing in self.drops.get(u, ()):
                if (corridor is None or (u, v) in corridor) and can_reach(cur, ledge[:2]):
                    span = math.dist(ledge[:2], landing[:2])
                    price = gen_nav.drop_cost(span, ledge[2] - landing[2]) if running else span
                    paid = cur.price(ledge[:2]) + price
                    put(Window(v, PointSource(landing[:2], paid, weight(v)), None, 0, 1, cur, (ledge, landing)))
        if end is None:
            return incumbent or (None, set(), False, math.inf)

        # Trace the chosen ray back through each portal. Every piece belongs to a named surface,
        # including horizontal-mode walks that cross a shore in the middle of a straight leg.
        steps, here, cur = [], tuple(b), end
        suffix = -math.inf
        while cur.previous is not None:
            prev = cur.previous
            if cur.drop is not None:
                ledge, landing = cur.drop
                steps.append((cur.poly, prev.poly, landing, here, False))
                steps.append((prev.poly, None, ledge, landing, True))
                here = ledge
                suffix = -math.inf
            else:
                xy = cur.crossing(here[:2], suffix)
                if (prev.poly, cur.poly) in slopes:
                    suffix = max(suffix, self.height(cur.poly, *here[:2]))
                else:
                    suffix = -math.inf
                point = (*xy, self.height(cur.poly, *xy))
                if cur.bank_shore is not None:
                    steps.extend(reversed(list(self._bank_steps(cur, point, here))))
                else:
                    steps.append((cur.poly, prev.poly, point, here, False))
                here = (*xy, self.height(prev.poly, *xy))
            cur = prev
        steps.append((cur.poly, None, tuple(a), here, False))
        steps.reverse()
        polys, points = [s], [tuple(a)]
        length, cost = 0.0, 0.0
        rises = set()
        wet = False
        run = []
        ceiling = math.inf
        for k, previous, first, last, drop in steps:
            if k != polys[-1]:
                polys.append(k)
            span = math.dist(first[:2], last[:2])
            length += span
            if not drop:
                wet = wet or (self.polys[k]["water"] and span > 0)
            if drop or not self.polys[k]["steep"]:
                run.clear()
                ceiling = math.inf
            else:
                edge = (previous, k)
                run.append(edge)
                entry_z = self.height(k, *first[:2])
                ceiling = min(ceiling, entry_z)
                exit_z = self.height(k, *last[:2])
                if exit_z > ceiling + 0.01:
                    missing = set(run).difference(slopes)
                    if missing:
                        rises.update(missing)
                    else:
                        raise ArithmeticError(f"Native corridor ascends a constrained steep run at {edge!r}")
            cost += (
                gen_nav.drop_cost(span, first[2] - last[2])
                if drop
                else span * (gen_nav.SWIM if self.polys[k]["water"] else 1.0)
            )
            if first != points[-1]:
                points.append(first)
            if last != points[-1]:
                points.append(last)
        return (
            Walk(length, sum(math.dist(p, q) for p, q in zip(points, points[1:], strict=False)), cost, points, polys),
            rises,
            wet,
            best,
        )


def load(map_id, tiles=None):
    return Reference(map_id, tiles)


def locate(graph, x, y, z):
    return graph.locate((x, y, z))


def path(graph, a, b):
    return graph.walk(a, b)


def tiles_around(a, b, pad=2):
    rows = sorted(int(32 - p[0] / gen_nav.T) for p in (a, b))
    cols = sorted(int(32 - p[1] / gen_nav.T) for p in (a, b))
    return [(r, c) for r in range(rows[0] - pad, rows[1] + pad + 1) for c in range(cols[0] - pad, cols[1] + pad + 1)]


def main():
    map_id, vals = int(sys.argv[1]), [float(v) for v in sys.argv[2:]]
    for n in range(0, len(vals), 6):
        a, b = tuple(vals[n : n + 3]), tuple(vals[n + 3 : n + 6])
        gen_nav.configure(map_id)
        walk = path(load(map_id, tiles_around(a, b)), a, b)
        print(f"{a} -> {b}: " + ("unreachable" if walk is None else f"{walk.length:.1f} yd ({len(walk.polys)} polys)"))


if __name__ == "__main__":
    main()
