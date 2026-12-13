"""The trail coverage check must pass on the shipped maps and fail when its allowance is tightened."""

import hashlib
import math
import os
import subprocess
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock

if __package__:
    from .gen_trail_provenance import CityMesh, Record, classify_record, inside_window, require_continent
else:
    from gen_trail_provenance import CityMesh, Record, classify_record, inside_window, require_continent

ROOT = Path(__file__).resolve().parent.parent


def check(*args, **env):
    return subprocess.run(
        ["luajit", "tools/check_trail_coverage.lua", *args],
        cwd=ROOT,
        env={**os.environ, **env},
        capture_output=True,
        text=True,
        check=False,
    )


class CheckTrailCoverageTest(unittest.TestCase):
    def test_provenance_matches_pinned_trail_records(self):
        path = ROOT / "tools" / "trail_provenance.tsv"
        with path.open() as source:
            self.assertIn(hashlib.sha256((ROOT / "tools/RoadTrails.lua").read_bytes()).hexdigest(), source.readline())
        # The full six-symbol identity includes the weight. Multiple records can share a cell and Z.
        script = """
local trails = assert(loadfile("tools/RoadTrails.lua"))()
local changes = assert(loadfile("tools/trail_provenance.lua"))()
local seen = {}
for row in io.lines("tools/trail_provenance.tsv") do
    if row:sub(1,1) ~= "#" then
        local m,k,id,status = row:match("^(%d+)%s+(%d+)%s+(%S+)%s+(%a+)")
        local key = m .. ":" .. k .. ":" .. id
        assert(not seen[key], key)
        seen[key] = true
        local overrides = changes[tonumber(m)][tonumber(k)] or {}
        assert((overrides[id] ~= nil) == (status == "sealed"))
        assert(overrides.unknown == nil)
    end
end
for m,clusters in pairs(trails) do
    for k,chunk in pairs(clusters) do
        for i=1,#chunk,6 do
            local key = m .. ":" .. (k-1) .. ":" .. chunk:sub(i,i+5)
            assert(seen[key], key)
            seen[key] = nil
        end
    end
end
assert(next(seen) == nil)
"""
        subprocess.run(["luajit", "-e", script], cwd=ROOT, check=True)

    def test_shipped_nav_is_within_the_allowance(self):
        self.assertEqual(check("Darnassus").returncode, 0)

    def test_a_zero_allowance_fails(self):
        result = check("Darnassus", SPF_TRAIL_ALLOW_STRICT="1")
        self.assertEqual(result.returncode, 1)
        self.assertRegex(result.stderr, r"Darnassus: \d+ failing samples \(allowance 0\)")


class ProvenanceTest(unittest.TestCase):
    def setUp(self):
        self.mesh = CityMesh.__new__(CityMesh)
        self.mesh.anchor = (48, 30, 100)
        self.mesh.out = [-math.inf, math.inf]
        self.mesh.back = [math.inf, -math.inf]
        self.mesh.possible = [-math.inf, math.inf]
        self.mesh.possible_back = [math.inf, -math.inf]
        low = SimpleNamespace(node=0, raw=800, area=11, flags=1)
        street = SimpleNamespace(node=1, raw=400, area=11, flags=1)
        self.mesh.at = lambda x, y: [(low, 59.5), (street, 95.25)]
        self.record = Record(314, "test", -8816, 649, 59.5)
        self.collision = SimpleNamespace(terrain_at=lambda x, y: 59.4, structure_at=lambda x, y: [(94.4, True)])

    def result(self):
        return self.mesh.classify(self.record, self.collision)

    def test_sealed_both_levels_have_source_evidence(self):
        self.assertEqual(self.result().split("\t")[:5], ["sealed", "95.25", "-8816", "649", "48,30"])

    def test_street_below_an_isolated_surface(self):
        self.record.z = 95.25
        self.mesh.out.reverse()
        self.mesh.back.reverse()
        self.mesh.possible.reverse()
        self.mesh.possible_back.reverse()
        self.assertEqual(self.result().split("\t")[:2], ["sealed", "59.5"])

    def test_reachable_record_keeps_its_own_height(self):
        self.mesh.out[0] = math.inf
        self.assertEqual(self.result(), "reachable")

    def test_an_arrival_without_return_keeps_its_height(self):
        self.mesh.possible[0] = math.inf
        self.assertEqual(self.result(), "other")

    def test_a_drop_exit_keeps_its_height(self):
        self.mesh.possible_back[0] = -math.inf
        self.assertEqual(self.result(), "other")

    def test_attachment_centre_inside_but_disc_leaves_window(self):
        self.assertFalse(inside_window((-0.25, -15, 75), 0.5, {(32, 32)}))
        self.assertTrue(inside_window((-1, -15, 75), 0.5, {(32, 32)}))

    def test_a_complete_crop_can_hide_an_entrance(self):
        for bounds in ({"rows": [47, 50], "cols": None}, {"rows": None, "cols": [29, 33]}):
            with self.assertRaisesRegex(ValueError, "uncropped"):
                require_continent(bounds)

    def test_missing_or_one_way_street_keeps_original(self):
        self.mesh.back[1] = math.inf
        self.assertEqual(self.result(), "other")
        self.mesh.back[1] = -math.inf
        self.collision.structure_at = lambda x, y: []
        self.assertEqual(self.result(), "other")

    def test_every_original_polestar_cell_must_support_the_substitution(self):
        for conflict in ("other", "reachable", "sealed\t104.5"):
            mesh = SimpleNamespace(classify=Mock(side_effect=["sealed\t96.5", "sealed\t95.8", conflict]))
            self.assertEqual(classify_record(mesh, self.record, self.collision, True, [62, 63]), "other")

    def test_mixed_original_cells_do_not_establish_reachability(self):
        mesh = SimpleNamespace(classify=Mock(side_effect=["reachable", "reachable", "other"]))
        self.assertEqual(classify_record(mesh, self.record, self.collision, True, [62, 63]), "other")

    def test_unknown_original_floor_keeps_its_height(self):
        self.record.z = 75
        self.assertEqual(self.result(), "other")


if __name__ == "__main__":
    unittest.main()
