#!/usr/bin/env python3
"""Write the indexed coarse layer from bake_mesh_coarse.lua output or a legacy generated Lua layer."""

import argparse
import math
import re
import struct
import sys
import zlib
from pathlib import Path

import mesh_blocks
from forever_tools.fsio import atomic_write
from grid import ADT_GRID, SUBDIV, TILE_STEPS

MAP_HEADER = re.compile(rb"map (\d+) (\d+)\n")
LEGACY_MAP = re.compile(rb'\s*\[(\d+)\] = "((?:[^"\\\r\n]|\\.)*)",')
LUA_ESCAPE = re.compile(rb"\\(000|[0nr\"\\])")
LUA_BYTES = {escaped[1:]: bytes((byte,)) for byte, escaped in mesh_blocks.ESCAPES.items()}
LUA_BYTES[b"000"] = b"\0"
VERSION = b"C3"
U16 = struct.Struct("<H")
U32 = struct.Struct("<I")
SQUARE = struct.Struct("<HH")
EDGE = struct.Struct("<HB")
ESCAPE = struct.Struct("<II")
# Coarse entrance coordinates use an eight-step lattice and a common margin (which cancels in distances).
QUANT = 8
STEPS = 15


def read_varint(blob, pos):
    value = shift = 0
    while True:
        byte = blob[pos]
        pos += 1
        value |= (byte & 127) << shift
        if byte < 128:
            return value, pos
        shift += 7


def indexed_rows(rows):
    """Write the row offsets, fixed-width edges and a sparse list of escaped weights."""
    size = sum(map(len, rows))
    edge_start = U32.size * (len(rows) + 1)
    output = bytearray(edge_start + EDGE.size * size)
    escapes = bytearray()
    at = 0
    for i, row in enumerate(rows):
        U32.pack_into(output, i * U32.size, at)
        for destination, code, weight in row:
            EDGE.pack_into(output, edge_start + EDGE.size * at, destination, code)
            if weight is not None:
                escapes.extend(ESCAPE.pack(at, weight))
            at += 1
    U32.pack_into(output, len(rows) * U32.size, at)
    output.extend(escapes)
    return zlib.compress(output, level=9)


def crossings(blob, pos):
    """Read the directed endpoints and any escaped weight in each crossing column."""
    count, pos = read_varint(blob, pos)
    columns = []
    for _ in range(3):
        length, pos = read_varint(blob, pos)
        columns.append(memoryview(blob)[pos : pos + length])
        pos += length
    sources, targets, costs = columns
    source = sp = tp = cp = 0
    for _ in range(count):
        delta, sp = read_varint(sources, sp)
        source += delta
        delta, tp = read_varint(targets, tp)
        target = source + (delta // 2 if delta % 2 == 0 else -(delta + 1) // 2)
        code = costs[cp]
        cp += 1
        weight = None
        if code == 255:
            weight, cp = read_varint(costs, cp)
        yield source - 1, target - 1, weight


def index(blob):
    """Convert the baker's bitmap/code stream without re-quantizing costs or revisiting terrain."""
    (square_count,) = U16.unpack_from(blob)
    header_end = U16.size + SQUARE.size * square_count
    squares = list(SQUARE.iter_unpack(blob[U16.size : header_end]))
    entrance_count = sum(count for _, count in squares)
    bit_pos = header_end + 3 * U16.size * entrance_count
    bits_start = bit_pos
    codes_pos = bit_pos + sum(count * ((count + 7) // 8) for _, count in squares)
    entrance_squares = [square for square, count in squares for _ in range(count)]

    def point(i):
        square = entrance_squares[i]
        at = header_end + i
        x = blob[at + 2 * entrance_count] + 256 * blob[at + 3 * entrance_count]
        y = blob[at + 4 * entrance_count] + 256 * blob[at + 5 * entrance_count]
        row, col = divmod(square, ADT_GRID)
        return x * QUANT - row * SUBDIV * TILE_STEPS, y * QUANT - col * SUBDIV * TILE_STEPS

    def validate_weight(weight, source, target):
        x0, y0 = point(source)
        x1, y1 = point(target)
        base = max(math.hypot(x1 - x0, y1 - y0), STEPS)
        if weight < math.floor(base / STEPS * 4 + 0.5):
            raise ValueError("invalid coarse escape weight")

    roots = list(range(entrance_count))
    streams = {}

    def root(i):
        while roots[i] != i:
            roots[i] = roots[roots[i]]
            i = roots[i]
        return i

    first = 0
    for square, count in squares:
        stride = (count + 7) // 8
        forward = [[] for _ in range(count)]
        reverse = [[] for _ in range(count)]
        for source in range(count):
            source_root = root(first + source)
            bits = int.from_bytes(blob[bit_pos : bit_pos + stride], "little")
            bit_pos += stride
            while bits:
                flag = bits & -bits
                target = flag.bit_length() - 1
                bits ^= flag
                if target >= count:
                    raise ValueError(f"square {square} row {source}: entrance {target} is outside the square")
                code = blob[codes_pos]
                if code == 0:
                    raise ValueError(f"square {square} row {source}: zero coarse cost code")
                codes_pos += 1
                weight = None
                if code == 255:
                    weight, codes_pos = read_varint(blob, codes_pos)
                    validate_weight(weight, first + source, first + target)
                forward[source].append((target, code, weight))
                # The forward stream enumerates sources and destinations in entrance order.
                reverse[target].append((source, code, weight))
                roots[root(first + target)] = source_root
        first += count
        if any(forward):
            streams[square] = indexed_rows(forward), indexed_rows(reverse)
    for source, target, weight in crossings(blob, codes_pos):
        if not (0 <= source < entrance_count and 0 <= target < entrance_count):
            raise ValueError("coarse crossing entrance outside the map")
        roots[root(target)] = root(source)
        if weight is not None:
            validate_weight(weight, source, target)

    # Only equality matters for connectivity. Number the completed components by first appearance.
    by_root = {}
    labels = [by_root.setdefault(root(i), len(by_root)) for i in range(entrance_count)]
    width = max(1, ((len(by_root) - 1).bit_length() + 7) // 8)
    components = bytes([width]) + b"".join(label.to_bytes(width, "little") for label in labels)
    header = zlib.compress(VERSION + blob[:bits_start] + components + blob[codes_pos:], level=9)
    return entrance_count, header, streams


def baked_blobs(baked):
    """Read the framed map blobs written by the Lua baker."""
    at = 0
    while at < len(baked):
        header = MAP_HEADER.match(baked, at)
        if not header:
            raise ValueError(f"expected map header at byte {at}")
        map_id, size = map(int, header.groups())
        start, at = header.end(), header.end() + size
        if at > len(baked):
            raise ValueError(f"truncated coarse blob for map {map_id}")
        yield map_id, baked[start:at]


def legacy_blobs(source):
    """Read the former generated map strings as data, without executing the Lua file."""
    opening = b"ShortestPathForeverMeshCoarse = {"
    source = source.strip()
    if not source.startswith(opening) or not source.endswith(b"}"):
        raise ValueError("expected a legacy generated MeshCoarse.lua table")
    body = source[len(opening) : -1].rstrip()
    at = 0
    while at < len(body):
        row = LEGACY_MAP.match(body, at)
        if not row:
            raise ValueError(f"expected legacy coarse map at byte {at}")
        at = row.end()
        packed = LUA_ESCAPE.sub(lambda match: LUA_BYTES[match[1]], row[2])
        yield int(row[1]), zlib.decompress(packed)


def lua(blobs):
    output = [
        b"-- Generated by tools/baker/mesh_coarse.py; do not edit.\n",
        b"ShortestPathForeverMeshCoarse = {\n",
    ]
    for map_id, blob in blobs:
        count, header, streams = index(blob)
        if not count:
            continue
        output.append(b"\t[%d] = { %s, {\n" % (map_id, mesh_blocks.quoted(header)))
        for square, (forward, reverse) in streams.items():
            output.append(
                b"\t\t[%d] = { %s, %s },\n" % (square, mesh_blocks.quoted(forward), mesh_blocks.quoted(reverse))
            )
        output.append(b"\t} },\n")
    output.append(b"}\n")
    return b"".join(output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--legacy", type=Path, help="read the old generated Lua table instead of raw baker output on stdin"
    )
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    blobs = legacy_blobs(args.legacy.read_bytes()) if args.legacy else baked_blobs(sys.stdin.buffer.read())
    atomic_write(args.output, lua(blobs))


if __name__ == "__main__":
    main()
