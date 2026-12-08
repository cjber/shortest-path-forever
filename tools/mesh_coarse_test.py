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
        # A fixed place in square 2, its two costs and the exact point used to bake them.
        key = b"\x05taxi1"
        identity = b"99:0:0:10"
        place = key + bytes((192, 132, 61)) * 2 + struct.pack("<H2B", 2, 5, 9)
        tail = bytes(4) + b"\x01" + place + key + bytes([len(identity)]) + identity
        raw = header + bytes((6, 0, 2, 0, 255, 172, 2, 255, 172, 2, 1)) + tail
        packed = mesh_blocks.literal(zlib.compress(raw))
        legacy = b'ShortestPathForeverMeshCoarse = {\n\t[99] = "' + packed + b'",\n}\n'
        baked = b"map 99 %d\n" % len(raw) + raw
        self.assertEqual(
            mesh_coarse.lua(mesh_coarse.legacy_blobs(legacy)), mesh_coarse.lua(mesh_coarse.baked_blobs(baked))
        )

        count, indexed_header, streams = mesh_coarse.index(raw)
        self.assertEqual(count, 4)
        self.assertEqual(zlib.decompress(indexed_header), b"C3" + header + bytes((1, 0, 0, 0, 1)) + tail)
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

    def test_import_escape_weight_respects_quarter_yard_rounding(self):
        for crossing in (False, True):
            for separation, weight, valid in ((0, 0, False), (30, 4, False), (2, 4, True)):
                with self.subTest(crossing=crossing, separation=separation, weight=weight):
                    squares = (2, 0, 1, 65, 1) if crossing else (1, 1, 2)
                    header = struct.pack(f"<{len(squares)}H", *squares)
                    # Adjacent diagonal squares shift both stored coordinates by 1000 lattice units.
                    qx, qy = (1000 + separation, 1000) if crossing else (separation, 0)
                    columns = bytes((0, 0, 0, 0, 0, qx % 256, 0, qx // 256, 0, qy % 256, 0, qy // 256))
                    stream = (
                        bytes((0, 0, 1, 1, 1, 1, 2, 2, 255, weight, 0))
                        if crossing
                        else bytes((2, 0, 255, weight)) + bytes(5)
                    )
                    raw = header + columns + stream
                    if valid:
                        mesh_coarse.index(raw)
                    else:
                        with self.assertRaisesRegex(ValueError, "invalid coarse escape weight"):
                            mesh_coarse.index(raw)

    def test_crossing_merges_the_components_of_separate_squares(self):
        header = struct.pack("<5H", 2, 1, 1, 2, 1) + bytes(12)
        # Both squares have one entrance and no internal edge. A crossing goes from 1 to 2.
        crossing = bytes((1, 1, 1, 1, 2, 1, 1, 0))
        _, packed, _ = mesh_coarse.index(header + bytes(2) + crossing)
        self.assertEqual(zlib.decompress(packed), b"C3" + header + bytes((1, 0, 0)) + crossing)

    def test_disconnected_entrances_span_two_label_bytes(self):
        count = 257
        header = struct.pack("<3H", 1, 0, count) + bytes(6 * count)
        raw = header + bytes(count * ((count + 7) // 8)) + bytes(5)
        _, packed, _ = mesh_coarse.index(raw)
        labels = struct.pack(f"<{count}H", *range(count))
        self.assertEqual(zlib.decompress(packed), b"C3" + header + bytes((2,)) + labels + bytes(5))

    def test_import_rejects_edges_that_cannot_be_used(self):
        header = struct.pack("<3H", 1, 1, 1) + bytes(6)
        for row, message in ((bytes((2, 1)), "outside the square"), (bytes((1, 0)), "zero coarse cost code")):
            with self.subTest(row=row), self.assertRaisesRegex(ValueError, message):
                mesh_coarse.index(header + row)


if __name__ == "__main__":
    unittest.main()
