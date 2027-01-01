"""Paid path records do not make a hidden taxi node a usable flight master."""

import io
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from gen_transit import LIFT_GUARDS, add_lift_boarding, entrances, hops, lift_guard_factions, location, taxis
from inflight_durations import inflight
from instance_doors import forever_doors


class InFlightTest(unittest.TestCase):
    def test_forever_times_apply_over_classic_per_faction(self):
        def table(name, factions):
            lines = [f"local {name} = {{"]
            for faction, pairs in factions.items():
                lines.append(f'  ["{faction}"] = {{')
                for (source, destination), seconds in pairs.items():
                    lines += [f"    [{source}] = {{", f"      [{destination}] = {seconds},", "    },"]
                lines.append("  },")
            return "\n".join([*lines, "}", ""])

        content = table("global_classic", {"Horde": {(1, 2): 100, (3, 4): 50}, "Alliance": {(1, 2): 90}}) + table(
            "global_forever", {"Alliance": {(1, 2): 120}, "Horde": {(5, 6): 30}}
        )
        for ending in ("\n", "\r\n"):
            with self.subTest(ending=ending):
                converted = content.replace("\n", ending)
                self.assertEqual(inflight(converted), {(1, 2): 100, (3, 4): 50, (5, 6): 30})


class LiftBoardingTest(unittest.TestCase):
    def test_each_row_matches_one_distinct_dock(self):
        header = "map,x,y,z,lip_x,lip_y,lip_z\n"
        row = "1,10,20,30,11,22,33\n"
        dock = location(1, (10, 20, 30))
        for keys, rows, expected in [
            ([1, 1], row, None),  # Two route stops can share one dock.
            ([1], row.replace("10,", "10.1,"), 0),
            ([1], row * 2, 0),
            ([1, 2], row, 2),
        ]:
            with (
                self.subTest(keys=keys, rows=rows),
                patch.object(Path, "open", return_value=io.StringIO(header + rows)),
            ):
                docks = {key: dock.copy() for key in keys}
                routes = {1: {"kind": "lift", "stops": [{"dock": key} for key in keys]}}
                if expected is None:
                    add_lift_boarding(docks, routes)
                    self.assertEqual(docks[1]["walk"], location(1, (11, 22, 33)))
                else:
                    with self.assertRaisesRegex(ValueError, f"found {expected}"):
                        add_lift_boarding(docks, routes)


class LiftGuardTest(unittest.TestCase):
    def setUp(self):
        self.templates = {npc: {"Name": name, "Faction": "104"} for npc, name, _, _ in LIFT_GUARDS.values()}
        self.spawns = {guid: {"id": str(npc), "map": str(map_id)} for npc, _, guid, map_id in LIFT_GUARDS.values()}
        self.factions = {104: {"FriendGroup": "4", "EnemyGroup": "2"}}

    def test_each_site_requires_its_exact_witness(self):
        self.assertEqual(set(lift_guard_factions(self.templates, self.spawns, self.factions).values()), {"Horde"})
        for _, _, guid, _ in LIFT_GUARDS.values():
            with self.subTest(guid=guid):
                changed = {key: dict(row) for key, row in self.spawns.items()}
                changed[guid]["id"] = "1"
                with self.assertRaisesRegex(ValueError, "landing guard witness"):
                    lift_guard_factions(self.templates, changed, self.factions)

    def test_side_comes_from_reaction_not_site_name(self):
        self.factions[104] = {"FriendGroup": "2", "EnemyGroup": "4"}
        self.assertEqual(set(lift_guard_factions(self.templates, self.spawns, self.factions).values()), {"Alliance"})
        self.factions[104] = {"FriendGroup": "0", "EnemyGroup": "0"}
        with self.assertRaisesRegex(ValueError, "unambiguous"):
            lift_guard_factions(self.templates, self.spawns, self.factions)


class HopTest(unittest.TestCase):
    def test_a_same_map_teleport_within_reach_is_a_hop(self):
        def trigger(map_id, x):
            return {"ContinentID": str(map_id), "Pos_0": str(x), "Pos_1": "0", "Pos_2": "33.5", "Radius": "7"}

        triggers = {702: trigger(0, 0), 704: trigger(0, 0), 1103: trigger(0, 0), 2: trigger(0, 0), 542: trigger(1, 0)}
        teleports = {
            702: location(0, (20.0, 0.0, 148.6)),  # the Sanctum: one walking place
            704: location(0, (30.5, 0.0, 29.6)),  # beyond one baked link
            1103: location(0, (9000.0, 0.0, 260.0)),  # across the continent: a journey, not a hop
            2: location(36, (0.0, 0.0, 0.0)),  # into an instance
            542: location(1, (10.0, 0.0, 0.0)),  # a named public portal stays a portal
        }
        self.assertEqual(
            hops(triggers, teleports),
            [(702, {"from": location(0, (0.0, 0.0, 33.5)), "radius": 7.0, "to": teleports[702]})],
        )


class TaxiVisibilityTest(unittest.TestCase):
    def test_paid_paths_require_flight_map_flags(self):
        nodes = [
            {
                "ID": node,
                "Flags": 1,
                "ContinentID": 0,
                "Name_lang": name,
                "ConditionID": 0,
                "VisibilityConditionID": 0,
                "MountCreatureID_0": 0,
                "MountCreatureID_1": 541,
                "Pos_0": x,
                "Pos_1": 0,
                "Pos_2": 0,
            }
            for node, name, x in [(3275, "Powderfuse Port", 0), (3276, "Farholde Keep", 100)]
        ]
        paths = [{"ID": 11582, "FromTaxiNode": 3275, "ToTaxiNode": 3276, "Cost": 330}]
        geometry = [
            {
                "PathID": 11582,
                "NodeIndex": i,
                "Flags": 0,
                "ContinentID": 0,
                "Loc_0": x,
                "Loc_1": 0,
                "Loc_2": 0,
            }
            for i, x in enumerate([0, 100])
        ]
        for flags in [0, 4, 1024, 1, 2, 3, 1025]:
            with self.subTest(flags=flags):
                nodes[0]["Flags"] = flags
                generated, connections = taxis(nodes, paths, geometry, {})
                if flags & 3:
                    self.assertEqual(set(generated), {3275, 3276})
                    self.assertEqual([(p["from"], p["to"]) for p in connections], [(3275, 3276)])
                else:
                    self.assertEqual(generated, {})
                    self.assertEqual(connections, [])


class ForeverDoorTest(unittest.TestCase):
    def setUp(self):
        self.triggers = {
            10556: {"ID": "10556", "ContinentID": "3001", "Pos_0": "-5800", "Pos_1": "-1280", "Pos_2": "-7"},
            10557: {"ID": "10557", "ContinentID": "1", "Pos_0": "-2108", "Pos_1": "-437", "Pos_2": "-8"},
        }
        self.maps = {3001: {"ID": "3001", "InstanceType": "1", "MapName_lang": "The Shaper's Terrace",
                            "CorpseMapID": "-1", "Corpse_0": "0", "Corpse_1": "0"}}  # fmt: skip
        self.zone = [{"MapID": "1", "UiMapID": "7", "WMOGroupID": "0", "AreaID": "17", "Region_0": "-9000",
                      "Region_1": "-9000", "Region_3": "9000", "Region_4": "9000"}]  # fmt: skip

    def test_a_forever_door_is_its_outside_trigger(self):
        found = forever_doors(self.triggers)
        self.assertEqual(found, {10557: 3001})
        door = entrances(self.triggers, found, self.maps, self.zone, {})[3001]
        self.assertEqual((door["map"], door["x"], door["y"]), (1, -2108, -437))

    def test_a_door_whose_exit_is_not_in_the_instance_fails(self):
        self.triggers[10556]["ContinentID"] = "1"
        with self.assertRaisesRegex(ValueError, "exit"):
            forever_doors(self.triggers)


class EntranceHeightTest(unittest.TestCase):
    def setUp(self):
        self.triggers = {288: {"ID": "288", "ContinentID": "70"}}
        self.maps = {
            70: {
                "ID": "70",
                "InstanceType": "1",
                "MapName_lang": "Uldaman",
                "CorpseMapID": "0",
                "Corpse_0": "100",
                "Corpse_1": "200",
            },
            329: {
                "ID": "329",
                "InstanceType": "1",
                "MapName_lang": "Stratholme",
                "CorpseMapID": "0",
                "Corpse_0": "100",
                "Corpse_1": "200",
            },
        }
        self.zone = [
            {
                "MapID": "0",
                "UiMapID": "1418",
                "WMOGroupID": "0",
                "AreaID": "1",
                "Region_0": "-9000",
                "Region_1": "-9000",
                "Region_3": "9000",
                "Region_4": "9000",
            }
        ]

    def doors(self, teleports):
        return entrances(self.triggers, {}, self.maps, self.zone, teleports)

    def test_height_comes_from_the_paired_exit(self):
        self.assertEqual(self.doors({288: location(0, (104.0, 200.0, 20.0))})[70]["z"], 20.0)

    def test_bad_pairings_raise(self):
        cases = {
            "missing": ({}, {288: {"ID": "288", "ContinentID": "70"}}),
            "other continent": ({288: location(1, (104.0, 200.0, 20.0))}, {288: {"ID": "288", "ContinentID": "70"}}),
            "wrong instance map": (
                {288: location(0, (104.0, 200.0, 20.0))},
                {288: {"ID": "288", "ContinentID": "469"}},
            ),
        }
        for label, (teleports, triggers) in cases.items():
            with self.subTest(label):
                self.triggers = triggers
                with self.assertRaisesRegex(ValueError, "exit trigger 288"):
                    self.doors(teleports)

    def test_an_unpaired_door_stays_heightless(self):
        door = self.doors(
            {
                288: location(0, (104.0, 200.0, 20.0)),
                1: location(0, (101.0, 200.0, 50.0)),
            }
        )[329]
        self.assertNotIn("z", door)
