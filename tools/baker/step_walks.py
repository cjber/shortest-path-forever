"""Measure directed dry walks on the native mesh at the final grid standing points."""

import struct
import subprocess
from collections import Counter, defaultdict
from functools import cache, lru_cache
from pathlib import Path
from tempfile import TemporaryDirectory


def build(directory):
    binary = Path(directory) / "step_walks"
    source = Path(__file__).with_suffix(".cpp")
    subprocess.run(["c++", "-std=c++17", "-O3", str(source), "-o", str(binary)], check=True)
    return binary


def dry_mesh(polys, links, identify):
    """Keep Detour's single-precision vertices and its directed portals. Water cannot prove a dry walk."""
    ids = {i: identify(i) for i, _, water, _ in polys if not water}
    faces, gates = bytearray(), bytearray()
    for i, points, water, steep in polys:
        if water:
            continue
        faces.extend(struct.pack("<IBB", ids[i], len(points), steep))
        for point in points:
            faces.extend(struct.pack("<fff", *point))
    for u, v, a, b in links:
        if u in ids and v in ids:
            gates.extend(struct.pack("<II4f", ids[u], ids[v], *a, *b))
    return faces, gates, ids


def search(nav, binary, faces, gates, points, pairs):
    """One batch per window. A zero length means clear. A negative result has no local dry proof."""
    data = bytearray(struct.pack("<ddddI", nav.PLAYER_STEP, nav.CLIMB, nav.CS, nav.MARGIN, len(faces)))
    data.extend(faces)
    data.extend(struct.pack("<I", len(gates) // 24))
    data.extend(gates)
    data.extend(struct.pack("<I", len(points)))
    for point in points:
        data.extend(struct.pack("<ddd", *point))
    data.extend(struct.pack("<I", len(pairs)))
    for u, v in pairs:
        data.extend(struct.pack("<II", u, v))
    result = subprocess.run([binary], input=data, stdout=subprocess.PIPE, check=True)
    if len(result.stdout) != 20 * len(pairs):
        raise ValueError("Incomplete native walk measurements")
    return struct.iter_unpack("<5f", result.stdout)


def standing_point(nav, node):
    cell = nav.cell_of(node)
    x, y = nav.cell_centre(cell)
    offset = nav.STANDS.get(nav.cluster_of_cell(cell), {}).get(node)
    if offset:
        x += ((offset[0] + 0.5) / 64 - 0.5) * nav.CS
        y += ((offset[1] + 0.5) / 64 - 0.5) * nav.CS
    return x, y, nav.stored_z(node)


def windows(nav):
    # Only retain the tiles of the adjacent rows. The cache lives for one map.
    @lru_cache(maxsize=3 * nav.NY)
    def tile(rc):
        polys, links, edges, _ = nav.read_tile(rc)
        faces, gates, ids = dry_mesh(polys, links, lambda i: nav.gid(rc, i))
        return faces, gates, [(key, (rc, i), *edge) for key, i, *edge in edges if i in ids]

    walks = defaultdict(set)
    for u, v in nav.WALKS:
        walks[nav.cluster_of_cell(u)].add((u, v))
    with TemporaryDirectory() as directory:
        binary = build(directory)
        for k in sorted(nav.WET_STEPS.keys() | walks.keys()):
            pairs = sorted(nav.WET_STEPS[k] | walks[k])
            if not pairs:
                continue
            row, col = 31 - nav.CX0 - k // nav.NY, 31 - nav.CY0 - k % nav.NY
            borders, faces, gates = defaultdict(list), bytearray(), bytearray()
            for r in range(row - 1, row + 2):
                for c in range(col - 1, col + 2):
                    if (r, c) in nav.TILES:
                        mesh, paths, edges = tile((r, c))
                        faces.extend(mesh)
                        gates.extend(paths)
                        for key, *edge in edges:
                            borders[key].append(edge)
            for a, b, left, right in nav.match_borders(borders):
                u, v = nav.gid(*a), nav.gid(*b)
                for start, end, (p, q) in ((u, v, left), (v, u, right)):
                    gates.extend(struct.pack("<II4f", start, end, *p, *q))
            nodes = dict.fromkeys(node for pair in pairs for node in pair)
            index = {node: i for i, node in enumerate(nodes)}
            points = [standing_point(nav, node) for node in nodes]
            indices = [(index[u], index[v]) for u, v in pairs]
            yield k, pairs, search(nav, binary, faces, gates, points, indices)


def price(nav, grid, masks, measurements):
    """Price only the directions lacking a straight proof at raster time, including the existing paid walks.

    At a shore or the edge of a ledge the exact standing point may have no dry support. Only retire an
    anchor connection when two surviving local steps prove the same directed reachability. Never use a
    reverse walk as that proof. Limit the witness to one cluster so its entrances stay connected too.
    """
    counts = Counter()
    for k, pairs, rows in measurements:
        missing = set()
        for (u, v), (yards, span, x, y, gap) in zip(pairs, rows, strict=True):
            counts["directions"] += 1
            if yards < 0:
                if yards == -1:
                    missing.add((u, v))
                else:
                    counts["unsupported"] += 1
                continue
            if gap:
                counts["projected"] += 1
            a, b = nav.cell_of(u), nav.cell_of(v)
            length = nav.CS if abs(a - b) in (1, nav.GH) else nav.CS * 2**0.5
            # The link and graph formats both use whole running yards. A projected endpoint can be
            # farther away than its cell centre. That shift alone does not make a detour.
            paid = round(yards) > max(round(length), round(span))
            if (u, v) in nav.WALKS:
                if gap:
                    # A dock lip can end short of its cell centre. A projected
                    # segment cannot supersede the complete walk between the
                    # original supported anchors, even if the projection is straight.
                    yards = nav.LINKS[u][v]
                    paid = round(yards) > round(length)
                    counts["anchor price"] += 1
                nav.WALKS.remove((u, v))
                nav.LINKS[u][v] = None
                nav.WET_STEPS[k].add((u, v))
                counts["rechecked"] += 1
            if not paid:
                counts["implicit"] += 1
                continue
            if a == u and b == v and v in nav.LINKS.get(u, {}):
                # The drop and the base step have independent costs.
                counts["parallel"] += 1
            nav.STEP_YARDS[k][u, v] = round(yards)
            counts["base" if a == u and b == v else "layer"] += 1
            if x or y:
                # One six-bit symbol identifies the nearest point on an 8 by 8 lattice
                # centred between the two cells. Its outer points are a cell away.
                ax, ay = divmod(a, nav.GH)
                bx, by = divmod(b, nav.GH)
                col = round(3.5 * (1 + x / nav.CS - (bx - ax) / 2))
                row = round(3.5 * (1 + y / nav.CS - (by - ay) / 2))
                assert 0 <= row < 8 and 0 <= col < 8, (row, col)
                nav.TURNS[k][u, v] = col * 8 + row
                counts["turns"] += 1

        box = nav.cluster_box(k)

        # Each source may lose several directions. Reuse the same surviving
        # neighbours throughout this cluster, excluding every removal candidate.
        @cache
        def neighbours(u, *, bounds=box, rejected=frozenset(missing)):
            return {
                v
                for v, _ in nav.moves(None, grid, masks, u, bounds)
                if (u, v) not in rejected and nav.value_of(grid, v) == 1
            }

        counts["no dry walk"] += len(missing)
        for u, v in sorted(missing):
            if nav.cluster_of_cell(v) != k or not any(v in neighbours(w) for w in neighbours(u)):
                counts["anchor only"] += 1
                continue
            nav.WET_STEPS[k].discard((u, v))
            if u == nav.cell_of(u) and v == nav.cell_of(v):
                a, b = divmod(u, nav.GH)
                c, d = divmod(v, nav.GH)
                masks[u] &= ~(1 << nav.DIRS[c - a, d - b])
            else:
                del nav.LINKS[u][v]
                nav.WALKS.discard((u, v))
            counts["removed"] += 1
            if (v, u) not in missing and u in neighbours(v):
                counts["one-way"] += 1
    print("Local walks", counts, flush=True)
    return counts
