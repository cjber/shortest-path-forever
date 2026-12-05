import struct
import unittest

from tools.baker.terrain import (
    CELL_SIZE,
    CELLS_PER_GRID,
    HEIGHT_AS_INT8,
    HEIGHT_AS_INT16,
    NO_HEIGHT,
    Tile,
)

MAGIC, VERSION, BUILD = b"MAPS", 10, 70862


def map_file(kind, v9, v8, grid_height=0.0, grid_max=0.0, holes=None):
    flags = {"flat": NO_HEIGHT, "int16": HEIGHT_AS_INT16, "int8": HEIGHT_AS_INT8}.get(kind, 0)
    values = b""
    if kind == "float":
        values = struct.pack(f"<{len(v9) + len(v8)}f", *v9, *v8)
    elif kind == "int16":
        values = struct.pack(f"<{len(v9) + len(v8)}H", *v9, *v8)
    elif kind == "int8":
        values = struct.pack(f"<{len(v9) + len(v8)}B", *v9, *v8)
    height = struct.pack("<4sIff", b"MHGT", flags, grid_height, grid_max) + values
    height_offset = 44
    holes_offset = height_offset + len(height) if holes else 0
    header = struct.pack(
        "<4s10I", MAGIC, VERSION, BUILD, 0, 0, height_offset, len(height), 0, 0, holes_offset, len(holes or b"")
    )
    return header + height + (holes or b"")


def hole_bitmap(row, col):
    holes = bytearray(CELLS_PER_GRID * CELLS_PER_GRID * CELL_SIZE)
    index = (row // CELL_SIZE) * CELLS_PER_GRID * CELL_SIZE + (col // CELL_SIZE) * CELL_SIZE + row % CELL_SIZE
    holes[index] |= 1 << (col % CELL_SIZE)
    return bytes(holes)


class TerrainTileTest(unittest.TestCase):
    def test_flat_tile_is_one_height(self):
        tile = Tile(map_file("flat", [], [], 7.25, 7.25), "flat")
        self.assertEqual(tile.height(0.5, 0.5), 7.25)

    def test_float_tile_interpolates_the_server_triangles(self):
        # A plane V9[i][j] = i + j, with each V8 the mean of its four corners, is exact under GridMap's triangles.
        v9 = [float(i + j) for i in range(129) for j in range(129)]
        v8 = [float(i + j + 1) for i in range(128) for j in range(128)]
        tile = Tile(map_file("float", v9, v8), "float")
        self.assertAlmostEqual(tile.height(65.5 / 128, 33.5 / 128), 99.0)

    def test_int16_and_int8_tiles_scale_between_their_bounds(self):
        tile = Tile(map_file("int16", [65535] * (129 * 129), [65535] * (128 * 128), -10.0, 10.0), "int16")
        self.assertEqual(tile.height(0.5, 0.5), 10.0)
        tile = Tile(map_file("int8", [255] * (129 * 129), [255] * (128 * 128), -10.0, 10.0), "int8")
        self.assertEqual(tile.height(0.5, 0.5), 10.0)

    def test_a_hole_has_no_terrain(self):
        tile = Tile(
            map_file("float", [0.0] * (129 * 129), [0.0] * (128 * 128), holes=hole_bitmap(64, 64)),
            "holes",
        )
        self.assertIsNone(tile.height(0.5, 0.5))
        self.assertEqual(tile.height(0.5, 0.6), 0.0)

    def test_rejects_another_map_version(self):
        data = bytearray(map_file("flat", [], [], 1.0, 1.0))
        struct.pack_into("<I", data, 4, 9)
        with self.assertRaisesRegex(ValueError, "Unsupported"):
            Tile(bytes(data), "old")


if __name__ == "__main__":
    unittest.main()
