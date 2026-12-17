"""Continuous arrival costs and visible intervals on native navigation portals."""

import math
from bisect import bisect_left, bisect_right, insort
from dataclasses import dataclass

from baker.geometry import height, height_interval, lerp

# A crossing is settled once its cost is proved within this many yards of the portal's minimum and the next step moves
# it no farther. Searching on to the last bit multiplies over every nested portal.
CERTIFIED = 1e-9
FLAT = 1e-13  # yards a minimum can still fall over the whole bracket when its slope is only rounding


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
        self.free = None
        self.coupled = isinstance(before, Interface) and (
            before.coupled or (before.face is not None and face is not None)
        )

    def sample(self, dest):
        return self.conditioned(dest, -math.inf)[:4]

    def carries(self):
        """Whether the face before this one shares its ceiling."""
        return self.face is not None and isinstance(self.before, Interface) and self.before.face is not None

    def unlimited(self):
        """This run of steep faces without its ceiling."""
        if self.free is None:
            before = self.before.unlimited() if self.carries() else self.before
            self.free = Interface(before, self.p, self.q, self.weight, None, self.exit_limit)
        return self.free

    def under_ceiling(self, dest, suffix):
        """The unlimited run's sample when its own crossings keep the ceiling, which makes it the limited optimum too;
        else None. It ignores the required height, so it stays cached as the destination's height changes."""
        sample = self.unlimited().sample(dest)
        if math.isfinite(sample[0]):
            run, to, required = self, dest, suffix
            while True:
                required = max(required, height(run.face, *to))
                to = run.unlimited().sample(to)[2]
                if height(run.face, *to) + 0.01 < required:
                    return None
                if not run.carries():
                    break
                run = run.before
        return *sample, 0

    def conditioned(self, dest, suffix):
        """Return the ordinary arrival sample and its marginal cost per yard of required
        downstream height. All contiguous steep faces must support that same ceiling."""
        key = dest if suffix == -math.inf else (dest, suffix)
        cached = self.samples.get(key)
        if cached is not None:
            return cached
        if self.face is not None and (sample := self.under_ceiling(dest, suffix)) is not None:
            if len(self.samples) >= 32:
                self.samples.clear()
            self.samples[key] = sample
            return sample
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

        carry = self.carries()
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
        low = high = result = None  # at() on the left and right of the minimum
        # For a new destination the prefix cost and gradient at each cached
        # crossing are unchanged. Their monotone directional derivatives bracket
        # the new minimizer before any recursive function evaluation.
        first = bisect_left(self.fractions, lo)
        stop = bisect_right(self.fractions, hi)
        while first < stop:
            i = (first + stop) // 2
            f = self.fractions[i]
            trial = at(f)
            if trial[0] < 0:
                lo, low = f, trial
                first = i + 1
            elif trial[0] > 0:
                hi, high = f, trial
                stop = i
            else:
                result = trial
                break
        if result is not None:
            pass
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
            extent = math.hypot(self.dx, self.dy)
            previous_width = math.inf
            turn = 0
            if low and high:
                f = lo - low[0] * (hi - lo) / (high[0] - low[0])
            else:
                # The run crosses near where it would without its ceiling, or exactly at the end that ceiling sets.
                near = self.unlimited().sample(dest)[2] if self.face is not None else lerp(p, q, (lo + hi) / 2)
                f = ((near[0] - p[0]) * self.dx + (near[1] - p[1]) * self.dy) / extent**2 if extent else lo
                f = max(lo, min(hi, f))
                if low and f == lo:
                    f = hi
                elif high and f == hi:
                    f = lo
            while True:
                result = at(f)
                slope, second = result[:2]
                if slope == 0 or (slope > 0 and f <= domain_lo) or (slope < 0 and f >= domain_hi):
                    break
                if slope < 0:
                    lo, low = f, result
                else:
                    hi, high = f, result
                width = hi - lo
                newton = nxt = f - slope / second if second > 0 else math.inf
                if low and high:
                    # The tangents at both ends of the bracket bound the convex cost from below where they meet.
                    rise = high[4][0] - low[4][0]
                    meet = lo + (high[0] * width - rise) / (high[0] - low[0])
                    gap = min(0, rise) - low[0] * (meet - lo)
                    step = min(abs(newton - f), abs(meet - f), width) * extent
                    # Tangents that miss the bracket show a step in the cost: a face's floor height covers a stretch of
                    # its portal, and that whole stretch closes once the destination rises above the floor.
                    stepped = not lo <= meet <= hi
                    # A step off the bracket marks a kink, and a coupled run can have missing second derivatives at a
                    # switch of binding face. There, take in turn the tangents' meeting point, which lands on a kink,
                    # the slopes' secant and the midpoint.
                    if stepped:
                        nxt = math.inf
                    elif not lo < newton < hi or (self.coupled and width > previous_width / 2):
                        nxt = (meet, lo - low[0] * width / (high[0] - low[0]), math.inf)[turn % 3]
                        turn += 1
                    previous_width = width
                else:
                    gap, step = abs(slope) * width, abs(newton - f) * extent
                if max(gap, step) <= CERTIFIED or abs(slope) * width <= FLAT:
                    break
                if not lo < nxt < hi:
                    # An end no step has reached yet may be the minimum itself.
                    nxt = hi if slope < 0 and not high else lo if slope > 0 and not low else (lo + hi) / 2
                if lerp(p, q, nxt) == lerp(p, q, f):
                    break
                f = nxt
            # At a step the minimum is the cheaper side, whichever side the search ended on.
            for side, sided in ((lo, low), (hi, high)):
                if sided and sided[4][0] < result[4][0] - CERTIFIED:
                    f, result = side, sided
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
