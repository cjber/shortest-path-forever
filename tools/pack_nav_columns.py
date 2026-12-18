"""Physical columns for the headers and priced links of a format 4 floor field."""

try:
    from tools.pack_nav_clearance import ALPHABET, Reader
except ModuleNotFoundError:
    from pack_nav_clearance import ALPHABET, Reader

COLUMNS = b":"
# Overrides and landing sets use only the baker's Base64 alphabet.
END_LANDINGS = b"|"


def symbols(value, width):
    return bytes(ALPHABET[(value >> shift) & 63] for shift in range(6 * (width - 1), -1, -6))


def columns(rows, width):
    return b"".join(rows[i::width] for i in range(width))


def rows_at(data, start, count, width):
    rows = bytearray(count * width)
    for column in range(width):
        pos = start + column * count
        rows[column::width] = data[pos : pos + count]
    return rows


def take_delta_bytes(raw, reader):
    start = reader.pos
    reader.delta()
    return raw[start : reader.pos]


def pack_columns(prefix, drops_at):
    """Keep cell deltas and landing sets in bake order. Split fixed-width records into byte planes."""
    if prefix == b"A" * 12:  # all four counts are zero; only clearance follows
        return prefix
    reader = Reader(prefix)
    packed = bytearray(COLUMNS)
    for floors in (True, False):
        start = reader.pos
        count = reader.take(3)
        packed.extend(prefix[start : reader.pos])
        rows, deltas = bytearray(), bytearray()
        last_z = 0
        for _ in range(count):
            deltas.extend(take_delta_bytes(prefix, reader))
            if floors:
                rows.append(reader.take())
                z = reader.take(2)
                rows.extend(((z - last_z) % 4096).to_bytes(2, "little"))
                last_z = z
            rows.append(reader.take(2))  # eight outgoing directions
        packed.extend(columns(rows, 4 if floors else 1))
        packed.extend(deltas)
    packed.extend(prefix[reader.pos : drops_at])
    reader.pos = drops_at
    drops = reader.take(3)
    packed.extend(END_LANDINGS + prefix[drops_at : reader.pos])
    rows = bytearray()
    last_node = 0
    for _ in range(drops):
        node = reader.take(3)
        rows.extend(((node - last_node) % 262144).to_bytes(3, "little"))
        last_node = node
        x, y = reader.take(), reader.take()  # dx + 8, dy + 8
        if x > 15 or y > 15:
            raise ValueError("Format 4 priced link exceeds its signed four-bit offset")
        rows.append(x * 16 + y)
        rows.append(reader.take())
        rows.extend(reader.take(2).to_bytes(2, "little"))
    packed.extend(columns(rows, 7))
    return bytes(packed) + prefix[reader.pos :]


def restore_columns(packed):
    """Restore the ASCII bake prefix before inspecting the independent binary clearance tail."""
    if not packed.startswith(COLUMNS):
        return packed
    reader = Reader(packed)
    reader.pos = len(COLUMNS)
    restored = bytearray()
    for floors in (True, False):
        start = reader.pos
        count = reader.take(3)
        restored.extend(packed[start : reader.pos])
        width = 4 if floors else 1
        rows = rows_at(packed, reader.pos, count, width)
        reader.pos += len(rows)
        last_z = 0
        for i in range(0, len(rows), width):
            restored.extend(take_delta_bytes(packed, reader))
            if floors:
                last_z = (last_z + rows[i + 1] + 256 * rows[i + 2]) % 4096
                restored.extend(symbols(rows[i], 1) + symbols(last_z, 2))
            restored.extend(symbols(rows[i + width - 1], 2))
    drops_at = packed.index(END_LANDINGS, reader.pos)
    restored.extend(packed[reader.pos : drops_at])
    reader.pos = drops_at + 1
    drops = reader.take(3)
    restored.extend(packed[drops_at + 1 : reader.pos])
    rows = rows_at(packed, reader.pos, drops, 7)
    last_node = 0
    for i in range(0, len(rows), 7):
        delta = int.from_bytes(rows[i : i + 3], "little")
        last_node = (last_node + delta) % 262144
        x, y = divmod(rows[i + 3], 16)
        restored.extend(symbols(last_node, 3) + symbols(x, 1) + symbols(y, 1) + symbols(rows[i + 4], 1))
        restored.extend(symbols(int.from_bytes(rows[i + 5 : i + 7], "little"), 2))
    return bytes(restored) + packed[reader.pos + len(rows) :]
