"""A tile's falls from compiled surface builds (tools/baker/surface_bake.py), by tools/baker/surface_falls.cpp.

A walker steps off an open edge of ground or steep ground: one that is not a tile border, not joined to another edge,
and folded onto no neighbour. An edge of steep ground whose only way off climbs the face (its outward normal is
exactly the face's uphill direction, Mesh.Descends) is never left. A walker walks on when a surface within a step lies
under the point one lattice step past the edge. Otherwise it falls onto the highest surface lower than a step, on the
part of it past the edge's line, within the radius in plan: a wall under the ledge pushes the falling body off it by
at most the body polygon's corner radius (the build cuts a floor that far from a wall), and the ledge's and the
landing's ends are each rounded onto the lattice by up to half a step on both axes. Of equally high contacts the
nearest in plan lands, then the smaller tile and triangle. A fall from a ledge that stands at the foot of a wall (the
build's own body test blocks the point past the edge) is no fall, nor is one of FALL_SAFE or more (the client's
damaging falls are not baked). Each fall is the edge's midpoint to the landing's point nearest it; the stage writes
both triangles, the landing's in its own tile's surface numbering, and each end is stored at mesh_in.end_point of its
triangle.

tools/baker/mesh_bake.py runs the stage on every tile (its falls pass). attach(mesh, path) gives a TileMesh its own
falls; arrivals(rc, falls_dir) gives the landings of the neighbours' falls into tile rc.
"""

import math
import sys
from dataclasses import dataclass
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import gen_nav  # noqa: E402
import mesh_in  # noqa: E402

SOURCE = Path(__file__).resolve().with_name("surface_falls.cpp")


@dataclass
class Row:
    """One fall as the stage wrote it: triangles in their tiles' surface numbering, ends in world yards."""

    start_tri: int
    start: tuple  # (X, Y, Z), the ledge's edge's midpoint
    delta: tuple  # the landing tile less this tile, (rows, columns)
    end_tri: int
    end: tuple  # (X, Y, Z), the landing
    corners: tuple  # the landing triangle's corners as its tile stores them, ((x, y, z) steps, ...)
    z_base: int  # the landing tile's height base


def read(path):
    """The radius and the rows of the falls the stage wrote to path."""
    lines = Path(path).read_text().splitlines()
    key, radius = lines[0].split()
    if key != "radius":
        raise ValueError(f"{path} is not a falls file")
    rows = []
    for line in lines[1:]:
        v = line.split()
        n = [int(k) for k in v[10:]]
        rows.append(
            Row(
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
    numbering, each end stored at mesh_in.end_point of its triangle."""
    rc = (mesh.rc[0] + row.delta[0], mesh.rc[1] + row.delta[1])
    sx, sy = mesh.local(row.start[0], row.start[1])
    height = row.start[2] - row.end[2]
    horizontal = math.hypot(row.end[0] - row.start[0], row.end[1] - row.start[1])
    return mesh_in.Fall(
        mesh_in.FALL,
        row.start,
        row.end,
        row.start_tri,
        rc,
        row.end_tri,
        height,
        gen_nav.drop_cost(horizontal, height),
        mesh_in.fall_class(height),
        mesh_in.end_point([mesh.verts[v] for v in mesh.tris[row.start_tri]], mesh.z_base, sx, sy, row.start[2]),
        landing(row, rc),
    )


def attach(mesh, path):
    """Set mesh.falls to the falls the stage wrote to path for the tile of surface build mesh."""
    mesh.falls = [make_fall(mesh, row) for row in read(path)[1]]


def arrivals(rc, falls_dir):
    """(triangle in rc's surface numbering, stored landing) of every fall the stage found from a neighbour tile into
    tile rc, from the neighbours' outputs in falls_dir (one map's RR_CC.falls)."""
    out = []
    for dr in (-1, 0, 1):
        for dc in (-1, 0, 1):
            path = Path(falls_dir) / f"{rc[0] + dr:02d}_{rc[1] + dc:02d}.falls"
            if (dr or dc) and path.exists():
                out += [(row.end_tri, landing(row, rc)) for row in read(path)[1] if row.delta == (-dr, -dc)]
    return out
