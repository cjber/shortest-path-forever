"""Repack format 4's clearance tail while keeping the raw baker format reversible."""

from collections import Counter

ALPHABET = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
SYMBOLS = bytes.maketrans(ALPHABET, bytes(range(64)))
MOVES = ((1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (1, -1), (-1, 1), (-1, -1))
MARKER = b"!"
LAYER_PLANES = b"~"
PAIRED_PLANES = b"^"
STANDS = b"@"
# Each reverse direction takes its bit from the next cell along the matching forward edge.
REVERSE_DIRECTIONS = (1, 3, 7, 6)
MASK_BYTES = {d: bytes(i & (1 << d) for i in range(256)) for d in REVERSE_DIRECTIONS}
FORWARD_MASK = 255 - sum(1 << d for d in REVERSE_DIRECTIONS)
FORWARD_BYTES = bytes(i & FORWARD_MASK for i in range(256))


def pair_directions(plane, cells, *, restore=False):
    """Rotate each reverse bit within the base plane. The ring retains every boundary bit."""
    size = cells * cells
    base = bytes(plane[:size])
    paired = int.from_bytes(base.translate(FORWARD_BYTES), "little")
    for direction in REVERSE_DIRECTIONS:
        dx, dy = MOVES[direction]
        offset = dx * cells + dy
        rotation = (offset if restore else -offset) % size
        reverse = base.translate(MASK_BYTES[direction])
        paired |= int.from_bytes(reverse[rotation:] + reverse[:rotation], "little")
    return paired.to_bytes(size, "little") + plane[size:]


def paired_layer(layer, wet, narrow, cells):
    return bytes([layer]) + pair_directions(wet, cells) + pair_directions(narrow, cells)


class Reader:
    def __init__(self, text):
        self.values = text.translate(SYMBOLS)
        self.pos = 0

    def take(self, width=1):
        value = 0
        for _ in range(width):
            value = value * 64 + self.values[self.pos]
            self.pos += 1
        return value

    def delta(self):
        value = self.take()
        return value if value < 63 else 63 + self.take(3)

    def skip_stands(self):
        """Pass the optional section of nodes that stand off their cell's centre."""
        if self.values[self.pos : self.pos + 1] != STANDS:
            return
        self.pos += 1
        count = self.take(3)
        for _ in range(count):
            self.delta()
        self.pos += 2 * count

    def restrictions(self):
        node = 0
        while self.pos < len(self.values):
            node += self.delta()
            yield node, self.take(), self.take()


def skip_masks(reader, count, value_width):
    cell = 0
    for _ in range(count):
        cell += reader.delta()
        reader.pos += value_width
        yield cell, reader.take(2)


def clearance_offset(reader, cells):
    floors = list(skip_masks(reader, reader.take(3), 3))
    bases = list(skip_masks(reader, reader.take(3), 0))
    overrides = reader.take(3)
    reader.pos += overrides
    layers = Counter(cell for cell, _ in floors)
    for count, masks in ((0, floors), (1, bases)):
        for cell, mask in masks:
            x, y = divmod(cell, cells)
            for d, (dx, dy) in enumerate(MOVES):
                if mask & (1 << d):
                    tx, ty = x + dx, y + dy
                    implicit = 0 <= tx < cells and 0 <= ty < cells and layers[tx * cells + ty] == count
                    if not implicit and reader.take() == 0:
                        landings = reader.take(2)
                        reader.pos += landings
    drops_at = reader.pos
    drops = reader.take(3)
    reader.pos += drops * 8
    reader.skip_stands()
    if reader.values[reader.pos : reader.pos + 1] == b"|":
        reader.pos += 1
        count = reader.take(3)
        reader.pos += 8 * count
    return drops_at, reader.pos, cells * cells + len(floors)


def write_records(records):
    output = bytearray()
    last = 0
    for node, direction, layer in records:
        delta = node - last
        if delta < 63:
            output.append(delta)
        else:
            delta -= 63
            output.extend((63, delta >> 12, (delta >> 6) & 63, delta & 63))
        output.extend((direction, layer))
        last = node
    return output.translate(bytes.maketrans(bytes(range(64)), ALPHABET))


def pack_clearance(raw, cells, encode_prefix=None):
    """Yield equivalent packed layouts for the zlib producer to compare."""
    reader = Reader(raw)
    drops_at, offset, nodes = clearance_offset(reader, cells)
    prefix = raw[:offset]
    if encode_prefix:
        prefix = encode_prefix(prefix, drops_at)
    if offset == len(raw):
        yield prefix
        return
    wet, narrow, upper = bytearray(nodes), bytearray(nodes), []
    previous = None
    for record in reader.restrictions():
        # Mask planes encode a set. Keep the record stream if it carries order or multiplicity.
        if previous is not None and record <= previous:
            yield prefix + raw[offset:]
            return
        previous = record
        node, direction, layer = record
        if layer:
            upper.append((node, direction, layer))
        elif direction >= 8:
            narrow[node] |= 1 << (direction - 8)
        else:
            wet[node] |= 1 << direction
    tail = write_records(upper)
    yield prefix + MARKER + wet + narrow + tail
    base = paired_layer(0, wet, narrow, cells)
    yield prefix + PAIRED_PLANES + bytes([1]) + base + tail
    if upper:
        # Keep wet/narrow masks contiguous so the reader can address them by layer and node.
        layers = {0: wet + narrow}
        for node, direction, layer in upper:
            plane = layers.get(layer)
            if plane is None:
                plane = layers[layer] = bytearray(2 * nodes)
            slot = node + (nodes if direction >= 8 else 0)
            plane[slot] |= 1 << (direction % 8)
        yield prefix + LAYER_PLANES + b"".join(bytes([layer]) + plane for layer, plane in sorted(layers.items()))
        others = (paired_layer(layer, p[:nodes], p[nodes:], cells) for layer, p in sorted(layers.items()) if layer)
        yield prefix + PAIRED_PLANES + bytes([len(layers)]) + base + b"".join(others)


def restore_clearance(raw, cells):
    # Search the ASCII baker prefix only. The binary masks can contain any of the markers.
    offset = min(
        (pos for marker in (MARKER, LAYER_PLANES, PAIRED_PLANES) if (pos := raw.find(marker)) >= 0), default=len(raw)
    )
    prefix, marker, suffix = raw[:offset], raw[offset : offset + 1], raw[offset + 1 :]
    if not marker:
        return raw
    nodes = cells * cells + Reader(prefix).take(3)
    if marker in (LAYER_PLANES, PAIRED_PLANES):
        stride = 1 + 2 * nodes
        size = len(suffix)
        if marker == PAIRED_PLANES:
            size = suffix[0] * stride
            suffix = suffix[1:]
        layers = ((suffix[pos], suffix[pos + 1 : pos + stride]) for pos in range(0, size, stride))
        records = list(Reader(suffix[size:]).restrictions())
    else:
        layers = ((0, suffix[: 2 * nodes]),)
        records = list(Reader(suffix[2 * nodes :]).restrictions())
    for layer, masks in layers:
        for flag, plane in ((0, masks[:nodes]), (8, masks[nodes:])):
            if marker == PAIRED_PLANES:
                plane = pair_directions(plane, cells, restore=True)
            for node, mask in enumerate(plane):
                if mask:
                    records.extend((node, direction + flag, layer) for direction in range(8) if mask & (1 << direction))
    return prefix + write_records(sorted(records))
