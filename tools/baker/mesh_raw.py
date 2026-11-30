"""The walkable surface of a map tile built from the client's raw triangles, as tools/baker/mesh_in.py's TileMesh.

The raw tiles come from tools/baker/raw_extract.py under NAV_RAW (its ``--out``), one ``<map>/<row>_<col>.rawtri``
per tile, for gen_nav's configured map; tools/baker/surface_gen.py builds each one.
"""

import os
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import gen_nav  # noqa: E402
import surface_gen  # noqa: E402

RAW = os.environ.get("NAV_RAW", "rawtri")


def read_raw_mesh(rc):
    """One tile's mesh_in.TileMesh from its raw triangles and its eight neighbours'."""
    return surface_gen.build_tile(RAW, gen_nav.MAP, rc)
