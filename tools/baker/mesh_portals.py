"""A tile's step portals, by tools/baker/mesh_portals.cpp: a step (tools/baker/surface_falls.py) whose ledge edge
faces an edge of its landing triangle, with every straight crossing between the two edges walkable, is stored once as
that pair of edges rather than as one point on each.

The ledge is the step's edge, and must be open (not a tile border, not joined); a step from any other edge has no
portal. A ledge holds one portal (the stored format's), so of an edge's steps onto several floors the first in the falls
file to pass is the portal and the others stay records. The landing edges tried are the open edges (not a tile border,
not joined) of the landing's star: the landing triangle and the ground triangles reached from it across edges through
the step's stored landing (star). The walk from a crossing on to the landing stays in that ground triangle, and the
landing leads on into the landing triangle at no length, so a portal onto the star reaches all the step reaches. Nearest
the step's landing first, the first edge that passes every test is the portal:
- the edges face each other: each edge's ends lie on or beyond the other's line on its outward side, not both on it.
  The quad ledge-start, ledge-end, landing-start, landing-end then turns one way at every corner (its four turns are
  those four signs) and has area, so it is convex and holds every crossing.
- every pair of ends, one from each edge, differs in height by at most STEP_UP: heights are linear along each edge,
  so the four pairs bound every crossing's rise. The affine height bounds of every original supporting face also
  have to fit the step limit over both edges. A failed span leaves the producer's witnessed point step as a record.
- both ledge ends lie within the falls stage's radius of the landing edge in plan (distance to a segment is convex in
  the point, so the ends bound the whole edge); for the way back also both landing ends within the radius of the ledge.
- no raw face other than liquid meets the convex hull of the body standing at the four ends. The body at an axis
  point is the build's polygon (BODY_XY) from STEP to HEIGHT over the axis's height (the build's blocked rule tilts it
  by the floor's slope in the frame lifted off the floor, which is this level prism in the tile's frame), and a body
  crossing straight from a ledge point to a landing point is a convex combination of the four. The meeting is closed:
  a face that only touches the hull refuses the portal.
- the way back (flags bit 0) also needs the portal's landing triangle to be ground, or steep ground whose edge is not
  left only by climbing the face (surface_falls' uphill rule).
Coordinates are the lattice's integers and the vertex heights' half yards; the body's corners and the raw faces are
the doubles the build uses, taken as exact rationals. The hull test proves each answer exactly: a parting plane, or a
meeting point, proposed by a double simplex and checked in rationals, else an exact simplex decides.

A pair of edges is stored once: when each edge is a step's ledge with the other its landing, the row whose ledge has
the lower key stays, walkable both ways since each way passed.

A step the tile's own portal admits is not stored as a record (admitted): the portal leaves the step's ledge triangle,
lands in the step's landing triangle or a ground triangle of its star, and the step's straight walk from ledge point
to landing point crosses the portal's ledge edge, then its landing edge (or, both ways, the other way round). The walk
is then one of the crossings the portal holds, followed by a walk inside the portal's landing triangle, and the search
finds it, or one no dearer, by the portal.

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


def star(mesh, u, p):
    """The triangles reached from triangle u across edges through lattice point p (which u holds): the surface around p
    by its own adjacency, never a floor that only touches it."""
    out, todo = {u}, [u]
    while todo:
        w = todo.pop()
        for k, n in enumerate(mesh.adj[w]):
            a, b = (mesh.verts[mesh.tris[w][i % 3]] for i in (k, k + 1))
            if (
                n >= 0
                and n not in out
                and mesh_in.cross(a, b, p) == 0
                and min(a[0], b[0]) <= p[0] <= max(a[0], b[0])
                and min(a[1], b[1]) <= p[1] <= max(a[1], b[1])
            ):
                out.add(n)
                todo.append(n)
    return out


def admitted(mesh):
    """The indices in mesh.falls of the steps within the tile a portal of the tile admits: the portal leaves the
    step's ledge triangle into its landing triangle or a ground triangle of the landing's star, and the step's walk
    from its ledge point to its landing point crosses the portal's ledge edge, then (or at the same point) its landing
    edge, or for a portal walkable both ways its landing edge, then its ledge edge."""
    by = {}
    for g in mesh.portals:
        by.setdefault(g.ledge[0], []).append((g.ledge, g.landing))
        if g.both:
            by.setdefault(g.landing[0], []).append((g.landing, g.ledge))
    out = set()
    for i, f in enumerate(mesh.falls):
        if f.kind != mesh_in.STEP or f.end_tile != mesh.rc:
            continue
        around = None
        for near, far in by.get(f.start_tri, ()):
            if far[0] != f.end_tri:
                if mesh.cls[far[0]] != mesh_in.GROUND:
                    continue
                around = around or star(mesh, f.end_tri, f.landing)
                if far[0] not in around:
                    continue
            s = crossing(mesh, f.ledge, f.landing, *near)
            r = crossing(mesh, f.ledge, f.landing, *far)
            if s is not None and r is not None and s <= r:
                out.add(i)
                break
    return out
