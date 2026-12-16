import base64
import re
import tempfile
import unittest
import zlib
from pathlib import Path
from unittest.mock import patch

from tools.pack_nav import BLOCK_BYTES, read_map, read_packed, write_bundle
from tools.pack_nav_clearance import pack_clearance, pair_directions, restore_clearance, write_records
from tools.pack_nav_columns import pack_columns, restore_columns


class NavigationPackingTest(unittest.TestCase):
    def source(self, root):
        directory = root / "ShortestPathForever_Nav0"
        directory.mkdir()
        path = directory / "Nav0.lua"
        path.write_text(
            "ShortestPathForeverPathData = ShortestPathForeverPathData or {}\n"
            "-- stylua: ignore\nShortestPathForeverPathData[0] = {\n"
            '\tcells = 67,\n\tgraph = {\n\t\t[1] = "AAA",\n\t},\n'
            '\tgrid = {\n\t\t[1] = "' + "ABCD" * 9000 + '",\n\t},\n'
            '\theight = {\n\t\t[1] = "EEE",\n\t},\n'
            '\tfloor = {\n\t\t[2] = "GGG",\n\t},\n}\n'
        )
        (directory / "ShortestPathForever_Nav0.toc").write_text("## LoadOnDemand: 1\n\nNav0.lua\n")
        return path

    def test_indexed_graph_keeps_arbitrary_bytes(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            src = self.source(root)
            graph = bytes(range(256)) * 65
            encoded = base64.b64encode(graph).decode("ascii").rstrip("=")
            source = src.read_text().replace('"AAA"', f'"{encoded}"')
            source = source.replace("\tcells = 67,", "\tcells = 67,\n\tgraphFormat = 1,")
            src.write_text(source)
            _, before, *_ = read_map(src, 0)
            write_bundle(root, [src])
            _, after, *_ = read_packed(root / "Nav/Nav0.lua", 0)
            self.assertEqual(before, after)
            part = (root / "Nav/Nav0_1.lua").read_text()

            def inflate(field):
                row = next(line for line in part.splitlines() if line.startswith(f"data.packed.{field}[1]"))
                return b"".join(zlib.decompress(base64.b64decode(block)) for block in re.findall(r'"([^"]+)"', row))

            self.assertEqual(inflate("graph"), graph)
            self.assertEqual(inflate("grid"), b"ABCD" * 9000)

    def test_bundle_preserves_data_and_is_stable(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            path = self.source(root)
            before = read_map(path, 0)[1]
            write_bundle(root, [path])
            bundled = root / "Nav/Nav0.lua"
            self.assertEqual(before, read_packed(bundled, 0)[1])
            for part in (root / "Nav").glob("Nav0_*.lua"):
                for block in re.findall(r'"([A-Za-z0-9+/=]+)"', part.read_text()):
                    self.assertLessEqual(len(zlib.decompress(base64.b64decode(block))), BLOCK_BYTES)
            self.assertFalse(list(root.glob("ShortestPathForever_Nav*")))
            first = {p.relative_to(root): p.read_bytes() for p in root.rglob("*") if p.is_file()}
            write_bundle(root, [bundled])
            self.assertEqual(first, {p.relative_to(root): p.read_bytes() for p in root.rglob("*") if p.is_file()})

    def test_ceiling_field_survives_packing(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            path = self.source(root)
            path.write_text(path.read_text()[:-2] + '\tceiling = {\n\t\t[1] = "BkrE",\n\t},\n}\n')
            write_bundle(root, [path])
            _, fields, *_ = read_packed(root / "Nav/Nav0.lua", 0)
            self.assertEqual(fields.get("ceiling"), {1: "BkrE"})

    def test_format_four_packs_clearance_and_restores_raw_records(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            path = self.source(root)
            floor = "A" * 12 + "AAAAIABAB"
            source = path.read_text().replace('"GGG"', f'"{floor}"')
            source = source.replace("\tcells = 67,", "\tcells = 2,\n\tformat = 4,\n\tfloorFormat = 1,")
            path.write_text(source)
            write_bundle(root, [path])
            bundled = root / "Nav/Nav0.lua"
            row = next(
                line for line in (root / "Nav/Nav0_1.lua").read_text().splitlines() if "data.packed.floor" in line
            )
            packed = b"".join(zlib.decompress(base64.b64decode(block)) for block in re.findall(r'"([^"]+)"', row))
            self.assertEqual(packed[:13], b"A" * 12 + b"!")
            self.assertEqual(read_packed(bundled, 0)[1]["floor"], {2: floor})

    def test_columnar_bundle_restores_headers_priced_link_and_every_clearance_layout(self):
        floors = b"AAGDBgCAC" + b"ABgCAA" * 5
        prefix = floors + b"AABAAQAAAAACBGAABAAEIIAAH"
        raw = prefix + write_records([(0, 4, 1), (1, 0, 0), (1, 9, 2)])
        for candidate in pack_clearance(raw, 2, pack_columns):
            self.assertTrue(candidate.startswith(b":"))
            self.assertEqual(restore_clearance(restore_columns(candidate), 2), raw)

        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            path = self.source(root)
            source = path.read_text().replace('"GGG"', f'"{raw.decode()}"')
            path.write_text(source.replace("cells = 67,", "cells = 2,\n\tformat = 4,\n\tfloorFormat = 1,"))
            with patch("tools.pack_nav.pack_columns", side_effect=lambda prefix, _: prefix + b"A"):
                with self.assertRaisesRegex(ValueError, "Map 0 cluster 2 changed during floor packing"):
                    write_bundle(root, [path])
            self.assertTrue(path.is_file())
            write_bundle(root, [path])
            bundled = root / "Nav/Nav0.lua"
            self.assertEqual(read_packed(bundled, 0)[1]["floor"][2].encode(), raw)
            part = root / "Nav/Nav0_1.lua"
            first = part.read_bytes()
            write_bundle(root, [bundled])
            self.assertEqual(part.read_bytes(), first)

    def test_standing_offsets_survive_every_floor_layout(self):
        floors = b"AAGDBgCAC" + b"ABgCAA" * 5
        prefix = floors + b"AABAAQAAAAACBGAABAAEIIAAH"
        stands = b"@AAC" + b"CB" + b"A/" + b"gB"
        records = write_records([(0, 4, 1), (1, 0, 0), (1, 9, 2)])
        origin = b"|AABAAEIIBEU"
        for raw in (prefix + stands, prefix + stands + records, prefix + stands + origin + records):
            candidates = list(pack_clearance(raw, 2, pack_columns))
            self.assertTrue(candidates)
            for candidate in candidates:
                self.assertIn(stands, candidate)
                self.assertEqual(restore_clearance(restore_columns(candidate), 2), raw)

    def test_a_bundle_keeps_a_cluster_with_standing_offsets(self):
        floor = "A" * 12 + "@AABDA/"
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            path = self.source(root)
            source = path.read_text().replace('"GGG"', f'"{floor}"')
            path.write_text(source.replace("cells = 67,", "cells = 2,\n\tformat = 4,\n\tfloorFormat = 1,"))
            write_bundle(root, [path])
            self.assertEqual(read_packed(root / "Nav/Nav0.lua", 0)[1]["floor"], {2: floor})

    def test_clearance_records_keep_noncanonical_order_and_repetitions(self):
        prefix = b"A" * 12
        raw = prefix + write_records([(0, 5, 0), (0, 1, 0), (0, 1, 0)])
        self.assertEqual(list(pack_clearance(raw, 2, pack_columns)), [raw])

    def test_floor_columns_restore_long_deltas_heights_and_priced_links(self):
        # Two floors share cell 63. Their 12-bit heights cross zero in both the low and high bytes.
        floors = b"AAC" + b"/AAA" + b"B//AA" + b"A" + b"CAAAA"
        bases = b"AAB" + b"/AAB" + b"AB"
        landings = b"AAE" + b"BACD" + b"AACBG"
        # Include both signed offset extremes, layer 63, and the priced-walk bit in the 12-bit cost.
        drops = b"AAC" + b"AAAAP///" + b"//APAAAB"
        prefix = floors + bases + landings + drops
        tail = b"!" + bytes(range(128))
        packed = pack_columns(prefix, len(floors + bases + landings))
        self.assertTrue(packed.startswith(b":"))
        self.assertEqual(restore_columns(packed + tail), prefix + tail)

    def test_layer_planes_restore_each_target_layers_wet_and_narrow_bits(self):
        prefix = b"A" * 12
        raw = prefix + write_records([(0, 1, 0), (1, 2, 1), (1, 11, 2), (3, 8, 1)])
        candidates = list(pack_clearance(raw, 2))
        self.assertEqual({candidate[len(prefix) : len(prefix) + 1] for candidate in candidates}, {b"!", b"~", b"^"})
        for candidate in candidates:
            self.assertEqual(restore_clearance(candidate, 2), raw)

    def test_reverse_directions_share_the_forward_edges_byte(self):
        # All four return steps land on cell 4. The boundary bit wraps within the base cells.
        plane = bytearray(11)
        for node, direction in ((7, 1), (5, 3), (8, 7), (6, 6), (0, 7), (9, 3)):
            plane[node] |= 1 << direction
        packed = pair_directions(plane, 3)
        self.assertEqual(packed[4], 2 + 8 + 128 + 64)
        self.assertEqual(packed[5], 128)
        self.assertEqual(packed[9:], plane[9:])
        self.assertEqual(pair_directions(packed, 3, restore=True), plane)

    def test_replacing_one_map_preserves_other_maps(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            source = self.source(root)
            other = root / "Nav1.lua"
            other.write_text(source.read_text().replace("PathData[0]", "PathData[1]"))
            write_bundle(root, [source, other])
            before = read_packed(root / "Nav/Nav1.lua", 1)[1]
            write_bundle(root, [root / "Nav/Nav0.lua"])
            self.assertEqual(before, read_packed(root / "Nav/Nav1.lua", 1)[1])
            self.assertIn("Nav1.lua", (root / "Nav/Nav.xml").read_text())

    def test_missing_compressed_file_fails_before_repacking(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            write_bundle(root, [self.source(root)])
            (root / "Nav/Nav0_1.lua").unlink()
            metadata = (root / "Nav/Nav0.lua").read_bytes()
            with self.assertRaisesRegex(ValueError, "inventory"):
                write_bundle(root, [root / "Nav/Nav0.lua"])
            self.assertEqual(metadata, (root / "Nav/Nav0.lua").read_bytes())

    def test_bad_input_leaves_previous_layout_untouched(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            path = self.source(root)
            source = path.read_bytes()
            with self.assertRaises(ValueError):
                write_bundle(root, [path], limit=128)
            self.assertEqual(source, path.read_bytes())
            self.assertFalse((root / "Nav").exists())


if __name__ == "__main__":
    unittest.main()
