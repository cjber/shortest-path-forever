"""Tiny DB2 exports for the Retail waypoint join and condition compiler."""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from forever_tools.csvtable import parse_csv
from gen_retail import (
    COST,
    RETURNS,
    TRANSITIONS,
    Compiler,
    entrance,
    flight_regions,
    generate,
    mage_landing,
    outputs,
    point,
)

CSV = {
    "WaypointEdge": f"""ID,Start,End,Flags,PlayerConditionID,{COST}
57,85,86,0,3,30
56,85,86,0,2,30
54,86,85,0,0,0
55,85,87,0,0,30
58,85,86,0,99,30
59,85,88,0,0,30
60,85,86,0,4,30
168,89,86,0,5,1
417,85,86,0,0,-10000
500,85,86,0,0,1
83,85,86,0,0,1
73,85,86,0,0,1
38,85,86,0,0,1
66,85,86,0,0,1
24,85,86,2,1,1
110,85,86,0,3,1
""",
    "WaypointNode": """ID,SafeLocID,PlayerConditionID,Flags,WaypointMapVolumeID
85,9,1,68,8
86,10,0,0,0
87,11,0,0,0
88,10,99,0,0
89,0,5,8,0
""",
    "WaypointSafeLocs": """ID,MapID,Pos_0,Pos_1,Pos_2
9,0,-3.5,2,4
10,1116,1,9,-11
""",
    "UiMap": "ID,Name_lang\n84,Stormwind City\n588,Ashran\n17,Blasted Lands\n",
    "PlayerCondition": """ID,Flags,RaceMasks_0,RaceMasks_1,ModifierTreeID,SpellID_0,SpellID_1,SpellLogic
1,1,-2147483648,-1,0,0,0,0
2,513,0,0,20,0,0,0
3,1,0,0,0,42,43,65538
4,1,0,0,30,0,0,0
5,33,0,0,0,3561,10059,2
6,1,0,0,0,42,0,0
""",
    "ModifierTree": """ID,Parent,Operator,Amount,Type,Asset,SecondaryAsset,TertiaryAsset
20,0,8,1,0,0,0,0
21,20,2,1,8,424143,0,0
22,20,3,1,73,23,0,0
23,0,4,1,0,0,0,0
24,23,2,1,2,6,0,0
30,0,2,1,2,99,0,0
""",
    "ChrRaces": "ID,PlayableRaceBit\n34,11\n95,32\n",
    "ContentTuning": """ID,MinLevelSquish,MaxLevelSquish,MinLevelScalingOffset,MaxLevelScalingOffset
1,70,80,0,0
2,30,60,0,0
""",
    "ConditionalContentTuning": "ID,ParentContentTuningID,RedirectContentTuningID\n1,1,2\n",
}


def tables(reverse=False):
    result = {}
    for name, source in CSV.items():
        rows = parse_csv(source, name, required=("ID",))
        if reverse:
            rows.reverse()
        result[name] = {int(row["ID"]): row for row in rows}
    return result


class RetailTest(unittest.TestCase):
    def test_entrance_uses_the_outdoor_assignment_before_volume_clipping(self):
        assignment = dict(
            MapID=0, UiMin_0=0, UiMin_1=0, UiMax_0=1, UiMax_1=1, Region_0=-1000, Region_1=-300, Region_3=0, Region_4=100
        )
        region = dict(map=0, minX=-900, minY=-100, maxX=0, maxY=100)
        description = "Teleport to the entrance to The Rookery."
        self.assertEqual(entrance(assignment, region, 25, 75, "The Rookery", description), dict(map=0, x=-750, y=0))
        with self.assertRaises(ValueError):
            entrance(assignment, region, 75, 25, "The Rookery", description)
        with self.assertRaises(ValueError):
            entrance(assignment, dict(region, above=-1000), 25, 75, "The Rookery", description)
        with self.assertRaises(ValueError):
            entrance(assignment, region, 25, 75, "The Stonevault", description)

    def test_spell_edge_must_still_name_the_personal_spell(self):
        data = tables()
        data["WaypointNode"][86]["PlayerConditionID"] = "5"
        data["PlayerCondition"][5]["SpellID_0"] = "3562"
        with self.assertRaises(ValueError):
            mage_landing(data, Compiler(data), 168, 3561)

    def test_outdoor_parents(self):
        maps = {
            10: (2, 0, 0, 0),  # continent
            11: (3, 10, 0, 1),  # zone
            12: (3, 11, 0, 1),  # city
            13: (3, 10, 0, 2),  # no flight
            114: (3, 10, 1, 3),  # another world
            15: (3, 10, 2, 4),  # instance
            16: (3, 10, 0, 0),  # no area
        }
        data = {
            "Map": {i: {"InstanceType": i == 2, "ParentMapID": -1, "CosmeticParentMapID": -1} for i in range(3)},
            "AreaTable": {
                i: {"ContinentID": world, "MountFlags": 13 if i == 2 else 15} for i, world in enumerate((0, 0, 1, 2), 1)
            },
            "UiMap": {
                i: {"Type": kind, "ParentUiMapID": parent, "System": 0, "VisibilityPlayerConditionID": 0}
                for i, (kind, parent, _, _) in maps.items()
            },
            "UiMapAssignment": {
                i: dict(
                    ID=i,
                    OrderIndex=0,
                    UiMapID=i,
                    MapID=world,
                    AreaID=area,
                    Region_0=0,
                    Region_1=0,
                    Region_3=i,
                    Region_4=i,
                )
                for i, (_, _, world, area) in maps.items()
            },
        }
        regions = flight_regions(data)
        self.assertEqual({i: r["region"] for i, r in regions.items()}, {11: 10, 12: 10, 114: 114})
        self.assertEqual(regions[12]["maxX"], 12)
        data["UiMap"][11]["VisibilityPlayerConditionID"] = 42890
        self.assertEqual(flight_regions(data)[12]["visibility"], 42890)
        data["UiMap"][11]["VisibilityPlayerConditionID"] = 73083
        self.assertEqual(set(flight_regions(data)), {114})

    def test_waypoint_needs_one_region(self):
        node = tables()["WaypointNode"][86]
        loc = tables()["WaypointSafeLocs"][10]
        box = dict(region=1, map=1116, minX=0, minY=0, maxX=10, maxY=10)
        regions = {10: box, 11: box}
        self.assertEqual(point(node, loc, regions, {})["region"], 1)
        regions[11] = dict(box, visibility=68088)
        self.assertNotIn("waypoint", point(node, loc, regions, {}))
        regions[11] = box
        regions[12] = dict(box, region=2)
        self.assertNotIn("waypoint", point(node, loc, regions, {}))
        self.assertNotIn("waypoint", point(node, loc, {10: dict(box, above=-11)}, {}))
        node["WaypointMapVolumeID"] = 3
        self.assertNotIn("waypoint", point(node, loc, {2215: dict(box, maxY=8)}, {}))
        self.assertNotIn("waypoint", point(node, loc, {2215: dict(box, above=-11)}, {}))
        self.assertEqual(point(node, loc, {2215: dict(box, region=3)}, {})["region"], 3)
        node["WaypointMapVolumeID"] = 8
        self.assertNotIn("region", point(node, loc, regions, {10: 86}))

    def test_partition_and_direction(self):
        portals, records, races, report = generate(tables(), {})
        self.assertEqual([p["edge"] for p in portals], [24, 24, 54, 56, 57])
        there, back = portals[:2]
        self.assertEqual((there["from"], there["to"]), (back["to"], back["from"]))
        self.assertEqual(report["way back"], [24])
        self.assertEqual(report["duplicate"], [110])
        portals = portals[2:]
        self.assertEqual([p["condition"] for p in portals], [0, 2, 3])
        self.assertEqual(portals[0]["from"], portals[1]["to"])
        self.assertEqual(portals[1]["from"], portals[2]["from"])
        self.assertEqual(portals[1]["from"]["x"], -3.5)
        self.assertEqual(portals[1]["from"]["condition"], 1)
        self.assertEqual(portals[1]["to"]["map"], 1116)
        self.assertEqual(portals[1]["uiMapID"], 588)
        self.assertEqual(portals[1]["seconds"], 5)
        self.assertEqual(report["missing position"], [55])
        self.assertEqual(report["missing condition"], [(58, 99), (59, 99), (60, 99)])
        self.assertEqual(report["negative cost"], [417])
        self.assertEqual(report["unclassified"], [500])
        self.assertEqual(report["conflicting endpoints"], [83])
        self.assertEqual(report["temporary node"], [73])
        self.assertEqual(report["other transport"], [38])
        self.assertEqual(report["waypoint connector"], [66])
        self.assertEqual(report["spell-created"], [(168, 89, 3561, 10059)])
        self.assertEqual(sum(map(len, report.values())), 17)
        self.assertEqual(set(records), {1, 2, 3, 6})
        self.assertEqual(races, {34: 11, 95: 32})

    def test_named_destinations(self):
        # WaypointNode names each way back; AreaPOI names both burrows "Portal to".
        ashran, vindicaar = 588, 831
        self.assertEqual(RETURNS, {24: 84, 90: ashran, 92: ashran, 342: vindicaar, 343: vindicaar})
        self.assertFalse({25, 27, 28, 31, 36, 94, 271, 272, 273}.intersection(TRANSITIONS))
        self.assertEqual((TRANSITIONS[292], TRANSITIONS[293]), (("portal", 2255), ("portal", 2339)))

    def test_compilation_and_determinism(self):
        result = generate(tables(), {})
        records = result[1]
        self.assertEqual(records[1], ["raceMask", 2147483648, 4294967295])
        self.assertEqual(records[2], ["not", ["or", ["aura", 424143], ["not", ["pc", 6]]]])
        self.assertEqual(records[3], ["or", ["not", ["spell", 42]], ["spell", 43]])
        self.assertEqual(outputs(*result[:3], {}, []), outputs(*generate(tables(True), {})[:3], {}, []))

    def test_unresolved_predicates_and_redirects(self):
        compiler = Compiler(tables())
        self.assertEqual(compiler.condition({"Flags": "1025"})[0], "unknown")
        self.assertEqual(compiler.condition({"Flags": "1", "NewField": "12"})[0], "unknown")
        self.assertEqual(compiler.tree(99)[0], "unknown")
        self.assertEqual(compiler.predicate(289, 2124, 0, 0), ["true"])
        self.assertEqual(compiler.predicate(289, 2125, 0, 0), ["unknown", 289, 2125])
        self.assertEqual(compiler.predicate(272, 1, 0, 0), ["level", 70, 0])
        self.assertEqual(
            compiler.condition({"Flags": "33", "ContentTuningID": "1"}),
            ["consensus", ["level", 30, 0], ["level", 70, 0]],
        )


if __name__ == "__main__":
    unittest.main()
