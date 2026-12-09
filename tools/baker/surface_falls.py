"""A tile's steps and falls from compiled surface builds (tools/baker/surface_bake.py), by
tools/baker/surface_falls.cpp.

A walker steps off an open edge of ground or steep ground: one that is not a tile border, not joined to another edge,
and folded onto no neighbour. An edge of steep ground whose only way off climbs the face (its outward normal is exactly
the face's uphill direction, Mesh.Descends) is never left, and a steep edge is left only from its part at or below its
midpoint, since reaching any higher part climbs along the face. The body leaving the edge meets
the part of each surface past the edge's line within the radius in plan: a wall under the ledge pushes a falling body
off it by at most the body polygon's corner radius (the build cuts a floor that far from a wall), and the ledge's and
the surface's ends are each rounded onto the lattice by up to half a step on both axes. Its contact with a surface is
the surface's point nearest the edge's midpoint, found exactly on the lattice. A contact within STEP_UP of the ledge,
above or below, is a step; one lower is a fall; one higher is a riser no step climbs, the rise being measured from the
point of the edge the body leaves from (on a steep edge below the ledge), not from the ledge. Stored motion must meet
the packed step and fall limits. The physical rise is checked from the original floor planes over the encoded chord.
When their bound crosses the step limit, supported intervals on the chord prove a step or a safe downward fall. The edge
keeps the highest fall the move can take, of equally high ones the nearest in plan, then the smaller tile and triangle,
and by the same order the best step onto each floor in reach (a tile's triangles joined by shared edges and joins,
steep ground apart from the rest, as the walk does not climb it): the body steps from the edge onto whichever floor it
chooses, so a second floor is a move of its own. An edge can be
both stepped and fallen off: a body on the step's surface still drops past its far side where the step's surface ends.
A triangle the walk reaches turning about either end of the edge is no contact: a step onto that floor would land on
ground the walk already takes, in place of ground past a gap. A move is not taken from a
point of the ledge at the foot of a wall (the build's own body test blocks the point one lattice step past the edge
there, with the body on the higher of the ledge and the contact, since a step up lifts it onto the contact): the body
leaves instead from the edge's lattice crossing clear of the wall nearest that point that still meets the surface within
the radius at a contact of the same kind. A raw wall above both endpoints' floors can also block the centerline of the
stored step. The stage checks the original floor where its carved patch supports the endpoint, so a lip at the
original floor height is passable even when the floor rounds down. The stage writes the tile's own surfaces a wall
keeps from every eligible contact (walled), or whose raw support within the raw reach of the edge is more than a step
above the edge's own raw floor everywhere (riser), whether its stored heights round the rise to a step or not.
A fall of FALL_SAFE or more, or within mesh_landing.EPS of it, is not baked,
since the client damages it. The next best contact stands in for one not taken. Nor is a fall through a gap narrower
than the body:
off an edge of a hole in the surface (a ring of open and wall edges on no tile border, winding over itself nowhere in
plan) every point of which lies strictly within RADIUS of its ring, to below the ring's lowest corner. The body's axis
cannot stand over such a gap clear of its rim, so it rests on the rim. A step across the gap stays. The stage writes
the ledge's triangle and edge and the landing's triangle in their tiles' surface numbering. On ground, the ledge
defaults to mesh_in.ledge_point of its edge. When a step needs the contact's departure to stay within reach after
snapping, or when the edge is steep, it uses the triangle's lattice point nearest that departure. The landing is stored
at mesh_in.end_point of its triangle. Between those stored ends, a step must stay within the stage's plan radius
and STEP_UP in either direction. A fall must stay below FALL_SAFE on their triangles' planes.

tools/baker/mesh_bake.py runs the stage on every tile (its falls pass). attach(mesh, path) gives a TileMesh its own
steps and falls (mesh.falls, by kind); arrivals(rc, falls_dir) gives the landings of the neighbours' steps and falls
into tile rc.
"""

import math
import sys
from dataclasses import dataclass
from fractions import Fraction
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import mesh_in  # noqa: E402
import player  # noqa: E402

SOURCE = Path(__file__).resolve().with_name("surface_falls.cpp")
KINDS = {"step": mesh_in.STEP, "fall": mesh_in.FALL}


@dataclass
class Row:
    """One step or fall as the stage wrote it: triangles in their tiles' surface numbering, ends in world yards."""

    kind: int  # mesh_in.STEP or mesh_in.FALL
    start_tri: int
    edge: int  # the ledge's edge of start_tri
    start: tuple  # (X, Y, Z), the ledge midpoint or the departure chosen for steep ground or a step
    delta: tuple  # the landing tile less this tile, (rows, columns)
    end_tri: int
    end: tuple  # (X, Y, Z), the landing
    corners: tuple  # the landing triangle's corners as its tile stores them, ((x, y, z) steps, ...)
    z_base: int  # the landing tile's height base
    ledge: tuple  # (x, y) steps, the ledge as stored on start_tri


def read(path):
    """Radius, moves and two ledge maps of landing triangles: wall-blocked and physically too high."""
    lines = Path(path).read_text().splitlines()
    key, radius = lines[0].split()
    if key != "radius":
        raise ValueError(f"{path} is not a falls file")
    rows = []
    barriers = {"walled": {}, "riser": {}}
    for line in lines[1:]:
        kind, *v = line.split()
        if kind in barriers:
            t, e, landing = (int(k) for k in v)
            barriers[kind].setdefault((t, e), set()).add(landing)
            continue
        n = [int(k) for k in v[11:]]
        rows.append(
            Row(
                KINDS[kind],
                int(v[0]),
                int(v[1]),
                tuple(float(k) for k in v[2:5]),
                (int(v[5]), int(v[6])),
                int(v[7]),
                tuple(float(k) for k in v[8:11]),
                (tuple(n[0:3]), tuple(n[3:6]), tuple(n[6:9])),
                n[9],
                (n[10], n[11]),
            )
        )
    return float(radius), rows, barriers["walled"], barriers["riser"]


def landing(row, rc):
    """Where a row's landing is stored on its triangle in its tile rc (steps)."""
    ox, oy = mesh_in.tile_origin(rc)
    ex = (row.end[0] - ox) * mesh_in.XY_STEPS + mesh_in.XY_BIAS
    ey = (row.end[1] - oy) * mesh_in.XY_STEPS + mesh_in.XY_BIAS
    return mesh_in.end_point(row.corners, row.z_base, ex, ey, row.end[2])


def stored_height(corners, z_base, point):
    """Yards, exactly, at stored point (x, y) steps of the plane of a triangle with these stored corners on a tile of
    height base z_base."""
    z = mesh_in.plane_z(corners, Fraction(point[0]), point[1])
    return Fraction(z_base, mesh_in.Z_BASE_STEPS) + z / mesh_in.Z_STEPS


def make_fall(mesh, row):
    """The mesh_in.Fall of one row, from a tile of the surface build mesh: its triangles in their tiles' surface
    numbering, the ledge where the stage stored it and the landing at mesh_in.end_point of its triangle. A step costs
    its run, as a walk does."""
    rc = (mesh.rc[0] + row.delta[0], mesh.rc[1] + row.delta[1])
    corners = [mesh.verts[v] for v in mesh.tris[row.start_tri]]
    ledge, end = row.ledge, landing(row, rc)
    # the height between the stored ends, as the stage judged it and the runtime derives it
    height = float(stored_height(corners, mesh.z_base, ledge) - stored_height(row.corners, row.z_base, end))
    horizontal = math.hypot(row.end[0] - row.start[0], row.end[1] - row.start[1])
    step = row.kind == mesh_in.STEP
    return mesh_in.Fall(
        row.kind,
        row.start,
        row.end,
        row.start_tri,
        row.edge,
        rc,
        row.end_tri,
        height,
        horizontal if step else player.drop_cost(horizontal, height),
        mesh_in.SAFE if step else mesh_in.fall_class(height),
        ledge,
        end,
    )


def attach(mesh, path):
    """Set mesh.falls to the steps and falls the stage wrote to path for the tile of surface build mesh, and
    its ledge barriers to the native stage's proofs (read)."""
    _radius, rows, mesh.walled, mesh.risers = read(path)
    mesh.falls = [make_fall(mesh, row) for row in rows]


def arrivals(rc, falls_dir):
    """(triangle in rc's surface numbering, stored landing) of every step and fall the stage found from a neighbour
    tile into tile rc, from the neighbours' outputs in falls_dir (one map's RR_CC.falls)."""
    out = []
    for dr in (-1, 0, 1):
        for dc in (-1, 0, 1):
            path = Path(falls_dir) / f"{rc[0] + dr:02d}_{rc[1] + dc:02d}.falls"
            if (dr or dc) and path.exists():
                out += [(row.end_tri, landing(row, rc)) for row in read(path)[1] if row.delta == (-dr, -dc)]
    return out
