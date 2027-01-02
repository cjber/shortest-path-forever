"""Each riding rank the spellbook shows gets the fastest speed it allows, and each mount type its own."""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from gen_speeds import mount_skills, mount_types


def aura(spell, percent, kind=32):
    return {
        "SpellID": str(spell),
        "Effect": "6",
        "EffectAura": str(kind),
        "EffectBasePointsF": str(percent),
        "EffectMiscValue_0": "0",
    }


def rank(spell, step, skill=762):
    return {
        "SpellID": str(spell),
        "Effect": "118",
        "EffectAura": "0",
        "EffectBasePointsF": str(step),
        "EffectMiscValue_0": str(skill),
    }


def capability(needed, spell, **fields):
    row = {
        "ReqRidingSkill": needed,
        "ModSpellAuraID": spell,
        "ReqMapID": -1,
        "ReqAreaID": 0,
        "ReqSpellAuraID": 0,
        "ReqSpellKnownID": 0,
        "PlayerConditionID": 0,
    }
    row.update(fields)
    return {key: str(value) for key, value in row.items()}


EFFECTS = [aura(86457, 60), aura(86458, 100), rank(33391, 2), rank(33388, 1)]
CAPABILITIES = [capability(75, 86457, ReqSpellKnownID=824), capability(150, 86458), capability(0, 0)]


class MountSkillTest(unittest.TestCase):
    def test_keys_each_speed_by_the_riding_rank_not_the_aura(self):
        found = mount_skills(EFFECTS, CAPABILITIES)
        self.assertEqual(list(found.items()), [(33388, 60), (33391, 100)])

    def test_a_higher_rank_keeps_the_speed_below_it(self):
        self.assertEqual(mount_skills([*EFFECTS, rank(34090, 3)], CAPABILITIES)[34090], 100)

    def test_leaves_out_speeds_the_rank_alone_does_not_give(self):
        effects = [*EFFECTS, aura(1, 200), aura(2, 300, kind=31), rank(2018, 1, skill=164)]
        extra = [
            capability(75, 1, ReqMapID=531),
            capability(75, 1, ReqAreaID=12),
            capability(75, 1, ReqSpellAuraID=5),
            capability(75, 1, PlayerConditionID=163365),
            capability(0, 1),
            capability(75, 2),
        ]
        self.assertEqual(mount_skills(effects, [*CAPABILITIES, *extra]), {33388: 60, 33391: 100})

    def test_refuses_a_build_without_riding_ranks(self):
        with self.assertRaises(SystemExit):
            mount_skills([aura(86457, 60)], CAPABILITIES)


class MountTypeTest(unittest.TestCase):
    def test_gives_each_type_its_fastest_speed_and_leaves_out_one_map(self):
        capabilities = [
            capability(75, 86457, ID=1),
            capability(150, 86458, ID=2, PlayerConditionID=5),
            capability(150, 86458, ID=3, ReqMapID=531),
        ]
        links = [
            {"MountTypeID": str(kind), "MountCapabilityID": str(which)}
            for kind, which in ((10, 1), (11, 2), (11, 1), (12, 3))
        ]
        self.assertEqual(mount_types(EFFECTS, capabilities, links), {10: 60, 11: 100})


if __name__ == "__main__":
    unittest.main()
