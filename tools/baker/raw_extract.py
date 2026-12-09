"""Write every surface triangle of a map tile from the client's own terrain, liquid and collision data.

The input is a TrinityCore extract: ``maps/`` from map_extractor, ``vmaps/`` from vmap4_extractor and
vmap4_assembler, and ``dbc/`` for LiquidType.db2. Nothing is voxelised or eroded: each tile's output is the exact
triangles the client collides with and stands on, in game world coordinates (x north, y west, z up).

Sources, each read as the TrinityCore code named here writes it:

* Terrain: the ``.map`` height section (map_extractor/System.cpp, read as terrain.Tile does). Each of the 128 x 128
  squares is four triangles fanned to its V8 centre (mmaps_common/Generator/TerrainBuilder.cpp, TOP, RIGHT, LEFT and
  BOTTOM); a square whose MCNK hole bit is set has none.
* ADT liquid: the ``.map`` liquid section (map_liquidHeader in Collision/Maps/MapDefines.h, written by
  System.cpp). Our patched extractor (tools/baker/trinitycore.patch, flag ChunkHeights) writes the heights as one
  9 x 9 block per chunk over the chunks holding the box's squares, as the client's MCLQ and MH2O chunks hold them,
  and ends the section with a 128 x 128 byte mask of the shown squares. A square is liquid exactly when its mask byte
  is set, and its four corners are its own chunk's, even where a neighbouring chunk sets their shared edge to another
  height. A section without the flag comes from an unpatched extractor and is refused. The diagonal runs from
  (row, col) to (row + 1, col + 1). With NoHeight every shown corner lies at liquidLevel.
* WMO and M2 collision: each ``.vmtile`` spawn (vmap4_assembler/TileAssembler.cpp) and its ``.vmo`` groups
  (Collision/Models/WorldModel.cpp, GroupModel::readFromFile), placed by ModelInstance's transform
  (overhead.transform). Destructible WMOs (MOD_PATH_ONLY) are kept, as the mmaps generator keeps them
  (LoadPathOnlyModels). A WMO's doodad set is its own M2 spawns in the tile (vmap4_extractor Doodad::ExtractSet).
  M2 index order is reversed, as TerrainBuilder::copyIndices does, so WMO and M2 floors alike face up. Winding is
  not solidity: cave and interior WMO shells are single sided and face into the room, so their tops face down.
* WMO liquid: a group's LIQU chunk (WmoLiquid::readFromFile). A liquid tile is present unless its flags' low nibble is
  0x0F, and is split along (0, 0) to (1, 1) as WmoLiquid::GetLiquidHeight interpolates it. A liquid with no tiles is
  a group filled with liquid, one height (the group bound's top, vmap4_assembler/TileAssembler.cpp) over the whole
  group, so its triangles span the group's bounding rectangle.

The source byte's low bits are the kind: 0 terrain, 1 ADT (map) liquid, 2 WMO collision, 3 doodad (M2) collision, 4
WMO liquid. Bit 0x80 marks a face of a WMO group with mogp flag 0x2000, interior (GroupModel::iMogpFlags, "0x2000
indoor", Collision/Models/WorldModel.h), on its collision and its liquid alike. TrinityCore treats the two liquids
differently: map liquid is dropped under terrain (TerrainBuilder::loadMap, GridMap::GetLiquidStatus) and over a WMO
interior floor (TerrainMgr.cpp IsInWMOInterior), WMO liquid never (TerrainBuilder::loadVMap).

The liquid byte is map_liquidHeaderTypeFlags (Water 1, Ocean 2, Magma 4, Slime 8, DarkWater 16): the ADT chunk's
liquid flags, or for a WMO liquid ``1 << SoundBank`` of its LiquidType.db2 row, as the mmaps generator's
GetLiquidFlags computes it. Terrain and liquid are listed counterclockwise seen from above. Collision triangles keep
their facing and are clipped to the tile; a piece lying in the tile's low-x or low-y border plane belongs to the
neighbour, so each border piece is written once. Only exactly degenerate triangles (zero cross product) are dropped.

The tiles are the walking mesh's (grid.py): each ADT tile is extracted whole, then cut into SUBDIV x SUBDIV tiles by
that same clip, and only the tiles are written. Output, one file per tile at ``<out>/<map>/<row>_<col>.rawtri`` (the
row and column of grid.GRID, at least two digits): zlib of b"RTRI", uint32 version 2, uint32 count, count * 9 float32
(x, y, z of the three corners), count uint8 sources and count uint8 liquid types, little endian.

Run from the repository root:

    python3 -m tools.baker.raw_extract extract --extract DIR --rows 52 55 --cols 31 35 --out RAWDIR
    python3 -m tools.baker.raw_extract split OLDDIR --out RAWDIR

``extract`` takes ADT rows and columns; without ``--rows`` and ``--cols`` it writes every ADT tile that has a ``.map``
or a ``.vmtile``. ``split`` cuts an existing tree of ADT-tile files the same way, so an extraction need not be repeated.
"""

import argparse
import json
import struct
import sys
import time
import zlib
from array import array
from functools import lru_cache
from pathlib import Path

from .grid import ADT_EDGE, EDGE, SUBDIV
from .grid import TILE as SUB_TILE
from .overhead import MOD_HAS_BOUND, VMAP_MAGIC, Reader, transform
from .terrain import TILE, Tile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from forever_tools.fsio import atomic_write  # noqa: E402

MAGIC = b"RTRI"
# The version names the grid a file's tile is on: VERSION one of the walking mesh's tiles (grid.py), ADT_VERSION one
# whole ADT tile, as extraction wrote it before the mesh moved to the finer grid. `split` cuts an ADT tree onto the
# grid; every other reader takes only grid tiles, so an ADT tree, whose names are valid on both grids, is never baked.
VERSION = 3
ADT_VERSION = 2

SOURCE_TERRAIN = 0
SOURCE_LIQUID = 1
SOURCE_WMO = 2
SOURCE_DOODAD = 3
SOURCE_WMO_LIQUID = 4
SOURCE_INTERIOR = 0x80  # with SOURCE_WMO or SOURCE_WMO_LIQUID: the face's WMO group is interior (mogp 0x2000)

GRID = 128
LIQUID_NO_TYPE = 0x01  # map_liquidHeaderFlags::NoType
LIQUID_NO_HEIGHT = 0x02  # map_liquidHeaderFlags::NoHeight
LIQUID_CHUNK_HEIGHTS = 0x04  # map_liquidHeaderFlags::ChunkHeights, added by tools/baker/trinitycore.patch
CHUNK = 8  # squares along an ADT chunk's side
MODEL_IS_M2 = 1  # ModelFlags::IsM2 in the vmo's WMOD header
MOGP_INDOOR = 0x2000  # GroupModel::iMogpFlags, "0x2000 indoor" (Collision/Models/WorldModel.h)
# VMapDefinitions.h LIQUID_TILE_SIZE, a float expression: 533.333f / 128.f.
LIQUID_TILE = struct.unpack("<f", struct.pack("<f", 533.333))[0] / 128.0
LIQUID_TYPE_SOUND_BANK = 3  # LiquidTypeLoadInfo field order: Name, Texture[6], Flags, SoundBank


def edge(k):
    """The world x (or y) of the high edge of ADT tile row (or column) k, the one expression every ADT tile shares."""
    return (ADT_EDGE - k) * TILE


def tile_box(row, col):
    return edge(row + 1), edge(row), edge(col + 1), edge(col)


def sub_edge(k):
    """The world x (or y) of the high edge of tile row (or column) k of the walking mesh's grid (grid.py)."""
    return (EDGE - k) * SUB_TILE


def sub_box(row, col):
    return sub_edge(row + 1), sub_edge(row), sub_edge(col + 1), sub_edge(col)


# ---------------------------------------------------------------- the rawtri file


def encode(coords, sources, liquids, version=VERSION):
    count = len(sources)
    if len(coords) != 9 * count or len(liquids) != count:
        raise ValueError("rawtri arrays disagree on the triangle count")
    floats = array("f", coords)
    if sys.byteorder != "little":
        floats.byteswap()
    return MAGIC + struct.pack("<II", version, count) + floats.tobytes() + bytes(sources) + bytes(liquids)


def write_rawtri(path, coords, sources, liquids):
    """Write one tile atomically; returns (raw bytes, zlib bytes)."""
    raw = encode(coords, sources, liquids)
    packed = zlib.compress(raw)
    atomic_write(Path(path), packed)
    return len(raw), len(packed)


def header(raw, expect=VERSION):
    """The triangle count of a rawtri header, refusing a file on another grid than `expect` names."""
    if len(raw) < 12 or raw[:4] != MAGIC:
        raise ValueError("not a rawtri file")
    version, count = struct.unpack_from("<II", raw, 4)
    if version == ADT_VERSION and expect == VERSION:
        raise ValueError("rawtri version 2 is a whole ADT tile; cut its tree with `raw_extract split`")
    if version != expect:
        raise ValueError(f"unsupported rawtri version {version}")
    return count


def decode(raw, expect=VERSION):
    count = header(raw, expect)
    start = 12
    end = start + 36 * count
    if len(raw) != end + 2 * count:
        raise ValueError("rawtri length disagrees with its count")
    coords = array("f")
    coords.frombytes(raw[start:end])
    if sys.byteorder != "little":
        coords.byteswap()
    return coords, raw[end : end + count], raw[end + count :]


def read_rawtri(path, expect=VERSION):
    """(coords array('f') of 9 floats per triangle, source bytes, liquid bytes) for one tile."""
    try:
        return decode(zlib.decompress(Path(path).read_bytes()), expect)
    except ValueError as error:
        raise ValueError(f"{path}: {error}") from None


def check_grid(path):
    """Refuse a raw tile that is not on the walking mesh's grid, reading only its header."""
    with Path(path).open("rb") as stream:
        head = zlib.decompressobj().decompress(stream.read(256), 12)
    try:
        header(head)
    except ValueError as error:
        raise ValueError(f"{path}: {error}") from None


# ---------------------------------------------------------------- LiquidType.db2 (WDC5)


def db2_column(data, field):
    """{record id: value} for one scalar field of a WDC5 table with a separate ID list.

    Layout per the WDC5 format the client ships: a 204-byte header, 40-byte section headers, field structures, field
    storage info, pallet and common data, then each section's records, strings, ID list and copy table. Only the
    compressions a scalar needs are read (none, bitpacked, bitpacked signed); any other raises.
    """
    if data[:4] != b"WDC5":
        raise ValueError("LiquidType.db2 is not WDC5")
    (record_count, field_count, record_size, _strings, _table, _layout, _min, _max, _locale, flags, _id_index) = (
        struct.unpack_from("<9I2H", data, 136)
    )
    (total_fields, _bitpacked, _lookup, storage_size, _common, _pallet, section_count) = struct.unpack_from(
        "<7I", data, 176
    )
    if not flags & 0x4 or flags & 0x1:
        raise ValueError("LiquidType.db2 needs an ID list and no offset map")
    position = 204
    sections = [struct.unpack_from("<Q8I", data, position + 40 * i) for i in range(section_count)]
    position += 40 * section_count + 4 * total_fields
    storage = [struct.unpack_from("<HHIIIII", data, position + 24 * i) for i in range(storage_size // 24)]
    if len(storage) != field_count:
        raise ValueError("LiquidType.db2 field storage disagrees with its field count")
    bit_offset, bit_size, _extra, compression, _v1, _v2, _v3 = storage[field]
    if compression not in (0, 1, 5):
        raise ValueError(f"LiquidType.db2 field {field} uses compression {compression}")
    values = {}
    for key, file_offset, count, string_size, _end, id_size, _relations, _offsets, copies in sections:
        if key:
            raise ValueError("LiquidType.db2 has an encrypted section")
        ids_at = file_offset + count * record_size + string_size
        ids = struct.unpack_from(f"<{id_size // 4}I", data, ids_at)
        for index, record_id in enumerate(ids):
            record = data[file_offset + index * record_size : file_offset + (index + 1) * record_size]
            bits = int.from_bytes(record, "little") >> bit_offset
            value = bits & ((1 << bit_size) - 1)
            if compression == 5 and value >> (bit_size - 1):
                value -= 1 << bit_size
            values[record_id] = value
        copy_at = ids_at + id_size
        for i in range(copies):
            new, old = struct.unpack_from("<II", data, copy_at + 8 * i)
            values[new] = values[old]
    if len(values) < record_count:
        raise ValueError("LiquidType.db2 has fewer readable rows than its header counts")
    return values


def liquid_flags_by_type(dbc):
    """map_liquidHeaderTypeFlags for each LiquidType id: 1 << SoundBank (PathGenerator's GetLiquidFlags)."""
    sound_banks = db2_column((Path(dbc) / "LiquidType.db2").read_bytes(), LIQUID_TYPE_SOUND_BANK)
    return {liquid_id: 1 << bank for liquid_id, bank in sound_banks.items()}


# ---------------------------------------------------------------- vmo models


@lru_cache(maxsize=64)
def read_model(path):
    """(is M2, [(mogp flags, vertices, triangles, bound, liquid or None)]) for one assembled model."""
    reader = Reader(path)
    reader.expect(VMAP_MAGIC)
    reader.expect(b"WMOD")
    header_size, flags, _root = reader.read("III")
    if header_size != 8:
        raise ValueError(f"Unsupported VMAP model header: {path}")
    groups = []
    if reader.position == len(reader.data):
        return bool(flags & MODEL_IS_M2), groups
    reader.expect(b"GMOD")
    for _ in range(reader.integer()):
        bound = reader.read("6f")
        mogp_flags, _group_id = reader.read("II")
        reader.expect(b"VERT")
        vertices_size, vertices_count = reader.read("II")
        if vertices_size != 4 + 12 * vertices_count:
            raise ValueError(f"Invalid VMAP vertex count: {path}")
        if not vertices_count:
            continue  # GroupModel::readFromFile: a group without collision geometry ends here
        vertices = tuple(struct.iter_unpack("<fff", reader.take(12 * vertices_count)))
        reader.expect(b"TRIM")
        triangle_size, triangle_count = reader.read("II")
        if triangle_size != 4 + 12 * triangle_count:
            raise ValueError(f"Invalid VMAP triangle count: {path}")
        triangles = tuple(struct.iter_unpack("<III", reader.take(12 * triangle_count)))
        reader.expect(b"MBIH")
        reader.skip_bih()
        reader.expect(b"LIQU")
        liquid = None
        if reader.integer():
            tiles_x, tiles_y, cx, cy, cz, liquid_type = reader.read("II3fI")
            if tiles_x and tiles_y:
                heights = reader.read(f"{(tiles_x + 1) * (tiles_y + 1)}f")
                liquid_tiles = reader.take(tiles_x * tiles_y)
            else:
                heights, liquid_tiles = reader.read("f"), None
            liquid = (tiles_x, tiles_y, (cx, cy, cz), liquid_type, heights, liquid_tiles)
        groups.append((mogp_flags, vertices, triangles, bound, liquid))
    reader.expect(b"GBIH")
    reader.skip_bih()
    if reader.position != len(reader.data):
        raise ValueError(f"Trailing data in VMAP model: {path}")
    return bool(flags & MODEL_IS_M2), groups


def liquid_quads(liquid, bound):
    """Model-space corner quads (a, b, c, d around the tile) of a WMO liquid's present tiles."""
    tiles_x, tiles_y, (cx, cy, _cz), _type, heights, liquid_tiles = liquid
    if liquid_tiles is None:
        z = heights[0]
        x0, y0, _z0, x1, y1, _z1 = bound
        yield (x0, y0, z), (x1, y0, z), (x1, y1, z), (x0, y1, z)
        return

    def corner(i, j):
        return cx + i * LIQUID_TILE, cy + j * LIQUID_TILE, heights[i + j * (tiles_x + 1)]

    for ty in range(tiles_y):
        for tx in range(tiles_x):
            if liquid_tiles[tx + ty * tiles_x] & 0x0F != 0x0F:
                yield corner(tx, ty), corner(tx + 1, ty), corner(tx + 1, ty + 1), corner(tx, ty + 1)


def spawns(path):
    """(spawn id, flags, position, rotation, scale, model name) for each spawn listed in one ``.vmtile``."""
    reader = Reader(path)
    reader.expect(VMAP_MAGIC)
    for _ in range(reader.integer()):
        flags, _adt, spawn_id, px, py, pz, rx, ry, rz, scale = reader.read("2BI7f")
        if flags & MOD_HAS_BOUND:
            reader.take(24)
        name = reader.take(reader.integer()).decode()
        yield spawn_id, flags, (px, py, pz), (rx, ry, rz), scale, name
    if reader.position != len(reader.data):
        raise ValueError(f"Trailing data in VMAP tile: {path}")


# ---------------------------------------------------------------- geometry


def cross(a, b, c):
    ux, uy, uz = b[0] - a[0], b[1] - a[1], b[2] - a[2]
    vx, vy, vz = c[0] - a[0], c[1] - a[1], c[2] - a[2]
    return uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx


def clip(polygon, axis, value, keep_above):
    """Sutherland-Hodgman against the plane coordinate[axis] == value; points on the plane get it exactly."""
    out = []
    previous = polygon[-1]
    previous_in = previous[axis] >= value if keep_above else previous[axis] <= value
    for point in polygon:
        inside = point[axis] >= value if keep_above else point[axis] <= value
        if inside != previous_in:
            t = (value - previous[axis]) / (point[axis] - previous[axis])
            crossing = [previous[k] + t * (point[k] - previous[k]) for k in range(3)]
            crossing[axis] = value
            out.append(tuple(crossing))
        if inside:
            out.append(point)
        previous, previous_in = point, inside
    deduplicated = []
    for point in out:
        if not deduplicated or deduplicated[-1] != point:
            deduplicated.append(point)
    if len(deduplicated) > 1 and deduplicated[0] == deduplicated[-1]:
        deduplicated.pop()
    return deduplicated


def round32(point):
    return struct.unpack("<3f", struct.pack("<3f", *point))


class TileMesh:
    """The triangles inside one (high x, low x, high y, low y) box, in output order, with the counts the extract
    reports."""

    def __init__(self, box):
        self.box = box
        self.coords = array("f")
        self.sources = bytearray()
        self.liquids = bytearray()
        self.stats = {"degenerate": 0, "clipped": 0, "border_owned_by_neighbour": 0}

    def add(self, a, b, c, source, liquid=0):
        a, b, c = round32(a), round32(b), round32(c)
        if cross(a, b, c) == (0.0, 0.0, 0.0):
            self.stats["degenerate"] += 1
            return False
        self.coords.extend(a + b + c)
        self.sources.append(source)
        self.liquids.append(liquid)
        return True

    def add_clipped(self, a, b, c, source, liquid=0):
        """Add the part of a triangle inside the tile; returns how many triangles were written."""
        x0, x1, y0, y1 = self.box
        xs, ys = (a[0], b[0], c[0]), (a[1], b[1], c[1])
        if max(xs) < x0 or min(xs) > x1 or max(ys) < y0 or min(ys) > y1:
            return 0
        polygon = [a, b, c]
        if min(xs) < x0 or max(xs) > x1 or min(ys) < y0 or max(ys) > y1:
            self.stats["clipped"] += 1
            for axis, value, keep_above in ((0, x0, True), (0, x1, False), (1, y0, True), (1, y1, False)):
                polygon = clip(polygon, axis, value, keep_above)
                if len(polygon) < 3:
                    return 0
        if all(p[0] == x0 for p in polygon) or all(p[1] == y0 for p in polygon):
            self.stats["border_owned_by_neighbour"] += 1
            return 0
        written = 0
        for i in range(1, len(polygon) - 1):
            written += self.add(polygon[0], polygon[i], polygon[i + 1], source, liquid)
        return written

    def add_up(self, a, b, c, source, liquid=0):
        """Add a surface counterclockwise seen from above (terrain and liquid face up)."""
        if cross(a, b, c)[2] < 0:
            b, c = c, b
        return self.add_clipped(a, b, c, source, liquid)


# ---------------------------------------------------------------- the tile


def map_liquid(tile_data, liquid_offset):
    """The shown squares of a ``.map`` liquid section: [((row, col), (h00, h10, h01, h11), flags)]."""
    magic, flags, liquid_flags, _type, off_x, off_y, width, height, level = struct.unpack_from(
        "<4sBBH4Bf", tile_data, liquid_offset
    )
    if magic != b"MLIQ":
        raise ValueError("Map tile has no liquid header")
    if not flags & LIQUID_CHUNK_HEIGHTS:
        raise ValueError("Map liquid has no per-chunk heights: extract the maps with the patched mapextractor")
    position = liquid_offset + 16
    if flags & LIQUID_NO_TYPE:
        chunk_flags = None
    else:
        position += 2 * 16 * 16  # liquid_entry: MCLQ and MH2O fill it with different ids, so flags carry the type
        chunk_flags = tile_data[position : position + 16 * 16]
        position += 16 * 16
    # The chunks holding the box's squares; the box is in vertices, one more than squares.
    chunk_x, chunk_y = off_x // CHUNK, off_y // CHUNK
    chunk_cols = (off_x + width - 2) // CHUNK - chunk_x + 1
    chunk_rows = (off_y + height - 2) // CHUNK - chunk_y + 1
    chunk_verts = (CHUNK + 1) * (CHUNK + 1)
    heights = None
    if not flags & LIQUID_NO_HEIGHT:
        count = chunk_verts * chunk_cols * chunk_rows
        heights = struct.unpack_from(f"<{count}f", tile_data, position)
        position += 4 * count
    shown = tile_data[position : position + GRID * GRID]
    if len(shown) != GRID * GRID:
        raise ValueError("Map liquid shown mask is truncated")
    squares = []
    for i in range(GRID):
        for j in range(GRID):
            if not shown[i * GRID + j]:
                continue
            if heights is None:
                corners = (level, level, level, level)
            else:
                if not (off_y <= i < off_y + height - 1 and off_x <= j < off_x + width - 1):
                    raise ValueError(f"Map liquid square {(i, j)} lies outside its height box")
                chunk = (i // CHUNK - chunk_y) * chunk_cols + j // CHUNK - chunk_x
                base = chunk * chunk_verts + (i % CHUNK) * (CHUNK + 1) + j % CHUNK
                corners = (heights[base], heights[base + CHUNK + 1], heights[base + 1], heights[base + CHUNK + 2])
            square_flags = liquid_flags if chunk_flags is None else chunk_flags[(i // CHUNK) * 16 + j // CHUNK]
            squares.append(((i, j), corners, square_flags))
    return squares


def add_terrain(mesh, tile, row, col):
    top, left = ADT_EDGE - row, ADT_EDGE - col
    v9, v8 = tile.v9, tile.v8
    xs = [(top - i / GRID) * TILE for i in range(GRID + 1)]
    ys = [(left - j / GRID) * TILE for j in range(GRID + 1)]
    xm = [(top - (i + 0.5) / GRID) * TILE for i in range(GRID)]
    ym = [(left - (j + 0.5) / GRID) * TILE for j in range(GRID)]
    for i in range(GRID):
        for j in range(GRID):
            if tile.is_hole(i, j):
                continue
            if v9 is None:
                z = tile.grid_height
                a, b, c, d, m = z, z, z, z, z
            else:
                a, b = v9[i * 129 + j], v9[(i + 1) * 129 + j]
                c, d = v9[i * 129 + j + 1], v9[(i + 1) * 129 + j + 1]
                m = v8[i * GRID + j]
            pa, pb = (xs[i], ys[j], a), (xs[i + 1], ys[j], b)
            pc, pd = (xs[i], ys[j + 1], c), (xs[i + 1], ys[j + 1], d)
            pm = (xm[i], ym[j], m)
            # Corners a, b, d, c run counterclockwise seen from above around the centre (x north, y west).
            for p, q in ((pa, pb), (pb, pd), (pd, pc), (pc, pa)):
                mesh.add(p, q, pm, SOURCE_TERRAIN)


def add_map_liquid(mesh, squares, row, col):
    top, left = ADT_EDGE - row, ADT_EDGE - col
    for (i, j), (h00, h10, h01, h11), flags in squares:
        x0, x1 = (top - i / GRID) * TILE, (top - (i + 1) / GRID) * TILE
        y0, y1 = (left - j / GRID) * TILE, (left - (j + 1) / GRID) * TILE
        a, b, c, d = (x0, y0, h00), (x1, y0, h10), (x0, y1, h01), (x1, y1, h11)
        mesh.add(a, b, d, SOURCE_LIQUID, flags)
        mesh.add(a, d, c, SOURCE_LIQUID, flags)


def add_models(mesh, vmaps, map_id, row, col, liquid_flags):
    stats = {"spawns": 0, "wmo_liquid_tiles": 0, "unknown_liquid_type": 0}
    path = vmaps / f"{map_id:04d}" / f"{map_id:04d}_{row:02d}_{col:02d}.vmtile"
    if not path.is_file():
        return stats
    seen = set()
    for spawn_id, _flags, position, rotation, scale, name in spawns(path):
        if (spawn_id, name) in seen:
            continue
        seen.add((spawn_id, name))
        stats["spawns"] += 1
        is_m2, groups = read_model(vmaps / f"{name}.vmo")
        world = transform(position, rotation, scale)
        for mogp_flags, vertices, triangles, bound, liquid in groups:
            interior = SOURCE_INTERIOR if not is_m2 and mogp_flags & MOGP_INDOOR else 0
            source = SOURCE_DOODAD if is_m2 else SOURCE_WMO | interior
            placed = [world(point) for point in vertices]
            for a, b, c in triangles:
                if is_m2:
                    a, c = c, a  # TerrainBuilder::copyIndices reverses M2 winding
                mesh.add_clipped(placed[a], placed[b], placed[c], source)
            if liquid is None:
                continue
            flags = liquid_flags.get(liquid[3])
            if flags is None:
                stats["unknown_liquid_type"] += 1
                flags = 0
            for a, b, c, d in liquid_quads(liquid, bound):
                a, b, c, d = world(a), world(b), world(c), world(d)
                wmo_liquid = SOURCE_WMO_LIQUID | interior
                if mesh.add_up(a, b, c, wmo_liquid, flags) + mesh.add_up(a, c, d, wmo_liquid, flags):
                    stats["wmo_liquid_tiles"] += 1
    return stats


def extract_tile(extract, map_id, row, col, liquid_flags):
    """A TileMesh holding every surface triangle of one tile, with its stats."""
    mesh = TileMesh(tile_box(row, col))
    stats = mesh.stats
    path = Path(extract) / "maps" / f"{map_id:04d}_{row:02d}_{col:02d}.map"
    if path.is_file():
        data = path.read_bytes()
        add_terrain(mesh, Tile(data, path.name), row, col)
        liquid_offset = struct.unpack_from("<I", data, 28)[0]  # map_fileheader.liquidMapOffset
        if liquid_offset:
            squares = map_liquid(data, liquid_offset)
            stats["liquid_squares"] = len(squares)
            add_map_liquid(mesh, squares, row, col)
    stats.update(add_models(mesh, Path(extract) / "vmaps", map_id, row, col, liquid_flags))
    return mesh


def map_tiles(extract, map_id):
    """(row, col) of every tile of a map with terrain or models in the extract."""
    tiles = set()
    for path in (Path(extract) / "maps").glob(f"{map_id:04d}_*_*.map"):
        tiles.add(tuple(int(k) for k in path.stem.split("_")[1:]))
    for path in (Path(extract) / "vmaps" / f"{map_id:04d}").glob(f"{map_id:04d}_*_*.vmtile"):
        tiles.add(tuple(int(k) for k in path.stem.split("_")[1:]))
    return sorted(tiles)


def bounds(coords):
    xs, ys, zs = coords[0::3], coords[1::3], coords[2::3]
    return (min(xs), max(xs)), (min(ys), max(ys)), (min(zs), max(zs))


def split_tile(coords, sources, liquids, row, col):
    """One ADT tile's triangles cut into its SUBDIV x SUBDIV tiles: {(row, col): TileMesh} of those with triangles.

    Each triangle is clipped to a tile by the rules of the ADT clip (add_clipped), so a piece in a tile's low-x or
    low-y border plane belongs to the neighbouring tile, and a triangle crossing a tile line is written in both.
    """
    meshes = {}
    for i in range(SUBDIV):
        for j in range(SUBDIV):
            sub = (SUBDIV * row + i, SUBDIV * col + j)
            meshes[sub] = TileMesh(sub_box(*sub))
    for face, source in enumerate(sources):
        v = coords[9 * face : 9 * face + 9]
        corners = tuple(v[0:3]), tuple(v[3:6]), tuple(v[6:9])
        for mesh in meshes.values():
            mesh.add_clipped(*corners, source, liquids[face])
    return {sub: mesh for sub, mesh in meshes.items() if mesh.sources}


def write_split(out, row, col, coords, sources, liquids):
    """Write one ADT tile's tiles under ``out`` (a map's folder); returns how many files and triangles."""
    meshes = split_tile(coords, sources, liquids, row, col)
    for (r, c), mesh in meshes.items():
        write_rawtri(out / f"{r:02d}_{c:02d}.rawtri", mesh.coords, mesh.sources, mesh.liquids)
    return len(meshes), sum(len(mesh.sources) for mesh in meshes.values())


def in_range(row, col, rows, cols):
    return (not rows or rows[0] <= row <= rows[1]) and (not cols or cols[0] <= col <= cols[1])


def run_extract(args):
    liquid_flags = liquid_flags_by_type(args.extract / "dbc" / "enUS")
    out = args.out / str(args.map)
    for row, col in map_tiles(args.extract, args.map):
        if not in_range(row, col, args.rows, args.cols):
            continue
        started = time.perf_counter()
        mesh = extract_tile(args.extract, args.map, row, col, liquid_flags)
        files, triangles = write_split(out, row, col, mesh.coords, mesh.sources, mesh.liquids)
        kinds = bytes(source & ~SOURCE_INTERIOR for source in mesh.sources)
        report = {
            "tile": f"{row}_{col}",
            "triangles": len(mesh.sources),
            "terrain": kinds.count(SOURCE_TERRAIN),
            "map_liquid": kinds.count(SOURCE_LIQUID),
            "wmo": kinds.count(SOURCE_WMO),
            "doodad": kinds.count(SOURCE_DOODAD),
            "wmo_liquid": kinds.count(SOURCE_WMO_LIQUID),
            "wmo_interior": sum(1 for source in mesh.sources if source & SOURCE_INTERIOR),
            **mesh.stats,
            "bounds": bounds(mesh.coords) if mesh.sources else None,
            "box": tile_box(row, col),
            "tiles": files,
            "tile_triangles": triangles,
            "seconds": round(time.perf_counter() - started, 2),
        }
        print(json.dumps(report), flush=True)


def run_split(args):
    out = args.out / str(args.map)
    for path in sorted((args.src / str(args.map)).glob("*.rawtri")):
        row, col = (int(k) for k in path.stem.split("_"))
        if not in_range(row, col, args.rows, args.cols):
            continue
        coords, sources, liquids = read_rawtri(path, ADT_VERSION)
        files, triangles = write_split(out, row, col, coords, sources, liquids)
        print(
            json.dumps(
                {"tile": f"{row}_{col}", "triangles": len(sources), "tiles": files, "tile_triangles": triangles}
            ),
            flush=True,
        )


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    commands = parser.add_subparsers(dest="command", required=True)
    extract = commands.add_parser("extract", help="write every tile of a TrinityCore extract")
    extract.add_argument("--extract", type=Path, required=True, help="TrinityCore extract with maps, vmaps and dbc")
    split = commands.add_parser("split", help="cut a tree of ADT-tile rawtri files into tiles")
    split.add_argument("src", type=Path, help="root of the ADT-tile tree; its tiles are <src>/<map>/<row>_<col>.rawtri")
    for command in (extract, split):
        command.add_argument("--map", type=int, default=0)
        command.add_argument("--rows", type=int, nargs=2, metavar=("FIRST", "LAST"), help="ADT rows; default: all")
        command.add_argument("--cols", type=int, nargs=2, metavar=("FIRST", "LAST"), help="ADT columns; default: all")
        command.add_argument("--out", type=Path, required=True, help="output root; tiles go to <out>/<map>/")
    args = parser.parse_args(argv)
    {"extract": run_extract, "split": run_split}[args.command](args)


if __name__ == "__main__":
    main()
