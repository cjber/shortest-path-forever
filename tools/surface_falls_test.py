"""Tests for tools/baker/surface_falls.cpp and surface_falls.py on synthetic raw triangle sets (no client data).

python3 -m unittest tools.surface_falls_test
"""

import math
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "baker"))
import mesh_in  # noqa: E402
import surface_build  # noqa: E402
import surface_falls  # noqa: E402
import surface_gen  # noqa: E402

from tools.baker import raw_extract  # noqa: E402
from tools.surface_gen_test import RC, box, grid, write_rawtri  # noqa: E402

GROUND = grid(200.0, 200.0, 260.0, 260.0)


def falls(tris):
    """The tile's surface with its falls attached and landed, and the stage's statistics."""
    with tempfile.TemporaryDirectory() as work:
        raw, surf = Path(work) / "raw", Path(work) / "surf"
        write_rawtri(surface_gen.tile_path(raw, 0, RC), tris)
        path = surf / "0" / f"{RC[0]:02d}_{RC[1]:02d}.surf"
        path.parent.mkdir(parents=True)
        surface_build.build(raw, 0, RC, path)
        out = Path(work) / "tile.falls"
        argv = [surface_build.binary(surface_falls.SOURCE), surf, raw, "0", str(RC[0]), str(RC[1]), out]
        printed = subprocess.run(argv, check=True, capture_output=True, text=True).stdout
        mesh = surface_build.read_surface(path, RC)
        surface_falls.attach(mesh, out)
    mesh_in.resolve_landings({RC: mesh})
    return mesh, {key: int(n) for key, n in (line.split() for line in printed.splitlines())}


class SurfaceFallTests(unittest.TestCase):
    def test_a_cliff_drops_off_each_side_onto_the_ground_its_walls_cut_back(self):
        # a block 8 yd high standing on wider ground: the build cuts the ground back from each wall by the body's
        # reach, and the top's open edge on each side falls onto that ground, past the edge
        mesh, stats = falls(GROUND + box(212.0, 212.0, 232.0, 248.0, 8.0))
        self.assertEqual(stats["falls"], len(mesh.falls))
        sides = set()
        for fall in mesh.falls:
            (sx, sy, sz), (ex, ey, ez) = fall.start, fall.end
            self.assertAlmostEqual(sz, 8.0, delta=0.25)
            self.assertAlmostEqual(ez, 0.0, delta=0.25)
            self.assertLessEqual(math.dist((sx, sy), (ex, ey)), fall.radius)
            self.assertTrue(ex < 212.0 or ex > 232.0 or ey < 212.0 or ey > 248.0)  # off the block, not inside it
            self.assertGreaterEqual(fall.start_tri, 0)
            self.assertEqual((fall.end_tile, fall.kind, fall.cls), (RC, mesh_in.FALL, mesh_in.SAFE))
            self.assertAlmostEqual(mesh.height_at(fall.end_tri, *mesh.local(ex, ey)), 0.0, delta=0.25)
            sides.add((round(ex - sx, 1), round(ey - sy, 1)))
        self.assertEqual(sides, {(0.4, 0.0), (-0.4, 0.0), (0.0, 0.4), (0.0, -0.4)})

    def test_a_floor_at_a_walls_foot_does_not_fall_through_the_wall(self):
        # a floor 5 yd over the ground that runs into a wall: past its edge at the wall's foot the ground lies within
        # reach below, but the body stands in the wall, so only the floor's open sides fall
        floor = grid(212.0, 212.0, 228.0, 248.0, z=5.0, source=raw_extract.SOURCE_WMO)
        wall = box(228.0, 212.0, 232.0, 248.0, 15.0, bottom=5.0)
        mesh, stats = falls(GROUND + floor + wall)
        self.assertGreater(stats["walled"], 0)
        floor_falls = [fall for fall in mesh.falls if abs(fall.start[2] - 5.0) <= 0.25]
        self.assertTrue(floor_falls)
        for fall in floor_falls:  # none leaves the floor's edge at the wall, eastward
            self.assertLessEqual(fall.end[0], fall.start[0])

    def test_a_drop_within_a_step_is_walked(self):
        mesh, stats = falls(GROUND + box(212.0, 212.0, 232.0, 248.0, 1.5))
        self.assertEqual((mesh.falls, stats["falls"]), ([], 0))

    def test_a_drop_that_hurts_is_counted_not_baked(self):
        mesh, stats = falls(GROUND + box(212.0, 212.0, 232.0, 248.0, mesh_in.FALL_SAFE + 1))
        self.assertEqual((mesh.falls, stats["falls"]), ([], 0))
        self.assertGreater(stats["beyond_safe"], 0)


if __name__ == "__main__":
    unittest.main()
