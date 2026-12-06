"""The weld (tools/baker/surface_build_weld.h weld_tile, surface_gen.weld) on every crop tile of the raw extract,
held against the raw faces: docs/nav-format.md 2 and 2.2. Skipped without the crop tiles under NAV_RAW.

    NAV_RAW=<rawtri> python3 -m unittest tools.surface_weld_test
"""

import os
import struct
import subprocess
import sys
import tempfile
import unittest
from array import array
from fractions import Fraction
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "baker"))
import mesh_in  # noqa: E402
import surface_build  # noqa: E402
import surface_gen  # noqa: E402

RAW = Path(os.environ.get("NAV_RAW", "rawtri"))
STAGE = Path(__file__).resolve().parent / "baker" / "surface_weld.cpp"
CROP = sorted(tuple(map(int, p.stem.split("_"))) for p in (RAW / "0").glob("*.rawtri"))


def welded(rc):
    """The weld stage's height base, vertices (lattice steps) and triangles (three vertices, then the raw face)."""
    with tempfile.TemporaryDirectory() as work:
        out = Path(work) / "weld"
        subprocess.run([surface_build.binary(STAGE), RAW, "0", str(rc[0]), str(rc[1]), out], check=True)
        data = out.read_bytes()
    (z_base,) = struct.unpack_from("<q", data, 0)
    (nv,) = struct.unpack_from("<i", data, 8)
    v = array("i", data[12 : 12 + 12 * nv])
    at = 12 + 12 * nv
    (nt,) = struct.unpack_from("<i", data, at)
    t = array("i", data[at + 4 : at + 4 + 16 * nt])
    verts = [tuple(v[i : i + 3]) for i in range(0, 3 * nv, 3)]
    return z_base, verts, [tuple(t[i : i + 4]) for i in range(0, 4 * nt, 4)]


@unittest.skipUnless(CROP, "needs the raw crop tiles (NAV_RAW)")
class CropWeld(unittest.TestCase):
    def test_every_corner_is_within_the_rounding_bound_of_its_own_face(self):
        # 2.2: a vertex is its own face's plane at its cell's anchor, so within 0.25 + |g| sqrt(2)/30 yd of that plane
        # at the vertex, exactly: (d - 1/4)^2 <= |g|^2 * 2/900 where d > 1/4
        for rc in CROP:
            z_base, verts, tris = welded(rc)
            faces, _own = surface_gen.load_faces(RAW, 0, rc)
            ox, oy = (Fraction(c) for c in mesh_in.tile_origin(rc))
            zb = Fraction(z_base, mesh_in.Z_BASE_STEPS)
            planes, over = {}, []
            for *corners, f in tris:
                if f not in planes:
                    planes[f] = tuple(map(Fraction, surface_gen.plane(faces.tris[f])))
                gx, gy, k = planes[f]
                for ix, iy, iz in (verts[v] for v in corners):
                    x = ox + Fraction(ix - mesh_in.XY_BIAS, mesh_in.XY_STEPS)
                    y = oy + Fraction(iy - mesh_in.XY_BIAS, mesh_in.XY_STEPS)
                    d = abs(zb + Fraction(iz, mesh_in.Z_STEPS) - (gx * x + gy * y + k)) - Fraction(1, 4)
                    if d > 0 and d * d > (gx * gx + gy * gy) * Fraction(2, 900):
                        over.append((f, float(x), float(y), float(d + Fraction(1, 4))))
            self.assertEqual(over, [], rc)

    def test_no_vertex_lies_inside_an_open_edge(self):
        # 2: every edge is redrawn through each hot cell it crosses, so no vertex's lattice point lies strictly inside
        # an open edge: two open edges that overlap along one lattice line end on shared lattice points
        for rc in CROP:
            _z_base, verts, tris = welded(rc)
            points = {(x, y) for x, y, _z in verts}
            directed = {e for a, b, c, _f in tris for e in ((a, b), (b, c), (c, a))}
            inside = []
            for u, w in directed:
                if (w, u) in directed:
                    continue
                p, q = verts[u][:2], verts[w][:2]
                dx, dy = q[0] - p[0], q[1] - p[1]
                for h in set(surface_gen.cells_near(p, q)) & points:
                    hx, hy = h[0] - p[0], h[1] - p[1]
                    if dx * hy == dy * hx and 0 < dx * hx + dy * hy < dx * dx + dy * dy:
                        inside.append((p, q, h))
            self.assertEqual(inside, [], rc)


if __name__ == "__main__":
    unittest.main()
