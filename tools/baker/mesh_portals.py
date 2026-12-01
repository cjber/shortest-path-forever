"""A tile's step portals, by tools/baker/mesh_portals.cpp: a step (tools/baker/surface_falls.py) whose ledge edge
faces an edge of its landing triangle, with every straight crossing between the two edges walkable, is stored once as
that pair of edges rather than as one point on each.

The ledge is the step's edge; the landing edges tried are the landing triangle's open edges (not a tile border, not
joined), nearest the step's landing first, and the first that passes every test is the portal:
- the edges face each other: each edge's ends lie on or beyond the other's line on its outward side, not both on it.
  The quad ledge-start, ledge-end, landing-start, landing-end then turns one way at every corner (its four turns are
  those four signs) and has area, so it is convex and holds every crossing.
- every pair of ends, one from each edge, differs in height by at most STEP_UP: heights are linear along each edge,
  so the four pairs bound every crossing's rise.
- both ledge ends lie within the falls stage's radius of the landing edge in plan (distance to a segment is convex in
  the point, so the ends bound the whole edge); for the way back also both landing ends within the radius of the ledge.
- no raw face other than liquid meets the convex hull of the body standing at the four ends. The body at an axis
  point is the build's polygon (BODY_XY) from STEP to HEIGHT over the axis's height (the build's blocked rule tilts it
  by the floor's slope in the frame lifted off the floor, which is this level prism in the tile's frame), and a body
  crossing straight from a ledge point to a landing point is a convex combination of the four. The meeting is closed:
  a face that only touches the hull refuses the portal.
- the way back (flags bit 0) also needs the landing triangle to be ground, or steep ground whose edge is not left only
  by climbing the face (surface_falls' uphill rule).
Coordinates are the lattice's integers and the vertex heights' half yards; the body's corners and the raw faces are
the doubles the build uses, taken as exact rationals. The hull test proves each answer exactly: a parting plane, or a
meeting point, proposed by a double simplex and checked in rationals, else an exact simplex decides.

A pair of edges is stored once: when each edge is a step's ledge with the other its landing, the row whose ledge has
the lower key stays, walkable both ways since each way passed.

A step the tile's own portal admits is not stored as a record (admitted): its straight walk from ledge point to
landing point leaves the ledge triangle through the portal's ledge edge and enters the landing triangle through its
landing edge (or, both ways, the other way round), so it is one of the crossings the portal holds and the search finds
it, or one no dearer, by the portal.

tools/baker/mesh_bake.py runs the stage on every tile (its portals pass); attach(mesh, path) gives a TileMesh its
portals (mesh.portals, mesh_in.Portal).
"""

import sys
from fractions import Fraction
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import mesh_in  # noqa: E402

SOURCE = Path(__file__).with_name("mesh_portals.cpp")


def read(path):
    """The portals the stage wrote to path."""
    out = []
    for line in Path(path).read_text().splitlines():
        t, e, u, f, flags = (int(v) for v in line.split())
        out.append(mesh_in.Portal((t, e), (u, f), bool(flags & 1)))
    return out


def attach(mesh, path):
    """Set mesh.portals to the portals the stage wrote to path for the tile of surface build mesh."""
    mesh.portals = read(path)


def crossing(mesh, p, q, t, e):
    """Where the segment p -> q (lattice points) crosses edge e of triangle t, as a fraction of the way from p, or
    None when it misses the edge or runs along its line."""
    a, b = (mesh.verts[mesh.tris[t][k % 3]] for k in (e, e + 1))
    rx, ry, ex, ey = q[0] - p[0], q[1] - p[1], b[0] - a[0], b[1] - a[1]
    den = rx * ey - ry * ex
    if den == 0:
        return None
    wx, wy = a[0] - p[0], a[1] - p[1]
    along, on = Fraction(wx * ey - wy * ex, den), Fraction(wx * ry - wy * rx, den)
    return along if 0 <= along <= 1 and 0 <= on <= 1 else None


def admitted(mesh):
    """The indices in mesh.falls of the steps within the tile a portal of the tile admits: the step's walk from its
    ledge point to its landing point crosses the portal's ledge edge, then (or at the same point) its landing edge,
    or for a portal walkable both ways its landing edge, then its ledge edge."""
    by = {}
    for g in mesh.portals:
        by.setdefault((g.ledge[0], g.landing[0]), []).append((g.ledge, g.landing))
        if g.both:
            by.setdefault((g.landing[0], g.ledge[0]), []).append((g.landing, g.ledge))
    out = set()
    for i, f in enumerate(mesh.falls):
        if f.kind != mesh_in.STEP or f.end_tile != mesh.rc:
            continue
        for near, far in by.get((f.start_tri, f.end_tri), ()):
            s = crossing(mesh, f.ledge, f.landing, *near)
            r = crossing(mesh, f.ledge, f.landing, *far)
            if s is not None and r is not None and s <= r:
                out.add(i)
                break
    return out
