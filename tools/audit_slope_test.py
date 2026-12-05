"""The slope audit must pass on the shipped maps and fail when its limit is tightened below them."""

import os
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def audit(*args, **env):
    return subprocess.run(
        ["luajit", "tools/audit_slope.lua", "--check", *args],
        cwd=ROOT,
        env={**os.environ, **env},
        capture_output=True,
        text=True,
        check=False,
    )


class AuditSlopeTest(unittest.TestCase):
    def test_shipped_map_is_within_the_limit(self):
        self.assertEqual(audit("2991").returncode, 0)

    def test_a_tighter_limit_fails(self):
        result = audit("2991", SPF_SLOPE_DEG="10")
        self.assertEqual(result.returncode, 1)
        self.assertRegex(result.stdout, r"[1-9]\d* over the slope limit")


if __name__ == "__main__":
    unittest.main()
