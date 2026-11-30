import subprocess
import tempfile
import unittest
from pathlib import Path

from tools import pack_mesh

ROOT = Path(__file__).resolve().parents[1]

# Prints every tile of map 0 the pack holds, as hex, after loading it the way the client does (tests/mesh_env.lua).
DUMP = r"""
package.path = "tests/?.lua;" .. package.path
require("mesh_env").unpack(arg[1])
local data = ShortestPathForeverMesh[0]
local keys = {}
for key in pairs(data.index) do
	keys[#keys + 1] = key
end
table.sort(keys)
for _, key in ipairs(keys) do
	if data.tiles[key] == nil then
		assert(C_AddOns.LoadAddOn(string.format("ShortestPathForeverMesh0_%02d_%02d",
			math.floor(key / 100 / data.side), math.floor(key % 100 / data.side))))
	end
	print(key, (data.tiles[key]:gsub(".", function(c) return string.format("%02x", c:byte()) end)))
end
"""

PKGMETA = "package-as: ShortestPathForever\n\nignore:\n  - tools\n"


class MeshPackingTest(unittest.TestCase):
    def dump(self, root):
        script = root / "dump.lua"
        script.write_text(DUMP)
        text = subprocess.run(
            ["luajit", str(script), str(root)], cwd=ROOT, check=True, capture_output=True, text=True
        ).stdout
        return {int(key): bytes.fromhex(value) for key, value in (line.split("\t") for line in text.splitlines())}

    def test_every_byte_survives_the_literal(self):
        every = bytes(range(256))
        blobs = {
            (0, 52, 31): every + every[::-1],
            (0, 52, 30): b'"\\\n0\x001\x7f9\xff',  # escapes, then digits after every escaped byte
            (0, 53, 36): b"",
        }
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            names = pack_mesh.write(root, blobs)
            self.assertEqual(names, ["ShortestPathForeverMesh0_13_07", "ShortestPathForeverMesh0_13_09"])
            got = self.dump(root)
        self.assertEqual(got, {r * 100 + c: blob for (_m, r, c), blob in blobs.items()})

    def test_repack_replaces_blocks_and_the_package_section(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / ".pkgmeta").write_text(PKGMETA)
            pack_mesh.write(root, {(0, 1, 1): b"a", (1, 62, 62): b"b"})
            pack_mesh.write(root, {(0, 1, 1): b"c"})
            self.assertEqual(sorted(p.name for p in (root / "Mesh").iterdir()), ["ShortestPathForeverMesh0_00_00"])
            block = root / "Mesh" / "ShortestPathForeverMesh0_00_00"
            self.assertEqual(
                sorted(p.name for p in block.iterdir()), ["LICENSE", "ShortestPathForeverMesh0_00_00.toc", "Tiles.lua"]
            )
            self.assertIn("## LoadOnDemand: 1\n", (block / "ShortestPathForeverMesh0_00_00.toc").read_text())
            self.assertEqual(
                (root / ".pkgmeta").read_text(),
                PKGMETA
                + "\n# Mesh blocks, written by tools/pack_mesh.py.\nmove-folders:\n"
                + "  ShortestPathForever/Mesh/ShortestPathForeverMesh0_00_00: ShortestPathForeverMesh0_00_00\n",
            )
            pack_mesh.write(root, {})
            self.assertEqual((root / ".pkgmeta").read_text(), PKGMETA)
            self.assertEqual(list((root / "Mesh").iterdir()), [])

    def test_a_map_without_a_name_is_refused(self):
        with self.assertRaises(ValueError):
            pack_mesh.pack({(9, 0, 0): b""}, "16001")


if __name__ == "__main__":
    unittest.main()
