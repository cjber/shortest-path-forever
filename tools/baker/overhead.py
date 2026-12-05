"""Read TrinityCore's assembled VMAP collision files and place their models in the world."""

import math
import struct

from .grid import ADT_EDGE
from .terrain import TILE

VMAP_MAGIC = b"VMAP_4.E"
MOD_HAS_BOUND = 1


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
        return ADT_EDGE * TILE - px - scale * x, ADT_EDGE * TILE - py - scale * y, pz + scale * z

    return world
