"""A tile's walkable surface built by the compiled tools/baker/surface_build.cpp, as tools/baker/mesh_in.py's TileMesh.

The compiled build is surface_gen.build_tile operation for operation and gives the same TileMesh; it only runs in a
fraction of the time and memory. The binary is compiled on first use into a cache directory named by the source's
hash, so an edited source is always rebuilt.

    python3 tools/baker/surface_build.py RAWDIR MAP ROW COL   # one tile's statistics, as surface_gen.py prints them
"""

import hashlib
import os
import struct
import subprocess
import sys
import tempfile
from array import array
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import mesh_in  # noqa: E402

SOURCE = Path(__file__).resolve().with_name("surface_build.cpp")
PARTS = sorted(SOURCE.parent.glob("surface_build_*.h"))  # the parts surface_build.cpp includes
MAGIC = b"SURF"
VERSION = 1


def binary(source=SOURCE):
    """The compiled program of source (the builder, or a stage that includes its parts), compiling it when this
    source has no build yet."""
    digest = hashlib.sha256(b"".join(path.read_bytes() for path in (source, *PARTS))).hexdigest()[:16]
    cache = Path(os.environ.get("XDG_CACHE_HOME", Path.home() / ".cache")) / "spf-surface-build" / digest
    path = cache / source.stem
    if not path.exists():
        cache.mkdir(parents=True, exist_ok=True)
        partial = cache / f"{source.stem}.{os.getpid()}"
        # no contraction into fused multiply-adds and libm's own sin and cos, so every float is the one Python computes
        flags = ["-std=c++20", "-O2", "-ffp-contract=off", "-fno-builtin-sin", "-fno-builtin-cos"]
        compiler = os.environ.get("CXX", "c++")
        subprocess.run([compiler, *flags, "-o", partial, source, "-lmpfr", "-lgmp", "-lz"], check=True)
        partial.replace(path)
    return path


def build(raw_dir, map_id, rc, out):
    """Build one tile into the file out."""
    subprocess.run([binary(), str(raw_dir), str(map_id), str(rc[0]), str(rc[1]), str(out)], check=True)


def header(path, data):
    """A compiled build's height base and statistics, and the offset its triangles start at."""
    if data[:4] != MAGIC:
        raise ValueError(f"{path} is not a surface build")
    version, z_base, stat_count = struct.unpack_from("<iqi", data, 4)
    if version != VERSION:
        raise ValueError(f"{path} is surface build version {version}")
    at = 20
    stats = {}
    for _ in range(stat_count):
        (length,) = struct.unpack_from("<i", data, at)
        key = sys.intern(data[at + 4 : at + 4 + length].decode())  # the same str a literal key is, as pickle sees it
        at += 4 + length
        (is_float,) = struct.unpack_from("<i", data, at)
        (stats[key],) = struct.unpack_from("<d" if is_float else "<q", data, at + 4)
        at += 12
    return z_base, stats, at


def top(path):
    """The height (yd) of the highest vertex a compiled build wrote to path, None when it has none."""
    data = Path(path).read_bytes()
    z_base, _, at = header(path, data)
    (count,) = struct.unpack_from("<i", data, at)
    if not count:
        return None
    z = memoryview(data)[at + 4 : at + 4 + 12 * count].cast("i")[2::3]
    return z_base / mesh_in.Z_BASE_STEPS + max(z) / mesh_in.Z_STEPS


def read_surface(path, rc):
    """The TileMesh a compiled build wrote to path."""
    data = Path(path).read_bytes()
    z_base, stats, at = header(path, data)

    def ints(count):
        nonlocal at
        values = array("i")
        values.frombytes(data[at : at + 4 * count])
        at += 4 * count
        return values

    (count,) = ints(1)
    flat = ints(3 * count)
    verts = list(zip(flat[0::3], flat[1::3], flat[2::3], strict=True))
    (count,) = ints(1)
    rows = ints(12 * count)
    tris = list(zip(rows[0::12], rows[1::12], rows[2::12], strict=True))
    cls, poly, piece, layer = list(rows[3::12]), list(rows[4::12]), list(rows[5::12]), list(rows[6::12])
    above = [step if has else None for has, step in zip(rows[7::12], rows[8::12], strict=True)]
    adj = [list(row) for row in zip(rows[9::12], rows[10::12], rows[11::12], strict=True)]
    (count,) = ints(1)
    flat = ints(8 * count)
    joins = [
        mesh_in.Join((t, e), (u, f), ((x0, y0), (x1, y1)))
        for t, e, u, f, x0, y0, x1, y1 in zip(*(flat[k::8] for k in range(8)), strict=True)
    ]
    (count,) = ints(1)
    gates = []
    for _ in range(count):
        side, lo, hi, z0, z1, floor, piece_of, cls_of, edges = ints(9)
        flat = ints(2 * edges)
        gates.append(
            mesh_in.Gate(side, lo, hi, z0, z1, floor, piece_of, cls_of, list(zip(flat[0::2], flat[1::2], strict=True)))
        )
    if at != len(data):
        raise ValueError(f"{path} has {len(data) - at} trailing bytes")
    origin = mesh_in.tile_origin(rc)
    return mesh_in.TileMesh(
        rc, origin, z_base, verts, tris, cls, poly, piece, layer, above, adj, joins, gates, [], stats
    )


def build_tile(raw_dir, map_id, rc):
    """One tile of raw triangles as a mesh_in.TileMesh, as surface_gen.build_tile builds it."""
    with tempfile.TemporaryDirectory(prefix="spf-surface-") as directory:
        out = Path(directory) / "tile.surf"
        build(raw_dir, map_id, rc, out)
        return read_surface(out, rc)


def main():
    raw_dir, map_id, row, col = sys.argv[1], *(int(v) for v in sys.argv[2:5])
    mesh = build_tile(raw_dir, map_id, (row, col))
    for key, value in mesh.stats.items():
        print(f"{key:16} {value}")


if __name__ == "__main__":
    main()
