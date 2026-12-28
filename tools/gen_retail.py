#!/usr/bin/env python3
"""Generate Retail waypoint transitions, PlayerConditions, flight regions and personal teleports."""

import argparse
import math
from collections import defaultdict
from ctypes import c_float
from decimal import Decimal
from pathlib import Path

from gen_transit import render

try:
    from tools.forever_tools.fsio import publish
    from tools.forever_tools.wago import db2_rows
except ModuleNotFoundError:
    from forever_tools.fsio import publish
    from forever_tools.wago import db2_rows

BUILD = "12.1.7.71586"
ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "Data" / "Retail"
COST = "Field_8_1_5_29281_005"
LEVEL_LIMIT = 123  # Storage limit for tuning bounds, independent of the expansion cap.
TABLES = (
    "WaypointEdge",
    "WaypointNode",
    "WaypointSafeLocs",
    "WaypointMapVolume",
    "AreaTable",
    "Map",
    "UiMap",
    "UiMapAssignment",
    "ChrRaces",
    "ContentTuning",
    "ConditionalContentTuning",
    "PlayerCondition",
    "ModifierTree",
)

# WaypointMapVolume -> UiMap. These crossings split even overlapping outdoor maps.
VOLUME_ZONES = {
    1: 2248,  # Isle of Dorn, surface side of the Coreway and burrow.
    2: 2255,  # Azj-Kahet, upper map only. The lower layer has its own area.
    3: 2215,  # Hallowfall, between the Gate and Arathi's End.
    4: 2214,  # Ringing Deeps, between the Coreway and the Gate.
}
# AreaMountFlags.AllowFlyingMounts. MountFlags is 15 in Shattrath and Stormwind,
# 13 in the Exodar, old Silvermoon, Timeless Isle, the Maw and Oribos.
FLYING = 0x2
CONTINENT, ZONE, ORPHAN = 2, 3, 6
# These assignments have no AreaID. Only the upper city and the Dream's outdoor world qualify.
AREA_OVERRIDES = {125: 4395, 2200: 14529}
# Reviewed VisibilityPlayerConditionIDs, including those inherited from a parent.
# Class masks, intact Teldrassil (level, quest and auras), and the Proscenium aura.
VISIBILITY = {42890, 35351, 68088, 119602}
# fmt: off
EXCLUDED_ZONES = {
    # https://warcraft.wiki.gg/wiki/Zidormi: these UiMaps do not distinguish the selected timeline.
    14, 2451,  # Arathi Highlands, including the returning player experience
    17,  # Blasted Lands
    18, 2070,  # Tirisfal Glades and Ruins of Lordaeron
    62,  # Darkshore
    70, 379,  # Theramore and Peak of Serenity
    81,  # Silithus
    2199,  # Time Rifts share alternate group 10 with ungated Thaldraszus.
    2369,  # Wings of the Siren still forbids flight in the storm (Blizzard news 24165119).
    86,  # Cleft of Shadow, WMO groups beneath Orgrimmar.
    94, 97,  # Sunstrider Isle and Ammen Vale inherit their no-flight starting islands.
    90,  # Undercity is below the Ruins of Lordaeron.
    203,  # Vashj'ir and its children are under water.
    2216,  # City of Threads lower floor, stacked under 2213.
    2256,  # Two lower Azj-Kahet layers, stacked under 2255.
}
# Safe locations inside overlapping boxes must not fall through to a neighbouring
# zone when their own phase is unavailable (notably Tirisfal into Western Plaguelands).
WAYPOINT_ZONES = {
    119: 18, 213: 18, 214: 18, 215: 18, 302: 18, 303: 18, 304: 18, 365: 18,
    154: 582,  # Lunarfall, not Talador or Shadowmoon Valley.
    210: 57, 211: 57, 367: 89,  # Rut'theran and Darnassus, https://warcraft.wiki.gg/wiki/Shores_of_Fate
}

# The two Coreway shafts change edges here. Only transfer at the identical waypoint.
SHAFT_ENDS = {401, 403}
# Indoor walks with outdoor connections at both ends of the journey. Use the two-way
# links in the Sanctum, not the earlier parallel one-way links. The other portals end
# in unconnected rooms, no-flight zones or have missing conditions.
LINKS = {
    84: (324, 326, 327, 328, 329, 333),  # Wizard's Sanctum, from the inner door (8).
}
# WaypointNode IDs, not distance from a city centre. A flyable city can contain several
# indoor floors. Without a waypoint passage to the outside these remain disconnected.
INDOOR = {
    78, 312, 371, 394, 530,  # Sanctum locations outside volume 8 (49, 217, 333 and 298).
    101, 115, 120, 122, 129, 132, 140, 144, 203, 212, 218, 309, 318, 391, 392, 525, 527, 538,  # Pathfinder's Den
    46, 57, 163,  # Ironforge's Hall of Mysteries and tram station
    79, 162,  # Stormwind tram station
    337, 339, 341, 342,  # Sanctum of Light
    137,  # Pools of Vision
    204, 207, 208, 453, 454,  # Caverns of Time
    29, 146, 53, 180,  # Dalaran faction enclaves
    336, 338, 340, 343, 504, 507, 511,  # Dalaran's class hall portals inside the enclaves
    502,  # Dalaran's Chamber of the Guardian, below the city
    298, 299,  # Geometric Cavern, Zereth Mortis
    24, 25, 103, 104,  # Temple of Earth
    54, 143,  # Vale shrines
    133, 134, 135, 136, 138, 173,  # Hall of Ancient Paths
    61, 62, 63, 169, 170, 196, 199,  # Sanctum of the Sages
    310, 311, 313, 319,  # Seat of the Aspects
    389, 390, 393, 396, 470, 471,  # Dornogal's Foundation Hall
    496, 497, 529,  # Silvermoon's Bazaar portal room
}
# fmt: on

# Destination UiMap -> reviewed WaypointEdges. Type 1 -> 2 also covers boats, NPC rides and jumps.
# The two Coreway shafts end on their original maps. Only 289 and 294 cross the seam.
PORTALS = {
    84: (4, 11, 12, 14, 15, 19, 23, 29, 34, 35, 39, 156, 158, 198, 219, 246, 250, 251, 252, 254, 265, 300, 353),
    85: (75, 77, 79, 85, 88, 91, 97, 101, 102, 104, 108, 137, 153, 160, 200, 211, 221, 241, 264, 299, 351),
    2339: (266, 267, 293, 309, 312),
    2393: (350, 354, 368, 369, 374, 401, 402),
    371: (5, 100),
    249: (6, 80),
    198: (7, 74, 258),
    241: (8, 78),
    203: (9, 81),
    245: (10, 82),
    207: (13, 76, 348),
    103: (18, 40),
    125: (20, 103),
    111: (21, 87),
    122: (22,),
    62: (33, 256),
    57: (157,),
    588: (26, 56, 57, 89, 110),
    87: (41,),
    630: (30, 93),
    1161: (32, 127, 145),
    100: (55,),
    17: (54,),
    539: (58, 59),
    577: (60,),
    627: (61, 62, 63, 231, 232, 337, 339, 355),
    110: (84, 96),
    18: (86, 105),
    534: (90, 92),
    1163: (95, 125, 129, 159),
    88: (98,),
    81: (99, 144),
    2070: (109, 238, 239, 240),
    1355: (126, 128, 130),
    74: (154, 155),
    117: (161, 210, 242),
    50: (162, 212, 243),
    1670: (165, 166, 193, 205, 208),
    1911: (196,),
    1961: (204, 206),
    1970: (207,),
    2112: (215, 216),
    24: (230, 233),
    2200: (234, 253),
    2239: (235, 255, 259, 260, 263),
    1: (245, 247, 248, 249),
    69: (262,),
    1543: (307,),
    2371: (308, 310, 314, 315),
    2346: (311,),
    107: (313,),
    942: (316,),
    2024: (317,),
    2255: (292, 318),
    1536: (319,),
    42: (335,),
    702: (336,),
    831: (341, 346),
    886: (342,),
    883: (343, 344),
    830: (345,),
    726: (349,),
    2352: (359,),
    2351: (360,),
    2413: (366, 373),
    2405: (367, 372, 378, 393, 395),
    95: (370,),
    23: (371,),
    2599: (392, 396),
    2600: (394, 397),
}
PASSAGES = {
    84: (24, 49, 119),
    499: (37, 50),
    87: (120,),
    1543: (197,),
    2023: (223, 227),
    2133: (224, 228, 229),
    2024: (226,),
    2214: (269, 277, 289, 291),
    2339: (270, 294),
    2215: (276, 280, 281),
    2255: (278, 279, 290),
    2413: (383,),
    2395: (384,),
    2509: (385, 387, 388),
    2512: (386, 389, 391),
}
TRANSITIONS = {
    edge: (kind, ui_map)
    for kind, groups in (("portal", PORTALS), ("passage", PASSAGES), ("connector", LINKS))
    for ui_map, edges in groups.items()
    for edge in edges
}

# Destination UiMap of the way back, for the edges flagged as two-way.
TWO_WAY = 2
RETURNS = {24: 84, 90: 588, 92: 588, 342: 831, 343: 831}

# The player picks the destination at Argus's Navigation Console. Any other doorway shared by several edges leads
# wherever the server decides.
CHOICES = {342, 343, 345}

# 83 starts inside Orgrimmar, 257 lands in Lordaeron, 338 in Netherlight Temple and 363 at its own start.
# 114 to 117 are the Horde side of the Dark Portal, but start from its Alliance-only node.
# 194 to 203 leave Oribos for a covenant zone with no transport named, and two of them name the wrong zone.
# The condition on 362 lets every class into the Demon Hunter hall.
# fmt: off
EXCLUSIONS = {
    # https://warcraft.wiki.gg/wiki/Patch_8.1.5_(undocumented_changes)
    "removed Stormshield portals to Darnassus and Ironforge": {25, 27, 28},
    # https://warcraft.wiki.gg/wiki/Chamber_of_the_Guardian (11.0.2, both directions).
    "expired Radiant Echoes portals": {271, 272, 273},
    # https://warcraft.wiki.gg/wiki/Portal_(city) and https://us.forums.blizzard.com/en/wow/t/spotlight-on-portals/118521
    # list inbound travel to Azsuna. Neither establishes the reverse or an Ironforge to Outland portal.
    "unconfirmed Crumbled Palace returns": {31, 94},
    "unconfirmed Hall of Mysteries portal": {36},
    "conflicting endpoints": {83, *range(114, 118), 257, 338, 363},
    "class hall without a class gate": {362},
    "unnamed Oribos link": {194, 195, 202, 203},
    "temporary node": {73},
    "other transport": {
        38, *range(42, 49), 51, 52, 53, 106, 107, 111, 112, 113, 118, 123, 135, 136,
        *range(138, 144), 192, 209, 213, 214, 220, 222, 282, 283, 284, 295, 296,
        *range(302, 307), 321, 322, 364, 365,
    },
    "waypoint connector": {
        *range(64, 73), 121, 122, 124, *range(131, 135), *range(147, 153), 167, 217,
        218, 285, 286, 297, 298, 323, 325, 330, 331, 332, 334, 347, 352, 358, 361,
    },
}
# fmt: on

# Unused columns in PlayerCondition have either a zero or a signed sentinel.
NEGATIVE_DEFAULT = {
    "Gender",
    "NativeGender",
    "MinExpansionLevel",
    "MaxExpansionLevel",
    "ChrSpecializationIndex",
    "ChrSpecializationRole",
    "PowerType",
    "MaxExpansionTier",
    "MinExpansionTier",
}
GROUPS = {
    "PrevQuest": "quest",
    "CurrQuest": "onQuest",
    "CurrentCompletedQuest": "complete",
    "Spell": "spell",
    "AuraSpell": "aura",
    "Area": "area",
}
# Time events that have already happened. No client API reads them. 2124 is inferred to be Midnight's launch:
# with the expansion and the faction, it is all that gates the live Silvermoon portals in both capitals.
PASSED_EVENTS = {2124}
PREDICATES = {
    8: "aura",
    25: "race",
    26: "class",
    84: "onQuest",
    106: "expansion",
    110: "quest",
    111: "complete",
    241: "questLine",
    382: "accountQuest",
}


def combine(op, terms):
    if not terms:
        return ["true"]
    return terms[0] if len(terms) == 1 else [op, *terms]


def group(fields, prefix, predicate):
    logic = fields.pop(prefix + "Logic", 0)
    ids = [fields.pop(f"{prefix}ID_{i}", 0) for i in range(4)]
    if not any(ids):
        return None
    # Four inversion bits above three two-bit links. Links fold left, including empty slots.
    if not ids[0] or logic & ~0xF003F:
        return ["unknown", prefix, logic]
    result = None
    for i, asset in enumerate(ids):
        term = [predicate, asset] if asset else ["true"]
        if asset and predicate == "area":
            term = ["unknown", "AreaID", asset]
        if logic & (1 << (16 + i)):
            term = ["not", term]
        if not i:
            result = term
            continue
        op = (logic >> (2 * (i - 1))) & 3
        if op == 3:
            return ["unknown", prefix, logic]
        if op:
            result = ["and" if op == 1 else "or", result, term]
    return result


class MissingCondition(Exception):
    pass


class Compiler:
    def __init__(self, tables):
        self.conditions = tables["PlayerCondition"]
        self.modifiers = tables["ModifierTree"]
        self.children = defaultdict(list)
        for key, row in self.modifiers.items():
            if int(row["Parent"]):
                self.children[int(row["Parent"])].append(key)
        self.tuning = tables["ContentTuning"]
        self.redirects = defaultdict(set)
        for row in tables["ConditionalContentTuning"].values():
            self.redirects[int(row["ParentContentTuningID"])].add(int(row["RedirectContentTuningID"]))
        self.records = {}
        self.active_trees = set()
        self.active_conditions = set()

    def level(self, key, above, redirects=False):
        # PlayerCondition can redirect through private character flags. Resolve only unanimous answers.
        choices = {key}
        if redirects:
            choices.update(self.redirects[key])
        bounds = set()
        for choice in choices:
            row = self.tuning.get(choice)
            if not row or int(row["MinLevelScalingOffset"]):
                return ["unknown", "ContentTuning", key]
            low, high = int(row["MinLevelSquish"]), int(row["MaxLevelSquish"])
            offset = int(row["MaxLevelScalingOffset"])
            if above or (offset == 2 and high == 0):
                high = 0
            elif offset:
                return ["unknown", "ContentTuning", key]
            else:
                high = min(LEVEL_LIMIT, max(1, high))
            bounds.add((min(LEVEL_LIMIT, max(1, low)), high))
        ranges = [["level", lo, hi] for lo, hi in sorted(bounds)]
        return combine("consensus", ranges)

    def tree(self, key):
        if key in self.active_trees or key not in self.modifiers:
            return ["unknown", "ModifierTree", key]
        self.active_trees.add(key)
        try:
            row = self.modifiers[key]
            op = int(row["Operator"])
            if op in (4, 8) and self.children[key]:
                terms = [self.tree(child) for child in sorted(self.children[key])]
                count = max(1, int(row["Amount"]))
                if op == 8 and count > 1:
                    return ["atLeast", count, *terms]
                return combine("and" if op == 4 else "or", terms)
            if op not in (2, 3) or self.children[key]:
                return ["unknown", "ModifierTree", key]
            term = self.predicate(*(int(row[k]) for k in ("Type", "Asset", "SecondaryAsset", "TertiaryAsset")))
            return ["not", term] if op == 3 else term
        finally:
            self.active_trees.remove(key)

    def predicate(self, kind, asset, secondary, tertiary):
        if kind == 369 and secondary and not tertiary:
            return ["and", self.predicate(271, asset, 0, 0), ["not", ["quest", secondary]]]
        if secondary or tertiary:
            return ["unknown", kind, asset, secondary, tertiary]
        if kind == 2:
            self.compile(asset)
            return ["pc", asset]
        if kind == 73:
            return self.tree(asset)
        if kind == 289 and asset in PASSED_EVENTS:
            return ["true"]
        if kind == 116 and asset in (0, 1):
            return ["faction", ("Horde", "Alliance")[asset]]
        if kind in (268, 272):
            return self.level(asset, kind == 272)
        if kind == 271:
            return ["or", ["quest", asset], ["and", ["onQuest", asset], ["not", ["failed", asset]]]]
        if kind in PREDICATES:
            return [PREDICATES[kind], asset]
        return ["unknown", kind, asset]

    def compile(self, key):
        if key in self.records or key == 0:
            return
        if key not in self.conditions:
            raise MissingCondition(key)
        if key in self.active_conditions:
            self.records[key] = ["unknown", "cycle", key]
            return
        self.active_conditions.add(key)
        try:
            value = self.condition(self.conditions[key])
            self.records.setdefault(key, value)
        finally:
            self.active_conditions.remove(key)

    def condition(self, row):
        fields = {
            k: int(v)
            for k, v in row.items()
            if k not in ("ID", "Failure_description_lang") and int(v) != (-1 if k in NEGATIVE_DEFAULT else 0)
        }
        flags = fields.pop("Flags", 0)
        if flags & ~(1 | 8 | 32 | 128 | 512):
            return ["unknown", "Flags", flags]
        tree = fields.pop("ModifierTreeID", 0)
        terms = []
        words = [fields.pop(f"RaceMasks_{i}", 0) & 0xFFFFFFFF for i in range(2)]
        if any(words):
            terms.append(["raceMask", *words])
        if "ClassMask" in fields:
            terms.append(["classMask", fields.pop("ClassMask")])
        if "MinExpansionLevel" in fields:
            terms.append(["expansion", fields.pop("MinExpansionLevel")])
        if "ContentTuningID" in fields:
            level = self.level(fields.pop("ContentTuningID"), flags & 32, redirects=True)
            terms.append(["not", level] if flags & 128 else level)
        for prefix, predicate in GROUPS.items():
            term = group(fields, prefix, predicate)
            if term:
                terms.append(term)
        if tree:
            expr = self.tree(tree)
            terms.append(["not", expr] if flags & 512 else expr)
        # 118328 has an orphan currency count. Only a nonzero currency ID starts that test.
        if not any(k.startswith("CurrencyID_") for k in fields):
            for i in range(4):
                fields.pop(f"CurrencyCount_{i}", None)
        terms.extend(["unknown", k, v] for k, v in sorted(fields.items()))
        result = combine("and", terms)
        return ["not", result] if flags & 8 else result


def flight_regions(tables):
    """Flatten the UiMap hierarchy once, retaining a footprint for each possible best map."""
    maps, areas, ui = tables["Map"], tables["AreaTable"], tables["UiMap"]
    assignments = defaultdict(list)
    for row in sorted(tables["UiMapAssignment"].values(), key=lambda r: (int(r["OrderIndex"]), int(r["ID"]))):
        assignments[int(row["UiMapID"])].append(row)

    def matches(world, other):
        # Phased areas (e.g. Uldum) can name a child of the world in the assignment.
        return other in maps and world in (int(maps[other]["ParentMapID"]), int(maps[other]["CosmeticParentMapID"]))

    axes = {"minX": 0, "minY": 1, "maxX": 3, "maxY": 4}
    regions = {}
    volumes = {zone: volume for volume, zone in VOLUME_ZONES.items()}
    for zone, info in sorted(ui.items()):
        kind = int(info["Type"])
        # Both versions of Dalaran classify the outdoor city as a dungeon floor.
        if int(info["System"]) or (kind not in (ZONE, ORPHAN) and zone not in (125, 627)):
            continue
        chain = []
        parent = zone
        while parent in ui:
            if parent in chain:
                raise ValueError(f"Cycle in UiMap parents for {zone}")
            chain.append(parent)
            parent = int(ui[parent]["ParentUiMapID"])
        if len(chain) < 2 or EXCLUDED_ZONES.intersection(chain) or not assignments[zone]:
            continue
        gates = {int(ui[i]["VisibilityPlayerConditionID"]) for i in chain} - {0}
        if len(gates) > 1 or not gates <= VISIBILITY:
            continue
        bounds = assignments[zone][0]
        world = int(bounds["MapID"])
        if world not in maps or int(maps[world]["InstanceType"]):
            continue
        area = int(bounds["AreaID"]) or AREA_OVERRIDES.get(zone)
        terrain = areas.get(area)
        if not terrain or not int(terrain["MountFlags"]) & FLYING:
            continue
        owner = int(terrain["ContinentID"])
        if owner not in maps or not (world == owner or matches(world, owner) or matches(owner, world)):
            continue
        # Use the outermost matching continent.
        # No primary assignment on this world means a separate zone, e.g. Zaralek Cavern.
        region = zone
        for ancestor in chain[1:]:
            if ancestor == 1550:  # Shadowlands covenant islands share 2222, with no flight between them.
                break
            if not assignments[ancestor] or int(assignments[ancestor][0]["MapID"]) != world:
                continue
            if ancestor in volumes:
                region = volumes[ancestor]
                break
            if int(ui[ancestor]["Type"]) in (CONTINENT, ZONE):
                region = ancestor
        if kind == ORPHAN and region == zone:
            continue  # Scenario and class hall maps without an outdoor parent on this world.
        box = {key: float(bounds[f"Region_{index}"]) for key, index in axes.items()}
        if zone in volumes:
            region = volumes[zone]
            volume = tables["WaypointMapVolume"][region]
            if int(volume["Field_11_1_0_58221_001"]) != area or int(volume["Field_11_1_0_58221_002"]) != world:
                raise ValueError(f"Flight volume {region} no longer matches zone {zone}")
            for key, index in axes.items():
                box[key] = (max if index < 2 else min)(box[key], float(volume[f"Bounds_{index}"]))
        if zone in (2255, 2213):
            lower = 2256 if zone == 2255 else 2216
            box["above"] = max(float(row["Region_5"]) for row in assignments[lower])
        if gates:
            box["visibility"] = gates.pop()
        regions[zone] = {"region": region, "map": world, **box}
    return regions


def world_point(location):
    # Restore the DB2 floats. Decimal keeps the Lua renderer from rounding exact
    # doorway coordinates to three places, which would break a live XYZ match.
    return {
        "map": int(location["MapID"]),
        **{axis: Decimal.from_float(c_float(float(location[f"Pos_{i}"])).value) for i, axis in enumerate("xyz")},
    }


def point(node, location, regions, links):
    place = {**world_point(location), "condition": int(node["PlayerConditionID"])}
    waypoint = int(node["ID"])
    volume = int(node["WaypointMapVolumeID"])
    if int(node["SafeLocID"]) in links:
        # A return portal can have a different node at the very same safe location
        # (Bel'ameth uses nodes 371 and 372). Transfer only at that exact landing.
        place["waypoint"] = links[int(node["SafeLocID"])]
    if waypoint in SHAFT_ENDS:
        place["waypoint"] = waypoint
    if waypoint in SHAFT_ENDS or waypoint in INDOOR or volume == 8:
        return place
    zone = VOLUME_ZONES.get(volume, WAYPOINT_ZONES.get(waypoint))
    boxes = regions.values() if zone is None else [regions.get(zone)]
    matches = {
        (box["region"], box.get("visibility"))
        for box in boxes
        if box
        and box["map"] == place["map"]
        and box["minX"] <= place["x"] <= box["maxX"]
        and box["minY"] <= place["y"] <= box["maxY"]
        and ("above" not in box or place["z"] > box["above"])
    }
    if len(matches) == 1:
        region, visibility = matches.pop()
        place.update(waypoint=waypoint, region=region)
        if volume in VOLUME_ZONES:
            place["volume"] = volume
        if visibility:
            place["visibility"] = visibility
    return place


def generate(tables, regions):
    nodes = tables["WaypointNode"]
    links = {
        int(node["SafeLocID"]): int(node["ID"])
        for edge, row in tables["WaypointEdge"].items()
        if edge in TRANSITIONS and TRANSITIONS[edge][0] == "connector"
        for key in ("Start", "End")
        if (node := nodes.get(int(row[key])))
    }
    compiler = Compiler(tables)
    for box in regions.values():
        if "visibility" in box:
            compiler.compile(box["visibility"])
    locations = tables["WaypointSafeLocs"]
    portals, report, seen = [], defaultdict(list), []
    for key, edge in sorted(tables["WaypointEdge"].items()):
        start, end = (nodes.get(int(edge[k])) for k in ("Start", "End"))
        if start and not int(start["SafeLocID"]):
            gate = tables["PlayerCondition"].get(int(start["PlayerConditionID"]), {})
            spells = [int(gate.get(f"SpellID_{i}", 0)) for i in range(4)]
            if any(spells):
                report["spell-created"].append((key, int(start["ID"]), *filter(None, spells)))
                continue
        source, target = (locations.get(int(n["SafeLocID"])) if n else None for n in (start, end))
        if not source or not target:
            report["missing position"].append(key)
            continue
        if int(edge[COST]) < 0:
            report["negative cost"].append(key)
            continue
        if key not in TRANSITIONS:
            reason = next((name for name, keys in EXCLUSIONS.items() if key in keys), "unclassified")
            report[reason].append(key)
            continue
        before = set(compiler.records)
        try:
            for row in (edge, start, end):
                compiler.compile(int(row["PlayerConditionID"]))
        except MissingCondition as exc:
            for unused in compiler.records.keys() - before:
                del compiler.records[unused]
            report["missing condition"].append((key, exc.args[0]))
            continue
        kind, ui_map = TRANSITIONS[key]
        here, there = point(start, source, regions, links), point(end, target, regions, links)
        gate = int(edge["PlayerConditionID"])
        # All three conditions must hold, so their order does not matter, only what they ask.
        rules = {str(compiler.records.get(c)) for c in (gate, here["condition"], there["condition"])}
        doorway = [[p[axis] for axis in ("map", "x", "y", "z")] for p in (here, there)], rules
        if doorway in seen:
            for unused in compiler.records.keys() - before:
                del compiler.records[unused]
            report["duplicate"].append(key)
            continue
        seen.append(doorway)
        # Room connectors are on foot. Price the distance between the two safe
        # locations at the client's base run speed (PaperDollFrame, 7 yards/s).
        seconds = 5
        if kind == "connector":
            seconds = math.dist([here[k] for k in "xyz"], [there[k] for k in "xyz"]) / 7
        ways = [(ui_map, here, there)]
        if int(edge["Flags"]) & TWO_WAY:
            ways.append((ui_map if kind == "connector" else RETURNS[key], there, here))
            report["way back"].append(key)
        for destination, origin, landing in ways:
            portals.append(
                {
                    "edge": key,
                    "kind": "passage" if kind == "connector" else kind,
                    "uiMapID": destination,
                    "name": tables["UiMap"][destination]["Name_lang"],
                    "from": origin,
                    "to": landing,
                    "seconds": seconds,
                    "condition": gate,
                    **({"choice": True} if key in CHOICES or kind == "connector" else {}),
                }
            )
        report[kind].append(key)
    races = {
        k: int(r["PlayableRaceBit"])
        for k, r in sorted(tables["ChrRaces"].items())
        if 0 <= int(r["PlayableRaceBit"]) < 64
    }
    return portals, dict(sorted(compiler.records.items())), races, report


# WaypointEdge -> (personal spell, outdoor UiMap). These spell-created edges
# share a condition with the corresponding group portal. Only the personal
# Teleport flyouts (1 and 8) prove which spell to take.
MAGE = {
    177: (49358, 51),  # Stonard
    178: (33690, 111),  # Shattrath, Alliance
    179: (35715, 111),  # Shattrath, Horde
    180: (53140, 125),  # Dalaran, Northrend
    189: (224869, 627),  # Dalaran, Broken Isles
}
# https://warcraft.wiki.gg/wiki/Teleport:_Darnassus and Teleport:_Undercity
# vary with phase, as do Theramore, the Vale shrines and the garrisons.
# Ancient Dalaran drops the caster in midair. Exodar, both Silvermoons,
# Oribos, Tol Barad and the Hall of the Guardian have no flight region.
# Stormwind (246 differs from 394), Ironforge, Orgrimmar, Thunder Bluff,
# Stormshield, Warspear, Boralus, Dazar'alor, Valdrakken and Dornogal land
# in rooms or towers without a proved exit at that XYZ. The Dalaran
# Hearthstone has no edge proving it shares the mage's safe location.

# Spell.Description names the JournalInstance at whose entrance each Path lands.
# Coordinates are the Location on the linked instance page, on the given UiMap.
# Spell -> (instance MapID, outdoor UiMap, horizontal %, vertical %).
# Neither a map centre nor a corpse point establishes a dungeon entrance.
DUNGEONS = {
    159895: (1175, 525, 49.6, 24.6),  # https://warcraft.wiki.gg/wiki/Bloodmaul_Slag_Mines
    410078: (1458, 650, 49.4, 68.2),  # https://warcraft.wiki.gg/wiki/Neltharion%27s_Lair
    393273: (2526, 2025, 58.28, 42.34),  # https://warcraft.wiki.gg/wiki/Algeth%27ar_Academy_(instance)
    393279: (2515, 2024, 38.89, 64.76),  # https://warcraft.wiki.gg/wiki/Azure_Vault
    424197: (2579, 2025, 61.2, 84.4),  # https://warcraft.wiki.gg/wiki/Dawn_of_the_Infinite
    445424: (670, 241, 19, 54),  # https://warcraft.wiki.gg/wiki/Grim_Batol_(instance)
    445440: (2661, 2248, 80.7, 43.7),  # https://warcraft.wiki.gg/wiki/Cinderbrew_Meadery
    445441: (2651, 2214, 55.5, 21.6),  # https://warcraft.wiki.gg/wiki/Darkflame_Cleft
    445269: (2652, 2214, 42.7, 8.6),  # https://warcraft.wiki.gg/wiki/Stonevault
    445443: (2648, 2339, 33, 35),  # https://warcraft.wiki.gg/wiki/Rookery
    445444: (2649, 2215, 42, 50),  # https://warcraft.wiki.gg/wiki/Priory_of_the_Sacred_Flame
    1237215: (2830, 2371, 65, 69),  # https://warcraft.wiki.gg/wiki/Eco-Dome_Al%27dani
}
# No timeline proof for Scarlet Monastery/Halls, Vortex Pinnacle, Shado-Pan
# Monastery or Mogu'shan Palace. No floor for Ara-Kara or City of Threads.


def mage_landing(tables, compiler, edge_id, spell):
    edge = tables["WaypointEdge"][edge_id]
    start, end = (tables["WaypointNode"][int(edge[k])] for k in ("Start", "End"))
    gate = int(edge["PlayerConditionID"])
    row = tables["PlayerCondition"][gate]
    if (
        int(start["SafeLocID"])
        or any(int(node["PlayerConditionID"]) != gate for node in (start, end))
        or compiler.condition(row) != ["or", ["spell", spell], ["spell", int(row["SpellID_1"])]]
    ):
        raise ValueError(f"Review personal spell {spell} on waypoint edge {edge_id}")
    return tables["WaypointSafeLocs"][int(end["SafeLocID"])]


def entrance(assignment, region, u, v, name, description):
    if description != f"Teleport to the entrance to {name}.":
        raise ValueError(f"Review teleport to {name}")

    # UiMap X runs east (decreasing world Y), Y south (decreasing world X).
    def world(axis, percent):
        low, high = (float(assignment[f"Region_{axis + i}"]) for i in (0, 3))
        return high - (high - low) * percent / 100

    x, y = world(0, v), world(1, u)
    if (
        any(float(assignment[f"UiMin_{i}"]) != 0 or float(assignment[f"UiMax_{i}"]) != 1 for i in (0, 1))
        or int(assignment["MapID"]) != region["map"]
        or "above" in region
        or not (region["minX"] <= x <= region["maxX"] and region["minY"] <= y <= region["maxY"])
    ):
        raise ValueError(f"Unproved dungeon entrance at {u}, {v}")
    return dict(map=region["map"], x=x, y=y)


# IsToyUsable is not known to check these toys' own limits. Any other hearthstone shares the destination.
RESTRICTED = {
    180290,  # Night Fae Hearthstone
    182773,  # Necrolord Hearthstone
    183716,  # Venthyr Sinstone
    184353,  # Kyrian Hearthstone
    190237,  # Broker Translocation Matrix, reputation
    210455,  # Draenic Hologem, race
}


def teleports(tables, regions, read):
    # Load the large spell tables one at a time. A shared charge category alone
    # does not prove a return to the bind point (ImplicitTarget DEST_HOME).
    shared = {int(r["SpellID"]) for r in read("SpellCategories") if int(r["ChargeCategory"]) == 2309}
    toys = {int(r["ItemID"]) for r in read("Toy")} - RESTRICTED
    effects = {
        int(r["ID"]): int(r["SpellID"])
        for r in read("ItemEffect")
        if int(r["SpellID"]) in shared and int(r["TriggerType"]) == 0 and not int(r["PlayerConditionID"])
    }
    toys.add(6948)
    items = {
        int(r["ItemID"]): effects[int(r["ItemEffectID"])]
        for r in read("ItemXItemEffect")
        if int(r["ItemID"]) in toys and int(r["ItemEffectID"]) in effects
    }
    mage = {spell for spell, _ in MAGE.values()}
    spells = set(items.values()) | {556, 1286909} | mage | DUNGEONS.keys()
    targets = {
        int(r["SpellID"]): (int(r["Effect"]), int(r["ImplicitTarget_1"]), int(r["EffectTriggerSpell"]))
        for r in read("SpellEffect")
        if int(r["SpellID"]) in spells
        and int(r["DifficultyID"]) == 0
        and int(r["EffectIndex"]) == 0
        and int(r["ImplicitTarget_0"]) == 1
    }
    times = {int(r["ID"]): int(r["Base"]) for r in read("SpellCastTimes")}
    casts = {
        int(r["SpellID"]): times[int(r["CastingTimeIndex"])]
        for r in read("SpellMisc")
        if int(r["SpellID"]) in spells and int(r["DifficultyID"]) == 0
    }
    names = {int(r["ID"]): r["Name_lang"] for r in read("SpellName") if int(r["ID"]) in spells}
    skills = {int(r["Spell"]): int(r["SkillLine"]) for r in read("SkillLineAbility") if int(r["Spell"]) in spells}
    flyouts = {int(r["ID"]): r for r in read("SpellFlyout")}
    paths = {96, 224, 227, 230, 232}
    personal = {
        int(r["SpellID"])
        for r in read("SpellFlyoutItem")
        if int(r["SpellFlyoutID"]) in flyouts
        and int(r["SpellFlyoutID"]) in ({1, 8} if int(r["SpellID"]) in mage else paths)
    }
    if not mage | DUNGEONS.keys() <= personal or items.get(6948) != 8690 or skills[556] != 924:
        raise ValueError("Review personal teleport sources")
    result = []
    for item, spell in [(None, 556), *sorted(items.items())]:
        target = targets[spell]
        # Mycomancer's Hearthspore triggers the home effect on a second spell.
        if spell == 1299014 and target == (64, 9, 1286909):
            target = targets[1286909]
        if target != (252, 9, 0):
            raise ValueError(f"Review bind target for {names[spell]}")
        result.append(dict(spell=spell, cast=casts[spell], bind=True, **({"item": item} if item else {})))
    compiler = Compiler(tables)
    for edge, (spell, zone) in MAGE.items():
        loc = mage_landing(tables, compiler, edge, spell)
        if skills[spell] != 904 or targets[spell] != (15, 17, 0) or int(loc["MapID"]) != regions[zone]["map"]:
            raise ValueError(f"Review {names[spell]} landing")
        result.append(dict(spell=spell, cast=casts[spell], to=dict(uiMapID=zone, **world_point(loc))))
    challenges = {int(r["MapID"]) for r in read("MapChallengeMode")}
    journal = {int(r["MapID"]): r["Name_lang"] for r in read("JournalInstance")}
    descriptions = {int(r["ID"]): r["Description_lang"] for r in read("Spell") if int(r["ID"]) in DUNGEONS}
    for spell, (instance, zone, u, v) in DUNGEONS.items():
        if skills[spell] != 183 or targets[spell] != (252, 17, 0) or instance not in challenges:
            raise ValueError(f"Review {names[spell]} entrance")
        (assignment,) = (
            r for r in tables["UiMapAssignment"].values() if int(r["UiMapID"]) == zone and int(r["OrderIndex"]) == 0
        )
        to = entrance(assignment, regions[zone], u, v, journal[instance], descriptions[spell])
        result.append(dict(spell=spell, cast=casts[spell], to=dict(uiMapID=zone, **to)))
    return result


def outputs(portals, records, races, regions, teleports):
    # Adding an indoor walk should not renumber the portal it leads to.
    links, transitions = [], []
    for p in portals:
        target = links if TRANSITIONS[p["edge"]][0] == "connector" else transitions
        target.append(p)
    header = (
        "-- Generated by tools/gen_retail.py - do not edit.\n"
        f"-- DB2: https://wago.tools/db2 (CSV build {BUILD}).\n"
        "---@type string, SPFNamespace\nlocal _, ns = ...\n\n"
    )
    return {
        OUTPUT / "Teleports.lua": header
        + "-- Personal spells and on-use hearthstones. Cast times in ms. Landing sources in gen_retail.py.\n"
        + "-- stylua: ignore\nns.Teleports = "
        + render(teleports)
        + "\n",
        OUTPUT / "FlightRegions.lua": header
        + "-- UiMapAssignment and WaypointMapVolume, checked against AreaTable and Map. Indexed by UiMap ID.\n"
        + "-- stylua: ignore\nns.RetailFlightRegions = "
        + render(regions)
        + "\n",
        OUTPUT / "Portals.lua": header
        + "-- WaypointEdge, WaypointNode, WaypointSafeLocs and UiMap. Loading allowance 5 s, not the DB2 weight.\n"
        + "-- stylua: ignore\nns.Portals = "
        + render(transitions)
        + "\n\n-- stylua: ignore\nns.RetailPassages = "
        + render(links)
        + "\n",
        OUTPUT / "Conditions.lua": header
        + "-- PlayerCondition, ModifierTree, ChrRaces, ContentTuning and ConditionalContentTuning.\n"
        + "-- stylua: ignore\nns.RetailRaceBits = "
        + render(races)
        + "\n\n-- stylua: ignore\nns.RetailConditions = "
        + render(records)
        + "\n",
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--refresh", action="store_true", help="redownload pinned sources")
    mode.add_argument("--offline", action="store_true", help="use cached sources only")
    parser.add_argument("--cache", type=Path, default=ROOT / "tools" / ".cache")
    args = parser.parse_args()

    def read(name):
        return db2_rows(
            name,
            BUILD,
            args.cache,
            user_agent="ShortestPathForever/1.0",
            required=("ID",),
            refresh=args.refresh,
            offline=args.offline,
            floats=("Pos_0", "Pos_1", "Pos_2") if name == "WaypointSafeLocs" else (),
        )

    tables = {name: {int(row["ID"]): row for row in read(name)} for name in TABLES}
    regions = flight_regions(tables)
    portals, records, races, report = generate(tables, regions)
    personal = teleports(tables, regions, read)
    publish(outputs(portals, records, races, regions, personal))
    print(f"Retail: {len(personal)} personal teleports, {sum('to' in t for t in personal)} fixed landings")
    for reason, entries in sorted(report.items()):
        print(f"{reason}: {len(entries)}")
        if reason == "spell-created":
            for edge, node, *spells in entries:
                print(f"  edge {edge}, node {node}, spells", *spells)
        elif reason not in ("portal", "passage"):
            print(" ", *entries)
    transitions = [p for p in portals if TRANSITIONS[p["edge"]][0] != "connector"]
    covered = sum("region" in p["from"] and "region" in p["to"] for p in transitions)
    print(f"Retail: {covered}/{len(transitions)} transitions with two flight regions, {len(records)} conditions")


if __name__ == "__main__":
    main()
