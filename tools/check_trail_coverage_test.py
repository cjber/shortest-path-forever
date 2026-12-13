"""The trail coverage check must pass on the shipped maps and fail when its allowance is tightened."""

import hashlib
import os
import subprocess
import unittest
from pathlib import Path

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


if __name__ == "__main__":
    unittest.main()
