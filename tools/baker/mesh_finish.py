"""The pack's pass over encoded tiles (docs/nav-format.md 4.7): rewrites each blob from the blob and its far copy alone,
so tiles a bake has already encoded take it without their cost search, and the runtime decodes the same tables.

The full blob's graph columns (mesh_sections.GRAPH_COLUMNS) are the far copy's bytes, so the pass empties them and sets
GRAPH_FAR: the runtime reads them from the far copy (Routing/MeshFalls.lua GraphSource). S2's gate rows are the far
copy's S2, so the pass cuts them and sets GATES_FAR (Routing/MeshGates.lua FarGates). The vertices' corner and
shore bits, which Routing/MeshGeometry.lua's sweep finds, are swept once here (tools/baker/mesh_corners.lua, the
runtime's own code) and stored at S1's end with SWEPT, so the runtime reads them in place of the sweep. A blob the pass
has already finished is left as it is.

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

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import mesh_sections  # noqa: E402
from mesh_layout import read_varint, varint  # noqa: E402

GRAPH_FAR = 4  # flags bit 2: the graph columns are empty, the far copy holds them
SWEPT = 8  # flags bit 3: S1 ends in the corner and shore bits
GATES_FAR = 16  # flags bit 4: S2 holds only the portals, the far copy the gate rows
FINISHED = GRAPH_FAR | SWEPT | GATES_FAR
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


def swept_bits(raw, row, col):
    """The corner bits and then the shore bits of tile (row, col)'s inflated blob `raw`, as the runtime sweeps them."""
    with tempfile.TemporaryDirectory() as work:
        blob, out = Path(work) / "blob", Path(work) / "bits"
        blob.write_bytes(raw)
        sweep = ["luajit", "tools/baker/mesh_corners.lua", str(blob), str(row), str(col), str(out)]
        subprocess.run(sweep, cwd=ROOT, check=True)
        return out.read_bytes()


def finish(raw, far_raw, row, col):
    """The finished blob of tile (row, col)'s inflated blob `raw` and its inflated far copy `far_raw`."""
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
    rows = far.sections[2]
    if blob.sections[2][: len(rows)] != rows:
        raise ValueError("the far copy's gate rows are not the blob's")
    blob.sections[2] = blob.sections[2][len(rows) :]
    bits = swept_bits(raw, row, col)
    if len(bits) != 2 * ((blob.counts[0] + 7) // 8):
        raise ValueError("the sweep's bits are not two a vertex")
    blob.sections[1] += bits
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


def finish_all(blobs, fars, jobs):
    """Every compressed blob of `blobs`, keyed (map, row, col), finished against its compressed far copy in `fars`,
    and the far copies' groups (far_groups), all packed (pack), `jobs` at a time: ({key: blob}, {group key: group})."""

    def one(key):
        return pack(finish(zlib.decompress(blobs[key]), zlib.decompress(fars[key]), key[1], key[2]))

    groups = far_groups({key: zlib.decompress(far) for key, far in fars.items()})
    with ThreadPoolExecutor(jobs) as pool:
        finished = dict(zip(blobs, pool.map(one, blobs), strict=True))
        packed = dict(zip(groups, pool.map(pack, groups.values()), strict=True))
    return finished, packed
