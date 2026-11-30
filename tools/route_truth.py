"""Ground truth for walking routes: route start and goal pairs on the shipped walking maps through the real planner
(tools/route_truth.lua, Path.FindSync) and check each against the raw navmesh the map was baked from
(tools/nav_reference.py). Writes tests/fixtures/route_truth.lua, which tests/route_truth_spec.lua reads.

    NAV_MM=<bake>/trinity0/mmaps python3 tools/route_truth.py [--count 300] [--seed 1] [--report FILE]

NAV_MM holds a crop's raw tiles; its source.json names the build, recipe and crop, and the recipe must be the shipped
map's. Pairs are the in-game walls the fixture names, the issue routes, and --count pairs sampled on the raw navmesh in
the crop's inner tiles: tile seams, steep ground, cliffs, long and medium walks. Per pair:

- reference: the navmesh's shortest walk (horizontal yards), false when it has none; a pair whose route leaves the
  crop has none, as the crop's navmesh cannot judge it.
- every drawn segment: its ends must stand on a navmesh poly within the router's own ZTOL (Routing/PathGrid.lua), and
  the straight line between them must stay on the navmesh (Detour's raycast: poly to poly through shared edges, steep
  ground left no higher than it was entered). A line that leaves it is "bend" when the navmesh still joins its ends,
  with the extra yards, and "no-walk" when it does not: a false connection. A drop is checked as a navmesh walk.

The spec applies the lower and upper bounds tests/caves_cities_spec.lua uses (walk_follow.lua) to the live route.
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
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
sys.path.insert(0, str(ROOT / "tools" / "baker"))

import gen_nav  # noqa: E402
import nav_reference as ref  # noqa: E402
from baker.geometry import point_in_convex  # noqa: E402

OUTPUT = ROOT / "tests" / "fixtures" / "route_truth.lua"
MAP = 0
T = gen_nav.T
ZTOL = float(re.search(r"^local ZTOL = (\d+)", (ROOT / "Routing/PathGrid.lua").read_text(), re.M)[1])
FALL = 14.57  # NAV_DROP_REACH, tools/baker/README.md: a landing farther down is beyond a safe drop
STEP = 2.0  # the player's step height, tools/baker/README.md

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
    def __init__(self, source):
        self.rows, self.cols = source["rows"], source["cols"]
        tiles = [(r, c) for r in range(self.rows[0], self.rows[1] + 1) for c in range(self.cols[0], self.cols[1] + 1)]
        gen_nav.configure(MAP)
        self.g = ref.load(MAP, tiles)
        self.crop = tile_bounds(self.rows, self.cols)
        self.inner = tile_bounds((self.rows[0] + 1, self.rows[1] - 1), (self.cols[0] + 1, self.cols[1] - 1))

    def on(self, p):
        """Every poly holding p's (x, y) within the planner's standing tolerance of its height, nearest first, and the
        nearest gap of any poly holding it (inf when none does)."""
        x, y, z = p
        held = sorted(
            (abs(self.g.height(k, x, y) - z), k)
            for k in self.g.cells.get((int(x // 8), int(y // 8)), ())
            if point_in_convex(x, y, self.g.polys[k]["xy"])
        )
        return [k for d, k in held if d <= ZTOL], held[0][0] if held else math.inf

    def ray(self, start, p, q):
        """Detour's raycast from poly start at p toward q: the poly q's (x, y) is reached in, else None."""
        g, d = self.g, (q[0] - p[0], q[1] - p[1])
        cur, prev, z, seen = start, None, p[2], set()
        while cur not in seen:
            seen.add(cur)
            poly = g.polys[cur]
            xy = poly["xy"]
            if point_in_convex(q[0], q[1], xy):
                return cur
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
                if w in g.polys and w != prev and seg_dist(e, *g.portal[(cur, w)]) <= 0.01  # nav_reference's seam
            ]
            nxt.sort(key=lambda w: not point_in_convex(*ahead, g.polys[w]["xy"]))
            if not nxt:
                return None
            prev, cur = cur, nxt[0]
            z = g.height(cur, *e)
        return None

    def segment(self, p, q, jump):
        """("on-mesh" | "drop" | "bend" | "no-walk" | "outside", extra yards, whether an end is off the navmesh).

        A drawn point stands on any poly within the planner's tolerance of its height (an overlapping islet as well as
        the ground under it), so the segment is joined when any pair of them is."""
        if not (inside(self.crop, p) and inside(self.crop, q)):
            return "outside", 0.0, False
        (ps, dp), (qs, dq) = self.on(p), self.on(q)
        off = dp > ZTOL or dq > ZTOL
        if off:
            walks = [self.g.walk(p, q)]  # an end off the navmesh is located as nav_reference does, on the nearest poly
        else:
            if not jump and any(kp == kq or self.ray(kp, p, q) == kq for kp in ps for kq in qs):
                return "on-mesh", 0.0, False
            walks = [self.g.walk(p, q, (kp, kq)) for kp in ps for kq in qs]
        walks = [w.length for w in walks if w is not None]
        if not walks:
            return "no-walk", math.inf, off
        return ("drop" if jump else "bend"), max(0.0, min(walks) - math.dist(p[:2], q[:2])), off

    def reference(self, a, b, points):
        """The navmesh's shortest walk, False when it has none, None when the crop cannot judge the pair."""
        if a[2] is None or b[2] is None or not all(inside(self.crop, p) for p in [a, b, *points]):
            return None
        walk = self.g.walk(a, b)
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


def verdict(r, reference):
    """Pair verdicts: (a) false connection, (c) missing shortcut, by walk_follow's bounds on the live route."""
    if r["cost"] is None:
        return "no-route" if reference else "both-none" if reference is False else "no-route-unreferenced"
    if False in r["stands"]:
        return "end-off-map"  # the router snapped an end onto other ground: no walk from the point itself to judge
    if reference is None:
        return "unreferenced"
    if reference is False:
        return "false-connection"
    slack = r["slack"]
    if r["cost"] + r["credit"] < reference - slack or r["drawn"] < reference - slack:
        return "false-connection"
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


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--count", type=int, default=300)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--report", type=Path, help="also write the scoreboard and every finding as Markdown")
    args = ap.parse_args()
    source = json.loads((Path(gen_nav.MM) / "source.json").read_text())
    header = (ROOT / "Nav/Nav0.lua").read_text()[:600]
    if source["recipe"] not in header or source["build"] not in header:
        raise SystemExit("NAV_MM is not the bake the shipped map 0 came from (build or recipe differs)")
    truth = Truth(source)
    sampled = Sampler(truth, args.seed).pairs(args.count)
    cases = [(n, "wall", a, b) for n, a, b, _ in WALLS] + [(n + "-back", "wall", b, a) for n, a, b, _ in WALLS]
    cases += [(n, "issue", a, b) for n, a, b in ISSUES] + sampled
    rows = planner([(n, a, b) for n, _, a, b in cases])

    results = []
    for name, kind, a, b in cases:
        r = rows[name]
        pts = [p for p, _ in r["points"]]
        reference = truth.reference(a, b, pts)
        segs, worst, nowalk = {}, None, []
        for i in range(1, len(r["points"])):
            (p, jump), (q, _) = r["points"][i - 1], r["points"][i]
            cls, extra, off = truth.segment(p, q, jump)
            segs[cls] = segs.get(cls, 0) + 1
            if off:
                segs["off-mesh"] = segs.get("off-mesh", 0) + 1
            if cls == "no-walk":
                nowalk.append((p, q))
            elif cls == "bend" and (worst is None or extra > worst[0]):
                worst = (extra, p, q)
        v = by_length = verdict(r, reference)
        if nowalk and v in ("ok", "missing-shortcut", "unreferenced"):
            v = "false-connection"
        results.append(
            dict(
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
            )
        )
        print(name, v, reference, r["cost"], r["drawn"], segs, file=sys.stderr)

    write_fixture(source, truth, results)
    if args.report:
        args.report.write_text(report(source, results))


SEGS = ("on-mesh", "drop", "bend", "no-walk", "off-mesh", "outside")


def write_fixture(source, truth, results):
    out = [
        "-- Generated by tools/route_truth.py - do not edit.",
        "-- rule-ignore: file-size-no-growth - generated data, one row per pair",
        f"-- References: tools/nav_reference.py over the raw navmesh tiles of build {source['build']}, recipe "
        f"{source['recipe'][:12]}, map {MAP} rows {source['rows']} cols {source['cols']}.",
        "-- crop = { x0, x1, y0, y1 }; walls = { { name, x1, y1, z1, x2, y2, z2, source } }; pairs = { { name, kind,",
        "-- x1, y1, z1, x2, y2, z2, reference (false: no navmesh walk, nil: the crop cannot judge it), cost and",
        "-- segments (on-mesh, drop, bend, no-walk, off-mesh, outside) of the route the generator checked } }",
        "-- stylua: ignore",
        "return {",
        f"\tmap = {MAP},",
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


def report(source, results):
    kinds = ["wall", "issue", *MIX]
    lines = [
        f"Build {source['build']}, recipe {source['recipe'][:12]}, map {MAP} crop rows {source['rows']} "
        f"cols {source['cols']}.",
        "",
        "| kind | pairs | referenced | end off map | no route | false conn. | of which shorter | missing shortcut | "
        "ratio median | ratio p90 | ratio max | segments | bend | no-walk | off-mesh |",
        "|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|",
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
        lines.append(
            f"| {kind} | {len(xs)} | {sum(x['ref'] is not None for x in xs)} | {count('end-off-map')} | "
            f"{count('no-route')} | {count('false-connection')} | "
            f"{sum(x['by_length'] == 'false-connection' for x in xs)} | {count('missing-shortcut')} | "
            + (
                f"{statistics.median(ratios):.3f} | {ratios[math.ceil(0.9 * len(ratios)) - 1]:.3f} | {ratios[-1]:.3f}"
                if ratios
                else "- | - | -"
            )
            + f" | {sum(sum(x['segs'].values()) for x in xs)} | {seg('bend')} | {seg('no-walk')} | {seg('off-mesh')} |"
        )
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
