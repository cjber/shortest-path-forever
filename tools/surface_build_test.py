"""tools/baker/surface_build.cpp against tools/baker/surface_gen.py: every synthetic scenario of surface_gen_test, built
by both, must give the same TileMesh to the byte, and the compiled mesh must pass the scenario's own assertions.

    python3 -m unittest tools.surface_build_test
"""

import pickle
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent / "baker"))
import surface_build  # noqa: E402
import surface_gen  # noqa: E402
from mesh_in import GROUND, TILE  # noqa: E402

from tools import surface_gen_test as scenarios  # noqa: E402


def build_both(tiles, rc=scenarios.RC):
    with tempfile.TemporaryDirectory() as raw:
        for tile_rc, tris in tiles.items():
            scenarios.write_rawtri(surface_gen.tile_path(raw, 0, tile_rc), tris)
        reference = surface_gen.build_tile(raw, 0, rc)
        compiled = surface_build.build_tile(raw, 0, rc)
    if pickle.dumps(compiled) != pickle.dumps(reference):
        raise AssertionError(f"the compiled build differs from surface_gen's: {compiled.stats} != {reference.stats}")
    return compiled


class CompiledSurfaceTests(scenarios.SurfaceTests):
    def setUp(self):
        patch = mock.patch.object(scenarios, "build", build_both)
        patch.start()
        self.addCleanup(patch.stop)

    def test_a_gate_on_a_tile_side_keeps_the_spans_the_compiled_format_omits(self):
        # RC's minimum corner is its -X border. The .surf format stores each gate's edges, not their spans, and
        # build_both compares the whole TileMesh, so this fails if the reader does not rebuild them.
        x0 = TILE
        mesh = scenarios.build({scenarios.RC: scenarios.grid(x0, 100, x0 + 8, 108)})
        self.assertEqual(len(mesh.gates), 1)
        gate = mesh.gates[0]
        self.assertEqual(
            (gate.side, gate.lo, gate.hi, gate.z0, gate.z1, gate.floor, gate.piece, gate.cls, gate.edges),
            (0, -484, -364, 0, 0, 0, 0, GROUND, [(0, 1), (2, 0)]),
        )
        self.assertEqual(gate.spans, [(-484, -424, 0, 0), (-424, -364, 0, 0)])


if __name__ == "__main__":
    unittest.main()
