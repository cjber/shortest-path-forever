"""Trail levels can move only with a sealed ADT floor and an unambiguous two-way street at the same XY."""

import math
import unittest
from types import SimpleNamespace

from gen_trail_provenance import CityMesh, Record


class ProvenanceTest(unittest.TestCase):
    def setUp(self):
        self.mesh = CityMesh.__new__(CityMesh)
        self.mesh.anchor = (48, 30, 100)
        self.mesh.out = [-math.inf, math.inf]
        self.mesh.back = [math.inf, -math.inf]
        self.mesh.possible = [-math.inf, math.inf]
        low = SimpleNamespace(node=0, raw=800, area=11, flags=1)
        street = SimpleNamespace(node=1, raw=400, area=11, flags=1)
        self.mesh.at = lambda x, y: [(low, 59.5), (street, 95.25)]
        self.record = Record(314, "test", -8816, 649, 59.5)
        self.collision = SimpleNamespace(terrain_at=lambda x, y: 59.4, structure_at=lambda x, y: [(94.4, True)])

    def result(self):
        return self.mesh.classify(self.record, self.collision)

    def test_sealed_both_levels_have_source_evidence(self):
        self.assertEqual(self.result().split("\t")[:3], ["sealed", "95.25", "48,30"])

    def test_reachable_record_keeps_its_own_height(self):
        self.mesh.out[0] = math.inf
        self.assertEqual(self.result(), "reachable")

    def test_an_arrival_without_return_keeps_its_height(self):
        self.mesh.possible[0] = math.inf
        self.assertEqual(self.result(), "other")

    def test_missing_or_one_way_street_keeps_original(self):
        self.mesh.back[1] = math.inf
        self.assertEqual(self.result(), "other")
        self.mesh.back[1] = -math.inf
        self.collision.structure_at = lambda x, y: []
        self.assertEqual(self.result(), "other")

    def test_unknown_original_floor_keeps_its_height(self):
        self.record.z = 75
        self.assertEqual(self.result(), "other")


if __name__ == "__main__":
    unittest.main()
