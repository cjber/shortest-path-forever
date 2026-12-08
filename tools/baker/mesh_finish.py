"""The pack's pass over encoded tiles (docs/nav-format.md 4.7): rewrites each blob from the blob and its far copy alone,
so tiles a bake has already encoded take it without their cost search, and the runtime decodes the same tables.

The full blob's graph columns (mesh_sections.GRAPH_COLUMNS) are the far copy's bytes, so the pass empties them and sets
GRAPH_FAR: the runtime reads them from the far copy (Routing/MeshFalls.lua GraphSource). S2's gate rows are the far
copy's S2, so the pass cuts them and sets GATES_FAR (Routing/MeshGates.lua FarGates). The vertices' corner and
shore bits, which Routing/MeshGeometry.lua's sweep finds, are swept once here (tools/baker/mesh_corners.lua, the
runtime's own code) and stored at S1's end with SWEPT, so the runtime reads them in place of the sweep. The floors that
lie on the client's terrain and overlap another floor are stored after them with TERRAIN (terrain_runs), for the
ground-level test (Routing/Path.lua Ground). A blob the pass has already finished is left as it is.

The far copies are stored FAR_GROUP by FAR_GROUP tiles to a stream (far_groups, docs/nav-format.md 3): a far copy alone
is a few hundred bytes, too few for deflate to find what neighbouring tiles' copies share.
"""

import struct
import subprocess
import sys
import tempfile
import zlib
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import mesh_sections  # noqa: E402
import surface_gen  # noqa: E402
from mesh_in import XY_STEPS  # noqa: E402
from mesh_layout import read_varint, varint  # noqa: E402

GRAPH_FAR = 4  # flags bit 2: the graph columns are empty, the far copy holds them
SWEPT = 8  # flags bit 3: S1 ends in the corner and shore bits
GATES_FAR = 16  # flags bit 4: S2 holds only the portals, the far copy the gate rows
TERRAIN = 32  # flags bit 5: S1 ends in the terrain runs, S0 in their byte length
FINISHED = GRAPH_FAR | SWEPT | GATES_FAR | TERRAIN
FAR_GROUP = 4  # far copies of FAR_GROUP x FAR_GROUP tiles share one stream (Routing/MeshTile.lua FAR_GROUP)
ROOT = Path(__file__).resolve().parents[2]


class Blob:
    """An inflated blob's header fields, S0 counts and four sections."""

    def __init__(self, raw):
        if raw[:4] != mesh_sections.MAGIC or raw[4] != mesh_sections.VERSION:
            raise ValueError("not a mesh tile blob of this version")
        self.coding, self.flags = raw[5], raw[6]
        (self.z_base,) = struct.unpack_from("<i", raw, 7)
        pos, sizes = 11, []
        for _ in range(4):
            n, pos = read_varint(raw, pos)
            sizes.append(n)
        self.sections = []
        for n in sizes:
            self.sections.append(bytes(raw[pos : pos + n]))
            pos += n
        if pos != len(raw):
            raise ValueError("blob sections do not fill the blob")
        self.counts, pos = [], 0
        while pos < len(self.sections[0]):
            n, pos = read_varint(self.sections[0], pos)
            self.counts.append(n)

    def raw(self):
        head = bytearray(mesh_sections.MAGIC + bytes((mesh_sections.VERSION, self.coding, self.flags)))
        head += struct.pack("<i", self.z_base)
        for s in self.sections:
            varint(head, len(s))
        return bytes(head + b"".join(self.sections))


def split_columns(s3, names):
    """{name: bytes} of a section stored as `names`' byte lengths and then the columns (mesh_sections.columns)."""
    pos, sizes = 0, []
    for _ in names:
        n, pos = read_varint(s3, pos)
        sizes.append(n)
    out = {}
    for name, n in zip(names, sizes, strict=True):
        out[name], pos = s3[pos : pos + n], pos + n
    if pos != len(s3):
        raise ValueError("columns do not fill the section")
    return out


# S0's count of incoming entries, nodes and edges, which a blob and its far copy share
GRAPH_COUNTS = slice(5, 8)


def sweep(raw, row, col):
    """The corner bits and then the shore bits of tile (row, col)'s inflated blob `raw`, as the runtime sweeps them, and
    its stacked floors: [(triangle, class, ((x, y, z) x 3))], x and y in global lattice steps, z in yards
    (mesh_corners.lua)."""
    with tempfile.TemporaryDirectory() as work:
        blob, out, stacked = Path(work) / "blob", Path(work) / "bits", Path(work) / "stacked"
        blob.write_bytes(raw)
        run = ["luajit", "tools/baker/mesh_corners.lua", str(blob), str(row), str(col), str(out), str(stacked)]
        subprocess.run(run, cwd=ROOT, check=True)
        floors = []
        for line in stacked.read_text().splitlines():
            t, cls, *v = line.split()
            floors.append((int(t), int(cls), tuple(tuple(float(k) for k in v[i : i + 3]) for i in (0, 3, 6))))
        return out.read_bytes(), floors


class Terrain:
    """The client's terrain faces over one tile, from its raw tile under `raw_dir` (surface_gen.tile_path), whose faces
    are cut to the tile's square (raw_extract.split_tile), so every point of the tile's floors finds its face here."""

    def __init__(self, raw_dir, key):
        self.faces, self.cells = np.zeros((0, 3, 3)), {}
        path = surface_gen.tile_path(raw_dir, key[0], key[1:])
        if not path.exists():
            return
        coords, sources, _ = surface_gen.read_rawtri(path)
        kind = np.frombuffer(sources, dtype=np.uint8) & (0xFF ^ surface_gen.INTERIOR)
        faces = np.frombuffer(coords, dtype=np.float32).reshape(-1, 3, 3)[kind == surface_gen.TERRAIN]
        self.faces = faces.astype(np.float64)
        lo = np.floor(self.faces[:, :, :2].min(axis=1) / surface_gen.BUCKET).astype(int).tolist()
        hi = np.floor(self.faces[:, :, :2].max(axis=1) / surface_gen.BUCKET).astype(int).tolist()
        for f, ((x0, y0), (x1, y1)) in enumerate(zip(lo, hi, strict=True)):
            for i in range(x0, x1 + 1):
                for j in range(y0, y1 + 1):
                    self.cells.setdefault((i, j), []).append(f)

    def height(self, x, y):
        """The terrain's height under world (x, y) yards, or None where the tile has none."""
        for f in self.cells.get((int(x // surface_gen.BUCKET), int(y // surface_gen.BUCKET)), ()):
            (ax, ay, az), (bx, by, bz), (cx, cy, cz) = self.faces[f]
            det = (bx - ax) * (cy - ay) - (cx - ax) * (by - ay)
            if det == 0:
                continue
            u = ((x - ax) * (cy - ay) - (cx - ax) * (y - ay)) / det
            w = ((bx - ax) * (y - ay) - (x - ax) * (by - ay)) / det
            if min(u, w, 1 - u - w) >= -EDGE:
                return az + u * (bz - az) + w * (cz - az)
        return None


# Barycentric slack for a point on a face's edge: a stored corner on a raw edge is inside both faces in exact
# arithmetic, so this is float rounding's allowance on yard coordinates, not a tolerance on the geometry.
EDGE = 1e-9


def on_terrain(terrain, corners, cls):
    """Whether a floor of class `cls` with `corners` lies on the terrain: each corner and its centroid within the
    stored height's bound E (surface_gen.HEIGHT_ERROR, nav-format 2.2) of the terrain under it."""
    bound = surface_gen.HEIGHT_ERROR[cls]
    points = [(x / XY_STEPS, y / XY_STEPS, z) for x, y, z in corners]
    points.append(tuple(sum(p[k] for p in points) / 3 for k in range(3)))
    for x, y, z in points:
        h = terrain.height(x, y)
        if h is None or abs(z - h) > bound:
            return False
    return True


def terrain_runs(terrain, floors):
    """The runs of the stacked `floors` (sweep) that lie on the terrain, as stored at S1's end (nav-format 4.7): a
    varint count, then per run the varint gap from the last run's end (from triangle 0 for the first) and its length
    less one."""
    on = [t for t, cls, corners in floors if on_terrain(terrain, corners, cls)]
    runs = []
    for t in on:
        if runs and runs[-1][1] == t - 1:
            runs[-1][1] = t
        else:
            runs.append([t, t])
    out, at = bytearray(), 0
    varint(out, len(runs))
    for first, last in runs:
        varint(out, first - at)
        varint(out, last - first)
        at = last + 1
    return bytes(out)


def finish(raw, far_raw, key, raw_dir):
    """The finished blob of tile `key` (map, row, col)'s inflated blob `raw` and its inflated far copy `far_raw`, its
    terrain read from the raw tiles under `raw_dir`."""
    blob, far = Blob(raw), Blob(far_raw)
    if blob.flags & FINISHED == FINISHED:
        return raw
    if blob.flags & FINISHED:
        raise ValueError("a blob finished in part")
    if blob.flags & mesh_sections.FAR_COPY or not far.flags & mesh_sections.FAR_COPY:
        raise ValueError("finish takes a full blob and its far copy")
    if far.coding != blob.coding or far.counts[GRAPH_COUNTS] != blob.counts[GRAPH_COUNTS]:
        raise ValueError("the far copy is not this blob's")
    cols = split_columns(blob.sections[3], mesh_sections.S3_COLUMNS)
    far_col = split_columns(far.sections[3], mesh_sections.FAR_COLUMNS)
    for k in mesh_sections.GRAPH_COLUMNS:
        if cols[k] != far_col[k]:
            raise ValueError(f"the far copy's {k} column is not the blob's")
        cols[k] = b""
    blob.sections[3] = bytes(mesh_sections.columns(cols, mesh_sections.S3_COLUMNS))
    if (blob.flags ^ far.flags) & mesh_sections.GATE_DIRECTIONS:
        raise ValueError("the far copy's gate direction format is not the blob's")
    rows = far.sections[2]
    if blob.sections[2][: len(rows)] != rows:
        raise ValueError("the far copy's gate rows are not the blob's")
    blob.sections[2] = blob.sections[2][len(rows) :]
    bits, floors = sweep(raw, key[1], key[2])
    if len(bits) != 2 * ((blob.counts[0] + 7) // 8):
        raise ValueError("the sweep's bits are not two a vertex")
    runs = terrain_runs(Terrain(raw_dir, key), floors)
    blob.sections[1] += bits + runs
    count = bytearray()
    varint(count, len(runs))
    blob.sections[0] += count
    blob.flags |= FINISHED
    return blob.raw()


def pack(raw):
    """`raw` as the pack stores it: zlib data deflated by zopfli, which searches for a smaller deflate stream than
    zlib's level 9 finds (some 3% on tile blobs); the runtime inflates any zlib data."""
    with tempfile.TemporaryDirectory() as work:
        path = Path(work) / "blob"
        path.write_bytes(raw)
        return subprocess.run(["zopfli", "--zlib", "-c", str(path)], check=True, capture_output=True).stdout


def far_group_key(key):
    """The key (map, row, col) of the group holding tile `key`'s far copy: its first tile's."""
    map_id, row, col = key
    return map_id, row - row % FAR_GROUP, col - col % FAR_GROUP


def far_groups(fars):
    """The inflated far copies `fars`, keyed (map, row, col), as their groups keyed by far_group_key: a varint length
    for each of the FAR_GROUP * FAR_GROUP tiles in row-major order (0 for a tile with no copy), then the copies."""
    slots = {}
    for (map_id, row, col), far in fars.items():
        group = slots.setdefault(far_group_key((map_id, row, col)), [b""] * FAR_GROUP**2)
        group[row % FAR_GROUP * FAR_GROUP + col % FAR_GROUP] = far
    out = {}
    for key, group in slots.items():
        head = bytearray()
        for far in group:
            varint(head, len(far))
        out[key] = bytes(head) + b"".join(group)
    return out


def transpose_far_group(raw):
    """Store like fields together across the 16 slots, so deflate can reuse the graph columns' patterns."""
    sizes, pos = [], 0
    for _ in range(FAR_GROUP**2):
        size, pos = read_varint(raw, pos)
        sizes.append(size)
    slots = []
    for size in sizes:
        if size:
            tile = raw[pos : pos + size]
            counts, s1, s2, s3 = Blob(tile).sections
            slots.append((tile[:11] + counts, s1, s2, *split_columns(s3, mesh_sections.FAR_COLUMNS).values()))
        else:
            slots.append((b"",) * (3 + len(mesh_sections.FAR_COLUMNS)))
        pos += size
    if pos != len(raw):
        raise ValueError("far copies do not fill the group")
    head, body = bytearray((1,)), bytearray()
    for field in zip(*slots, strict=True):
        for value in field:
            varint(head, len(value))
            body.extend(value)
    return bytes(head + body)


# High bits of the coding byte leave the seam direction flag untouched.
CLASS_PACKED, ARC_PACKED = 2, 4


def near_variants(raw):
    """Yield exact alternatives for a finished near tile's class bytes and reach arc columns."""
    tile = Blob(raw)
    if tile.coding & (CLASS_PACKED | ARC_PACKED):
        return
    s1, s3 = tile.sections[1], tile.sections[3]
    packed_classes = None
    if tile.coding == 1 and tile.counts[1]:
        size, start = read_varint(s1, 0)
        start += size
        stop = start + tile.counts[1]
        classes = bytearray((tile.counts[1] + 3) // 4)
        for i, kind in enumerate(s1[start:stop]):
            classes[i // 4] |= kind << (i % 4 * 2)
        packed_classes = s1[:start] + classes + s1[stop:]
        tile.sections[1], tile.coding = packed_classes, tile.coding | CLASS_PACKED
        yield tile.raw()
        tile.sections[1], tile.coding = s1, tile.coding ^ CLASS_PACKED

    fields = split_columns(s3, mesh_sections.S3_COLUMNS)
    arcs = fields["arc_ends"]
    if arcs:
        starts, targets, pos = bytearray(), bytearray(), 0
        for _ in fields["arc_flag"]:
            start, pos = read_varint(arcs, pos)
            target, pos = read_varint(arcs, pos)
            varint(starts, start)
            varint(targets, target)
        if pos != len(arcs):
            raise ValueError("arc endpoints do not fill the column")
        head = bytearray()
        varint(head, len(starts))
        fields["arc_ends"] = head + starts + targets
        tile.sections[3], tile.coding = (
            mesh_sections.columns(fields, mesh_sections.S3_COLUMNS),
            tile.coding | ARC_PACKED,
        )
        yield tile.raw()
        if packed_classes is not None:
            tile.sections[1], tile.coding = packed_classes, tile.coding | CLASS_PACKED
            yield tile.raw()


def finish_all(blobs, fars, jobs, raw_dir, pack_tile, pack_group):
    """Every compressed blob of `blobs`, keyed (map, row, col), finished against its compressed far copy in `fars` and
    the raw tiles under `raw_dir`, and the far groups, packed `jobs` at a time:
    ({key: blob}, {group key: group})."""

    def one(key):
        return pack_tile(finish(zlib.decompress(blobs[key]), zlib.decompress(fars[key]), key, raw_dir))

    groups = far_groups({key: zlib.decompress(far) for key, far in fars.items()})
    with ThreadPoolExecutor(jobs) as pool:
        finished = dict(zip(blobs, pool.map(one, blobs), strict=True))
        packed = dict(zip(groups, pool.map(pack_group, groups.values()), strict=True))
    return finished, packed
