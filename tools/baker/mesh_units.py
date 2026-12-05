"""A tile's directed reachability (docs/nav-format.md 4.5) from the contacts tools/baker/mesh_flood.cpp's reach
search finds, so the router prunes by the walks the runtime's own search takes.

A unit is a set of flat (not steep) polygons joined by shared edges: a region of the tile's triangles, walked every
way. The search runs from each unit as a whole and from each gate and landing, and stops where it first touches
another unit or sees a gate or a ledge. Those contacts, without falls and then with them, are the arcs between
units and nodes. Units that reach each other without falls (across a join, a step, a portal both ways) are one
component: the strongly connected components of the walking unit graph, so the walking arcs between components form
a DAG. The stored arcs are the contacts between components and nodes, flag 1 on one only a walk with falls makes.

The search bends only where the runtime's does, so a stored arc is a walk the runtime finds, and the router may
prune by the arcs.
"""

import sys
from dataclasses import dataclass
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import mesh_in  # noqa: E402

FALLS = 1  # an arc's flag: only a walk with the tile's falls makes it


@dataclass
class Reach:
    """A tile's directed reachability as stored: `comp` per stored triangle (0 on steep ground, else its component
    from 1 in order of first use in stored order) and `arcs` sorted (from, to, flag) over vertices 1..ncomp, the
    components, and ncomp + 1 + n, S3 node n."""

    comp: list
    ncomp: int
    arcs: list


def regions(mesh, lay):
    """A Reach whose components are the regions, the flat triangles joined by shared edges, with no arcs: what the
    cost search's blob holds before the reach is known (the search reads no reach)."""
    flat = [mesh.cls[t] != mesh_in.STEEP for t in lay.old]
    new = {t: i for i, t in enumerate(lay.old)}
    comp, n = [0] * len(lay.old), 0
    for s in range(len(lay.old)):
        if not flat[s] or comp[s]:
            continue
        n += 1
        comp[s], todo = n, [s]
        while todo:
            for u in mesh.adj[lay.old[todo.pop()]]:
                if u >= 0 and flat[new[u]] and not comp[new[u]]:
                    comp[new[u]] = n
                    todo.append(new[u])
    return Reach(comp, n, [])


def parse(lines):
    """The reach lines of one tile's flood output: units per stored triangle (-1 on steep ground) and the contacts as
    (from, to, flag), each end ("u", unit) or ("n", node)."""
    units, contacts = None, []
    for line in lines:
        kind, _key, *rest = line.split()
        if kind == "units":
            units = [int(u) for u in rest[1:]]
            if len(units) != int(rest[0]):
                raise ValueError(f"units line holds {len(units)} of {rest[0]} triangles")
        elif kind == "reach":
            a, b, flag = rest
            contacts.append(((a[0], int(a[1:])), (b[0], int(b[1:])), int(flag)))
    if units is None:
        raise ValueError("flood output without a units line")
    return units, contacts


def components(n, arcs):
    """Strongly connected components of units 0..n-1 under arcs (a, b): a component id per unit (Tarjan's,
    iterative)."""
    out = [[] for _ in range(n)]
    for a, b in arcs:
        out[a].append(b)
    index, low, comp = [-1] * n, [0] * n, [-1] * n
    stack, on, count, found = [], [False] * n, 0, 0
    for root in range(n):
        if index[root] >= 0:
            continue
        work = [(root, 0)]
        index[root] = low[root] = count
        count += 1
        stack.append(root)
        on[root] = True
        while work:
            v, i = work[-1]
            if i < len(out[v]):
                work[-1] = (v, i + 1)
                w = out[v][i]
                if index[w] < 0:
                    index[w] = low[w] = count
                    count += 1
                    stack.append(w)
                    on[w] = True
                    work.append((w, 0))
                elif on[w]:
                    low[v] = min(low[v], index[w])
                continue
            work.pop()
            if work:
                low[work[-1][0]] = min(low[work[-1][0]], low[v])
            if low[v] == index[v]:
                while True:
                    w = stack.pop()
                    on[w] = False
                    comp[w] = found
                    if w == v:
                        break
                found += 1
    return comp


def reach(units, contacts):
    """The stored Reach of a tile's units (per stored triangle) and contacts."""
    n = max(units, default=-1) + 1
    scc = components(n, [(a[1], b[1]) for a, b, flag in contacts if a[0] == b[0] == "u" and not flag])
    name = {}
    for u in units:
        if u >= 0:
            name.setdefault(scc[u], len(name) + 1)
    ncomp = len(name)

    def vertex(v):
        return name[scc[v[1]]] if v[0] == "u" else ncomp + 1 + v[1]

    walking, falling = set(), set()
    for a, b, flag in contacts:
        pair = (vertex(a), vertex(b))
        if pair[0] != pair[1]:
            (falling if flag else walking).add(pair)
    arcs = sorted([(a, b, 0) for a, b in walking] + [(a, b, FALLS) for a, b in falling - walking])
    return Reach([name[scc[u]] if u >= 0 else 0 for u in units], ncomp, arcs)


def check_node_arcs(reach, walks, falls):
    """Raises unless every node to node arc is a walk the cost search found between its nodes: an unflagged arc one
    with no falls, a flagged one with or without them. The two are one search, so a gap is a bake error."""
    walking, falling = ({(a, b) for a, b, _ in costs} for costs in (walks, falls))
    n = reach.ncomp + 1
    missing = []
    for a, b, flag in reach.arcs:
        if a >= n and b >= n:
            pair = (a - n, b - n)
            if pair not in walking and (not flag or pair not in falling):
                missing.append((*pair, flag))
    if missing:
        raise ValueError(f"node arcs the cost search does not walk (from, to, falls): {missing[:10]}")
