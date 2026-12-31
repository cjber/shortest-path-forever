"""Exact food, drink, trainer and battlemaster readings from tiny fixture rows."""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from gen_services import (
    battlemasters,
    class_reagents,
    class_trainers,
    cooking_fires,
    food_and_drink,
    mailboxes,
    portal_trainers,
    profession_items,
    profession_skill_spells,
    profession_trainers,
    skill_line_categories,
    vendor_item_professions,
    weapon_masters,
)


def creature(entry, trainer_type, trainer_class=0, template=0, name=None):
    return {
        "Entry": str(entry),
        "Name": name or f"Trainer {entry}",
        "TrainerType": str(trainer_type),
        "TrainerClass": str(trainer_class),
        "TrainerTemplateId": str(template),
    }


def effect(spell, aura=0, effect=0, trigger=0, misc=0):
    return {
        "SpellID": str(spell),
        "EffectAura": str(aura),
        "Effect": str(effect),
        "EffectTriggerSpell": str(trigger),
        "EffectMiscValue_0": str(misc),
    }


def spell(entry, effect=0, trigger=0):
    row = {"Id": str(entry)}
    for index in (1, 2, 3):
        row[f"Effect{index}"] = str(effect if index == 1 else 0)
        row[f"EffectTriggerSpell{index}"] = str(trigger if index == 1 else 0)
    return row


class WeaponMastersTest(unittest.TestCase):
    def test_direct_and_template_proficiencies_exclude_attacks_and_other_skills(self):
        result = weapon_masters(
            [creature(1, 0), creature(2, 0, template=10), creature(3, 0)],
            [{"entry": "1", "spell": "100"}, {"entry": "3", "spell": "101"}],
            [{"entry": "10", "spell": "100"}],
            [spell(100, 36, 200), spell(101, 36, 201), spell(200, 25), spell(201, 2)],
            [{"SkillLine": "43", "Spell": "200"}, {"SkillLine": "43", "Spell": "201"}],
            {43: 6},
        )
        self.assertEqual(result, {1: [43], 2: [43]})


class FoodDrinkTest(unittest.TestCase):
    def test_a_use_spell_or_one_trigger_hop_decides_food_and_drink_and_an_equip_spell_does_not(self):
        items = [
            {"ItemID": "1", "ItemEffectID": "10"},
            {"ItemID": "2", "ItemEffectID": "11"},
            {"ItemID": "3", "ItemEffectID": "12"},
            {"ItemID": "4", "ItemEffectID": "13"},
            {"ItemID": "5", "ItemEffectID": "14"},
        ]
        use = [
            {"ID": "10", "SpellID": "100", "TriggerType": "0"},
            {"ID": "11", "SpellID": "101", "TriggerType": "0"},
            {"ID": "12", "SpellID": "102", "TriggerType": "0"},
            {"ID": "13", "SpellID": "103", "TriggerType": "0"},
            {"ID": "14", "SpellID": "101", "TriggerType": "1"},
        ]
        spells = [
            effect(100, aura=84),
            effect(101, aura=85),
            effect(102, effect=64, trigger=200),
            effect(200, aura=85),
            effect(103, aura=99),
        ]
        food, drink = food_and_drink(items, use, spells)
        self.assertEqual(food, [1])
        self.assertEqual(drink, [2, 3])


class MailboxTest(unittest.TestCase):
    def test_only_mailbox_templates_name_sorted_spawns(self):
        templates = [
            {"entry": "20", "type": "5"},
            {"entry": "10", "type": "19"},
            {"entry": "30", "type": "19"},
        ]
        spawns = [
            {"guid": "2", "id": "20", "map": "0", "position_x": "1", "position_y": "2"},
            {"guid": "3", "id": "30", "map": "1", "position_x": "3.5", "position_y": "4.5"},
            {"guid": "1", "id": "10", "map": "1", "position_x": "5", "position_y": "6"},
        ]
        self.assertEqual(
            mailboxes(templates, spawns),
            [
                {"id": 1, "map": 1, "x": 5.0, "y": 6.0},
                {"id": 3, "map": 1, "x": 3.5, "y": 4.5},
            ],
        )


class CookingFireTest(unittest.TestCase):
    def test_only_spawned_cooking_focus_objects_are_stations(self):
        templates = [
            {"entry": "20", "type": "8", "data0": "4"},
            {"entry": "10", "type": "8", "data0": "4"},
            {"entry": "30", "type": "8", "data0": "1"},
            {"entry": "40", "type": "5", "data0": "4"},
            {"entry": "50", "type": "8", "data0": "4"},
        ]
        spawns = [
            {"guid": "1", "id": "20"},
            {"guid": "2", "id": "40"},
            {"guid": "3", "id": "30"},
            {"guid": "4", "id": "20"},
        ]
        self.assertEqual(cooking_fires(templates, spawns), [20])


class SkillTest(unittest.TestCase):
    def test_only_profession_and_secondary_skill_lines_are_learned(self):
        categories = skill_line_categories(
            [
                {"ID": "171", "CategoryID": "11"},
                {"ID": "356", "CategoryID": "9"},
                {"ID": "6", "CategoryID": "7"},
            ]
        )
        learned = profession_skill_spells(
            [
                {"Spell": "1100", "SkillLine": "171"},
                {"Spell": "1101", "SkillLine": "6"},
                {"Spell": "1102", "SkillLine": "356"},
            ],
            categories,
        )
        self.assertEqual(learned, {1100: {171}, 1102: {356}})


def item(entry, required_skill=0, totem=0):
    return {"ID": str(entry), "RequiredSkill": str(required_skill), "TotemCategoryID": str(totem)}


def reagent(spell, entries):
    row = {"SpellID": str(spell)}
    for index in range(8):
        entry, count = entries[index] if index < len(entries) else (0, 0)
        row[f"Reagent_{index}"] = str(entry)
        row[f"ReagentCount_{index}"] = str(count)
    return row


def totem(spell, category):
    return {
        "SpellID": str(spell),
        "RequiredTotemCategoryID_0": str(category),
        "RequiredTotemCategoryID_1": "0",
    }


class ClassReagentTest(unittest.TestCase):
    def test_only_a_class_spells_reagent_is_a_class_reagent(self):
        abilities = [
            {"Spell": "100", "SkillLine": "237", "ClassMask": "128"},  # Arcane: a mage teleport
            {"Spell": "101", "SkillLine": "185", "ClassMask": "0"},  # Cooking: a basic campfire
            {"Spell": "102", "SkillLine": "778", "ClassMask": "0"},  # Companions, filed with the class lines
        ]
        categories = {237: 7, 185: 9, 778: 7}
        reagents = [reagent(100, [(17031, 1)]), reagent(101, [(4470, 1)]), reagent(102, [(17202, 1)])]
        self.assertEqual(class_reagents(abilities, categories, reagents), [17031])


class VendorProfessionTest(unittest.TestCase):
    def test_a_recipe_reagent_and_tool_name_their_profession_and_a_riding_item_does_not(self):
        items = [
            item(1, required_skill=197),
            item(2, required_skill=762),
            item(3),
            item(4, totem=165),
            item(5),
        ]
        spells = {100: {171}, 101: {186}}
        supplied = profession_items(
            items,
            spells,
            [reagent(100, [(3, 2)])],
            [totem(101, 165)],
        )
        self.assertEqual(supplied, {1: [197], 3: [171], 4: [186]})

    def test_only_the_items_a_vendor_sells_are_classified(self):
        vendors = [
            {"entry": "10", "item": "1"},
            {"entry": "10", "item": "2"},
            {"entry": "11", "item": "5"},
            {"entry": "12", "item": "1"},
            {"entry": "12", "item": "3"},
        ]
        self.assertEqual(
            vendor_item_professions(vendors, {1: [197], 3: [171], 4: [185]}),
            {1: [197], 3: [171]},
        )


class TrainerTest(unittest.TestCase):
    def test_learn_spells_name_one_skill_line_each(self):
        creatures = [
            creature(1, 2),
            creature(2, 2, template=5),
            creature(3, 2),
        ]
        trainers = [{"entry": "1", "spell": "1000"}, {"entry": "3", "spell": "1002"}]
        templates = [{"entry": "5", "spell": "2000"}]
        spells = [
            effect(1000, effect=36, trigger=1100),
            effect(1002, effect=36, trigger=1102),
            effect(2000, effect=36, trigger=1200),
        ]
        skills = {1100: {171}, 1200: {165}}
        self.assertEqual(profession_trainers(creatures, trainers, templates, spells, skills), {1: 171, 2: 165})

    def test_two_skill_lines_name_the_trainer(self):
        creatures = [creature(4, 2, name="Mixed Trainer")]
        trainers = [{"entry": "4", "spell": "1000"}, {"entry": "4", "spell": "1001"}]
        spells = [
            effect(1000, effect=36, trigger=1100),
            effect(1001, effect=36, trigger=1101),
        ]
        with self.assertRaisesRegex(ValueError, "Mixed Trainer"):
            profession_trainers(creatures, trainers, [], spells, {1100: {171}, 1101: {165}})

    def test_class_trainers_keep_only_a_real_class(self):
        self.assertEqual(
            class_trainers([creature(7, 0, trainer_class=3), creature(8, 0), creature(9, 2, trainer_class=3)]),
            {7: 3},
        )

    def test_portal_trainers_are_mages_whose_every_lesson_opens_or_lands(self):
        creatures = [
            creature(20, 0, trainer_class=8),
            creature(21, 0, trainer_class=8),
            creature(22, 0, trainer_class=3),
            creature(23, 0, trainer_class=8),
        ]
        trainers = [
            {"entry": "20", "spell": "100"},
            {"entry": "20", "spell": "101"},
            {"entry": "21", "spell": "102"},
            {"entry": "22", "spell": "103"},
            {"entry": "22", "spell": "104"},
        ]
        spells = [
            spell(100, effect=36, trigger=110),
            spell(110, effect=50),
            spell(101, effect=36, trigger=111),
            spell(102, effect=36, trigger=112),
            spell(103, effect=36, trigger=110),
            spell(104, effect=36, trigger=111),
            spell(111),
            spell(112),
        ]
        self.assertEqual(portal_trainers(creatures, trainers, [], spells, {111}), {20: 8})

    def test_battlemasters_are_the_entries_that_link_to_a_battleground(self):
        self.assertEqual(
            battlemasters(
                [creature(10, 0), creature(11, 0)],
                [
                    {"entry": "11", "bg_template": "3"},
                    {"entry": "10", "bg_template": "1"},
                    {"entry": "12", "bg_template": "2"},
                ],
            ),
            {10: 1, 11: 3},
        )


if __name__ == "__main__":
    unittest.main()
