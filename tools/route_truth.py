"""Ground truth for walking routes: route start and goal pairs on the shipped walking maps through the real planner
(tools/route_truth.lua, Path.FindSync) and check each against the raw navmesh the map was baked from
(tools/nav_reference.py). Writes tests/fixtures/route_truth.lua, which tests/route_truth_spec.lua reads.

    NAV_MM=<bake>/trinity0/mmaps NAV_MAPS=<extract>/maps python3 tools/route_truth.py [--rows R0 R1 --cols C0 C1]
        [--report FILE]

NAV_MM holds the raw tiles; its source.json names the build, recipe and any crop, and the recipe must be the shipped
map's. The pairs come from tile rows and cols R0..R1 x C0..C1: the bake's own crop by default, required for a whole-map
bake. NAV_MAPS supplies the matching original terrain and adjacent vmaps for validating falls.
Pairs are the in-game walls the fixture names, the issue routes, and --count pairs sampled on the raw navmesh in
the crop's inner tiles: tile seams, steep ground, cliffs, long and medium walks. Per pair:

- reference: the navmesh's walk (horizontal yards), false when it has none, and none at all for a pair whose route
  leaves the crop, whose end height is unknown or whose search passes WALK_LIMIT. Where the route's own segment walks
  join into a shorter native walk, that witness supplies the reference.
- every drawn segment: its ends must stand on a navmesh poly within the router's own ZTOL (Routing/PathGrid.lua), and
  the straight line between them must stay on the navmesh (Detour's raycast: poly to poly through shared edges, steep
  ground left no higher than it was entered). A line that leaves it is "bend" when the navmesh still joins its ends,
  with the extra yards, and "no-walk" when it does not: a false connection. A bend whose walk is longer than its
  chord x OCTILE plus a cell's diagonal is a "long bend" (BEND_SLACK), a false connection too. A drop is checked as a
  navmesh walk. A segment whose own search passes SEGMENT_LIMIT is "too-large": unjudged, so not proven clean.

The lower bound is tests/caves_cities_spec.lua's (walk_follow.lua): cost plus link credit below the walk less the
ends' offsets is shorter than the navmesh allows. The upper bound holds the drawn length, not the cost, to the octile
bound: cost carries water and other penalties, so a straight route through water would read as a missing shortcut.
"""

import argparse
import json
import math
import random
import re
import statistics
import subprocess
import sys
import tempfile
from functools import partial
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
sys.path.insert(0, str(ROOT / "tools" / "baker"))

import gen_nav  # noqa: E402
import nav_reference as ref  # noqa: E402
from baker.geometry import point_in_convex  # noqa: E402
from forked import workers  # noqa: E402
from nav_arrival import SearchTooLarge, Work  # noqa: E402

OUTPUT = ROOT / "tests" / "fixtures" / "route_truth.lua"
MAP = 0
T = gen_nav.T
ZTOL = float(re.search(r"^local ZTOL = (\d+)", (ROOT / "Routing/PathGrid.lua").read_text(), re.M)[1])
FALL = 14.57  # NAV_DROP_REACH, tools/baker/README.md: a landing farther down is beyond a safe drop
STEP = 2.0  # the player's step height, tools/baker/README.md
# The most portal crossings one reference walk may settle. The exact search multiplies over consecutive steep faces, so
# one pair could run for hours; a walk past this is left unjudged and counted. Most walks settle under a tenth of it.
WALK_LIMIT = 1_000_000
# The same for one drawn segment's own walk. A segment is short, so only the steep faces near it bound the cost, and its
# class decides a finding: at the reference's limit a real long bend (1.13 million crossings) went unjudged.
SEGMENT_LIMIT = 20_000_000

# Walls players met in game that the walking map routes through: (name, a, b, source). a and b stand either side.
WALLS = [
    ("stv-wall", (-11737.3, -975.1, 80.0), (-11737.3, -983.1, 80.0), "#1347 #1415"),
]
# Issue routes. A goal outside the crop leaves its pair unreferenced; its segments inside the crop are still checked.
ISSUES = [
    ("1347-darkshire-to-wall", (-11006.2, -1072.4, 52.0), (-11737.3, -983.1, 80.0)),
    ("1347-darkshire-to-stv", (-11006.2, -1072.4, 52.0), (-13051.0, -826.0, None)),
    ("1415-stv-to-redridge", (-11630.4, -975.6, 90.0), (-9602.2, -1903.7, None)),
    ("1415-stv-to-wall", (-11630.4, -975.6, 90.0), (-11737.3, -975.1, 80.0)),
]
# Sampled pairs per category, out of --count (scaled).
MIX = {"seam-x": 60, "seam-other": 25, "steep": 45, "cliff": 40, "long": 65, "medium": 65}


def tile_bounds(rows, cols):
    """(x0, x1, y0, y1) of tile rows and cols, inclusive."""
    return ((31 - rows[1]) * T, (32 - rows[0]) * T, (31 - cols[1]) * T, (32 - cols[0]) * T)


def inside(box, p):
    return box[0] <= p[0] < box[1] and box[2] <= p[1] < box[3]


class Truth:
    def __init__(self, rows, cols):
        self.rows, self.cols = rows, cols
        tiles = [(r, c) for r in range(self.rows[0], self.rows[1] + 1) for c in range(self.cols[0], self.cols[1] + 1)]
        gen_nav.configure(MAP)
        self.g = ref.load(MAP, tiles)
        self.crop = tile_bounds(self.rows, self.cols)
        self.inner = tile_bounds((self.rows[0] + 1, self.rows[1] - 1), (self.cols[0] + 1, self.cols[1] - 1))
        # Pieces of navmesh joined by portals or drops either way, to say when a pair's end stands apart from the rest.
        self.piece = self.g.weak_components()
        sizes = {}
        for root in self.piece.values():
            sizes[root] = sizes.get(root, 0) + 1
        self.sizes = sizes
        self.largest = max(sizes, key=sizes.get)

    def on(self, p):
        """The poly holding p's (x, y) nearest its height, as nav_reference.locate picks it, and that height gap;
        (None, inf) when none holds it."""
        x, y, z = p
        best = (None, math.inf)
        for k in self.g.cells.get((int(x // 8), int(y // 8)), ()):
            if point_in_convex(x, y, self.g.polys[k]["xy"]):
                d = abs(self.g.height(k, x, y) - z)
                if d < best[1]:
                    best = (k, d)
        return best

    def ray(self, start, p, q):
        """Detour's raycast from poly start at p toward q: the poly q's (x, y) is reached in, else None."""
        g, d = self.g, (q[0] - p[0], q[1] - p[1])
        cur, prev, z, seen = start, None, g.height(start, *p[:2]), set()
        while cur not in seen:
            seen.add(cur)
            poly = g.polys[cur]
            xy = poly["xy"]
            if point_in_convex(q[0], q[1], xy):
                return cur if not poly["steep"] or g.height(cur, *q[:2]) <= z + 0.01 else None
            n = len(xy)
            area = sum(xy[i][0] * xy[(i + 1) % n][1] - xy[(i + 1) % n][0] * xy[i][1] for i in range(n))
            t_exit = math.inf
            for i in range(n):
                (ax, ay), (bx, by) = xy[i], xy[(i + 1) % n]
                nx, ny = (by - ay, ax - bx) if area > 0 else (ay - by, bx - ax)
                den = nx * d[0] + ny * d[1]
                if den > 1e-12:
                    t_exit = min(t_exit, (nx * (ax - p[0]) + ny * (ay - p[1])) / den)
            if t_exit == math.inf:
                return None
            e = (p[0] + t_exit * d[0], p[1] + t_exit * d[1])
            if poly["steep"] and g.height(cur, *e) > z + 0.01:
                return None  # steep ground is left only below where the line came onto it (nav_reference.walk)
            ahead = (e[0] + d[0] * 1e-4, e[1] + d[1] * 1e-4)
            nxt = [
                w
                for w in g.adj.get(cur, ())
                if w in g.polys
                and w != prev
                and seg_dist(e, *g.portal[(cur, w)]) <= 0.01
                and abs(g.height(cur, *e) - g.height(w, *e)) <= gen_nav.PLAYER_STEP
            ]
            nxt.sort(key=lambda w: not point_in_convex(*ahead, g.polys[w]["xy"]))
            if not nxt:
                return None
            prev, cur = cur, nxt[0]
            entry = g.height(cur, *e)
            # Adjacent steep faces share a downhill ceiling until the ray reaches ordinary ground.
            z = min(z, entry) if poly["steep"] and g.polys[cur]["steep"] else entry
        return None

    def walk(self, a, b, limit, polys=None):
        """The navmesh's walk, or SearchTooLarge past limit crossings."""
        Work.done, Work.limit = 0, limit
        try:
            return self.g.walk(a, b, polys)
        finally:
            Work.limit = math.inf

    def segment(self, p, q, jump):
        """("on-mesh" | "drop" | "bend" | "no-walk" | "outside" | "too-large", the navmesh walk's length, whether an end
        is off the navmesh)."""
        if not (inside(self.crop, p) and inside(self.crop, q)):
            return "outside", math.inf, False
        (kp, dp), (kq, dq) = self.on(p), self.on(q)
        off = dp > ZTOL or dq > ZTOL
        if not (jump or off) and self.ray(kp, p, q) == kq:
            return "on-mesh", math.dist(p[:2], q[:2]), False
        # An end off the navmesh is located as nav_reference does, on the nearest poly.
        try:
            walk = self.walk(p, q, SEGMENT_LIMIT, None if off else (kp, kq))
        except SearchTooLarge:
            return "too-large", math.inf, off
        if walk is None:
            return "no-walk", math.inf, off
        return ("drop" if jump else "bend"), walk.length, off

    def chained(self, a, b, points, walks):
        """The route's own segment walks joined into one walk from a to b, when they make one: every segment a
        navmesh walk with both ends on the navmesh, the route ending at b, and no joint on steep ground (whose way out
        depends on the height the walk came onto it at, which a segment's walk starts afresh)."""
        if None in walks or math.dist(points[-1][:2], b[:2]) > 0.01 or math.dist(points[0][:2], a[:2]) > 0.01:
            return None
        if any(self.g.polys[self.on(p)[0]]["steep"] for p in points[1:-1]):
            return None
        return sum(walks)

    def reference(self, a, b, points):
        """The navmesh's shortest walk, False when it has none, None when the crop or WALK_LIMIT leaves it unjudged."""
        if a[2] is None or b[2] is None or not all(inside(self.crop, p) for p in [a, b, *points]):
            return None
        try:
            walk = self.walk(a, b, WALK_LIMIT)
        except SearchTooLarge:
            return None
        return False if walk is None else walk.length


def seg_dist(p, a, b):
    ax, ay = a[:2]
    bx, by = b[:2]
    L = (bx - ax) ** 2 + (by - ay) ** 2
    t = 0.0 if L == 0 else max(0.0, min(1.0, ((p[0] - ax) * (bx - ax) + (p[1] - ay) * (by - ay)) / L))
    return math.hypot(ax + t * (bx - ax) - p[0], ay + t * (by - ay) - p[1])


class Sampler:
    def __init__(self, truth, seed):
        self.t, self.rng = truth, random.Random(seed)
        g = truth.g
        # Ends stand on ground a player stands on: steep ground is only slid down (nav_reference.walk), so an end on
        # it would judge the slope's own rule, not the route. The steep category puts the slope between the ends.
        self.keys = sorted(k for k, p in g.polys.items() if inside(truth.inner, p["plane"][:2]) and not p["steep"])
        flat = set(self.keys)
        self.foot = sorted({w for k, p in g.polys.items() if p["steep"] for w in g.adj.get(k, ()) if w in flat})

    def point(self, key):
        """A uniform point on poly key, at its height."""
        pts = self.t.g.polys[key]["xy"]
        tris = [(pts[0], pts[i], pts[i + 1]) for i in range(1, len(pts) - 1)]
        areas = [abs((b[0] - a[0]) * (c[1] - a[1]) - (c[0] - a[0]) * (b[1] - a[1])) for a, b, c in tris]
        a, b, c = self.rng.choices(tris, weights=[w + 1e-9 for w in areas])[0]
        u, v = self.rng.random(), self.rng.random()
        if u + v > 1:
            u, v = 1 - u, 1 - v
        x, y = a[0] + u * (b[0] - a[0]) + v * (c[0] - a[0]), a[1] + u * (b[1] - a[1]) + v * (c[1] - a[1])
        return (round(x, 1), round(y, 1), round(self.t.g.height(key, x, y), 1))

    def any(self, pool=None, test=lambda p: True):
        for _ in range(10000):
            p = self.point(self.rng.choice(pool or self.keys))
            if inside(self.t.inner, p) and test(p):
                return p
        raise SystemExit("no sample satisfies the category")

    def near(self, a, lo, hi, test=lambda p: True):
        """A navmesh point lo to hi yards from a (horizontally) that passes test."""
        g = self.t.g
        r = int(hi // 8) + 1
        cand = sorted(
            {
                k
                for dx in range(-r, r + 1)
                for dy in range(-r, r + 1)
                for k in g.cells.get((int(a[0] // 8) + dx, int(a[1] // 8) + dy), ())
                if not g.polys[k]["steep"]
            }
        )
        for _ in range(400):
            p = self.point(self.rng.choice(cand))
            if lo <= math.dist(a[:2], p[:2]) <= hi and inside(self.t.inner, p) and test(p):
                return p
        return None

    def pairs(self, count):
        out, mix = [], {k: round(v * count / sum(MIX.values())) for k, v in MIX.items()}
        inner = self.t.inner
        row_seams = [r * T for r in range(-40, 40) if inner[0] <= r * T <= inner[1]]
        col_seams = [c * T for c in range(-40, 40) if inner[2] <= c * T <= inner[3]]
        main_seam = (32 - 54) * T  # x = -11733.33, the seam beside the STV wall

        def add(kind, make):
            n = 0
            while n < mix[kind]:
                ab = make()
                if ab:
                    n += 1
                    out.append((f"{kind}-{n}", kind, *ab))

        def seam(axis, at):
            def make():
                a = self.any(test=lambda p: 0 < abs(p[axis] - at) <= 40)
                side = a[axis] < at
                b = self.near(a, 15, 120, lambda p: (p[axis] < at) != side and abs(p[axis] - at) <= 40)
                return b and (a, b)

            return make

        add("seam-x", seam(0, main_seam))
        others = [(0, s) for s in row_seams if abs(s - main_seam) > 1] + [(1, s) for s in col_seams]
        add("seam-other", lambda: seam(*self.rng.choice(others))())

        def steep():
            a = self.any(self.foot)  # beside steep ground, above or below it
            b = self.near(a, 15, 150)
            return b and ((a, b) if self.rng.random() < 0.5 else (b, a))

        add("steep", steep)

        def cliff():
            # Half the drops a player survives (a step to a safe fall), half beyond one; either way round.
            fall = self.rng.random() < 0.5
            a = self.any()
            b = self.near(a, 8, 40, lambda p: (STEP < a[2] - p[2] <= FALL) if fall else a[2] - p[2] > FALL)
            return b and ((a, b) if self.rng.random() < 0.5 else (b, a))

        add("cliff", cliff)
        add("long", lambda: (lambda a: (b := self.near(a, 400, 1100)) and (a, b))(self.any()))
        add("medium", lambda: (lambda a: (b := self.near(a, 20, 300)) and (a, b))(self.any()))
        return out


def planner(pairs):
    """tools/route_truth.lua's rows for (name, a, b) pairs, by name."""
    with tempfile.NamedTemporaryFile("w", suffix=".txt") as f:
        for name, a, b in pairs:
            f.write(" ".join([name, str(MAP), *("-" if v is None else f"{v}" for v in (*a, *b))]) + "\n")
        f.flush()
        done = subprocess.run(
            ["luajit", "tools/route_truth.lua", f.name], cwd=ROOT, capture_output=True, text=True, check=True
        )
    rows = {}
    for line in done.stdout.splitlines():
        name, sa, sb, cost, drawn, credit, slack, fol, pts = (line.split("\t") + [""])[:9]
        points = []
        for tok in pts.split():
            v = tok.split(",")
            points.append(((float(v[0]), float(v[1]), float(v[2])), len(v) > 3))
        rows[name] = {
            "stands": tuple({"true": True, "false": False, "nil": None}[v] for v in (sa, sb)),
            "cost": None if cost == "-" else float(cost),
            "drawn": None if drawn == "-" else float(drawn),
            "credit": None if credit == "-" else float(credit),
            "slack": float(slack),
            "follow": fol,
            "points": points,
        }
    return rows


OCTILE = 1 / math.cos(math.pi / 8)  # tests/walk_follow.lua
# A drawn point is its cell's centre and stands for anywhere in the cell, so each end of a step can sit up to half the
# cell's diagonal from the ground the step joins; the router charges the step its octile chord. A navmesh walk longer
# than chord * OCTILE + BEND_SLACK is more than the cells' own extent explains: the step goes through what the navmesh
# walks round (a long bend), a false connection as a no-walk segment is.
BEND_SLACK = gen_nav.CS * math.sqrt(2)


def verdict(r, reference):
    """The pair's verdict by walk_follow's bounds on the live route: "no-navmesh-walk" and "shorter" are false
    connections (a), "missing-shortcut" is (c)."""
    if r["cost"] is None:
        return "both-none" if reference is False else "no-route"
    if False in r["stands"]:
        return "end-off-map"  # the router snapped an end onto other ground: no walk from the point itself to judge
    if reference is None:
        return "unreferenced"
    if reference is False:
        return "no-navmesh-walk"
    slack = r["slack"]
    if r["cost"] + r["credit"] < reference - slack:
        return "shorter"
    if r["drawn"] > reference * OCTILE + slack:
        return "missing-shortcut"
    return "ok"


def lua(v):
    if v is None:
        return "nil"
    if v is False or v is True:
        return str(v).lower()
    if isinstance(v, str):
        return json.dumps(v)
    if isinstance(v, float):
        return "math.huge" if v == math.inf else f"{v:.2f}".rstrip("0").rstrip(".")
    return str(v)


def judge(truth, name, kind, a, b, r):
    """One pair's reference, segment classes and verdict for the planner's row r."""
    pts = [p for p, _ in r["points"]]
    reference = truth.reference(a, b, pts)
    segs, worst, nowalk, longbend, walks, causes = {}, None, [], [], [], set()
    for end in (a, b):
        k = truth.on(end)[0] if end[2] is not None else None
        if k is not None and truth.piece[k] != truth.largest:
            causes.add("an end on a navmesh islet")
    for i in range(1, len(r["points"])):
        (p, jump), (q, _) = r["points"][i - 1], r["points"][i]
        cls, length, off = truth.segment(p, q, jump)
        walks.append(None if off or length == math.inf else length)
        segs[cls] = segs.get(cls, 0) + 1
        if off:
            segs["off-mesh"] = segs.get("off-mesh", 0) + 1
        chord = math.dist(p[:2], q[:2])
        extra = length - chord
        if cls == "bend" and length > chord * OCTILE + BEND_SLACK:
            longbend.append((p, q))
            segs["long-bend"] = segs.get("long-bend", 0) + 1
            causes.add("long bend: a step the navmesh joins only by a walk longer than its cells explain")
        if cls == "no-walk":
            nowalk.append((p, q))
            causes.add("no-walk at a route end" if i in (1, len(r["points"]) - 1) else "no-walk inside the route")
            if off:
                causes.add("no-walk with a drawn point off the navmesh")
            else:
                kp, kq = truth.on(p)[0], truth.on(q)[0]
                try:
                    # The reverse only names a cause, so it keeps the lower limit.
                    back = truth.walk(q, p, WALK_LIMIT, (kq, kp))
                except SearchTooLarge:
                    causes.add("no-walk one way, the reverse search is too large")
                    continue
                if back is None:
                    causes.add("no-walk either way")
                elif truth.g.polys[kp]["steep"] or truth.g.polys[kq]["steep"]:
                    causes.add("no-walk up steep ground, the reverse walks")
                else:
                    causes.add("no-walk one way, no steep end (a drop climbed)")
        elif cls == "bend" and (worst is None or extra > worst[0]):
            worst = (extra, p, q)
    # The segment witnesses can supply a shorter continuous native walk between the same endpoints.
    chain = truth.chained(a, b, pts, walks) if reference is not None and pts else None
    chained = chain is not None and (reference is False or chain < reference)
    if chained:
        reference = chain
    v = by_length = verdict(r, reference)
    if v in ("no-navmesh-walk", "shorter") or (nowalk or longbend) and v in ("ok", "missing-shortcut", "unreferenced"):
        v = "false-connection"
    if v == "false-connection" and not (nowalk or longbend):
        causes.add("every segment walks, the route is shorter")
    return dict(
        name=name,
        kind=kind,
        a=a,
        b=b,
        r=r,
        ref=reference,
        segs=segs,
        worst=worst,
        nowalk=nowalk,
        verdict=v,
        by_length=by_length,
        chained=chained,
        causes=causes,
    )


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--count", type=int, default=300)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--report", type=Path, help="also write the scoreboard and every finding as Markdown")
    ap.add_argument("--rows", nargs=2, type=int, help="tile rows of the pairs (default: the bake's crop)")
    ap.add_argument("--cols", nargs=2, type=int, help="tile cols of the pairs (default: the bake's crop)")
    ap.add_argument("--jobs", type=int, default=1, help="pairs judged at once, each in its own process")
    args = ap.parse_args()
    source = json.loads((Path(gen_nav.MM) / "source.json").read_text())
    header = (ROOT / "Nav/Nav0.lua").read_text()[:600]
    if source["recipe"] not in header or source["build"] not in header:
        raise SystemExit("NAV_MM is not the bake the shipped map 0 came from (build or recipe differs)")
    tile_rows, tile_cols = args.rows or source["rows"], args.cols or source["cols"]
    if tile_rows is None or tile_cols is None:
        raise SystemExit("a whole-map bake needs --rows and --cols")
    for want, have in ((tile_rows, source["rows"]), (tile_cols, source["cols"])):
        if have is not None and not have[0] <= want[0] <= want[1] <= have[1]:
            raise SystemExit(f"tiles {want} lie outside the bake's crop {have}")
    truth = Truth(tile_rows, tile_cols)
    sampled = Sampler(truth, args.seed).pairs(args.count)
    cases = [(n, "wall", a, b) for n, a, b, _ in WALLS] + [(n + "-back", "wall", b, a) for n, a, b, _ in WALLS]
    cases += [(n, "issue", a, b) for n, a, b in ISSUES] + sampled
    rows = planner([(n, a, b) for n, _, a, b in cases])

    with workers(args.jobs, partial(judge, truth)) as each:
        results = []
        for x in each((*case, rows[case[0]]) for case in cases):
            print(
                x["name"],
                x["verdict"],
                x["ref"],
                x["r"]["cost"],
                x["r"]["drawn"],
                x["segs"],
                file=sys.stderr,
                flush=True,
            )
            results.append(x)

    write_fixture(source, truth, results)
    if args.report:
        args.report.write_text(report(source, truth, results))


SEGS = ("on-mesh", "drop", "bend", "no-walk", "off-mesh", "outside", "long-bend", "too-large")
# One per segment; off-mesh and long-bend overlap them.
CLASSES = ("on-mesh", "drop", "bend", "no-walk", "outside", "too-large")


def write_fixture(source, truth, results):
    out = [
        "-- Generated by tools/route_truth.py - do not edit.",
        "-- rule-ignore: file-size-no-growth - generated data, one row per pair",
        f"-- References: tools/nav_reference.py over the raw navmesh tiles of build {source['build']}, recipe "
        f"{source['recipe'][:12]}, map {MAP} rows {truth.rows} cols {truth.cols}.",
        "-- build and recipe: the bake the references come from, which Nav/Nav0.lua must name.",
        "-- crop = { x0, x1, y0, y1 }; walls = { { name, x1, y1, z1, x2, y2, z2, source } }; pairs = { { name, kind,",
        "-- x1, y1, z1, x2, y2, z2, reference (the navmesh's walk, or the route's own segment walks where they join",
        "-- into a shorter one; false: no navmesh walk, nil: unjudged), cost and segments (on-mesh,",
        "-- drop, bend, no-walk, off-mesh, outside, long-bend, too-large) of the route the generator checked } }",
        "-- stylua: ignore",
        "return {",
        f"\tmap = {MAP},",
        f"\tbuild = {lua(source['build'])},",
        f"\trecipe = {lua(source['recipe'])},",
        "\tcrop = { " + ", ".join(lua(round(v, 2)) for v in truth.crop) + " },",
        "\twalls = {",
    ]
    for name, a, b, src in WALLS:
        out.append("\t\t{ " + ", ".join(lua(v) for v in (name, *a, *b, src)) + " },")
    out += ["\t},", "\tpairs = {"]
    for x in results:
        segs = "{ " + ", ".join(str(x["segs"].get(s, 0)) for s in SEGS) + " }"
        vals = (x["name"], x["kind"], *x["a"], *x["b"], x["ref"], x["r"]["cost"])
        out.append("\t\t{ " + ", ".join(lua(v) for v in vals) + ", " + segs + " },")
    out += ["\t},", "}", ""]
    OUTPUT.write_text("\n".join(out))


def report(source, truth, results):
    kinds = ["wall", "issue", *MIX]
    lines = [
        f"Build {source['build']}, recipe {source['recipe'][:12]}, map {MAP} crop rows {truth.rows} cols {truth.cols}.",
        "",
        "| kind | pairs | ok | false conn. | no navmesh walk | shorter | segments only | missing shortcut | no route | "
        "both none | end off map | unjudged | chained ref. | ratio median | ratio p90 | ratio max | segments | bend | "
        "long bend | no-walk | off-mesh | too large |",
        "|" + "---|" * 22,
    ]
    for kind in [*kinds, "all"]:
        xs = [x for x in results if kind in ("all", x["kind"])]
        ratios = sorted(
            x["r"]["drawn"] / x["ref"]
            for x in xs
            if x["ref"] and x["r"]["drawn"] is not None and x["verdict"] != "end-off-map"
        )
        seg = lambda s, xs=xs: sum(x["segs"].get(s, 0) for x in xs)  # noqa: E731
        count = lambda v, xs=xs: sum(x["verdict"] == v for x in xs)  # noqa: E731
        length = lambda v, xs=xs: sum(x["by_length"] == v for x in xs)  # noqa: E731
        false = count("false-connection")
        lines.append(
            f"| {kind} | {len(xs)} | {count('ok')} | {false} | {length('no-navmesh-walk')} | {length('shorter')} | "
            f"{false - length('no-navmesh-walk') - length('shorter')} | {count('missing-shortcut')} | "
            f"{count('no-route')} | {count('both-none')} | {count('end-off-map')} | {count('unreferenced')} | "
            f"{sum(x['chained'] for x in xs)} | "
            + (
                f"{statistics.median(ratios):.3f} | {ratios[math.ceil(0.9 * len(ratios)) - 1]:.3f} | {ratios[-1]:.3f}"
                if ratios
                else "- | - | -"
            )
            + f" | {sum(seg(c) for c in CLASSES)} | {seg('bend')} | {seg('long-bend')} | {seg('no-walk')} | "
            f"{seg('off-mesh')} | {seg('too-large')} |"
        )
    flagged = [x for x in results if x["verdict"] == "false-connection"]
    lines += [
        "",
        f"What the {len(flagged)} false connections show (a pair can show several):",
        "",
        "| cause | pairs |",
        "|---|---|",
    ]
    tally = {}
    for x in flagged:
        for c in x["causes"]:
            tally[c] = tally.get(c, 0) + 1
    lines += [f"| {c} | {n} |" for c, n in sorted(tally.items(), key=lambda t: -t[1])]
    lines += [
        "",
        f"The largest navmesh piece holds {truth.sizes[truth.largest]} of {len(truth.g.polys)} polys.",
    ]
    lines += [
        "",
        "| pair | verdict | reference | cost | drawn | segments | first no-walk segment | worst bend |",
        "|---|---|---|---|---|---|---|---|",
    ]
    fmt = lambda p: "(" + ", ".join(f"{c:.1f}" for c in p) + ")"  # noqa: E731
    for x in results:
        if x["verdict"] in ("ok", "unreferenced") and x["kind"] not in ("wall", "issue") and not x["nowalk"]:
            continue
        w = x["worst"]
        ref_s = "none" if x["ref"] is False else "-" if x["ref"] is None else f"{x['ref']:.1f}"
        lines.append(
            f"| {x['name']} {fmt(x['a'])} -> {fmt(x['b'][:2])} | {x['verdict']} | {ref_s} | {x['r']['cost']} | "
            f"{x['r']['drawn']} | "
            + ", ".join(f"{k} {v}" for k, v in sorted(x["segs"].items()))
            + f" | {fmt(x['nowalk'][0][0]) + ' -> ' + fmt(x['nowalk'][0][1]) if x['nowalk'] else ''}"
            + f" | {f'{w[0]:.1f} yd {fmt(w[1])} -> {fmt(w[2])}' if w else ''} |"
        )
    return "\n".join(lines) + "\n"


if __name__ == "__main__":
    main()
