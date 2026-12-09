import struct
import tempfile
import unittest
import zlib
from array import array
from pathlib import Path

from tools.baker import raw_extract as rx
from tools.baker import surface_bake
from tools.baker.terrain import TILE, Tile

ROW = COL = 32  # tile (32, 32) spans x and y in [-TILE, 0], so a model at 32 * TILE lands at minus its local x, y


def cross_z(coords, t):
    a, b, c = (coords[9 * t + 3 * k : 9 * t + 3 * k + 3] for k in range(3))
    return (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])


def map_bytes(v9, v8, holes=None, liquid=b""):
    """A MAP_VERSION 10 tile with float heights, then liquid, then holes, as map_extractor writes it."""
    height = struct.pack("<4sIff", b"MHGT", 0, min(v9), max(v9)) + struct.pack(f"<{len(v9) + len(v8)}f", *v9, *v8)
    height_offset = 44
    liquid_offset = height_offset + len(height) if liquid else 0
    holes_offset = height_offset + len(height) + len(liquid) if holes else 0
    header = struct.pack(
        "<4s10I",
        b"MAPS",
        10,
        0,
        0,
        0,
        height_offset,
        len(height),
        liquid_offset,
        len(liquid),
        holes_offset,
        len(holes or b""),
    )
    return header + height + liquid + (holes or b"")


def liquid_bytes(flags, box, shown, chunks=None, chunk_flags=None, level=0.0, type_flags=1):
    """A map_liquidHeader section: ``box`` is (offsetX, offsetY, width, height) in vertices, ``shown`` the shown
    squares, ``chunks`` {(chunk row, chunk col): height(vertex row, vertex col)} over the box's chunks (others 0)."""
    out = struct.pack("<4sBBH4Bf", b"MLIQ", flags | rx.LIQUID_CHUNK_HEIGHTS, type_flags, 0, *box, level)
    if not flags & rx.LIQUID_NO_TYPE:
        out += bytes(2 * 256) + bytes(chunk_flags or [type_flags] * 256)
    if not flags & rx.LIQUID_NO_HEIGHT:
        off_x, off_y, width, height = box
        for chunk_row in range(off_y // 8, (off_y + height - 2) // 8 + 1):
            for chunk_col in range(off_x // 8, (off_x + width - 2) // 8 + 1):
                vertex = (chunks or {}).get((chunk_row, chunk_col), lambda y, x: 0.0)
                out += struct.pack("<81f", *(vertex(y, x) for y in range(9) for x in range(9)))
    mask = bytearray(128 * 128)
    for i, j in shown:
        mask[i * 128 + j] = 1
    return out + bytes(mask)


def vmo(is_m2, vertices, triangles, liquid=None, mogp=0):
    group = struct.pack("<6f", 0, 0, 0, 50, 50, 10) + struct.pack("<II", mogp, 0)
    group += b"VERT" + struct.pack("<II", 4 + 12 * len(vertices), len(vertices))
    group += b"".join(struct.pack("<3f", *v) for v in vertices)
    group += b"TRIM" + struct.pack("<II", 4 + 12 * len(triangles), len(triangles))
    group += b"".join(struct.pack("<3I", *t) for t in triangles)
    group += b"MBIH" + bytes(24) + struct.pack("<II", 0, 0)
    group += b"LIQU" + struct.pack("<I", len(liquid or b"")) + (liquid or b"")
    body = rx.VMAP_MAGIC + b"WMOD" + struct.pack("<III", 8, int(is_m2), 0) + b"GMOD" + struct.pack("<I", 1)
    return body + group + b"GBIH" + bytes(24) + struct.pack("<II", 0, 0)


def vmtile(entries):
    out = rx.VMAP_MAGIC + struct.pack("<I", len(entries))
    for spawn_id, name in entries:
        out += struct.pack("<2BI7f", 0, 0, spawn_id, 32 * TILE, 32 * TILE, 0, 0, 0, 0, 1)
        out += struct.pack("<I", len(name)) + name.encode()
    return out


def wdc5(rows, field):
    """A one-section WDC5 table of four uint8 fields, ids in a separate list; ``field`` holds each row's value."""
    record_size = 4
    storage = b"".join(struct.pack("<HHIIIII", 8 * i, 8, 0, 0, 0, 0, 0) for i in range(4))
    records = b"".join(bytes(value if i == field else 0 for i in range(4)) for _, value in rows)
    ids = struct.pack(f"<{len(rows)}I", *(record_id for record_id, _ in rows))
    header = b"WDC5" + struct.pack("<I", 5) + bytes(128)
    header += struct.pack("<9I2H", len(rows), 4, record_size, 0, 0, 0, 0, 0, 0, 4, 0)
    header += struct.pack("<7I", 4, 0, 0, len(storage), 0, 0, 1)
    sections_at = len(header) + 40 + 16 + len(storage)
    section = struct.pack("<Q8I", 0, sections_at, len(rows), 0, 0, len(ids), 0, 0, 0)
    return header + section + bytes(16) + storage + records + ids


class RawTriTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def test_round_trip(self):
        coords = [float(i) for i in range(18)]
        path = self.root / "0" / "1_2.rawtri"
        raw, packed = rx.write_rawtri(path, coords, [2, 3], [0, 4])
        got, sources, liquids = rx.read_rawtri(path)
        self.assertEqual(list(got), coords)
        self.assertEqual((bytes(sources), bytes(liquids)), (b"\x02\x03", b"\x00\x04"))
        self.assertEqual(raw, 12 + 2 * 38)
        self.assertEqual(packed, path.stat().st_size)
        version_one = rx.encode(coords, [2, 3], [0, 4])
        with self.assertRaisesRegex(ValueError, "version 1"):
            rx.decode(version_one[:4] + struct.pack("<I", 1) + version_one[8:])

    def test_an_adt_tree_is_split_onto_the_grid_and_refused_unsplit(self):
        # One triangle well inside ADT tile (ROW, COL), whose name is a valid tile name on the finer grid too.
        x, y = rx.edge(ROW) - 10.0, rx.edge(COL) - 10.0
        coords = [x, y, 0.0, x - 2.0, y, 0.0, x, y - 2.0, 0.0]
        adt = self.root / "adt"
        path = adt / "0" / f"{ROW}_{COL}.rawtri"
        path.parent.mkdir(parents=True)
        path.write_bytes(zlib.compress(rx.encode(coords, [0], [0], rx.ADT_VERSION)))
        for refuse in (rx.check_grid, rx.read_rawtri):
            with self.assertRaisesRegex(ValueError, "whole ADT tile; cut its tree with `raw_extract split`"):
                refuse(path)
        with self.assertRaisesRegex(SystemExit, "whole ADT tile"):
            surface_bake.verify_inputs(adt, self.root / "surf", [0], Path(surface_bake.__file__))
        grid = self.root / "grid"
        rx.main(["split", str(adt), "--map", "0", "--out", str(grid)])
        (tile,) = (grid / "0").glob("*.rawtri")
        rx.check_grid(tile)
        got, _, _ = rx.read_rawtri(tile)
        self.assertEqual(list(got), list(array("f", coords)))
        self.assertEqual(tile.stem, f"{rx.SUBDIV * ROW}_{rx.SUBDIV * COL}")

    def test_terrain_skips_holes_and_matches_the_height_field(self):
        v9 = [float((i * 7 + j * 3) % 11) for i in range(129) for j in range(129)]
        v8 = [float((i + 2 * j) % 5) for i in range(128) for j in range(128)]
        holes = bytearray(16 * 16 * 8)
        holes[0] = 0b10  # square (0, 1)
        data = map_bytes(v9, v8, bytes(holes))
        mesh = rx.TileMesh(rx.tile_box(ROW, COL))
        rx.add_terrain(mesh, Tile(data), ROW, COL)
        self.assertEqual(len(mesh.sources), 4 * (128 * 128 - 1))
        self.assertTrue(all(cross_z(mesh.coords, t) > 0 for t in range(len(mesh.sources))))
        # The first triangle is square (0, 0): v9[0][0], v9[1][0], then the V8 centre.
        first = list(mesh.coords[:9])
        part = TILE / 128
        self.assertEqual(first[:3], [0.0, 0.0, v9[0]])
        self.assertAlmostEqual(first[3], -part, 3)
        self.assertEqual(first[5], v9[129])
        self.assertEqual(first[8], v8[0])
        x, y = -2.5 * part - 0.3, -0.25 * part
        tile = Tile(data)
        want = tile.height((32 - ROW) - x / TILE, (32 - COL) - y / TILE)
        hits = []
        for t in range(len(mesh.sources)):
            a, b, c = (mesh.coords[9 * t + 3 * k : 9 * t + 3 * k + 3] for k in range(3))
            d = (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])
            u = ((x - a[0]) * (c[1] - a[1]) - (y - a[1]) * (c[0] - a[0])) / d
            v = ((b[0] - a[0]) * (y - a[1]) - (b[1] - a[1]) * (x - a[0])) / d
            if u >= 0 and v >= 0 and u + v <= 1:
                hits.append(a[2] + u * (b[2] - a[2]) + v * (c[2] - a[2]))
        self.assertEqual(len(hits), 1)
        self.assertAlmostEqual(hits[0], want, 3)

    def test_liquid_takes_its_squares_from_the_mask_and_keeps_every_corner(self):
        # Box rows 2-4, cols 3-5 as vertices: squares (2..3, 3..4). Square (2, 4) is dry, and its top-left vertex
        # (2, 4) is still the real top-right corner of square (2, 3).
        chunk = [1] * 256
        chunk[0] = 4  # chunk (0, 0) holds magma
        heights = {(0, 0): lambda y, x: 10.0 * y + x}
        data = liquid_bytes(0, (3, 2, 3, 3), [(2, 3), (3, 3), (3, 4)], heights, chunk)
        squares = rx.map_liquid(data, 0)
        self.assertEqual([s[0] for s in squares], [(2, 3), (3, 3), (3, 4)])
        corners = dict((s[0], s[1]) for s in squares)
        self.assertEqual(corners[(2, 3)], (23.0, 33.0, 24.0, 34.0))
        self.assertEqual(corners[(3, 4)], (34.0, 44.0, 35.0, 45.0))
        self.assertEqual({s[2] for s in squares}, {4})
        mesh = rx.TileMesh(rx.tile_box(ROW, COL))
        rx.add_map_liquid(mesh, squares, ROW, COL)
        self.assertEqual(bytes(mesh.sources), bytes([rx.SOURCE_LIQUID]) * 6)
        self.assertTrue(all(cross_z(mesh.coords, t) > 0 for t in range(6)))

    def test_each_square_takes_its_corners_from_its_own_chunk(self):
        # Chunks (0, 0) and (0, 1) share the vertex column 8: a step from 1 to 5 there, and chunk (0, 1)'s vertices
        # by its dry square (0, 8) hold 0. Squares (0, 7) and (1, 8) each keep their own chunk's heights.
        heights = {(0, 0): lambda y, x: 1.0, (0, 1): lambda y, x: 0.0 if y == 0 else 5.0}
        squares = rx.map_liquid(liquid_bytes(0, (7, 0, 3, 3), [(0, 7), (1, 8)], heights), 0)
        self.assertEqual([(s[0], s[1]) for s in squares], [((0, 7), (1.0,) * 4), ((1, 8), (5.0,) * 4)])

    def test_flat_liquid_covers_only_its_shown_squares(self):
        flat = rx.LIQUID_NO_TYPE | rx.LIQUID_NO_HEIGHT
        full = rx.map_liquid(liquid_bytes(flat, (0, 0, 129, 129), [(i, j) for i in range(128) for j in range(128)]), 0)
        self.assertEqual(len(full), 128 * 128)
        partial = liquid_bytes(flat, (5, 7, 3, 2), [(7, 5), (7, 6)], level=7.5, type_flags=2)
        self.assertEqual(rx.map_liquid(partial, 0), [((7, 5), (7.5,) * 4, 2), ((7, 6), (7.5,) * 4, 2)])
        self.assertEqual(rx.map_liquid(liquid_bytes(flat, (128, 128, 130, 130), []), 0), [])

    def test_liquid_without_chunk_heights_or_outside_its_box_is_refused(self):
        old = liquid_bytes(0, (3, 2, 2, 2), [(2, 3)])
        old = old[:4] + bytes([old[4] & ~rx.LIQUID_CHUNK_HEIGHTS]) + old[5:]
        with self.assertRaisesRegex(ValueError, "per-chunk heights"):
            rx.map_liquid(old, 0)
        with self.assertRaisesRegex(ValueError, "outside"):
            rx.map_liquid(liquid_bytes(0, (3, 2, 2, 2), [(2, 4)]), 0)

    def test_models_keep_wmo_facing_reverse_m2_and_add_wmo_liquid(self):
        vmaps = self.root / "vmaps"
        (vmaps / "0000").mkdir(parents=True)
        floor = [(10, 10, 5), (20, 10, 5), (10, 20, 5)]
        liquid = struct.pack("<II3fI", 1, 1, 30, 30, 0, 13) + struct.pack("<4f", 2, 2, 2, 2) + bytes([0])
        (vmaps / "inside.vmo").write_bytes(vmo(False, floor, [(0, 1, 2)], liquid, mogp=rx.MOGP_INDOOR))
        (vmaps / "outside.vmo").write_bytes(vmo(False, floor, [(0, 1, 2)], liquid))
        (vmaps / "m2.vmo").write_bytes(vmo(True, floor, [(0, 1, 2)]))
        (vmaps / "0000" / "0000_32_32.vmtile").write_bytes(
            vmtile([(1, "inside"), (2, "m2"), (2, "m2"), (3, "outside")])
        )
        rx.read_model.cache_clear()
        mesh = rx.TileMesh(rx.tile_box(ROW, COL))
        stats = rx.add_models(mesh, vmaps, 0, ROW, COL, {13: 1})
        self.assertEqual(stats, {"spawns": 3, "wmo_liquid_tiles": 2, "unknown_liquid_type": 0})
        inside, wmo_liquid = rx.SOURCE_INTERIOR, rx.SOURCE_WMO_LIQUID
        self.assertEqual(
            list(mesh.sources),
            [rx.SOURCE_WMO | inside, wmo_liquid | inside, wmo_liquid | inside, rx.SOURCE_DOODAD]
            + [rx.SOURCE_WMO, wmo_liquid, wmo_liquid],
        )
        self.assertEqual(list(mesh.liquids), [0, 1, 1, 0, 0, 1, 1])
        for got, want in zip(mesh.coords[:3], (-10.0, -10.0, 5.0), strict=True):
            self.assertAlmostEqual(got, want, 2)  # the spawn's float32 position is 32 * TILE to within 0.001
        facing = [cross_z(mesh.coords, t) > 0 for t in range(7)]
        self.assertEqual(facing, [True, True, True, False, True, True, True])

    def test_clipping_keeps_the_inside_and_gives_each_border_piece_one_owner(self):
        mesh = rx.TileMesh(rx.tile_box(ROW, COL))
        low_x = -TILE
        # Spans the low-x border: the quad with x >= -TILE stays as two triangles, its cut corners on the border.
        self.assertEqual(mesh.add_clipped((low_x + 10, -5, 0), (low_x - 10, -5, 0), (low_x + 10, -15, 0), 2), 2)
        self.assertEqual(min(mesh.coords[0::3]), rx.round32((low_x, 0, 0))[0])
        # A wall in the low-x border plane belongs to the neighbour; the same wall in the high-x plane is ours.
        self.assertEqual(mesh.add_clipped((low_x, -5, 0), (low_x, -15, 0), (low_x, -5, 9), 2), 0)
        self.assertEqual(mesh.add_clipped((0.0, -5, 0), (0.0, -15, 0), (0.0, -5, 9), 2), 1)
        # Wholly outside, and exactly degenerate.
        self.assertEqual(mesh.add_clipped((10, 10, 0), (20, 10, 0), (10, 20, 0), 2), 0)
        self.assertEqual(mesh.add_clipped((-5, -5, 0), (-6, -6, 0), (-7, -7, 0), 2), 0)
        self.assertEqual(mesh.stats, {"degenerate": 1, "clipped": 1, "border_owned_by_neighbour": 1})

    def test_liquid_flags_come_from_the_sound_bank(self):
        dbc = self.root / "dbc"
        dbc.mkdir()
        (dbc / "LiquidType.db2").write_bytes(wdc5([(1, 0), (2, 1), (13, 0), (19, 2)], rx.LIQUID_TYPE_SOUND_BANK))
        self.assertEqual(rx.liquid_flags_by_type(dbc), {1: 1, 2: 2, 13: 1, 19: 4})


if __name__ == "__main__":
    unittest.main()
