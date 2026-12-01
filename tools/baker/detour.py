"""Our own Detour bake of the local client: which tiles a map has and what each one holds.

The bake is TrinityCore's mmtile layout, <mm>/MMMM_RR_CC.mmtile with one Detour tile per ADT, read from NAV_MM.
Detour stores vertices as (worldY, worldZ, worldX); everything here is returned as world (X, Y, Z).
"""

import glob
import os
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from baker.tiles import load_tile, subtile_links  # noqa: E402

MM = os.environ.get("NAV_MM", "mm")
AREA_GROUND, AREA_GROUND_STEEP, AREA_WATER, AREA_OCEAN = 11, 10, 9, 6
FLAG_UNDER_HAZARD = 0x80  # Mappster: ground under magma or slime
FLAG_UNDER_LIQUID = 0x40  # Mappster: ground under liquid


def tiles(map_id, rows=None, cols=None):
    """{(row, col): path} of the map's tiles under MM, cut to the inclusive `rows` and `cols` bounds when given."""
    found = {}
    for path in glob.glob(os.path.join(MM, f"{map_id:04d}_??_??.mmtile")):
        rr, cc = map(int, re.findall(r"_(\d\d)_(\d\d)\.mmtile$", path)[0])
        if (rows is None or rows[0] <= rr <= rows[1]) and (cols is None or cols[0] <= cc <= cols[1]):
            found[(rr, cc)] = path
    if not found:
        sys.exit(f"no {map_id:04d}_RR_CC.mmtile files in {MM}")
    return found


def walkable(pts, flags, area, typ):
    # Ground under liquid is a hidden floor, such as the bare terrain about 35 yards under Stormwind. The player's
    # height is unknown when a walk starts, so a route could pick it. The TrinityCore patch bakes it as area 7 with
    # flag 0x40, the flag Mappster gave it, and both are refused here. Steep ground is kept and its steps become
    # downhill-only links.
    return (
        typ == 0
        and area in (AREA_GROUND, AREA_GROUND_STEEP, AREA_WATER, AREA_OCEAN)
        and not flags & (FLAG_UNDER_HAZARD | FLAG_UNDER_LIQUID)
        and pts
    )


def read_tile(path):
    """One tile's walkable polys as (local index, pts (X, Y, Z), water, steep), its intra-tile links, border edges
    and the one-way drops the local bake emitted as off-mesh connections, as ((start X, Y, Z), (end X, Y, Z))."""
    verts, tile_polys, connections = load_tile(path)
    pts_of = [[(verts[v * 3 + 2], verts[v * 3], verts[v * 3 + 1]) for v in pv] for pv, *_ in tile_polys]  # (X, Y, Z)
    ok = [bool(walkable(pts_of[i], flags, area, typ)) for i, (_, _, flags, area, typ) in enumerate(tile_polys)]
    # Detour holds (west, up, north); a connection's ends are in the same frame as the vertices
    drops = [((pos[2], pos[0], pos[1]), (pos[5], pos[3], pos[4])) for pos, _, _, _ in connections]
    polys, links, border, open_edges = [], [], [], []
    for i, (_pv, pn, _flags, area, _typ) in enumerate(tile_polys):
        if not ok[i]:
            continue
        pts = pts_of[i]
        polys.append((i, pts, area in (AREA_WATER, AREA_OCEAN), area == AREA_GROUND_STEEP))
        n = len(pts)
        for e, nb in enumerate(pn):
            p1, p2 = pts[e], pts[(e + 1) % n]
            if nb == 0:
                open_edges.append((i, p1, p2))
                continue
            if nb & 0x8000:  # tile-border edge; detour side 0/4 is an x (= world Y) border
                side = nb & 0xFF
                if side in (0, 4):
                    key, lo, hi = ("y", round(p1[1], 1)), *sorted((p1[0], p2[0]))
                else:
                    key, lo, hi = ("x", round(p1[0], 1)), *sorted((p1[1], p2[1]))
                border.append((key, i, lo, hi, (p1[2] + p2[2]) / 2))
            elif ok[nb - 1]:
                links.append((i, nb - 1, p1[:2], p2[:2]))
    links.extend(subtile_links(open_edges))
    return polys, links, border, drops
