"""Sample solid surfaces from TrinityCore's ADT height field and assembled VMAP collision meshes."""

import math
import struct
from functools import lru_cache
from pathlib import Path

from .geometry import clip_convex, clip_segment
from .terrain import RESOLUTION, TILE, Terrain
from .tiles import PLAYER_STEP

VMAP_MAGIC = b"VMAP_4.E"
MOD_HAS_BOUND = 1
MOD_PATH_ONLY = 4

# TileConfig::CELL_HEIGHT in trinitycore-nav.patch. Recast requires three of these
# voxels of clearance for a walkable span, so a hit within one is part of its floor.
RECAST_CELL_HEIGHT = 0.5


class Reader:
    def __init__(self, path):
        self.path = path
        self.data = path.read_bytes()
        self.position = 0

    def take(self, size):
        start = self.position
        self.position += size
        if self.position > len(self.data):
            raise ValueError(f"Truncated VMAP: {self.path}")
        return self.data[start : self.position]

    def expect(self, tag):
        if self.take(len(tag)) != tag:
            raise ValueError(f"Expected {tag!r} in VMAP: {self.path}")

    def read(self, fmt):
        fmt = "<" + fmt
        return struct.unpack(fmt, self.take(struct.calcsize(fmt)))

    def integer(self):
        return self.read("I")[0]

    def skip_bih(self):
        self.take(24)
        self.take(4 * self.integer())
        self.take(4 * self.integer())


@lru_cache(maxsize=32)
def read_model(path):
    reader = Reader(path)
    reader.expect(VMAP_MAGIC)
    reader.expect(b"WMOD")
    header_size, flags, _root = reader.read("III")
    if header_size != 8:
        raise ValueError(f"Unsupported VMAP model header: {path}")
    if reader.position == len(reader.data):
        return flags, []
    reader.expect(b"GMOD")
    groups = []
    for _ in range(reader.integer()):
        # Bounding box, WMO group flags and group ID precede collision geometry.
        reader.take(32)
        reader.expect(b"VERT")
        vertices_size, vertices_count = reader.read("II")
        if vertices_size != 4 + 12 * vertices_count:
            raise ValueError(f"Invalid VMAP vertex count: {path}")
        if not vertices_count:
            continue
        vertices = tuple(struct.iter_unpack("<fff", reader.take(12 * vertices_count)))
        reader.expect(b"TRIM")
        triangle_size, triangle_count = reader.read("II")
        if triangle_size != 4 + 12 * triangle_count:
            raise ValueError(f"Invalid VMAP triangle count: {path}")
        triangles = tuple(struct.iter_unpack("<III", reader.take(12 * triangle_count)))
        groups.append((vertices, triangles))
        reader.expect(b"MBIH")
        reader.skip_bih()
        reader.expect(b"LIQU")
        reader.take(reader.integer())
    reader.expect(b"GBIH")
    reader.skip_bih()
    return flags, groups


def transform(position, rotation, scale):
    """TerrainBuilder::transformVertices in world (X, Y, Z), using ModelInstance's ZYX Euler rotation."""
    px, py, pz = position
    pitch, yaw, roll = map(math.radians, rotation)
    cx, sx = math.cos(roll), math.sin(roll)
    cy, sy = math.cos(pitch), math.sin(pitch)
    cz, sz = math.cos(yaw), math.sin(yaw)

    def world(vertex):
        x, y, z = vertex
        y, z = cx * y - sx * z, sx * y + cx * z
        x, z = cy * x + sy * z, -sy * x + cy * z
        x, y = cz * x - sz * y, sz * x + cz * y
        return 32 * TILE - px - scale * x, 32 * TILE - py - scale * y, pz + scale * z

    return world


def model_triangles(vmaps, map_id, row, col):
    path = vmaps / f"{map_id:04d}" / f"{map_id:04d}_{row:02d}_{col:02d}.vmtile"
    if not path.is_file():
        return
    reader = Reader(path)
    reader.expect(VMAP_MAGIC)
    for _ in range(reader.integer()):
        flags, _adt, _spawn, px, py, pz, rx, ry, rz, scale = reader.read("2BI7f")
        if flags & MOD_HAS_BOUND:
            reader.take(24)
        name = reader.take(reader.integer()).decode()
        if flags & MOD_PATH_ONLY:
            continue
        model_flags, groups = read_model(vmaps / f"{name}.vmo")
        world = transform((px, py, pz), (rx, ry, rz), scale)
        for vertices, triangles in groups:
            vertices = [world(point) for point in vertices]
            for a, b, c in triangles:
                if model_flags & 1:  # WorldModel::IsM2; TerrainBuilder flips M2 winding.
                    a, c = c, a
                yield vertices[a], vertices[b], vertices[c]
    if reader.position != len(reader.data):
        raise ValueError(f"Trailing data in VMAP tile: {path}")


def crosses_standing_column(triangle, start, end, z, centre_z):
    """Intersect a model triangle with the player's upright clearance swept from an anchor to its cell centre."""
    ax, ay = start
    dx, dy = end[0] - ax, end[1] - ay
    span = dx * dx + dy * dy
    if not span:
        return False
    # Measure height relative to the floor as it rises or falls along the sweep.
    points = []
    for x, y, h in triangle:
        t = ((x - ax) * dx + (y - ay) * dy) / span
        points.append((t, h - t * (centre_z - z), (x - ax) * dy - (y - ay) * dx))
    clearance = (0, 1, z + RECAST_CELL_HEIGHT, z + 3 * RECAST_CELL_HEIGHT)
    if all(side == 0 for _, _, side in points):
        return bool(clip_convex([p[:2] for p in points], clearance))
    cuts = []
    for i, (t, h, side) in enumerate(points):
        u, k, other = points[i - 1]
        if side == 0:
            cuts.append((t, h))
        elif side * other < 0:
            f = side / (side - other)
            cuts.append((t + f * (u - t), h + f * (k - h)))
    return bool(cuts) and clip_segment(cuts[0], cuts[-1], clearance) is not None


class ClusterSurfaces:
    """Index source collision triangles by cell, then sample at a baked layer's anchor."""

    def __init__(self, maps_dir, map_id, row, col, cells, *, keep_walls=False):
        maps_dir = Path(maps_dir)
        self.terrain = Terrain(maps_dir, map_id).tile(row, col)
        self.east = (32 - row) * TILE
        self.north = (32 - col) * TILE
        self.x0 = self.east - TILE
        self.y0 = self.north - TILE
        self.cells = cells
        self.bins = {}
        for triangle in model_triangles(maps_dir.parent / "vmaps", map_id, row, col):
            (ax, ay, az), (bx, by, bz), (cx, cy, cz) = triangle
            denominator = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)
            if denominator == 0 and not keep_walls:
                continue  # A vertical triangle has no single height at an XY point.
            x0, y0 = self.cell(min(ax, bx, cx), min(ay, by, cy))
            x1, y1 = self.cell(max(ax, bx, cx), max(ay, by, cy))
            plane = (ax, ay, az, bx - ax, by - ay, bz - az, cx - ax, cy - ay, cz - az, denominator)
            for ix in range(max(0, x0), min(cells - 1, x1) + 1):
                for iy in range(max(0, y0), min(cells - 1, y1) + 1):
                    self.bins.setdefault((ix, iy), []).append(plane)

    def cell(self, x, y):
        return math.floor((x - self.x0) * self.cells / TILE), math.floor((y - self.y0) * self.cells / TILE)

    def terrain_at(self, x, y):
        if not self.terrain:
            return None
        # A narrow floor anchor may lie on its tile's low border. The height reader wraps a fraction of 1.
        edge = math.nextafter(1.0, 0.0)
        u = min(edge, (self.east - x) / TILE)
        v = min(edge, (self.north - y) / TILE)
        return self.terrain.height(u, v)

    def structure_at(self, x, y):
        """Projected triangle intersections at the anchor, with their orientation."""
        for ax, ay, az, bx, by, bz, cx, cy, cz, denominator in self.bins.get(self.cell(x, y), ()):
            if denominator == 0:
                continue
            dx, dy = x - ax, y - ay
            u = (dx * cy - dy * cx) / denominator
            v = (bx * dy - by * dx) / denominator
            if u >= 0 and v >= 0 and u + v <= 1:
                yield az + u * bz + v * cz, denominator > 0

    def standing_level(self, x, y, z):
        """The level a navmesh surface of height z really stands at. Recast keeps three voxels clear above a walkable
        span, so an upward source face inside them is that span's own floor, which the mesh runs a little below."""
        floors = [height for height, upward in self.structure_at(x, y) if upward]
        floors.append(self.terrain_at(x, y))
        own = [height for height in floors if height is not None and z < height <= z + 3 * RECAST_CELL_HEIGHT]
        return min(own, default=z)

    def blocks_anchor(self, anchor, centre, z, centre_z):
        """Both points lie in one raster cell. Check the model faces indexed in that cell, including vertical walls.
        Between two levels a step apart, a face that rises no higher than the upper one is the step's riser (a kerb
        the native mesh climbs), not a wall: the clearance swept along a straight floor would cut its top edge."""
        cell = self.cell((anchor[0] + centre[0]) / 2, (anchor[1] + centre[1]) / 2)
        low, high = min(z, centre_z), max(z, centre_z)
        step = high - low <= PLAYER_STEP
        for ax, ay, az, bx, by, bz, cx, cy, cz, _ in self.bins.get(cell, ()):
            top = max(az, az + bz, az + cz)
            if (
                top < low + RECAST_CELL_HEIGHT
                or (step and top <= high + RECAST_CELL_HEIGHT)
                or min(az, az + bz, az + cz) > high + 3 * RECAST_CELL_HEIGHT
            ):
                continue
            triangle = ((ax, ay, az), (ax + bx, ay + by, az + bz), (ax + cx, ay + cy, az + cz))
            if crosses_standing_column(triangle, anchor, centre, z, centre_z):
                return True
        return False

    def buries_floor(self, anchor, centre, z, centre_z):
        """Whether solid ADT rises through a standing level along the anchor's path to the centre."""
        level = z + RECAST_CELL_HEIGHT
        start, end = self.terrain_at(*anchor), self.terrain_at(*centre)
        if self.terrain is None or (start is not None and start > level):
            return False  # An underground floor can run beneath intact terrain.
        if not self.terrain.holes and end is not None and end > centre_z + RECAST_CELL_HEIGHT:
            return True  # A continuous heightfield must cross the standing level between these endpoints.
        # A ridge may rise and fall between clear endpoints. An entrance through a hole, however,
        # can put a real cave below terrain without crossing a solid face.
        size = TILE / RESOLUTION
        xy = [((self.east - x) / size, (self.north - y) / size) for x, y in (anchor, centre)]
        (x0, y0), (x1, y1) = xy
        cuts = {0.0, 1.0}
        # Grid lines and the two diagonals divide each ADT square into four affine triangles.
        for a, b in ((x0, x1), (y0, y1), (x0 + y0, x1 + y1), (x0 - y0, x1 - y1)):
            for line in range(math.floor(min(a, b)) + 1, math.ceil(max(a, b))):
                cuts.add((line - a) / (b - a))
        bounds = sorted(cuts)

        def along(t):
            return self.terrain.height((x0 + (x1 - x0) * t) / RESOLUTION, (y0 + (y1 - y0) * t) / RESOLUTION)

        for lo, hi in zip(bounds, bounds[1:], strict=False):
            # Interior samples stay on the correct side of a hole boundary. On this triangle they
            # give the exact two limiting heights of the clipped segment by linear extrapolation.
            first, second = along((2 * lo + hi) / 3), along((lo + 2 * hi) / 3)
            if first is not None and second is not None:
                ends = (2 * first - second, 2 * second - first)
                if ends[0] <= level + lo * (centre_z - z) and ends[1] > level + hi * (centre_z - z):
                    return True
        return False

    def above(self, x, y, floor_z, water=False):
        """Return the extracted height and kind of cover at a walkable layer's anchor."""
        terrain = self.terrain_at(x, y)
        structures = list(self.structure_at(x, y))
        if not water:
            # Recast approximates the original surface. Match the floor to the nearest upward source face
            # before testing what lies above it; otherwise even open ground can appear under itself.
            floors = [height for height, upward in structures if upward]
            if terrain is not None:
                floors.append(terrain)
            if floors:
                floor_z = min(floors, key=lambda height: abs(height - floor_z)) + RECAST_CELL_HEIGHT
        if terrain is not None and terrain > floor_z:
            yield terrain, "terrain"
        ceiling = min((height for height, _ in structures if height > floor_z), default=None)
        if ceiling is not None:
            yield ceiling, "structure"
