"""A tile's steps and falls from compiled surface builds (tools/baker/surface_bake.py), by
tools/baker/surface_falls.cpp.

A walker steps off an open edge of ground or steep ground: one that is not a tile border, not joined to another edge,
and folded onto no neighbour. An edge of steep ground whose only way off climbs the face (its outward normal is exactly
the face's uphill direction, Mesh.Descends) is never left. The body leaving the edge meets the part of each surface past
the edge's line within the radius in plan: a wall under the ledge pushes a falling body off it by at most the body
polygon's corner radius (the build cuts a floor that far from a wall), and the ledge's and the surface's ends are each
rounded onto the lattice by up to half a step on both axes. Its contact with a surface is the surface's point nearest
the edge's midpoint, found exactly on the lattice. A contact within STEP_UP of the ledge, above or below, is a step; one
lower is a fall; one higher is a riser no step climbs. Heights are compared exactly in the tiles' stored units, so a
drop of exactly STEP_UP is a step, as mesh_in's STEP_UP rule reads it. The edge keeps the highest contact of each kind,
of equally high ones the nearest in plan, then the smaller tile and triangle, so an edge can be both stepped and fallen
off: a body on the step's surface still drops past its far side where the step's surface ends. A ledge that stands at
the foot of a wall (the build's own body test blocks the point one lattice step past the edge) is left by neither, and a
fall of FALL_SAFE or more is not baked (the client's damaging falls). Each is the edge's midpoint to the contact; the
stage writes both triangles, the landing's in its own tile's surface numbering, and each end is stored at
mesh_in.end_point of its triangle.

tools/baker/mesh_bake.py runs the stage on every tile (its falls pass). attach(mesh, path) gives a TileMesh its own
steps and falls (mesh.falls, by kind); arrivals(rc, falls_dir) gives the landings of the neighbours' steps and falls
into tile rc.
"""

import math
import sys
from dataclasses import dataclass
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
    start: tuple  # (X, Y, Z), the ledge's edge's midpoint
    delta: tuple  # the landing tile less this tile, (rows, columns)
    end_tri: int
    end: tuple  # (X, Y, Z), the landing
    corners: tuple  # the landing triangle's corners as its tile stores them, ((x, y, z) steps, ...)
    z_base: int  # the landing tile's height base


def read(path):
    """The radius and the rows of the steps and falls the stage wrote to path."""
    lines = Path(path).read_text().splitlines()
    key, radius = lines[0].split()
    if key != "radius":
        raise ValueError(f"{path} is not a falls file")
    rows = []
    for line in lines[1:]:
        kind, *v = line.split()
        n = [int(k) for k in v[10:]]
        rows.append(
            Row(
                KINDS[kind],
                int(v[0]),
                tuple(float(k) for k in v[1:4]),
                (int(v[4]), int(v[5])),
                int(v[6]),
                tuple(float(k) for k in v[7:10]),
                (tuple(n[0:3]), tuple(n[3:6]), tuple(n[6:9])),
                n[9],
            )
        )
    return float(radius), rows


def landing(row, rc):
    """Where a row's landing is stored on its triangle in its tile rc (steps)."""
    ox, oy = mesh_in.tile_origin(rc)
    ex = (row.end[0] - ox) * mesh_in.XY_STEPS + mesh_in.XY_BIAS
    ey = (row.end[1] - oy) * mesh_in.XY_STEPS + mesh_in.XY_BIAS
    return mesh_in.end_point(row.corners, row.z_base, ex, ey, row.end[2])


def make_fall(mesh, row):
    """The mesh_in.Fall of one row, from a tile of the surface build mesh: its triangles in their tiles' surface
    numbering, each end stored at mesh_in.end_point of its triangle. A step costs its run, as a walk does."""
    rc = (mesh.rc[0] + row.delta[0], mesh.rc[1] + row.delta[1])
    sx, sy = mesh.local(row.start[0], row.start[1])
    height = row.start[2] - row.end[2]
    horizontal = math.hypot(row.end[0] - row.start[0], row.end[1] - row.start[1])
    step = row.kind == mesh_in.STEP
    return mesh_in.Fall(
        row.kind,
        row.start,
        row.end,
        row.start_tri,
        rc,
        row.end_tri,
        height,
        horizontal if step else player.drop_cost(horizontal, height),
        mesh_in.SAFE if step else mesh_in.fall_class(height),
        mesh_in.end_point([mesh.verts[v] for v in mesh.tris[row.start_tri]], mesh.z_base, sx, sy, row.start[2]),
        landing(row, rc),
    )


def attach(mesh, path):
    """Set mesh.falls to the steps and falls the stage wrote to path for the tile of surface build mesh."""
    mesh.falls = [make_fall(mesh, row) for row in read(path)[1]]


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
