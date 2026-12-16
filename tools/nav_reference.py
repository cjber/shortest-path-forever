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
from dataclasses import dataclass
from itertools import count, pairwise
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
from nav_arrival import Interface, PointSource, Window, crossing, dominates  # noqa: E402


def _clamp_fractions(faces, gate):
    fractions = {0.0, 1.0}
    for face in faces:
        cx, cy, cz, gx, gy = face["plane"]
        z0, z1 = (cz + gx * (x - cx) + gy * (y - cy) for x, y in gate)
        if z0 != z1:
            fractions.update((z - z0) / (z1 - z0) for z in face.get("zs", ()) if min(z0, z1) < z < max(z0, z1))
    return sorted(fractions)


def bank_landings(dry, bank, gate):
    """Native points where a swimmer can reset the ceiling between uphill dry pieces."""
    p, q = gate
    fractions = _clamp_fractions((dry, bank), gate)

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
        """Maximal closed segments where the clamped faces are within a player step."""
        # Use identical world coordinates for reciprocal copies of the same side.
        p, q = sorted(tuple(v[:2]) for v in self.portal[u, w])
        step = gen_nav.PLAYER_STEP

        def difference(t):
            xy = lerp(p, q, t)
            return self.height(u, *xy) - self.height(w, *xy)

        def boundary(bad, good, outside, inside):
            limit = math.copysign(step, outside)
            if inside == limit:
                return good
            if abs(limit - inside) < abs(limit - outside):
                cut = good + (bad - good) * ((limit - inside) / (outside - inside))
            else:
                cut = bad + (good - bad) * ((limit - outside) / (inside - outside))

            # The affine root can round outside the half-space at world XY.
            def fits(t):
                return difference(t) <= step if outside > 0 else difference(t) >= -step

            if fits(cut):
                return cut
            bad = cut
            while True:
                mid = (bad + good) / 2
                if mid == bad or mid == good:
                    return good
                if fits(mid):
                    good = mid
                else:
                    bad = mid

        cuts = _clamp_fractions((self.polys[u], self.polys[w]), (p, q))
        spans = []
        for (left, dl), (right, dr) in pairwise((t, difference(t)) for t in cuts):
            if min(dl, dr) > step or max(dl, dr) < -step:
                continue
            lo = boundary(left, right, dl, dr) if abs(dl) > step else left
            hi = boundary(right, left, dr, dl) if abs(dr) > step else right
            if lo <= hi:
                if spans and spans[-1][1] == lo:
                    spans[-1] = spans[-1][0], hi
                else:
                    spans.append((lo, hi))
        return tuple((lerp(p, q, lo), lerp(p, q, hi)) for lo, hi in spans)

    def _index_reachability(self):
        """Contract reciprocal nonsteep portals. Directional drops and steep polygons remain directed."""
        roots = {k: k for k in self.polys}

        def root(k):
            while roots[k] != k:
                roots[k] = roots[roots[k]]
                k = roots[k]
            return k

        for (u, v), gates in self._clipped.items():
            if gates and self._clipped.get((v, u)):
                if not self.polys[u]["steep"] and not self.polys[v]["steep"]:
                    a, b = root(u), root(v)
                    roots[max(a, b)] = min(a, b)
        self._parts = {k: root(k) for k in roots}
        reverse = {}
        for (u, v), gates in self._clipped.items():
            a, b = self._parts[u], self._parts[v]
            if a == b:
                continue
            for gate in gates:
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

    def _bank_shore(self, cur, v, gate):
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
        if gate != cur.gate:
            return None
        # A directed cross-tile portal can lie on a different native line than its reverse.
        forward, reverse = self.portal[u, v], self.portal[v, u]
        if forward != reverse and forward != reverse[::-1]:
            return None
        cache = self._bank_landings
        dry, bank = (u, v) if a["steep"] else (v, u)
        key = dry, bank, gate
        if key not in cache:
            cache[key] = bank_landings(self.polys[dry], self.polys[bank], gate)
        return cache[key]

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
                key = child.previous.poly, child.poly, child.gate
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
            elif not any(c is cur for c in entries[cur.previous.poly, u, cur.gate]):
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
                gates = self._clipped[u, v] if required is not None else self._crossings(u, v)
                for gate in gates:
                    if w != weight(v) and (landings := self._bank_shore(cur, v, gate)) is not None:
                        # Along a common shore the dry chord attains the minimum weight. A wet
                        # landing resets the ceiling whenever a dry uphill piece would exceed it.
                        # Further consecutive excursions can be combined by triangle inequality.
                        if cur.previous.bank_shore is not None and cur.previous.previous.bank_shore is not None:
                            continue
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
                    p, q = gate
                    vweight = weight(v)
                    projections = cur.project(p, q)
                    if p == q and cur.gate is not None and not cur.interface:
                        # A singleton can lie exactly on a visibility boundary. It has no
                        # open interval to project, but the path via this window still exists.
                        projections = ((0.0, 1.0, cur.crossing(p)),)
                    for lo, hi, turn in projections:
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
