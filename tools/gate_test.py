"""The gate's step header names the command it runs, so a copied header never starts the whole-repo LuaLS run."""

import contextlib
import io
import os
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

from tools import gate


class GateHeaderTest(unittest.TestCase):
    def test_changed_header_names_the_argv_it_runs(self):
        typecheck = next(step for step in gate.STEPS if step.name == "typecheck")
        self.assertEqual(typecheck.changed_args, ("--no-luals",))
        with tempfile.TemporaryDirectory() as directory:
            core = Path(directory)
            (core / "ForeverCore.toc").write_text("## Interface: 16001\n")
            invoked = []

            def run(argv, **kwargs):
                invoked.append(tuple(argv))
                return SimpleNamespace(returncode=0)

            output = io.StringIO()
            with (
                patch.object(gate, "STEPS", (typecheck,)),
                patch.object(gate, "changed_paths", return_value={"tools/gate.py"}),
                patch.object(gate.subprocess, "run", side_effect=run),
                patch.object(sys, "argv", ["gate.py", "--changed"]),
                patch.dict(os.environ, {"FOREVER_CORE": str(core)}),
                contextlib.redirect_stdout(output),
            ):
                self.assertEqual(gate.main(), 0)
        self.assertEqual(invoked, [(*typecheck.argv, *typecheck.changed_args)])
        self.assertIn(f"== typecheck: {' '.join(invoked[0])}", output.getvalue())


if __name__ == "__main__":
    unittest.main()
