"""Tests for tools/baker/mesh_blocks.py: blocks round-trip through the runtime loader, stay within CAP, follow the
curve, and carry each tile's far copy beside it.

python3 -I tools/mesh_blocks_test.py
"""

import hashlib
import re
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
sys.path.insert(0, str(ROOT / "tools" / "baker"))
import check_package  # noqa: E402
import mesh_blocks  # noqa: E402
import mesh_finish  # noqa: E402
import mesh_layout  # noqa: E402
import mesh_sections  # noqa: E402
from grid import KEY  # noqa: E402

# Prints every tile of map 0 and every far group, as hex, read through Routing/MeshTile.lua's loader after loading the
# pack the way the client does (tests/mesh_env.lua).
DUMP = r"""
package.path = "tests/?.lua;" .. package.path
local env = require("mesh_env")
env.unpack(arg[1])
local T = env.load().MeshTile
local data = ShortestPathForeverMesh[0]
local keys = {}
for key in pairs(data.index) do
	keys[#keys + 1] = key
end
table.sort(keys)
local function hex(s)
	return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end
for _, key in ipairs(keys) do
	print("tile", key, hex(T.source(0, key)))
end
for key in pairs(data.far.index) do
	print("far", key, hex(T.source(0, key, true)))
end
"""

PKGMETA = "package-as: ShortestPathForever\n\nignore:\n  - tools\n"
MOVE = "\nmove-folders:\n"


def varints(values):
    out = bytearray()
    for v in values:
        mesh_layout.varint(out, v)
    return bytes(out)


def blob(*sections):
    """A tile blob holding `sections` (S0 to S3) behind a real header."""
    head = mesh_sections.MAGIC + bytes((mesh_sections.VERSION, 1, 1)) + struct.pack("<i", -512)
    return mesh_sections.compress(head + varints(len(s) for s in sections) + b"".join(sections))


def noise(seed, n):
    """`n` bytes zlib cannot shrink, so the stored blob is about `n` bytes long and holds every byte value."""
    out = b""
    while len(out) < n:
        out += hashlib.sha256(f"{seed} {len(out)}".encode()).digest()
    return out[:n]


def groups(tiles, far=b"far"):
    """A far group `far` for each group of `tiles`."""
    return {mesh_finish.far_group_key(k): far for k in tiles}


class MeshBlocksTest(unittest.TestCase):
    def dump(self, root):
        script = root / "dump.lua"
        script.write_text(DUMP)
        text = subprocess.run(
            ["luajit", str(script), str(root)], cwd=ROOT, check=True, capture_output=True, text=True
        ).stdout
        got = {"tile": {}, "far": {}}
        for kind, key, data in (line.split("\t") for line in text.splitlines()):
            got[kind][int(key)] = bytes.fromhex(data)
        return got

    def test_every_byte_survives_the_literal_and_the_loader(self):
        blobs = {(0, 52, c): blob(b"s0", noise(c, 4000), noise(-c, 300), b"s3") for c in (30, 31, 36)}
        fars = {mesh_finish.far_group_key(k): blob(b"s0", b"", noise(k[2] + 100, 300), b"s3") for k in blobs}
        stored = b"".join(blobs.values()) + b"".join(fars.values())
        self.assertEqual(set(stored), set(range(256)))  # every byte value is written through the escapes
        pairs = zip(stored, stored[1:], strict=False)
        self.assertTrue(any(a == 0 and 48 <= b <= 57 for a, b in pairs))  # a NUL before a digit
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            mesh_blocks.write(root, blobs, fars)
            got = self.dump(root)
        self.assertEqual(got["tile"], {r * KEY + c: b for (_m, r, c), b in blobs.items()})
        self.assertEqual(got["far"], {r * KEY + c: b for (_m, r, c), b in fars.items()})

    def test_duplicate_tile_bytes_share_one_literal_inside_a_block(self):
        data = blob(b"s0", noise(0, 400), b"", b"")
        tiles = {(0, 52, c): data for c in (28, 29, 36)}
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            mesh_blocks.write(root, tiles, groups(tiles, data))
            files = [root / path for path in mesh_blocks.mesh_files(root) if "/Tiles" in path]
            self.assertEqual(len(files), 2)
            for path in files:
                text = path.read_bytes()
                self.assertEqual(text.count(mesh_blocks.quoted(data)), 1)
                self.assertIn(b"]=T[", text)
                self.assertIn(b"]=" + mesh_blocks.quoted(data), text)
                self.assertNotIn(b'] = "', text)
            got = self.dump(root)
        self.assertEqual(got["tile"], {r * KEY + c: data for _, r, c in tiles})
        self.assertEqual(got["far"], {r * KEY + c: data for _, r, c in groups(tiles)})

    def test_the_literal_escapes_only_what_the_lexer_reads_otherwise(self):
        data = bytes(range(256)) + b"\x001\x00a\\0\r\n"
        text = mesh_blocks.literal(data)
        self.assertEqual(text.count(b"\\000"), 1)  # the NUL before "1"; the NUL before "a" stays short
        # each of the five escaped bytes costs one more byte, the NUL before a digit three: 5 in the range, 7 after it
        self.assertEqual(len(text), len(data) + 12)
        self.assertEqual(set(text), set(range(256)) - {0, 10, 13})  # every byte but these is written raw

    def test_literal_chooses_the_shorter_delimiter(self):
        single = b'"' * 5 + b"\x001\x00a\\\r\n'"
        double = b"'" * 5 + b'\x001\x00a\\\r\n"'
        self.assertEqual(mesh_blocks.quoted(single)[:1], b"'")
        self.assertEqual(mesh_blocks.quoted(double)[:1], b'"')
        self.assertEqual(mesh_blocks.quoted(bytes((39, 34)))[:1], b'"')
        tiles = {(0, 52, 28): single, (0, 52, 29): double}
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            mesh_blocks.write(root, tiles, groups(tiles, single))
            self.assertEqual(self.dump(root)["tile"], {r * KEY + c: b for (_, r, c), b in tiles.items()})

    def test_the_curve_visits_every_tile_once_stepping_to_a_neighbour(self):
        order = sorted(
            ((r, c) for r in range(mesh_blocks.GRID) for c in range(mesh_blocks.GRID)),
            key=lambda rc: mesh_blocks.hilbert(*rc),
        )
        self.assertEqual(sorted(mesh_blocks.hilbert(r, c) for r, c in order), list(range(mesh_blocks.GRID**2)))
        for (r0, c0), (r1, c1) in zip(order, order[1:], strict=False):
            self.assertEqual(abs(r0 - r1) + abs(c0 - c1), 1)

    def test_blocks_fill_to_the_cap_in_curve_order(self):
        # A literal is about 1.02 bytes per stored byte: each small tile is about 0.4 of the cap, two fit, three do not.
        blobs = {
            (0, r, c): blob(b"", noise(r * KEY + c, mesh_blocks.CAP * 2 // 5), b"", b"")
            for r in (10, 11)
            for c in (20, 21)
        }
        blobs[(0, 40, 40)] = blob(b"", noise(9, mesh_blocks.CAP * 11 // 10), b"", b"")  # a literal over the cap alone
        files = mesh_blocks.pack(blobs, {})
        blocks = {}
        for path, text in files.items():
            if "/Tiles" in path and "Far" not in path:
                self.assertTrue(len(text) <= mesh_blocks.CAP or text.count(b"\nT[") == 1, path)
                blocks[path] = sorted(
                    int(line[2 : line.index(b"]")]) for line in text.split(b"\n") if line.startswith(b"T[")
                )
        # The curve runs 10_20, 11_20, 11_21, 10_21, then 40_40.
        self.assertEqual(sorted(blocks.values()), [[10020, 11020], [10021, 11021], [40040]])
        self.assertIn("Tiles003.lua\n", files["Mesh/ShortestPathForeverMesh0/ShortestPathForeverMesh0.toc"])
        self.assertNotIn("Tiles004.lua", files["Mesh/ShortestPathForeverMesh0/ShortestPathForeverMesh0.toc"])
        index = files["Data/MeshIndex.lua"]
        self.assertIn("\t\t40040, 1, 3,\n", index)

    def test_each_map_digest_names_its_tiles(self):
        def digests(blobs, far=b"far"):
            index = mesh_blocks.pack(blobs, groups(blobs, far))["Data/MeshIndex.lua"]
            return dict(re.findall(r'\[(\d+)\] = \{ digest = "([0-9a-f]{16})"', index))

        a, b, c = blob(b"a", b"", b"", b""), blob(b"b", b"", b"", b""), blob(b"c", b"", b"", b"")
        base = digests({(0, 1, 1): a, (0, 1, 2): b, (1, 2, 2): c})
        self.assertEqual(base, digests({(0, 1, 2): b, (1, 2, 2): c, (0, 1, 1): a}))
        rebaked = digests({(0, 1, 1): a, (0, 1, 2): blob(b"B", b"", b"", b""), (1, 2, 2): c})
        self.assertNotEqual(rebaked["0"], base["0"])
        self.assertEqual(rebaked["1"], base["1"])
        self.assertNotEqual(digests({(0, 1, 1): a, (0, 1, 2): b, (1, 2, 2): c}, b"other far copy"), base)

    def test_repack_replaces_blocks_and_manifest(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / ".pkgmeta").write_text(PKGMETA)
            two = {(0, 1, 1): blob(b"a", b"", b"", b""), (1, 62, 62): blob(b"b", b"", b"", b"")}
            mesh_blocks.write(root, two, groups(two))
            one = {(0, 1, 1): blob(b"c", b"", b"", b"")}
            names = mesh_blocks.write(root, one, groups(one))
            self.assertEqual(
                names, ["Mesh/ShortestPathForeverMesh0/Tiles001.lua", "Mesh/ShortestPathForeverMeshFar0_001/Tiles.lua"]
            )
            self.assertEqual(
                sorted(mesh_blocks.validate_pack(root, (root / mesh_blocks.INDEX).read_text())),
                mesh_blocks.mesh_files(root),
            )
            self.assertFalse((root / "Mesh/ShortestPathForeverMesh1").exists())
            old = root / "Mesh/ShortestPathForeverMesh0_001/Tiles.lua"
            old.parent.mkdir()
            old.write_bytes(b"old layout")
            mesh_blocks.write(root, one, groups(one))
            self.assertFalse(old.parent.exists())
            mesh_blocks.write(root, {}, {})
            self.assertEqual((root / ".pkgmeta").read_text(), PKGMETA)
            self.assertEqual(list((root / "Mesh").iterdir()), [root / mesh_blocks.MANIFEST])

    def test_a_bake_directory_reads_each_blob_with_its_far_copy_past_the_logs(self):
        with tempfile.TemporaryDirectory() as temporary:
            spm = Path(temporary)
            for name, data in (("0000_01_02.spm", b"near"), ("0000_01_02.far", b"far"), ("0000_01_02.log", b"x")):
                (spm / name).write_bytes(data)
            self.assertEqual(mesh_blocks.read_blobs(spm), ({(0, 1, 2): b"near"}, {(0, 1, 2): b"far"}))
            (spm / "0000_01_02.far").unlink()
            with self.assertRaises(ValueError):
                mesh_blocks.read_blobs(spm)

    def test_a_map_without_a_name_is_refused(self):
        with self.assertRaises(ValueError):
            mesh_blocks.pack({(9, 0, 0): blob(b"", b"", b"", b"")}, {})

    def _pack(self, root, tiles):
        mesh_blocks.write(root, tiles, groups(tiles))
        return root

    def test_the_index_names_its_blocks_and_refuses_a_gap(self):
        tiles = {(0, 1, 1): blob(b"a", b"", b"", b""), (1, 62, 62): blob(b"b", b"", b"", b"")}
        index = mesh_blocks.pack(tiles, groups(tiles))["Data/MeshIndex.lua"]
        self.assertEqual(
            mesh_blocks.read_index(index),
            {0: (1, 1), 1: (1, 1)},
        )
        with self.assertRaises(ValueError):
            mesh_blocks.read_index(index.replace("1001, 1, 1,", "1001, 1, 3,"))
        with self.assertRaises(ValueError):
            mesh_blocks.read_index(mesh_blocks.INDEX_HEAD + mesh_blocks.INDEX_TAIL)

    def test_an_imported_pack_replaces_the_checkouts_blocks_and_manifest(self):
        with tempfile.TemporaryDirectory() as temporary:
            pack, repo = Path(temporary, "pack"), Path(temporary, "repo")
            self._pack(repo, {(1, 62, 62): blob(b"b", b"", b"", b"")})
            self._pack(pack, {(0, 1, 1): blob(b"a", b"", b"", b"")})
            names = mesh_blocks.import_pack(pack, repo)
            self.assertEqual([n for n in mesh_blocks.mesh_files(repo) if "/Tiles" in n], names)
            for filename in (mesh_blocks.INDEX, mesh_blocks.MANIFEST):
                self.assertEqual((repo / filename).read_bytes(), (pack / filename).read_bytes())
            (pack / names[0]).unlink()
            with self.assertRaises(ValueError):
                mesh_blocks.import_pack(pack, repo)

    def _child(self, root):
        self._pack(root, {(0, 1, 1): blob(b"a", b"", b"", b"")})
        return root / "Mesh/ShortestPathForeverMesh0"

    def test_a_maps_tiles_are_one_load_on_demand_addon(self):
        interface = mesh_blocks.main_interface()
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            two = {
                (0, r, c): blob(b"a", noise(r * 7 + c, mesh_blocks.CAP * 2 // 5), b"", b"")
                for r in (10, 11)
                for c in (20, 21)
            }
            mesh_blocks.write(root, two, groups(two))
            child = root / "Mesh/ShortestPathForeverMesh0"
            self.assertEqual(
                (child / "ShortestPathForeverMesh0.toc").read_text(),
                f"## Interface: {interface}\n"
                "## Title: Shortest Path Forever - Walking map (Eastern Kingdoms)\n"
                "## Notes: Walkable ground for walking routes in Eastern Kingdoms. Loaded on arrival there.\n"
                "## Group: ShortestPathForever\n"
                "## LoadOnDemand: 1\n"
                "## Dependencies: ShortestPathForever\n"
                "## X-License: GPL-3.0-or-later\n"
                "## IconTexture: Interface\\AddOns\\ShortestPathForever\\media\\Icon\n\n"
                "Tiles001.lua\nTiles002.lua\n",
            )
            self.assertEqual(
                sorted(p.name for p in child.iterdir()),
                ["LICENSE", "ShortestPathForeverMesh0.toc", "Tiles001.lua", "Tiles002.lua"],
            )
            self.assertEqual((child / "LICENSE").read_bytes(), (ROOT / "LICENSE").read_bytes())
            self.assertTrue(
                (child / "Tiles001.lua")
                .read_bytes()
                .startswith(mesh_blocks.HEADER.encode() + b"local T = ShortestPathForeverMesh[0].tiles\n")
            )

    def test_the_manifest_lists_only_far_blocks(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            self._child(root)
            self.assertEqual(
                (root / mesh_blocks.MANIFEST).read_text(),
                '<Ui xmlns="http://www.blizzard.com/wow/ui/">\n'
                '\t<Script file="ShortestPathForeverMeshFar0_001\\Tiles.lua"/>\n</Ui>\n',
            )

    def test_validate_refuses_a_toc_listing_a_missing_file_or_a_stale_interface(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            toc = self._child(root) / "ShortestPathForeverMesh0.toc"
            index = (root / mesh_blocks.INDEX).read_text()
            good = toc.read_text()
            mesh_blocks.validate_pack(root, index)
            toc.write_text(good + "Tiles002.lua\n")
            with self.assertRaisesRegex(ValueError, r"--tocs"):
                mesh_blocks.validate_pack(root, index)
            toc.write_text(good.replace(f"Interface: {mesh_blocks.main_interface()}", "Interface: 10000"))
            with self.assertRaisesRegex(ValueError, r"--tocs"):
                mesh_blocks.validate_pack(root, index)
            toc.write_text(good.replace("LoadOnDemand: 1", "LoadOnDemand: 0"))
            with self.assertRaisesRegex(ValueError, r"--tocs"):
                mesh_blocks.validate_pack(root, index)
            toc.write_text(good)
            (toc.parent / "LICENSE").write_bytes(b"other")
            with self.assertRaisesRegex(ValueError, "stale or edited"):
                mesh_blocks.validate_pack(root, index)
            (toc.parent / "LICENSE").write_bytes((ROOT / "LICENSE").read_bytes())
            (toc.parent / "notes.txt").write_text("x")
            with self.assertRaisesRegex(ValueError, "not a file"):
                mesh_blocks.validate_pack(root, index)

    def test_tocs_rewrites_the_scaffolding_and_keeps_the_blocks(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            child = self._child(root)
            tiles = (child / "Tiles001.lua").read_bytes()
            (child / "ShortestPathForeverMesh0.toc").write_text("## Interface: 10000\n")
            (child / "LICENSE").unlink()
            (root / mesh_blocks.MANIFEST).write_text("")
            mesh_blocks.refresh(root)
            mesh_blocks.validate_pack(root, (root / mesh_blocks.INDEX).read_text())
            self.assertEqual((child / "Tiles001.lua").read_bytes(), tiles)

    def test_package_requires_one_addon_and_a_complete_mesh_manifest(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            self.assertIsNone(check_package.validate_mesh(root), "a checkout without a pack")
            self._pack(root, {(0, 1, 1): blob(b"a", b"", b"", b"")})
            toc = root / "ShortestPathForever.toc"
            toc.write_text("Data\\MeshIndex.lua\nMesh\\Mesh.xml\n")
            (root / ".pkgmeta").write_text(PKGMETA)
            with self.assertRaisesRegex(SystemExit, "move-folders"):
                check_package.validate_mesh(root)
            (root / ".pkgmeta").write_text(
                PKGMETA + MOVE + "  ShortestPathForever/Mesh/ShortestPathForeverMesh0: ShortestPathForeverMesh0\n"
            )
            self.assertIsNone(check_package.validate_mesh(root))
            self.assertEqual(check_package.mesh_addons(root), ("ShortestPathForeverMesh0",))
            toc.write_text("Mesh\\Mesh.xml\nData\\MeshIndex.lua\n")
            with self.assertRaisesRegex(SystemExit, "must immediately follow"):
                check_package.validate_mesh(root)
            toc.write_text("Data\\MeshIndex.lua\nMesh\\Mesh.xml\n")
            (root / mesh_blocks.MANIFEST).write_text(mesh_blocks.manifest({}))
            with self.assertRaisesRegex(SystemExit, "--tocs"):
                check_package.validate_mesh(root)


if __name__ == "__main__":
    unittest.main()
