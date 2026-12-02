"""The pack's pass over encoded tiles (docs/nav-format.md 4.7): rewrites each blob from the blob and its far copy alone,
so tiles a bake has already encoded take it without their cost search, and the runtime decodes the same tables.

The full blob's graph columns (mesh_sections.GRAPH_COLUMNS) are the far copy's bytes, so the pass empties them and sets
GRAPH_FAR: the runtime reads them from the far copy (Routing/MeshFalls.lua GraphSource). A blob the pass has already
finished is left as it is.
"""

import struct
import sys
import zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import mesh_sections  # noqa: E402
from mesh_layout import read_varint, varint  # noqa: E402

GRAPH_FAR = 4  # flags bit 2: the graph columns are empty, the far copy holds them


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


def finish(raw, far_raw):
    """The finished blob of the inflated blob `raw` and its inflated far copy `far_raw`."""
    blob, far = Blob(raw), Blob(far_raw)
    if blob.flags & GRAPH_FAR:
        return raw
    if blob.flags & mesh_sections.FAR_COPY or not far.flags & mesh_sections.FAR_COPY:
        raise ValueError("finish takes a full blob and its far copy")
    if far.coding != blob.coding or far.counts[GRAPH_COUNTS] != blob.counts[GRAPH_COUNTS]:
        raise ValueError("the far copy is not this blob's")
    col = split_columns(blob.sections[3], mesh_sections.S3_COLUMNS)
    far_col = split_columns(far.sections[3], mesh_sections.FAR_COLUMNS)
    for k in mesh_sections.GRAPH_COLUMNS:
        if col[k] != far_col[k]:
            raise ValueError(f"the far copy's {k} column is not the blob's")
        col[k] = b""
    blob.sections[3] = bytes(mesh_sections.columns(col, mesh_sections.S3_COLUMNS))
    blob.flags |= GRAPH_FAR
    return blob.raw()


def finish_all(blobs, fars):
    """Every compressed blob of `blobs` finished against its compressed far copy in `fars`, recompressed."""
    return {
        key: mesh_sections.compress(finish(zlib.decompress(data), zlib.decompress(fars[key])))
        for key, data in blobs.items()
    }
