"""Tests for the coding 1 section of tools/baker/mesh_gen.py (docs/nav-format.md 4.2), against a reference decoder here
and the runtime's (Routing/MeshTile.lua). The synthetic tiles and the luajit dump come from mesh_gen_test.py.

python3 -I tools/mesh_coding_test.py
"""

import collections
import math
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
sys.path.insert(0, str(ROOT / "tools" / "baker"))
import mesh_gen_test as shared  # noqa: E402
import mesh_in  # noqa: E402
import mesh_layout  # noqa: E402
import mesh_sections  # noqa: E402
import mesh_units  # noqa: E402
import surface_gen  # noqa: E402
from grid import KEY  # noqa: E402

A, LO = shared.A, shared.LO
pair, tile, decode, stored_adjacency = shared.pair, shared.tile, shared.decode, shared.stored_adjacency


class Reader:
    def __init__(self, buf, pos=0):
        self.buf, self.pos = buf, pos

    def varint(self):
        n, self.pos = mesh_layout.read_varint(self.buf, self.pos)
        return n


class Coded:
    """A reference decoder of S1's range coded stream (docs/nav-format.md 4.2), the n bytes of buf from pos."""

    def __init__(self, buf, pos, n):
        self.buf, self.at, self.stop = buf, pos + 5, pos + n
        self.code, self.range = int.from_bytes(buf[pos + 1 : pos + 5], "big"), 0xFFFFFFFF
        self.models = collections.defaultdict(lambda: [1024] * 192)

    def _more(self):
        while self.range < 1 << 24:
            assert self.at < self.stop, "the coder reads inside its stream"
            self.range, self.code, self.at = self.range << 8, self.code << 8 | self.buf[self.at], self.at + 1

    def bit(self, context, i):
        p = self.models[context]
        bound = (self.range >> 11) * p[i]
        b = int(self.code >= bound)
        if b:
            self.code, self.range, p[i] = self.code - bound, self.range - bound, p[i] - (p[i] >> 5)
        else:
            self.range, p[i] = bound, p[i] + ((2048 - p[i]) >> 5)
        self._more()
        return b

    def value(self, context):
        """A signed value and its slot, at most 8."""
        node = 1
        for _ in range(5):
            node = node * 2 + self.bit(context, node)
        s = node - 32
        if s == 0:
            return 0, 0
        neg, a, node = self.bit(context, 32 + s), 1, 1
        for k in range(s - 2, -1, -1):
            if k > s - 4:
                b = self.bit(context, 64 + 4 * s + node)
                node = node * 2 + b
            else:
                self.range >>= 1
                b = int(self.code >= self.range)
                self.code -= b * self.range
                self._more()
            a = a * 2 + b
        return (-a if neg else a), min(s, 8)


def positions(r, nv, tris, cases):
    """Coding 1's positions from the coded stream r: outline loops first, then the vertices left, then heights in
    that order."""
    count = {}
    for t in tris:
        for e in range(3):
            count[t[e], t[(e + 1) % 3]] = count.get((t[e], t[(e + 1) % 3]), 0) + 1
    # an open edge: its reverse not held exactly once, or itself held more than once (mesh_in.adjacency's walls)
    opens = [
        (3 * i + e, t[e], t[(e + 1) % 3])
        for i, t in enumerate(tris)
        for e in range(3)
        if count.get((t[(e + 1) % 3], t[e])) != 1 or count[t[e], t[(e + 1) % 3]] != 1
    ]
    out_of = {}
    for k, a, b in opens:
        out_of.setdefault(a, []).append((k, b))
    xy, order, last, sx = {}, [], (0, 0), 0

    def residual(kind):
        nonlocal sx
        rx, sx = r.value(("x", kind, sx))
        return rx, r.value(("y", kind, sx))[0]

    def add(v, p):
        nonlocal last
        xy[v], last = p, p
        order.append(v)

    def half_up(n, d):
        q, m = divmod(n, d)
        return q + (2 * m >= d)

    used = set()
    for k, a, b in opens:
        if k in used:
            continue
        used.add(k)
        loop = [a]
        while b != a:
            loop.append(b)
            nxt = [(kk, bb) for kk, bb in out_of[b] if kk not in used] if b in out_of else []
            if not nxt:
                break
            used.add(nxt[0][0])
            b = nxt[0][1]
        for i, v in enumerate(loop):
            if v in xy:
                continue
            if i >= 2 and xy[loop[i - 2]] != xy[loop[i - 1]]:
                (x2, y2), (x1, y1) = xy[loop[i - 2]], xy[loop[i - 1]]
                along, cross = residual("frame")
                # the previous step as the unit frame's first octant: mirror, then swap so 0 <= dy <= dx
                dx, dy = x1 - x2, y1 - y2
                mx, my = (-1 if dx < 0 else 1), (-1 if dy < 0 else 1)
                dx, dy = abs(dx), abs(dy)
                swap = dy > dx
                if swap:
                    dx, dy = dy, dx
                u, w = along, cross + half_up(along * dy, dx)
                if swap:
                    u, w = w, u
                add(v, (x1 + mx * u, y1 + my * w))
                cases.add("frame")
            else:
                base, (rx, ry) = (xy[loop[i - 1]] if i else last), residual("plain")
                add(v, (base[0] + rx, base[1] + ry))
                cases.add(
                    "plain loop start" if i == 0 else "plain loop second" if i == 1 else "plain after a zero step"
                )
    near = [set() for _ in range(nv)]
    for t in tris:
        for v in t:
            near[v].update(q for q in t if q != v)
    for v in range(nv):
        if v in xy:
            continue
        known = [xy[q] for q in near[v] if q in xy]
        rx, ry = residual("mean")
        if known:
            add(
                v,
                (
                    half_up(sum(p[0] for p in known), len(known)) + rx,
                    half_up(sum(p[1] for p in known), len(known)) + ry,
                ),
            )
            cases.add("mean")
        else:
            add(v, (last[0] + rx, last[1] + ry))
            cases.add("no placed neighbour")
    z, pz, sz = {}, 0, 0
    for v in order:
        known = [z[q] for q in near[v] if q in z]
        rz, sz = r.value(("z", sz, min(len(known), 4)))
        pz = z[v] = (half_up(sum(known), len(known)) if known else pz) + rz
    return [(*xy[v], z[v]) for v in range(nv)]


def predicted_s1(raw, cases=None):
    """A reference decoder of coding 1 (mesh_sections.encode_s1), kept apart from the encoder: the blob's (vertices,
    triangles, class bytes, pieces, components), S1 read to its end. `cases` (a set) collects the
    position predictions and attribute codes the tile used."""
    cases = set() if cases is None else cases
    head = Reader(raw, 11)
    sizes = [head.varint() for _ in range(4)]
    s0 = sizes[0] + head.pos
    r = Reader(raw, head.pos)
    nv, nt = r.varint(), r.varint()
    r.pos = s0
    n = r.varint()
    coded = Coded(raw, r.pos, n)
    r.pos += n
    tris, entry, stack = [], [], []
    placed, left, right = set(), {}, {}
    high, made, last = -1, [], "start"
    while len(tris) < nt:
        if stack:
            p, e = stack.pop()
            a, b = tris[p][e], tris[p][(e + 1) % 3]
            if (b, a) in placed:
                continue
            k = 0
            while k < 4 and coded.bit(("decide", e, made[p], last), k):
                k += 1
            last = k
            if k == 0:
                continue
            x, y = left.get(a), right.get(b)
            if k == 1:
                high = c = high + 1
            elif k == 2:
                assert x is not None and (a, x) not in placed
                c = x
            elif k == 3:
                assert y is not None and (y, b) not in placed
                c = y
            else:
                assert k == 4
                cases.add("old corner")
                c = high - coded.value("old")[0]
            ring = (b, a, c)
            low = ring.index(min(ring))
            tri, via = ring[low:] + ring[:low], (p, e)
        else:
            tri, k, last = [], "start", "start"
            for _ in range(3):
                d = coded.value("start")[0]
                tri.append(high + 1 if d == 0 else high - d + 1)
                high = max(high, tri[-1])
            tri, via = tuple(tri), None
        edges = [(tri[i], tri[(i + 1) % 3]) for i in range(3)]
        placed.update(edges)
        for u, v in edges:
            if (v, u) not in placed:
                left[v], right[u] = u, v
        tris.append(tri)
        entry.append(via)
        made.append(k)
        stack.extend((len(tris) - 1, e) for e in (2, 1, 0))
    verts = positions(coded, nv, tris, cases)
    attrs = raw[r.pos : r.pos + nt]
    r.pos += nt

    def first_use(count, what):
        k = r.varint()
        cases.add(f"{what} {'new' if k == 0 else 'seen'}")
        value = count if k == 0 else k - 1
        return value, max(count, value + 1)

    pieces, count = [], 0
    for t in range(nt):
        if entry[t]:
            pieces.append(pieces[entry[t][0]])
        else:
            piece, count = first_use(count, "piece")
            pieces.append(piece)
    # components: a varint per region of non-steep triangles joined by shared edges, steep triangles 0
    holders = {}
    for t, tri in enumerate(tris):
        for i in range(3):
            holders.setdefault((tri[i], tri[(i + 1) % 3]), []).append(t)

    def across(t, i):
        a, b = tris[t][i], tris[t][(i + 1) % 3]
        there, here = holders.get((b, a), []), holders[(a, b)]
        return there[0] if len(there) == 1 and len(here) == 1 else -1

    comps, count = [None if attrs[t] != mesh_in.STEEP else 0 for t in range(nt)], 0
    for t in range(nt):
        if comps[t] is None:
            c, count = first_use(count, "component")
            comps[t], todo = c + 1, [t]
            while todo:
                u = todo.pop()
                for i in range(3):
                    w = across(u, i)
                    if w >= 0 and comps[w] is None:
                        comps[w] = c + 1
                        todo.append(w)
    assert r.pos == s0 + sizes[1]
    return verts, tris, attrs, pieces, comps


def fan(rc):
    """A tile whose walk meets every coding 1 case: a fan closing on old corners, an interior hole, a directed edge two
    triangles hold, a closed surface (no outline, so its first vertex has no placed neighbour) and an upright triangle
    (an outline step of zero in plan)."""
    n = 7
    ring = [
        (
            LO + 9000 + int(3000 * math.cos(2 * math.pi * i / n)),
            LO + 9000 + int(3000 * math.sin(2 * math.pi * i / n)),
            50 + 7 * i,
        )
        for i in range(n)
    ]
    verts = [(LO + 9000, LO + 9000, 40), *ring]
    tris = [(0, 1 + i, 1 + (i + 1) % n) for i in range(n) if i != 3]
    outer = [(LO + 13000 + 600 * i, LO + 13000 + 900 * (i % 3) + 200 * (i % 2), 30 * i) for i in range(6)]
    verts += outer
    base = len(ring) + 1
    tris += [(base, base + 1, base + 2), (base + 1, base + 3, base + 2), (base + 2, base + 3, base + 4)]
    tris += [(base + 1, base + 5, base + 3), (base + 1, base + 3, base + 4)]  # (base + 1, base + 3) held twice
    shell = len(verts)
    verts += [
        (LO + 3000, LO + 3000, 10),
        (LO + 3600, LO + 3000, 10),
        (LO + 3000, LO + 3600, 10),
        (LO + 3200, LO + 3200, 30),
    ]
    tris += [(shell, shell + 2, shell + 1), (shell, shell + 1, shell + 3), (shell + 1, shell + 2, shell + 3)]
    tris += [(shell + 2, shell, shell + 3)]
    upright = len(verts)
    verts += [(LO + 5000, LO + 3000, 10), (LO + 5000, LO + 3000, 20), (LO + 5500, LO + 3000, 10)]
    tris += [(upright, upright + 1, upright + 2)]
    nt = len(tris)
    piece = [0] * (n - 1) + [1] * 5 + [2] * 4 + [3]
    adj = mesh_in.adjacency(tris)[0]
    return mesh_in.TileMesh(
        rc,
        (0, 0),
        0,
        verts,
        tris,
        [i % 4 for i in range(nt)],
        [0] * nt,
        piece,
        adj,
        surface_gen.find_joins(verts, tris, adj),
        [],
        [],
        {},
    )


class Predicted(unittest.TestCase):
    def test_decodes_to_the_stored_tile(self):
        cases = set()
        for m in [*pair().values(), fan(A)]:
            lay = mesh_layout.layout(m)
            regions = mesh_units.regions(m, lay)
            # pairs of regions as one component, as a join or a step both ways makes them, so a component recurs
            reach = mesh_units.Reach([(c + 1) // 2 for c in regions.comp], (regions.ncomp + 1) // 2, [])
            raw = mesh_sections.blob(m, lay, [], [], reach, [], [], mesh_sections.PREDICTED)
            self.assertEqual(raw[5], mesh_sections.PREDICTED)
            verts, tris, classes, pieces, comps = predicted_s1(raw, cases)
            self.assertEqual(tris, lay.tris)
            self.assertEqual(verts, [tuple(v) for v in lay.verts])
            self.assertEqual(classes, mesh_sections.classes(m, lay))
            self.assertEqual(pieces, lay.piece)
            self.assertEqual(comps, reach.comp)
        self.assertEqual(
            cases,
            {
                "frame",
                "plain loop start",
                "plain loop second",
                "plain after a zero step",
                "mean",
                "no placed neighbour",
                "old corner",
                "piece new",
                "piece seen",
                "component new",
                "component seen",
            },
        )


class LuaCoding1(unittest.TestCase):
    def test_runtime_decodes_coding_1_as_coding_0(self):
        tiles = {**pair(), (50, 30): fan((50, 30))}
        with tempfile.TemporaryDirectory() as work:
            dumps = []
            for coding in (mesh_sections.PLAIN, mesh_sections.PREDICTED):
                blobs = {}
                for rc, m in tiles.items():
                    lay = mesh_layout.layout(m)
                    raw = mesh_sections.blob(m, lay, [], [], mesh_units.regions(m, lay), [], [], coding)
                    self.assertEqual(raw[5], coding)
                    blobs[(0, *rc)] = mesh_sections.compress(raw)
                (Path(work) / str(coding)).mkdir()
                dumps.append(decode(blobs, Path(work) / str(coding), {}))
        self.assertEqual(dumps[1], dumps[0])
        for rc, m in tiles.items():
            lay = mesh_layout.layout(m)
            dec = dumps[1][rc[0] * KEY + rc[1]]
            self.assertEqual(dec["v"], [tuple(v) for v in lay.verts])
            self.assertEqual([row[:3] for row in dec["t"]], lay.tris)
            self.assertEqual([row[7] for row in dec["t"]], lay.piece)
            self.assertEqual([row[8] for row in dec["t"]], mesh_units.regions(m, lay).comp)
            self.assertEqual([row[3:6] for row in dec["t"]], stored_adjacency(m, lay))
        self.assertIn(mesh_in.WALL, [u for row in tiles[50, 30].adj for u in row])


if __name__ == "__main__":
    unittest.main()
