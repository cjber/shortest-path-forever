#!/usr/bin/env python3
"""Generate lifts, trams, flights, public passages, personal teleports and zone levels for the pinned Forever client
(stdlib)."""

import argparse
import csv
import gzip
import json
import math
import re
import sys
import urllib.error
from collections import defaultdict
from itertools import pairwise

from gen_routes import BUILD, CACHE, ROOT, STOP, db2, download
from instance_doors import forever_doors
from personal_teleports import personal_teleports

try:
    from tools.forever_tools.fsio import publish
    from tools.forever_tools.wago import fetch
except ModuleNotFoundError:
    from forever_tools.fsio import publish
    from forever_tools.wago import fetch

DB_REV = "22b51464f1625f6ef6275771de1f5466c6f5d19e"
DB_URL = f"https://raw.githubusercontent.com/cmangos/classic-db/{DB_REV}/Full_DB/ClassicDB_1_12_1_z2815.sql.gz"
INFLIGHT_REV = "38c6a71a612f9dc0b0fa756f985bc518f21d36e4"
INFLIGHT_URL = f"https://raw.githubusercontent.com/LudiusMaximus/InFlight/{INFLIGHT_REV}"
# CMaNGOS mangos-classic src/game/MotionGenerators/PathMovementGenerator.cpp: TAXI_FLIGHT_SPEED.
TAXI_SPEED = 32.0
TAXI_POINT_ERROR = 20.0  # World yards; retain bends, without shipping every spline control point.
STEP = 2.0  # The client's step height in yards: a player walks between surfaces this close in height.
LIFTS = {11898, 11899, 4170, 4171, 47296, 47297, 20649, 20652, 20655, 80023, 149045, 149046}
TRAMS = {176080, 176081, 176082, 176083, 176084, 176085}
# Curated landing/approach witnesses, not a proximity classifier or physical lift ownership.
# Exact classic-db creature GUIDs at DB_REV: Great Lift's upper approach, Freewind's lower approach,
# Thunder Bluff's city approaches and Undercity's upper doors. FactionTemplate is the pinned Forever client.
# https://github.com/cmangos/classic-db/tree/22b51464f1625f6ef6275771de1f5466c6f5d19e/Full_DB
# Classic spawn evidence is not a live Forever guard survey or a guarantee against PvP encounters.
LIFT_GUARDS = {
    "Great Lift": (10079, "Brave Moonhorn", 21566, 1),
    "Freewind Post": (9525, "Freewind Brave", 21478, 1),
    "Thunder Bluff, west lift": (3084, "Bluffwatcher", 24699, 1),
    "Thunder Bluff, north lift": (3084, "Bluffwatcher", 24703, 1),
    "Undercity, west lift": (5624, "Undercity Guardian", 34105, 0),
    "Undercity, east lift": (5624, "Undercity Guardian", 41887, 0),
    "Undercity, south lift": (5624, "Undercity Guardian", 38301, 0),
}
# Plaguewood tower flights depend on PvP control, which the planner's faction/known-node contract cannot express.
# Mount IDs alone also admit quest/test nodes.
RESTRICTED_NODES = {84, 85, 86, 87}
# Nighthaven's druid flight masters (Silva Fil'naveth, Bunthen Plainswind) fly druids, by gossip, to Rut'theran
# Village and Thunder Bluff. The nodes have no discovery bit (TaxiNodes.CharacterBitNumber 0) and the paths are free
# (TaxiPath.Cost 0): a druid of the node's faction always has them, and the flight lands without the landing being
# known.
CLASS_NODES = {62: "DRUID", 63: "DRUID"}
# Continents with walking maps: the only places a route can continue from.
MAPS = (0, 1, 2991)
# A hop's landing is at most this far across the map from its trigger: gen_nav bakes a hop as one link whose landing
# must lie within DROP_COLUMNS (4) of its 7.96-yard cells, and 30 yd never spans more than 4 cells.
HOP_REACH = 30
# SpellEffect.Effect TELEPORT_UNITS (the classic number, and the number this client uses) and its destinations:
# Zone level ranges: Forever's client links no zone to a level range (UiMap and AreaTable ContentTuningID are 0), so
# the original game's zones take the published range below, by UiMap ID, and Forever's own zones the lowest and highest
# AreaTable.ExplorationLevel among their subzones. Cities and battlegrounds have none.
ZONE_SOURCE = "https://warcraft.wiki.gg/wiki/Zones_by_level_(original)"
PUBLISHED_LEVELS = {
    # Eastern Kingdoms
    1416: (30, 40),  # Alterac Mountains
    1417: (30, 40),  # Arathi Highlands
    1418: (35, 45),  # Badlands
    1419: (45, 55),  # Blasted Lands
    1420: (1, 10),  # Tirisfal Glades
    1421: (10, 20),  # Silverpine Forest
    1422: (51, 58),  # Western Plaguelands
    1423: (53, 60),  # Eastern Plaguelands
    1424: (20, 30),  # Hillsbrad Foothills
    1425: (40, 50),  # The Hinterlands
    1426: (1, 10),  # Dun Morogh
    1427: (45, 50),  # Searing Gorge
    1428: (50, 58),  # Burning Steppes
    1429: (1, 10),  # Elwynn Forest
    1430: (55, 60),  # Deadwind Pass
    1431: (18, 30),  # Duskwood
    1432: (10, 20),  # Loch Modan
    1433: (15, 25),  # Redridge Mountains
    1434: (30, 45),  # Stranglethorn Vale
    1435: (35, 45),  # Swamp of Sorrows
    1436: (10, 20),  # Westfall
    1437: (20, 30),  # Wetlands
    # Kalimdor
    1411: (1, 10),  # Durotar
    1412: (1, 10),  # Mulgore
    1413: (10, 25),  # The Barrens
    1438: (1, 10),  # Teldrassil
    1439: (10, 20),  # Darkshore
    1440: (18, 30),  # Ashenvale
    1441: (25, 35),  # Thousand Needles
    1442: (15, 27),  # Stonetalon Mountains
    1443: (30, 40),  # Desolace
    1444: (40, 50),  # Feralas
    1445: (35, 45),  # Dustwallow Marsh
    1446: (40, 50),  # Tanaris
    1447: (45, 55),  # Azshara
    1448: (48, 55),  # Felwood
    1449: (48, 55),  # Un'Goro Crater
    1450: (55, 60),  # Moonglade
    1451: (55, 60),  # Silithus
    1452: (53, 60),  # Winterspring
}
# UiMap puts each capital directly under its continent, with the zone it stands in a sibling map, so a world point
# inside the capital's coarse region never resolves to that zone. The zone each capital stands in is a classic fact,
# needed where a dock at the capital's gates belongs on the zone's map.
CAPITAL_ZONES = {
    1453: 1429,  # Stormwind City, Elwynn Forest
    1454: 1411,  # Orgrimmar, Durotar
    1455: 1426,  # Ironforge, Dun Morogh
    1456: 1412,  # Thunder Bluff, Mulgore
    1457: 1438,  # Darnassus, Teldrassil
    1458: 1420,  # Undercity, Tirisfal Glades
}
# Enum.UIMapType: a continent's zone children are what its map names on hover.
UI_ZONE, UI_CONTINENT, UI_WORLD = 3, 2, 947
PORTAL_NAMES = {
    527: ("Portal to Rut'theran Village", "portal"),
    542: ("Portal to Darnassus", "portal"),
    2166: ("Passage to Ironforge", "passage"),
    2171: ("Passage to Stormwind", "passage"),
    2173: ("Passage to Deeprun Tram (Stormwind)", "passage"),
    2175: ("Passage to Deeprun Tram (Ironforge)", "passage"),
}
# The Alliance-only Skyborne portal from Dalaran is absent from the classic-db AreaTrigger table.
# Forever's travel guide documents it as one-way: the Stormwind return portal was removed (#684).
# https://wow-travelcraft.com/guide.html
# Only High Order Skyborne may take it: ChrRaces 95 (Windshaper Skyborne, the Horde side, shares its file name).
SKYBORNE_PORTALS = [
    {
        "name": "Portal to Stormwind",
        "kind": "portal",
        "faction": "Alliance",
        "raceID": 95,
        "from": {"map": 571, "x": 5807.06, "y": 506.244, "z": 657.576},
        "to": {"map": 0, "x": -8842.09, "y": 626.358, "z": 94.087},
        "seconds": 5,
    },
]
# Each instance's classic-db areatrigger_teleport exit, whose landing gives its corpse-point door its height. 189 has
# four wing exits onto one court (602, 604, 606 and 608); 608 is paired. Heightless: 329 and 349 (no exit row lands at
# the door), and 429, 469, 509 and 531 (their exits land somewhere other than the corpse point).
INSTANCE_EXITS = {
    33: 194,  # Shadowfang Keep - Exiting
    34: 503,  # Stormwind stockades - Exiting
    36: 119,  # Deadmines - Exiting
    43: 226,  # The Barrens - Wailing Caverns
    47: 242,  # Razorfen Kraul - Exiting
    48: 259,  # Blackfathom Deeps Instance Start
    70: 288,  # Uldaman - Exiting
    90: 322,  # Gnomeregan Instance Start
    109: 448,  # Altar of Atal'Hakkar (Sunken Temple) - Exiting
    129: 444,  # Razorfen Downs Instance Start
    189: 608,  # Scarlet Monestary Library - Exiting
    209: 922,  # Zul'Farrak - Exiting
    229: 1470,  # Blackrock Spire - Exiting
    230: 1472,  # Blackrock Depths - Exiting
    249: 1064,  # Onyxia's Lair - Exiting
    289: 2568,  # Scholomance - Exiting
    309: 3930,  # Zul'Gurub - Exiting
    389: 2226,  # Ragefire Chasm - Exiting
    409: 2890,  # Molten Core Entrance, Inside
}


def classicdb(refresh=False, offline=False):
    path = CACHE / f"classicdb-{DB_REV[:8]}.sql.gz"
    fetch(
        DB_URL,
        path,
        user_agent="ShortestPathForever/1.0",
        refresh=refresh,
        offline=offline,
        timeout=60,
        validate=gzip.decompress,
    )
    spawns, teleports, positions, instances = defaultdict(list), {}, {}, {}
    # These three tables have one INSERT per line; quoted SQL strings may contain commas and parentheses.
    tuples = re.compile(r"\(((?:'(?:\\.|[^'\\])*'|[^()'])*)\)")
    with gzip.open(path, "rt", encoding="utf-8") as stream:
        for line in stream:
            if line.startswith("INSERT INTO `gameobject` VALUES "):
                for match in tuples.finditer(line):
                    row = match[1].split(",")
                    template, map_id = int(row[1]), int(row[2])
                    if template in LIFTS | TRAMS and map_id in (0, 1, 369):
                        spawns[template].append(
                            {
                                "guid": int(row[0]),
                                "map": map_id,
                                "pos": tuple(map(float, row[4:7])),
                                "orientation": float(row[7]),
                            }
                        )
            elif line.startswith("INSERT INTO `areatrigger_teleport` VALUES "):
                for match in tuples.finditer(line):
                    row = next(csv.reader([match[1]], quotechar="'", escapechar="\\"))
                    teleports[int(row[0])] = location(int(row[6]), map(float, row[7:10]))
                    instances[int(row[0])] = int(row[6])
            elif line.startswith("INSERT INTO `spell_target_position` VALUES "):
                for match in tuples.finditer(line):
                    row = match[1].split(",")
                    positions[int(row[0])] = location(int(row[1]), map(float, row[2:5]))
    if set(spawns) != LIFTS | TRAMS or not set(PORTAL_NAMES) <= set(teleports) or not positions or not instances:
        raise ValueError("classic-db: missing expected transport spawn, public passage, spell position or trigger")
    return spawns, teleports, positions, instances


def location(map_id, pos):
    return dict(zip(("map", "x", "y", "z"), (map_id, *pos), strict=False))


def point(row, prefix="Pos_"):
    return tuple(float(row[f"{prefix}{i}"]) for i in range(3))


def lift_guard_sources(path):
    """Read exact witness rows in CREATE TABLE column order; no name or distance matching."""
    headers, templates, spawns = {}, {}, {}
    table = None
    npcs = {npc for npc, _, _, _ in LIFT_GUARDS.values()}
    guids = {guid for _, _, guid, _ in LIFT_GUARDS.values()}
    tuples = re.compile(r"\(((?:'(?:\\.|[^'\\])*'|[^()'])*)\)")
    with gzip.open(path, "rt", encoding="utf-8") as stream:
        for line in stream:
            opened = re.match(r"CREATE TABLE `(creature_template|creature)`", line)
            if opened:
                table = opened[1]
                headers[table] = []
                continue
            if table:
                column = re.match(r"\s+`([^`]+)`", line)
                if column:
                    headers[table].append(column[1])
                elif line.startswith(")"):
                    table = None
                continue
            inserted = re.match(r"INSERT INTO `(creature_template|creature)` VALUES ", line)
            if not inserted:
                continue
            name = inserted[1]
            for match in tuples.finditer(line):
                # Both tables key their first column by the exact witness identity.
                key = int(match[1].split(",", 1)[0])
                if key not in (npcs if name == "creature_template" else guids):
                    continue
                values = next(csv.reader([match[1]], quotechar="'", escapechar="\\"))
                row = dict(zip(headers[name], values, strict=True))
                (templates if name == "creature_template" else spawns)[key] = row
    return templates, spawns


def lift_guard_factions(templates, spawns, factions):
    """Validate every curated association and derive its favoured side from the client's faction groups."""
    result = {}
    for site, (npc, name, guid, map_id) in LIFT_GUARDS.items():
        template, spawn = templates.get(npc), spawns.get(guid)
        if (
            not template
            or template["Name"] != name
            or not spawn
            or (int(spawn["id"]), int(spawn["map"]))
            != (
                npc,
                map_id,
            )
        ):
            raise ValueError(f"{site}: missing or changed landing guard witness {npc}/{guid}")
        faction = factions[int(template["Faction"])]
        friends, enemies = int(faction["FriendGroup"]), int(faction["EnemyGroup"])
        if friends & 6 == 4 and enemies & 6 == 2:
            result[site] = "Horde"
        elif friends & 6 == 2 and enemies & 6 == 4:
            result[site] = "Alliance"
        else:
            raise ValueError(f"{site}: landing guard has no unambiguous opposing-faction reaction")
    return result


def animation_tracks(rows, spawns):
    tracks = defaultdict(list)
    for row in rows:
        if int(row["TransportID"]) in spawns:
            tracks[int(row["TransportID"])].append((int(row["TimeIndex"]), point(row)))
    for template, track in tracks.items():
        track.sort()
        if len({t for t, _ in track}) != len(track) or math.dist(track[0][1], track[-1][1]) > HOLD:
            raise ValueError(f"animation {template}: timestamps overlap or loop does not close")
    return tracks


# A car that drifts less than this from where it stopped is holding at the landing, the same tolerance a loop closes
# within: the east scaffold car creeps 0.009 yd over its five-second stop at the bottom.
HOLD = 0.01


def world_track(track, spawn):
    # Vanilla animation Y is reversed (CMaNGOS ElevatorTransport::Update). Do not apply spawn facing:
    # the tram's +/-Y track must join map 369's stations at Y=10/2491; a 90-degree rotation cannot.
    # Lifts have only vertical displacement, so their spawn facing does not affect their track.
    frames = []
    for time, (x, y, z) in track:
        pos = (spawn["pos"][0] + x, spawn["pos"][1] - y, spawn["pos"][2] + z)
        if frames and math.dist(frames[-1]["pos"], pos) < HOLD:
            frames[-1]["depart"] = time
        else:
            frames.append({"arrive": time, "depart": time, "pos": pos, "map": spawn["map"]})
    return frames


def ride_fit(cars, period, speed):
    """How many 1 Hz sightings identify a ride: at most five over four seconds, fewer when a ride is shorter.

    A sighting counts only while the car moves at `speed` or faster, so the shortest ride's fast time bounds the
    samples a player can see on every ride: UC's whole ride is 3.5 s, Gnomeregan's drop 4.3 s.
    """
    shortest = math.inf
    for car in cars:
        start = next(i for i, f in enumerate(car) if f["depart"] > f["arrive"])
        origin, fast = car[start]["dock"], 0
        for k in range(len(car)):
            a, b = car[(start + k) % len(car)], car[(start + k + 1) % len(car)]
            # A ride ends at another floor; a car resettling on its own landing is still waiting there.
            if a["depart"] > a["arrive"] and a["dock"] != origin:
                shortest, origin, fast = min(shortest, fast), a["dock"], 0
            time = (b["arrive"] - a["depart"]) % period
            if time and math.dist(a["pos"], b["pos"]) * 1000 / time >= speed:
                fast += time
        if origin != car[start]["dock"]:
            shortest = min(shortest, fast)
    samples = min(5, int(shortest // 1000)) if shortest < math.inf else 0
    # A car slower than `speed` (the scaffold lifts climb at about 4 yd/s, slower than a player runs) cannot be told
    # from a player walking by, so it gets no fit and is never sighted.
    return {"samples": samples, "span": (samples - 1) * 1000, "speed": speed} if samples >= 2 else None


def transports(animation, spawns, triggers, guarded_factions):
    tracks = animation_tracks(animation, spawns)
    docks, routes = {}, {}
    # Explicit site/car identities keep IDs stable if the source gains more spawns.
    sites = [
        (118981, "Great Lift", [(11898, 16874), (11899, 16876)]),
        (118982, "Freewind Post", [(11898, 16875), (11899, 16877)]),
        (41701, "Thunder Bluff, west lift", [(4170, 18298), (4171, 18435)]),
        (472961, "Thunder Bluff, north lift", [(47296, 20639), (47297, 20640)]),
        (206491, "Undercity, west lift", [(20649, 44892)]),
        (206521, "Undercity, east lift", [(20652, 44962)]),
        (206551, "Undercity, south lift", [(20655, 44901)]),
        (800231, "Gnomeregan lift", [(80023, 9450)]),
        (1490451, "Searing Gorge, west scaffold lift", [(149045, 6945)]),
        (1490461, "Searing Gorge, east scaffold lift", [(149046, 6946)]),
    ]

    def car_frames(template, guid):
        spawn = next(s for s in spawns[template] if s["guid"] == guid)
        return template, world_track(tracks[template], spawn)

    def levels_of(frames):
        # A landing is a floor the car dwells at. Dwells within the player's 2-yard step of the floor above are the
        # same floor: the scaffold cars settle a yard or so apart on one landing.
        levels = []
        for frame in sorted((f for f in frames if f["depart"] > f["arrive"]), key=lambda f: -f["pos"][2]):
            if levels and levels[-1][-1]["pos"][2] - frame["pos"][2] <= STEP:
                levels[-1].append(frame)
            else:
                levels.append([frame])
        return levels

    runs = [(route_id, site, [car_frames(*car) for car in cars]) for route_id, site, cars in sites]
    # Each car rides its own shaft, so its landings are its own docks and it is its own route: a landing averaged over
    # two cars' positions stands over the gap between their shafts. First cars number their landings from 1001 in
    # site order and second cars follow, keeping the first cars' IDs.
    first = 1001
    second = first + sum(len(levels_of(cars[0][1])) for _, _, cars in runs)
    for route_id, site, cars in runs:
        for index, (template, frames) in enumerate(cars):
            levels = levels_of(frames)
            for level, members in enumerate(levels):
                name = "Top" if level == 0 else "Bottom" if level == len(levels) - 1 else f"Level {len(levels) - level}"
                pos = tuple(sum(f["pos"][axis] for f in members) / len(members) for axis in range(3))
                dock = first if index == 0 else second
                docks[dock] = {**location(members[0]["map"], pos), "site": site, "name": name}
                for frame in members:
                    frame["dock"] = dock
                if index == 0:
                    first += 1
                else:
                    second += 1
            frames[-1]["jump"] = 1
            period = tracks[template][-1][0]
            # TB is slower than the Great Lift during its cruise.
            speed = 6 if template in (4170, 4171, 47296, 47297) else 8
            fit = ride_fit([frames], period, speed)
            key = route_id + 10 * index
            routes[key] = {
                "kind": "lift",
                "site": site,
                "period": period,
                **({"fit": fit} if fit else {}),
                "stops": stops_of(frames, period),
                "frames": frames,
            }
            if guarded_factions and site in guarded_factions:
                routes[key]["guardedFaction"] = guarded_factions[site]
    for dock_id, station, trigger in ((1101, "Ironforge", 2175), (1102, "Stormwind", 2173)):
        ends = []
        for template in (176080, 176082):
            for frame in world_track(tracks[template], spawns[template][0]):
                if frame["depart"] > frame["arrive"] and (frame["pos"][1] < 1200) == (station == "Ironforge"):
                    ends.append(frame["pos"])
                    break
        pos = tuple(sum(p[axis] for p in ends) / len(ends) for axis in range(3))
        docks[dock_id] = {
            **location(369, pos),
            "site": "Deeprun Tram",
            "name": station,
            "pin": location(0, point(triggers[trigger])),
        }
    # 176081/176085 follow 176080; 176083/176084 follow 176082. One timetable per train.
    for template in (176080, 176082):
        frames = world_track(tracks[template], spawns[template][0])
        for frame in frames:
            if frame["depart"] > frame["arrive"]:
                frame["dock"] = 1101 if frame["pos"][1] < 1200 else 1102
                entrance = triggers[2166 if frame["dock"] == 1101 else 2171]
                if math.dist(frame["pos"][:2], point(entrance)[:2]) > 150:
                    raise ValueError(f"tram {template}: transformed track misses its station")
        routes[template] = {
            "kind": "tram",
            "site": "Deeprun Tram",
            "period": tracks[template][-1][0],
            "stops": stops_of(frames, tracks[template][-1][0]),
            "frames": frames,
        }
    for route in routes.values():
        route["frames"] = [
            [f["arrive"], f["depart"], f["map"], *f["pos"][:2], f.get("jump"), f["pos"][2]] for f in route["frames"]
        ]
    return docks, routes


def stops_of(frames, period):
    stops = []
    for frame in frames:
        if "dock" not in frame:
            continue
        stop = {"dock": frame["dock"], "arrive": frame["arrive"], "depart": frame["depart"]}
        # Join a dwell straddling phase zero, without joining the tracks of separate cars.
        previous = next((s for s in stops if s["dock"] == stop["dock"] and s["arrive"] == 0), None)
        if stop["depart"] == period and previous:
            previous["arrive"] = stop["arrive"]
        else:
            stops.append(stop)
    return sorted(stops, key=lambda s: (s["arrive"], s["dock"]))


def inflight(content):
    section = content.split("local global_classic = {", 1)[1].split("local global_tbc = {", 1)[0]
    durations, source = {}, None
    for line in section.splitlines():
        node = re.fullmatch(r"    \[(\d+)\] = \{", line)
        duration = re.fullmatch(r"      \[(\d+)\] = (\d+),", line)
        if node:
            source = int(node[1])
        elif duration and source is not None:
            key, seconds = (source, int(duration[1])), int(duration[2])
            # Shared neutral endpoints occasionally have faction-specific observations.
            durations[key] = min(seconds, durations.get(key, seconds))
    if not durations:
        raise ValueError("InFlight classic section has no duration pairs")
    return durations


def taxi_points(track):
    coords = [point(row, "Loc_")[:2] for row in track]
    keep = {0, len(track) - 1}
    pending = [(0, len(track) - 1)]
    while pending:
        start, end = pending.pop()
        ax, ay = coords[start]
        bx, by = coords[end]
        dx, dy = bx - ax, by - ay
        length = dx * dx + dy * dy
        farthest, error = None, TAXI_POINT_ERROR**2
        for index in range(start + 1, end):
            x, y = coords[index]
            t = max(0, min(1, ((x - ax) * dx + (y - ay) * dy) / length)) if length else 0
            distance = (x - ax - t * dx) ** 2 + (y - ay - t * dy) ** 2
            if distance > error:
                farthest, error = index, distance
        if farthest is not None:
            keep.add(farthest)
            pending.extend(((start, farthest), (farthest, end)))
    return [v for i in sorted(keep) for v in (int(track[i]["ContinentID"]), *[round(c, 1) for c in coords[i]])]


def taxis(node_rows, path_rows, geometry, durations):
    nodes, by_path = {}, defaultdict(list)
    for row in node_rows:
        node_id, flags = int(row["ID"]), int(row["Flags"])
        # Bits 1/2 advertise ordinary Alliance/Horde flight-map nodes. This drops transport endpoints,
        # quest/test/obsolete paths, battleground taxis and nodes with unmodelled visibility conditions.
        if (
            node_id in RESTRICTED_NODES
            or not flags & 3
            or int(row["ContinentID"]) not in MAPS
            or row["Name_lang"].startswith(("zzOLD", "Quest "))
            or int(row["ConditionID"])
            or int(row["VisibilityConditionID"])
        ):
            continue
        horde, alliance = int(row["MountCreatureID_0"]), int(row["MountCreatureID_1"])
        if not horde and not alliance:
            continue
        node = {**location(int(row["ContinentID"]), point(row)), "name": row["Name_lang"]}
        if not (horde and alliance):
            node["faction"] = "Horde" if horde else "Alliance"
        if node_id in CLASS_NODES:
            if int(row["CharacterBitNumber"]):
                raise ValueError(f"class flight node {node_id} has a discovery bit")
            node["class"] = CLASS_NODES[node_id]
        nodes[node_id] = node
    for row in geometry:
        by_path[int(row["PathID"])].append(row)
    paths, used, seen = [], set(), set()
    for row in sorted(path_rows, key=lambda r: int(r["ID"])):
        start, end = int(row["FromTaxiNode"]), int(row["ToTaxiNode"])
        track = sorted(by_path[int(row["ID"])], key=lambda r: int(r["NodeIndex"]))
        # Missing/zero endpoints, geometry-less path 472 and stopped passenger transports are not flights.
        if start not in nodes or end not in nodes or len(track) < 2 or any(int(r["Flags"]) & STOP for r in track):
            continue
        if (start, end) in seen:
            continue
        if len({r["ContinentID"] for r in track}) != 1:
            raise ValueError(f"flight {row['ID']}: cross-map geometry needs an explicit duration")
        seconds = durations.get((start, end))
        path = {"from": start, "to": end}
        if seconds is None:
            seconds = sum(math.dist(point(a, "Loc_"), point(b, "Loc_")) for a, b in pairwise(track)) / TAXI_SPEED
            path["estimated"] = True
        path["seconds"] = round(seconds, 1)
        path["points"] = taxi_points(track)
        paths.append(path)
        used.update((start, end))
        seen.add((start, end))
    return {key: nodes[key] for key in sorted(used)}, paths


def landmasses(assignments, maps):
    result = []
    # Client zone bounds include Rut'theran. Zephras already has a separate world map (2991).
    for ui_map, name in ((1438, "Teldrassil"), (2521, maps[2991]["MapName_lang"])):
        row = next(r for r in assignments if int(r["UiMapID"]) == ui_map)
        result.append(
            {
                "map": int(row["MapID"]),
                "name": name,
                "minX": float(row["Region_0"]),
                "maxX": float(row["Region_3"]),
                "minY": float(row["Region_1"]),
                "maxY": float(row["Region_4"]),
            }
        )
    # Sardor (Feathermoon) and Isle of Dread share Feralas's UiMap, so use conservative coastal boxes.
    # Boat dock 15 and flight node 41 are on Sardor; dock 16 is on the mainland. Theramore has a bridge.
    result.extend(
        [
            {"map": 1, "name": "Sardor Isle", "minX": -4900, "maxX": -3900, "minY": 2900, "maxY": 3900},
            {"map": 1, "name": "Isle of Dread", "minX": -6300, "maxX": -4900, "minY": 2900, "maxY": 4300},
        ]
    )
    return result


def zones(ui_maps, assignments, areas):
    """Return hover metadata, English names for world and continent zones, and unranged hover zone names."""
    by_id = {int(r["ID"]): r for r in areas}
    children = defaultdict(list)
    for area in areas:
        children[int(area["ParentAreaID"])].append(int(area["ID"]))
    continents = {
        int(r["ID"]) for r in ui_maps if int(r["ParentUiMapID"]) == UI_WORLD and int(r["Type"]) == UI_CONTINENT
    }
    boxes, own_areas = {}, defaultdict(set)
    for row in assignments:
        ui_map, area = int(row["UiMapID"]), int(row["AreaID"])
        if not area or int(row["WMOGroupID"]) or int(row["MapID"]) not in MAPS:
            continue
        own_areas[ui_map].add(area)
        game_map, *corners = int(row["MapID"]), *(float(row[f"Region_{i}"]) for i in (0, 1, 3, 4))
        box = boxes.get(ui_map, (game_map, *corners))
        boxes[ui_map] = (game_map, *map(min, box[1:3], corners[:2]), *map(max, box[3:], corners[2:]))

    def explored(ui_map):
        stack, levels = list(own_areas[ui_map]), []
        while stack:
            area = stack.pop()
            level = int(by_id[area]["ExplorationLevel"]) if area in by_id else 0
            if level > 0:
                levels.append(level)
            stack.extend(children.get(area, ()))
        return (min(levels), max(levels)) if levels else None

    # Include zones under the world map, such as Zephras Isle.
    name_parents = continents | {UI_WORLD}
    result, names, missing = {}, {}, []
    for row in sorted(ui_maps, key=lambda r: int(r["ID"])):
        ui_map = int(row["ID"])
        parent = int(row["ParentUiMapID"])
        if int(row["Type"]) != UI_ZONE or parent not in name_parents:
            continue
        names[ui_map] = row["Name_lang"]
        if parent not in continents or ui_map not in boxes:
            continue
        capital = [by_id[a] for a in own_areas[ui_map] if a in by_id and int(by_id[a]["Flags_0"]) & 0x100]
        sides = {2: "Alliance", 4: "Horde"}
        levels = PUBLISHED_LEVELS.get(ui_map) or (None if capital else explored(ui_map))
        if capital and int(capital[0]["FactionGroupMask"]) in sides:
            zone = CAPITAL_ZONES.get(ui_map)
            if zone is None:
                raise ValueError(f"capital with no zone: {row['Name_lang']}")
            fields = {"city": sides[int(capital[0]["FactionGroupMask"])], "zone": zone}
        elif levels:
            fields = {"low": levels[0], "high": levels[1]}
        else:
            missing.append(row["Name_lang"])
            continue
        game_map, x0, y0, x1, y1 = boxes[ui_map]
        fields.update(map=game_map, minX=round(x0), minY=round(y0), maxX=round(x1), maxY=round(y1))
        result[ui_map] = fields
    absent = set(PUBLISHED_LEVELS) - set(result)
    if absent:
        raise ValueError(f"published zones no longer on a continent map: {sorted(absent)}")
    # A capital's zone must be a zone on the same continent, not another capital.
    for ui_map, fields in result.items():
        zone = fields.get("zone")
        if zone is None:
            continue
        name = names[ui_map]
        if zone not in result:
            raise ValueError(f"{name}: capital zone {zone} is not a zone map")
        if "city" in result[zone]:
            raise ValueError(f"{name}: capital zone {zone} is another capital")
        if result[zone]["map"] != fields["map"]:
            raise ValueError(f"{name}: capital zone {zone} is on another continent")
    return result, names, missing


def portals(triggers, teleports):
    return [
        (
            key,
            {
                "name": name,
                "kind": kind,
                "from": location(int(triggers[key]["ContinentID"]), point(triggers[key])),
                "to": teleports[key],
                "seconds": 5,
            },
        )
        for key, (name, kind) in PORTAL_NAMES.items()
    ]


def hops(triggers, teleports):
    """Teleports that move a player within one walking place, such as Stormwind's Wizard's Sanctum basement and its
    tower room: a trigger on a walking continent whose landing is on the same map within HOP_REACH yards. They are
    no journey of their own, so they are not portals; gen_nav bakes each one as a one-way link between the floors
    it joins, which keeps ground reached only through it (the Sanctum's trainers) and lets a walk take it."""
    found = []
    for key, to in sorted(teleports.items()):
        row = triggers.get(key)
        if not row or key in PORTAL_NAMES or int(row["ContinentID"]) != to["map"] or to["map"] not in MAPS:
            continue
        x, y, z = point(row)
        if math.hypot(to["x"] - x, to["y"] - y) <= HOP_REACH:
            found.append((key, {"from": location(to["map"], (x, y, z)), "radius": float(row["Radius"]), "to": to}))
    return found


def zones_of(assignments, door):
    """The outdoor zone maps whose UiMapAssignment region holds a door, leaving out the world and continent maps
    (no area) and indoor (WMO) assignments. Zone regions are rectangles and overlap, so a door may sit in several."""
    found = set()
    for row in assignments:
        if int(row["MapID"]) != door["map"] or int(row["WMOGroupID"]) or not int(row["AreaID"]):
            continue
        min_x, min_y, max_x, max_y = (float(row[f"Region_{i}"]) for i in (0, 1, 3, 4))
        if min_x <= door["x"] <= max_x and min_y <= door["y"] <= max_y:
            found.add(int(row["UiMapID"]))
    return sorted(found)


def entrances(triggers, instance_triggers, maps, assignments, teleports):
    """Where a goal inside a dungeon or raid is reached from: [instance map] = its door on a walkable continent.

    The door's XY is the instance's corpse point in the client's Map table: where a ghost is sent to walk back in,
    outside the door on the walking map. A corpse-point door paired in INSTANCE_EXITS takes its height from that
    classic-db areatrigger_teleport landing, and raises ValueError when the trigger is missing from classic-db, its
    landing is not on the door's continent, or the client's AreaTrigger table places it on another map; an unpaired
    door has no height. An instance without a corpse point (Naxxramas) takes the AreaTrigger that classic-db's
    areatrigger_teleport sends into it from a continent, the lowest ID where there are several. A door that is on no
    outdoor zone map is left out rather than guessed."""
    result = {}
    for target, instance in sorted(maps.items()):
        corpse = int(instance["CorpseMapID"])
        x, y = float(instance["Corpse_0"]), float(instance["Corpse_1"])
        if (
            instance["InstanceType"] in ("1", "2")
            and corpse in MAPS
            and (x, y) != (0, 0)
            and not instance["MapName_lang"].startswith("<")
        ):
            door = {"name": instance["MapName_lang"], "map": corpse, "x": round(x, 2), "y": round(y, 2)}
            exit_id = INSTANCE_EXITS.get(target)
            if exit_id is not None:
                landing = teleports.get(exit_id)
                if landing is None:
                    raise ValueError(f"{instance['MapName_lang']}: missing classic-db exit trigger {exit_id}")
                if landing["map"] != corpse:
                    raise ValueError(
                        f"{instance['MapName_lang']}: exit trigger {exit_id} lands on map "
                        f"{landing['map']}, not {corpse}"
                    )
                row = triggers.get(exit_id)
                if row and int(row["ContinentID"]) != target:
                    raise ValueError(
                        f"{instance['MapName_lang']}: exit trigger {exit_id} is on map "
                        f"{row['ContinentID']}, not {target}"
                    )
                door["z"] = landing["z"]
            result[target] = door
    for trigger, target in sorted(instance_triggers.items()):
        row, instance = triggers.get(trigger), maps.get(target)
        if not row or not instance or instance["InstanceType"] not in ("1", "2") or target in result:
            continue
        continent = int(row["ContinentID"])
        if continent in MAPS:
            result[target] = {"name": instance["MapName_lang"], **location(continent, point(row))}
    doors = {}
    for target, door in sorted(result.items()):
        zones = zones_of(assignments, door)
        if zones:
            doors[target] = {**door, "zones": zones}
    return doors


def lua(value):
    if value is None:
        return "nil"
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, str):
        return json.dumps(value, ensure_ascii=False)
    if isinstance(value, float):
        return f"{value:.3f}".rstrip("0").rstrip(".")
    return str(value)


def render(value, depth=0):
    if not isinstance(value, (dict, list)):
        return lua(value)
    if isinstance(value, list) and value and len(value) % 3 == 0 and all(isinstance(v, (int, float)) for v in value):
        # Keep flattened geometry compact, wrapping only between complete map/x/y triples.
        lines, line = [], ""
        for offset in range(0, len(value), 3):
            triple = ", ".join(lua(v) for v in value[offset : offset + 3])
            if line and len(line) + len(triple) + (depth + 1) * 4 + 2 > 116:
                lines.append(line)
                line = ""
            line += (", " if line else "") + triple
        lines.append(line)
        return "{\n" + "\n".join("\t" * (depth + 1) + line + "," for line in lines) + "\n" + "\t" * depth + "}"
    items = (
        [((f"[{k}]" if isinstance(k, int) else k) + " = ", v) for k, v in value.items()]
        if isinstance(value, dict)
        else [("", v) for v in value]
    )
    flat = "{ " + ", ".join(k + render(v, depth + 1) for k, v in items) + " }"
    if "\n" not in flat and len(flat) + depth * 4 <= 100:
        return flat
    return (
        "{\n"
        + "\n".join("\t" * (depth + 1) + k + render(v, depth + 1) + "," for k, v in items)
        + "\n"
        + "\t" * depth
        + "}"
    )


def header(source):
    return [
        "-- Generated by tools/gen_transit.py — do not edit.",
        f"-- Source: {source}",
        f"-- DB2: https://wago.tools/db2 (CSV build {BUILD}).",
        f"-- DB: https://github.com/cmangos/classic-db/tree/{DB_REV}",
        "---@type string, SPFNamespace",
        "local _, ns = ...",
        "",
    ]


def assignment(name, value):
    return ["-- stylua: ignore", name + " = " + render(value), ""]


def add_lift_boarding(docks, routes):
    # The shaft centre belongs to the timetable. Terrain generation locates the static lip where a walk ends.
    lift_stops = {stop["dock"] for route in routes.values() if route["kind"] == "lift" for stop in route["stops"]}
    origins = {}
    for key in lift_stops:
        dock = docks[key]
        origin = (dock["map"], *(float(lua(dock[k])) for k in ("x", "y", "z")))
        origins.setdefault(origin, []).append(key)

    with (ROOT / "tools/lift_boarding.csv").open() as stream:
        for row in csv.DictReader(stream):
            map_id = int(row["map"])
            origin = (map_id, *(float(row[k]) for k in ("x", "y", "z")))
            matches = origins.pop(origin, [])
            if len(matches) != 1:
                raise ValueError(
                    f"Lift boarding row {origin} requires exactly one unused lift dock, found {len(matches)}"
                )
            docks[matches[0]]["walk"] = location(map_id, (float(row[k]) for k in ("lip_x", "lip_y", "lip_z")))


def transport_output(docks, routes):
    lines = header("TransportAnimation + classic-db gameobject spawns; milliseconds, world yards.")
    lines += [
        "-- TB pairs have 30000/30033 ms periods: each car is a separate route.",
        "-- UC 20650/51/53/54/56/57 are upperLdoor/lowerLdoor (display 462), not riding platforms.",
        "-- Tram offsets use (x, -y, z), without rotating by spawn facing, to join station ends.",
        "-- 176080 leads 176081/176085; 176082 leads 176083/176084. Each train uses its lead track.",
        "-- guardedFaction: curated landing guard witnesses in gen_transit.LIFT_GUARDS, not physical ownership.",
        "",
    ]
    for key, dock in sorted(docks.items()):
        lines += assignment(f"ns.Docks[{key}]", dock)
    for key, route in sorted(routes.items()):
        lines += assignment(f"ns.Routes[{key}]", route)
    return lines


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--refresh", action="store_true", help="redownload pinned sources")
    mode.add_argument("--offline", action="store_true", help="use cached sources only")
    args = parser.parse_args()
    tables = {
        name: db2(name, args.refresh, args.offline)
        for name in (
            "TransportAnimation",
            "TaxiNodes",
            "TaxiPath",
            "TaxiPathNode",
            "AreaTrigger",
            "Map",
            "UiMapAssignment",
            "SpellEffect",
            "SpellName",
            "SpellMisc",
            "SpellCastTimes",
            "SpellReagents",
            "SkillLineAbility",
            "ItemEffect",
            "ItemXItemEffect",
            "ItemSparse",
            "UiMap",
            "AreaTable",
            "FactionTemplate",
        )
    }
    spawns, teleports, positions, instance_triggers = classicdb(args.refresh, args.offline)
    guard_templates, guard_spawns = lift_guard_sources(CACHE / f"classicdb-{DB_REV[:8]}.sql.gz")
    guarded_factions = lift_guard_factions(
        guard_templates, guard_spawns, {int(row["ID"]): row for row in tables["FactionTemplate"]}
    )
    triggers = {int(r["ID"]): r for r in tables["AreaTrigger"]}
    docks, routes = transports(tables["TransportAnimation"], spawns, triggers, guarded_factions)
    durations = inflight(
        download(f"{INFLIGHT_URL}/Defaults.lua", f"InFlight-{INFLIGHT_REV}-Defaults.lua", args.refresh, args.offline)
    )
    license_text = download(f"{INFLIGHT_URL}/LICENSE", f"InFlight-{INFLIGHT_REV}-LICENSE", args.refresh, args.offline)
    nodes, paths = taxis(tables["TaxiNodes"], tables["TaxiPath"], tables["TaxiPathNode"], durations)
    islands = landmasses(tables["UiMapAssignment"], instance_maps := {int(r["ID"]): r for r in tables["Map"]})
    passages = portals(triggers, teleports)
    walks = hops(triggers, teleports)
    doors = entrances(
        triggers,
        instance_triggers | forever_doors(triggers),
        instance_maps,
        tables["UiMapAssignment"],
        teleports,
    )
    add_lift_boarding(docks, routes)
    transport_lines = transport_output(docks, routes)
    covered = sum(not p.get("estimated") for p in paths)
    taxi_lines = header("TaxiNodes/TaxiPath/TaxiPathNode; InFlight classic directed durations (seconds).")
    taxi_lines += (
        [
            f"-- InFlight: https://github.com/LudiusMaximus/InFlight/tree/{INFLIGHT_REV}",
            f"-- Measured durations: {covered}/{len(paths)} ({covered / len(paths):.1%}); "
            "remaining paths estimated at 32 yd/s.",
            "-- Speed: cmangos/mangos-classic src/game/MotionGenerators/PathMovementGenerator.cpp, TAXI_FLIGHT_SPEED.",
            "-- Only ordinary flight-map nodes and the druid flight masters (class); "
            "quest/test/transport/PvP paths excluded.",
            "-- Path points: flattened map/x/y triples, simplified within 20 yd in XY, rounded to 0.1 yd.",
            "-- InFlight duration data license:",
        ]
        + ["-- " + line if line else "--" for line in license_text.splitlines()]
        + [""]
    )
    taxi_lines += assignment("ns.TaxiNodes", nodes) + assignment("ns.TaxiPaths", paths)
    taxi_lines += [
        "-- Teldrassil/Zephras: UiMapAssignment 1438/2521. Feralas islands: conservative coastal bounds.",
        "-- Zephras (map 2991) has two ferry docks and no ordinary flight nodes in this build.",
    ]
    taxi_lines += assignment("ns.Landmasses", islands)
    portal_lines = header("AreaTrigger source positions + classic-db areatrigger_teleport destinations.")
    portal_lines += [
        "-- Loading-screen allowance: 5 s. Only these public transitions are included.",
        "-- Excludes GM/test 1103/1104 and dungeon/raid triggers (Blizzard's own map shows those entrances).",
        "-- Hops within one walking place (Stormwind's Wizard's Sanctum 702/704) are ns.Hops below, not portals.",
        "-- Also excludes the unused vault 107/109 (map 35), the Leap of Faith fall 943, and PvP barracks",
        "-- 2527-2534, which have no AreaTrigger in this build.",
        "-- Skyborne Dalaran -> Stormwind: manually mapped High Order Skyborne portal (ChrRaces 95); the return",
        "-- portal was removed.",
        "-- https://wow-travelcraft.com/guide.html (Alliance portal; Horde Skyborne has no Dalaran portal).",
        "",
        "-- stylua: ignore",
        "ns.Portals = {",
    ]
    for trigger, portal in passages:
        portal_lines += [
            f"\t-- Source: AreaTrigger {trigger} -> classic-db areatrigger_teleport {trigger}.",
            "\t" + render(portal, 1) + ",",
        ]
    portal_lines += ["\t-- Forever Skyborne portal thresholds; only High Order Skyborne may take it."]
    portal_lines += ["\t" + render(portal, 1) + "," for portal in SKYBORNE_PORTALS]
    portal_lines += ["}", ""]
    portal_lines += [
        "-- Instance entrances: a goal on a dungeon or raid map is planned to its door. [instance map] = the door",
        "-- on a walkable continent: the Map table's corpse point (where a ghost walks back in), its height from the",
        "-- paired classic-db areatrigger_teleport exit in INSTANCE_EXITS; an unpaired door has no height. Without a",
        "-- corpse point the door is the AreaTrigger classic-db sends into the instance. zones: the outdoor UiMaps",
        "-- whose region holds it.",
        "",
    ]
    portal_lines += assignment("ns.Entrances", doors)
    portal_lines += [
        f"-- Hops: same-map teleports landing within {HOP_REACH} yd on a walking continent (AreaTrigger source and",
        "-- radius, classic-db areatrigger_teleport landing). gen_nav bakes each as a one-way link between the floors",
        "-- it joins; the planner reads them only through the baked nav.",
        "",
        "-- stylua: ignore",
        "ns.Hops = {",
    ]
    for trigger, hop in walks:
        portal_lines += [f"\t-- Source: AreaTrigger {trigger} -> classic-db areatrigger_teleport {trigger}."]
        portal_lines += ["\t" + render(hop, 1) + ","]
    portal_lines += ["}", ""]
    zone_rows, zone_names, unranged = zones(tables["UiMap"], tables["UiMapAssignment"], tables["AreaTable"])
    zone_lines = [
        "-- Generated by tools/gen_transit.py - do not edit.",
        f"-- Source: published level ranges ({ZONE_SOURCE}); otherwise AreaTable",
        "-- ExplorationLevel, capital flag and side, and UiMapAssignment regions",
        f"-- and English UiMap names (https://wago.tools/db2, build {BUILD}).",
        "-- low, high: a zone's level range; city: a capital's side; zone: the zone map a capital stands in. map,",
        "-- minX..maxY: the zone map's region in world yards. Regions overlap, so a box bounds where a zone can be",
        "-- and never decides which zone a point is in.",
        "-- Neither range nor side: " + (", ".join(unranged) or "none") + ".",
        "---@type string, SPFNamespace",
        "local _, ns = ...",
        "",
        "-- stylua: ignore",
        "ns.Zones = {",
    ]
    zone_lines.extend(f"\t[{ui_map}] = {render(fields, 1)}," for ui_map, fields in zone_rows.items())
    zone_lines += ["}", "", "-- English zone names for /way on localized clients.", "ns.ZoneNames = {"]
    zone_lines.extend(f"\t[{ui_map}] = {render(name, 1)}," for ui_map, name in zone_names.items())
    zone_lines += ["}", ""]
    personal, unsourced = personal_teleports(tables, positions, MAPS)
    teleport_lines = header("SpellEffect TELEPORT_UNITS + classic-db spell_target_position destinations.")
    teleport_lines += [
        "-- Class and item teleports. cast: ms; reagents: [item] = count; requiresEquip: item occupies a trinket slot.",
        "-- bind: lands where you bound, which the client only reports by name; to: a world point (yards).",
        "-- An item's failure spell is a separate landing and is never priced as the item's.",
        "-- An item with no sourced landing on a continent with walking maps is left out.",
        "-- No class destination on a continent with walking maps: " + (", ".join(unsourced) or "none") + ".",
        "",
        "-- stylua: ignore",
        "ns.Teleports = {",
    ]
    for name, entry in personal:
        teleport_lines += [f"\t-- {name}", "\t" + render(entry, 1) + ","]
    teleport_lines += ["}", ""]
    outputs = {}
    for name, lines in (
        ("Transports", transport_lines),
        ("Taxi", taxi_lines),
        ("Portals", portal_lines),
        ("Teleports", teleport_lines),
        ("Zones", zone_lines),
    ):
        outputs[ROOT / "Data" / f"{name}.lua"] = "\n".join(lines)
    publish(outputs)
    print(
        f"Transports: {len(routes)} routes, {len(docks)} docks; Taxi: {len(nodes)} nodes, {len(paths)} paths, "
        f"{covered / len(paths):.1%} measured; {len(islands)} landmasses; "
        f"Portals: {len(passages) + len(SKYBORNE_PORTALS)} directed entries, "
        f"{len(doors)} entrances; "
        f"Teleports: {len(personal)}; Zones: {len(zone_rows)}"
    )


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, urllib.error.URLError) as error:
        print(f"error: {error}", file=sys.stderr)
        sys.exit(1)
