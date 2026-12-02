"""Directed reachability within a tile: its ground components and the arcs steep ground, steps and falls draw
between them and the tile's S3 nodes, so a router answers "can this start reach that node" without a geometric
flood.

A component is a maximal set of non-steep triangles (ground and liquid, walked every way) joined by shared edges and
joins. Steep ground is walked only strictly downhill (docs/nav-format.md 8.1), so it links components one way: an arc
A -> B exists when a walk from A that stays on steep ground, its steps and (flagged) its falls reaches a point of B.
Components a walk joins both ways without falls are merged, so the walking arcs between components form a DAG.

The flood is exact. On one steep triangle, a walk entering at a point p goes on to every point strictly lower in the
triangle's plane (the triangle is convex and its plane descends along every such line), so the walk's reach in a
triangle is "lower than H", H the highest point it entered at, plus the entry points themselves. A walk crosses a shared
edge, a corner it reached (into every triangle around it, as the search rotates round a corner) and a join, and takes a
step, or a fall when flagged, from a ledge it reached. A portal (tools/baker/mesh_portals.py) is a step from every point
of its ledge edge to every point of its landing edge, and back when two-way: a walk that reached a point of the ledge
edge reaches both landing ends and the landing below the edge's highest end. The runtime's search bends only at corners
(8.1), so it finds no walk this flood refuses, and may miss one it allows: a router may prune by the arcs, never
conclude a walk exists from them.

H only rises, over a finite set, so the flood ends. Heights are exact rationals of the lattice's integers. A corner, an
entry point, a link's landing, a portal or a join crossed whole gives a constant. The rest carry a height on: across a
shared edge below its high end H passes unchanged, and across a join t's edge partly below H the walk crosses the join
up to the position where t's edge reaches H, so u's H is u's height at that position, k * H + c with k > 0. Each such
height keeps the chain of carries it came by. A chain that comes back through a join to a triangle it already holds is
a lap, an affine map F(x) = a * x + b while every carry on it holds (x < top), and the walk can go round it without
end, each lap entering higher. When a < 1 and F's fixed point b / (1 - a) is below top, the laps rise towards it and
never reach it: the limit is open, the triangle's H is that fixed point, and its reach is every point strictly lower,
as for any H, while a point exactly at the limit is not reached. Otherwise the laps pass top in finitely many, so H
takes top and the carry that ends there turns constant on the next lap. Either way the lap's height is a constant of
the lap, so every H is a constant, or one carried along a chain no lap repeats, from finitely many chains. For a
capsule on steep ground (50 to 61.6 degrees, walked only downhill) a lap is a seam crossed twice: the two surfaces a
join meets differ in height along it, so each crossing gives a little height back, less on each lap as the reach
narrows towards the fixed point. A finite walk makes finitely many laps, so it stands at every height below the limit
and none at it.
"""

import gc
import math
import multiprocessing
import sys
from collections import defaultdict, deque
from fractions import Fraction
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import mesh_in  # noqa: E402
from mesh_in import STEEP  # noqa: E402

INF = math.inf
_NONE = frozenset()


class _Tile:
    def __init__(self, verts, tris, cls, adj, joins, links, portals):
        self.verts, self.tris, self.cls, self.adj = verts, tris, cls, adj
        self.fan = defaultdict(list)  # vertex -> the triangles holding it
        for t, tri in enumerate(tris):
            for v in tri:
                self.fan[v].append(t)
        self.joins = defaultdict(list)  # triangle -> (other triangle, overlap ends)
        for j in joins:
            self.joins[j.a[0]].append((j.b[0], j.ends))
            self.joins[j.b[0]].append((j.a[0], j.ends))
        self.links = defaultdict(list)  # ledge triangle -> (ledge, landing triangle, landing, falls)
        for t, p, u, q, falls in links:
            self.links[t].append((p, u, q, falls))
        self.portals = defaultdict(list)  # ledge triangle -> (ledge edge, landing triangle, landing edge)
        for g in portals:
            self.portals[g.ledge[0]].append((g.ledge[1], *g.landing))
            if g.both:
                self.portals[g.landing[0]].append((g.landing[1], *g.ledge))

    def z(self, t, p):
        """Triangle t's plane height at plan point p, exactly."""
        (ax, ay, az), (bx, by, bz), (cx, cy, cz) = (self.verts[v] for v in self.tris[t])
        x, y = p
        det = (bx - ax) * (cy - ay) - (cx - ax) * (by - ay)
        u = Fraction((x - ax) * (cy - ay) - (cx - ax) * (y - ay), det)
        w = Fraction((bx - ax) * (y - ay) - (x - ax) * (by - ay), det)
        return az + u * (bz - az) + w * (cz - az)

    def corner(self, t, p):
        """The vertex of triangle t at plan point p, or None."""
        return next((v for v in self.tris[t] if self.verts[v][:2] == p), None)

    def at(self, t, p):
        """The triangles a walk standing at point p of triangle t stands on: t and those sharing a corner with it that
        hold p at the same height."""
        z = self.z(t, p)
        out = {t}
        for v in self.tris[t]:
            for u in self.fan[v]:
                if u not in out and mesh_in.contains(p, *(self.verts[w] for w in self.tris[u])) and self.z(u, p) == z:
                    out.add(u)
        return out


class _Flood:
    """One flood from a source: whole triangles (a component) or entry points."""

    def __init__(self, m, comp):
        self.m, self.comp, self.falls = m, comp, False
        self.h = {}  # triangle -> the highest height it was entered at; INF for the source component's
        self.rec = {}  # steep triangle -> how its height came: (triangle, height, parent record, carry, join targets)
        self.corners, self.points, self.ground = set(), set(), set()
        self.todo = deque()

    def fall(self):
        """Let the walk take falls too, from the walk without them run to its end: every triangle it reached that
        holds a fall's ledge goes back on the queue, so run() goes on to what a flood with falls from the start
        reaches. That is the same set, since every rule only ever adds to the reach (heights only rise, points and
        corners are only added, and each change queues the triangle it touches), so the end is the least set the
        rules close, whatever order they ran in. True when a triangle went back, else the reach is already the
        flood with falls: no fall leaves a triangle it reached."""
        self.falls = True
        back = [t for t in self.h if any(falls for *_, falls in self.m.links[t])]
        self.todo.extend(back)
        return bool(back)

    def rise(self, t, h, again=False, via=None):
        """Raise triangle t's height to h. via is None when h is one of the set's constants, else (record, k, c, cap,
        join): h = k * x + c of the height x the record holds, a carry that holds while x < cap."""
        m = self.m
        if m.cls[t] != STEEP and self.h.get(t) != INF:
            self.ground.add(t)  # another component: the walk ends here, an arc
            return
        if h > self.h.get(t, -INF):
            if via is None:
                self.rec[t] = (t, h, None, None, _NONE)
            else:
                src, k, c, cap, join = via
                if join and t in src[4]:
                    h = self._lap(t, src, (k, c, cap), h)
                    self.rec[t] = (t, h, None, None, _NONE)
                else:
                    self.rec[t] = (t, h, src, (k, c, cap), src[4] | {t} if join else src[4])
            self.h[t] = h
            again = True
        if again:
            self.todo.append(t)

    def _lap(self, u, src, link, h):
        """h is u's height carried through a join from src's record, whose chain holds an earlier record of u's: the
        chain from that record to h is a lap, F(x) = a * x + b while x < top, and the walk can go round it again and
        again. Returns the height the laps lead to: F's fixed point b / (1 - a) when a < 1 and it is below top, the
        limit of heights the laps rise to and never reach; else top, which the laps pass in finitely many, where a
        carry on the lap turns constant and the flood goes on from there; never below h, the first lap's own."""
        links, r = [link], src
        while r[0] != u:
            links.append(r[3])
            r = r[2]
        a, b, top = Fraction(1), Fraction(0), INF
        for k, c, cap in reversed(links):
            top = min(top, (cap - b) / a)  # a > 0: every carry rises with its height
            a, b = k * a, k * b + c
        limit = b / (1 - a) if a < 1 else INF
        return max(h, min(limit, top))

    def corner(self, v):
        if v not in self.corners:
            self.corners.add(v)
            for t in self.m.fan[v]:
                self.rise(t, self.m.verts[v][2], again=True)

    def enter(self, t, p):
        """A walk stands at point p of triangle t, at its height there."""
        m = self.m
        for u in m.at(t, p):
            v = m.corner(u, p)
            if v is not None:
                self.corner(v)
            elif (u, p) not in self.points:
                self.points.add((u, p))
                self.rise(u, m.z(u, p), again=True)

    def reached(self, t, p):
        """Has the walk reached point p of triangle t."""
        m = self.m
        h = self.h.get(t, -INF)
        v = m.corner(t, p)
        return h == INF or m.z(t, p) < h or (t, p) in self.points or (v is not None and v in self.corners)

    def edge(self, t, e):
        """Has the walk reached a point of triangle t's edge e."""
        m = self.m
        a, b = m.tris[t][e], m.tris[t][(e + 1) % 3]
        if self.h.get(t) == INF or min(m.verts[a][2], m.verts[b][2]) < self.h.get(t, -INF):
            return True
        if a in self.corners or b in self.corners:
            return True
        pa, pb = m.verts[a], m.verts[b]
        return any(u == t and mesh_in.cross(pa, pb, p) == 0 for u, p in self.points)

    def run(self):
        m = self.m
        while self.todo:
            t = self.todo.popleft()
            h = self.h[t]
            tri = m.tris[t]
            for e in range(3):
                a, b = m.verts[tri[e]], m.verts[tri[(e + 1) % 3]]
                if a[2] < h:
                    self.corner(tri[e])
                u = m.adj[t][e]
                if u >= 0 and min(a[2], b[2]) < h:
                    top = max(a[2], b[2])
                    if h < top:
                        self.rise(u, h, via=(self.rec[t], 1, 0, top, False))
                    else:
                        self.rise(u, top)
            for u, (p0, p1) in m.joins[t]:
                z0, z1 = m.z(t, p0), m.z(t, p1)
                if z0 > z1:
                    p0, p1, z0, z1 = p1, p0, z1, z0
                if z0 >= h:
                    continue
                w0, w1 = m.z(u, p0), m.z(u, p1)
                self.enter(u, p0)
                if z1 < h:
                    self.enter(u, p1)
                if z1 <= h or w1 <= w0:
                    self.rise(u, max(w0, w1) if z1 <= h else w0)
                else:
                    # the walk crosses the overlap up to where t's edge reaches h, not including it: u's height
                    # there, a position on the join carried as k * h + c
                    k = (w1 - w0) / (z1 - z0)
                    c = w0 - k * z0
                    self.rise(u, k * h + c, via=(self.rec[t], k, c, z1, True))
            for p, u, q, falls in m.links[t]:
                if (self.falls or not falls) and self.reached(t, p):
                    self.enter(u, q)
            for e, u, f in m.portals[t]:
                if self.edge(t, e):
                    a, b = m.tris[u][f], m.tris[u][(f + 1) % 3]
                    self.corner(a)
                    self.corner(b)
                    self.rise(u, max(m.verts[a][2], m.verts[b][2]))
        return self


def _components(m):
    """Union of the non-steep triangles over shared edges and joins: a list, 0 for steep, else a provisional id."""
    parent = list(range(len(m.tris)))

    def root(x):
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    flat = [c != STEEP for c in m.cls]
    for t, row in enumerate(m.adj):
        for u in row:
            if u >= 0 and flat[t] and flat[u]:
                parent[root(t)] = root(u)
    for t, others in m.joins.items():
        for u, _ in others:
            if flat[t] and flat[u]:
                parent[root(t)] = root(u)
    names = {}
    return [names.setdefault(root(t), len(names) + 1) if flat[t] else 0 for t in range(len(m.tris))]


def _merge(comp, walking):
    """Components the walking arcs join both ways become one, numbered from 1 in first-triangle order."""
    ids = sorted({c for c in comp if c})
    reach = {}
    for c in ids:
        seen, todo = {c}, [c]
        while todo:
            for b in walking.get(todo.pop(), ()):
                if b not in seen:
                    seen.add(b)
                    todo.append(b)
        reach[c] = seen
    rep = {c: min(d for d in reach[c] if c in reach[d]) for c in ids}
    names = {}
    for c in comp:
        if c:
            names.setdefault(rep[c], len(names) + 1)
    return {c: names[rep[c]] for c in ids}


_shared = None  # (tile, comp, members, nodes) for the processes `reach` forks, which inherit it


def _arcs(source):
    """The arcs of one source's floods, ("c", component) or ("n", node index): the walk without falls, then on with
    them (_Flood.fall). Returns (walking arcs, arcs with falls)."""
    m, comp, members, nodes = _shared
    f = _Flood(m, comp)
    if source[0] == "c":
        for t in members[source[1]]:
            f.h[t] = INF
            f.todo.append(t)
    elif nodes[source[1]][0] == "gate":
        for t, e in nodes[source[1]][1]:
            f.corner(m.tris[t][e])
            f.corner(m.tris[t][(e + 1) % 3])
            f.rise(t, max(m.verts[m.tris[t][e]][2], m.verts[m.tris[t][(e + 1) % 3]][2]))
    else:
        f.enter(*nodes[source[1]][1:])

    def contacts():
        out = {("c", comp[t]) for t in f.ground}
        for i, node in enumerate(nodes):
            if node[0] == "gate":
                hit = any(f.edge(t, e) for t, e in node[1])
            elif node[0] == "ledge":
                hit = any(f.reached(u, node[2]) for u in m.at(node[1], node[2]))
            else:
                hit = False
            if hit:
                out.add(("n", i))
        return {(source, b) for b in out - {source}}

    f.run()
    walking = contacts()
    if not f.fall():
        return walking, walking
    f.run()
    return walking, contacts()


def reach(verts, tris, cls, adj, joins, links, portals, nodes, jobs=1):
    """A tile's components and arcs. verts (x, y, z) are lattice integers, tris counter-clockwise, cls and adj as
    mesh_in's, joins mesh_in.Join, links (ledge triangle, ledge point, landing triangle, landing point, is a fall) the
    steps and falls within the tile, portals the tile's mesh_in.Portal, and nodes the S3 nodes: ("gate", [(triangle,
    edge)]), ("ledge", triangle, point), ("landing", triangle, point). A walk may start at a gate or a landing and end
    at a gate or a ledge. Each flood is independent of the others, so `jobs` processes share them out; the result is
    the same for any count.

    Returns comp (per triangle: 0 on steep ground, else its component from 1, in first-triangle order) and the arcs,
    a set of (from, to, falls) with ("c", component) or ("n", node index) ends: falls is 1 for an arc only a walk with
    falls draws. A walk ends at a node, so no arc leaves a ledge, none enters a landing, and the flood that draws a
    component's arcs stops at every other component."""
    global _shared
    m = _Tile(verts, tris, cls, adj, joins, links, portals)
    comp = _components(m)
    members = defaultdict(list)
    for t, c in enumerate(comp):
        if c:
            members[c].append(t)
    sources = [("c", c) for c in members] + [("n", i) for i, node in enumerate(nodes) if node[0] != "ledge"]
    _shared = (m, comp, members, nodes)
    try:
        if jobs > 1 and len(sources) > 1:
            gc.freeze()  # the forked processes' collections then leave the inherited pages unwritten, so unshared
            with multiprocessing.get_context("fork").Pool(min(jobs, len(sources))) as pool:
                done = pool.map(_arcs, sources, chunksize=1)
        else:
            done = [_arcs(source) for source in sources]
    finally:
        gc.unfreeze()
        _shared = None
    walking = set().union(*(w for w, _ in done))
    falling = set().union(*(f for _, f in done))
    graph = defaultdict(set)
    for a, b in walking:
        if a[0] == b[0] == "c":
            graph[a[1]].add(b[1])
    name = _merge(comp, graph)

    def renamed(v):
        return ("c", name[v[1]]) if v[0] == "c" else v

    walk = {(renamed(a), renamed(b)) for a, b in walking}
    fall = {(renamed(a), renamed(b)) for a, b in falling} - walk
    return [name[c] if c else 0 for c in comp], {(a, b, 0) for a, b in walk if a != b} | {
        (a, b, 1) for a, b in fall if a != b
    }
