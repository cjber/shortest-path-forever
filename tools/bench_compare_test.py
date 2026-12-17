"""bench_compare measures a base tree with that tree's own bench, so a module this tree adds is not required of it."""

import contextlib
import io
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from tools import bench_compare

# A bench that times its pairs only when every module its driver lists is under the root it is given, as
# tests/journey_driver.lua loads them.
BENCH = """
for _, file in ipairs({ %s }) do
	assert(io.open(arg[1] .. "/" .. file), "cannot open " .. file):close()
end
for _, pair in ipairs({ %s }) do
	print(pair .. ": 3 searches (0 many), 1.000 ms worst frame, 1.000 ms worst moving frame, 0 client zone lookups")
	print("  client seconds: 2.0 to first followable")
end
"""


def tree(root: Path, modules: list[str], pairs: list[str]) -> Path:
    for module in modules:
        (root / module).parent.mkdir(parents=True, exist_ok=True)
        (root / module).write_text("")
    (root / "tests").mkdir()
    quoted = ", ".join(f'"{name}"' for name in modules), ", ".join(f'"{name}"' for name in pairs)
    (root / "tests" / "journey_bench.lua").write_text(BENCH % quoted)
    return root


class BenchCompareTest(unittest.TestCase):
    def test_a_module_and_pair_this_tree_adds_are_not_required_of_the_base(self):
        with tempfile.TemporaryDirectory() as directory:
            base = tree(Path(directory, "base"), ["Journey/Journey.lua"], ["Old pair"])
            head = tree(Path(directory, "head"), ["Journey/Journey.lua", "Journey/MapPoint.lua"], ["Old pair", "New"])
            output = io.StringIO()
            cwd = os.getcwd()
            os.chdir(head)
            try:
                with (
                    patch.object(sys, "argv", ["bench_compare.py", "--base", str(base), "--runs", "1"]),
                    contextlib.redirect_stdout(output),
                    patch.dict(os.environ, {"GITHUB_STEP_SUMMARY": ""}),
                ):
                    status = bench_compare.main()
            finally:
                os.chdir(cwd)
            self.assertEqual(status, 0, output.getvalue())
            self.assertIn("| New | nan | 2.0 |", output.getvalue())
            self.assertIn("Bar met.", output.getvalue())


if __name__ == "__main__":
    unittest.main()
