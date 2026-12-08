"""Provenance checks for converting the coarse baker's bitmap rows."""

import struct
import sys
import unittest
import zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "baker"))
import mesh_blocks  # noqa: E402
import mesh_coarse  # noqa: E402


class MeshCoarseTest(unittest.TestCase):
    def test_import_preserves_forward_order_transpose_escapes_and_header_tail(self):
        # One square with three entrances and an isolated entrance in a second square.
        header = struct.pack("<5H", 2, 1, 3, 2, 1) + bytes(24)
        tail = bytes(5)
        raw = header + bytes((6, 0, 2, 0, 255, 172, 2, 255, 172, 2, 1)) + tail
        packed = mesh_blocks.literal(zlib.compress(raw))
        legacy = b'ShortestPathForeverMeshCoarse = {\n\t[99] = "' + packed + b'",\n}\n'
        baked = b"map 99 %d\n" % len(raw) + raw
        self.assertEqual(
            mesh_coarse.lua(mesh_coarse.legacy_blobs(legacy)), mesh_coarse.lua(mesh_coarse.baked_blobs(baked))
        )

        count, indexed_header, streams = mesh_coarse.index(raw)
        self.assertEqual(count, 4)
        self.assertEqual(zlib.decompress(indexed_header), b"C2" + header + struct.pack("<4I", 1, 1, 1, 4) + tail)
        self.assertEqual(list(streams), [1])
        forward, reverse = map(zlib.decompress, streams[1])
        self.assertEqual(
            forward,
            struct.pack("<4I", 0, 2, 2, 3)
            + bytes((1, 0, 255, 2, 0, 255, 1, 0, 1))
            + struct.pack("<4I", 0, 300, 1, 300),
        )
        self.assertEqual(
            reverse,
            struct.pack("<4I", 0, 0, 2, 3)
            + bytes((0, 0, 255, 2, 0, 1, 0, 0, 255))
            + struct.pack("<4I", 0, 300, 2, 300),
        )

    def test_import_rejects_edges_that_cannot_be_used(self):
        header = struct.pack("<3H", 1, 1, 1) + bytes(6)
        for row, message in ((bytes((2, 1)), "outside the square"), (bytes((1, 0)), "zero coarse cost code")):
            with self.subTest(row=row), self.assertRaisesRegex(ValueError, message):
                mesh_coarse.index(header + row)


if __name__ == "__main__":
    unittest.main()
