"""Read TrinityCore's extracted terrain height field (``maps/<map>_<row>_<col>.map``).

A tile holds a header, area ids, a height section and optionally holes (map_extractor/System.cpp and the server's
GridMap loader). The height section is one flat height, or V9's 129 x 129 grid and V8's 128 x 128 grid as floats,
uint16 or uint8 scaled between gridHeight and gridMaxHeight. A point over an extracted hole, or outside every
extracted tile, has no terrain.

Only the standard library is used.
"""

import struct

from .grid import ADT_TILE

TILE = ADT_TILE
RESOLUTION = 128
CELLS_PER_GRID = 16
CELL_SIZE = 8
MAP_MAGIC = b"MAPS"
MAP_VERSION = 10
HEIGHT_MAGIC = b"MHGT"

NO_HEIGHT = 0x0001
HEIGHT_AS_INT16 = 0x0002
HEIGHT_AS_INT8 = 0x0004


class Tile:
    """One ADT tile's terrain height, read from its extracted ``.map`` file."""

    def __init__(self, data, name="<map>"):
        self.name = name
        if len(data) < 44:
            raise ValueError(f"Truncated map tile: {name}")
        (
            magic,
            version,
            _build,
            _area_offset,
            _area_size,
            height_offset,
            _height_size,
            _liquid_offset,
            _liquid_size,
            holes_offset,
            holes_size,
        ) = struct.unpack_from("<4s10I", data, 0)
        if magic != MAP_MAGIC or version != MAP_VERSION:
            raise ValueError(f"Unsupported map tile {name}: {magic!r} v{version}")
        if not height_offset or height_offset + 16 > len(data):
            raise ValueError(f"Map tile {name} has no height section")
        height_magic, flags, self.grid_height, self.grid_max_height = struct.unpack_from("<4sIff", data, height_offset)
        if height_magic != HEIGHT_MAGIC:
            raise ValueError(f"Map tile {name} has no height header")
        self.v9 = None
        self.v8 = None
        self.step = 0  # 0 floats, else the integer extractor's 65535 or 255
        self.holes = None
        if not flags & NO_HEIGHT:
            position = height_offset + 16
            if flags & HEIGHT_AS_INT16:
                self.v9, position = self._integers(data, position, 129 * 129, "H", name)
                self.v8, position = self._integers(data, position, 128 * 128, "H", name)
                self.step = 65535
            elif flags & HEIGHT_AS_INT8:
                self.v9, position = self._integers(data, position, 129 * 129, "B", name)
                self.v8, position = self._integers(data, position, 128 * 128, "B", name)
                self.step = 255
            else:
                count = 129 * 129 + 128 * 128
                if position + count * 4 > len(data):
                    raise ValueError(f"Truncated height data: {name}")
                values = struct.unpack_from(f"<{count}f", data, position)
                self.v9 = values[: 129 * 129]
                self.v8 = values[129 * 129 :]
        if self.step:
            scale = (self.grid_max_height - self.grid_height) / self.step
            self.v9 = [value * scale + self.grid_height for value in self.v9]
            self.v8 = [value * scale + self.grid_height for value in self.v8]
            self.step = 0
        if holes_offset and holes_size >= CELLS_PER_GRID * CELLS_PER_GRID * CELL_SIZE:
            self.holes = data[holes_offset : holes_offset + CELLS_PER_GRID * CELLS_PER_GRID * CELL_SIZE]

    @staticmethod
    def _integers(data, position, count, code, name):
        end = position + count * struct.calcsize("<" + code)
        if end > len(data):
            raise ValueError(f"Truncated height data: {name}")
        return struct.unpack_from(f"<{count}{code}", data, position), end

    def is_hole(self, row, col):
        if not self.holes:
            return False
        cell_row, cell_col = row // CELL_SIZE, col // CELL_SIZE
        index = cell_row * CELLS_PER_GRID * CELL_SIZE + cell_col * CELL_SIZE + row % CELL_SIZE
        return bool(self.holes[index] & (1 << (col % CELL_SIZE)))

    def height(self, u, v):
        """The terrain height at fractional tile coordinates u, v (0 at the high world-x/y edge), or None."""
        x, y = RESOLUTION * u, RESOLUTION * v
        x_int, y_int = int(x), int(y)
        x, y = x - x_int, y - y_int
        x_int &= RESOLUTION - 1
        y_int &= RESOLUTION - 1
        if self.is_hole(x_int, y_int):
            return None
        if self.v9 is None or self.v8 is None:
            return self.grid_height
        v9, v8 = self.v9, self.v8
        h1 = v9[x_int * 129 + y_int]
        h5 = 2 * v8[x_int * 128 + y_int]
        if x + y < 1:
            if x > y:
                h2 = v9[(x_int + 1) * 129 + y_int]
                a, b, c = h2 - h1, h5 - h1 - h2, h1
            else:
                h3 = v9[x_int * 129 + y_int + 1]
                a, b, c = h5 - h1 - h3, h3 - h1, h1
        elif x > y:
            h2 = v9[(x_int + 1) * 129 + y_int]
            h4 = v9[(x_int + 1) * 129 + y_int + 1]
            a, b, c = h2 + h4 - h5, h4 - h2, h5 - h4
        else:
            h3 = v9[x_int * 129 + y_int + 1]
            h4 = v9[(x_int + 1) * 129 + y_int + 1]
            a, b, c = h4 - h3, h3 + h4 - h5, h5 - h4
        return a * x + b * y + c
