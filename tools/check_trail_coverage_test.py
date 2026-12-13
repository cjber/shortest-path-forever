"""The trail coverage check must pass on the shipped maps and fail when its allowance is tightened."""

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
    def test_shipped_nav_is_within_the_allowance(self):
        self.assertEqual(check("Darnassus").returncode, 0)

    def test_a_zero_allowance_fails(self):
        result = check("Darnassus", SPF_TRAIL_ALLOW_STRICT="1")
        self.assertEqual(result.returncode, 1)
        self.assertRegex(result.stderr, r"Darnassus: \d+ failing samples \(allowance 0\)")


if __name__ == "__main__":
    unittest.main()
