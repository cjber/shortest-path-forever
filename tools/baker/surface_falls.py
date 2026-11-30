"""A tile's falls from compiled surface builds (tools/baker/surface_bake.py), by tools/baker/surface_falls.cpp.

A walker steps off an open edge of ground or steep ground: one that is not a tile border, not joined to another edge,
and folded onto no neighbour. It walks on when a surface within a step lies under the point one lattice step past
the edge. Otherwise it falls onto the highest surface lower than a step, on the part of it past the edge's line, within
the radius in plan: a wall under the ledge pushes the falling body off it by at most the body polygon's corner radius
(the build cuts a floor that far from a wall), and the ledge's and the landing's ends are each rounded onto the
lattice by up to half a step on both axes. A fall from a ledge that stands at the foot of a wall (the build's own body
test blocks the point past the edge) is no fall, nor is one of FALL_SAFE or more (the client's damaging falls are not
baked). Each fall is the edge's midpoint to the landing's point nearest it in plan; both ends attach by mesh_in.snap,
the landing in whichever loaded tile holds it.

    python3 tools/baker/surface_falls.py SURFDIR RAWDIR OUTDIR --maps 0 [--lanes 3]   # OUTDIR/MAP/RR_CC.falls

From Python: attach(mesh, path) gives a TileMesh its falls; mesh_in.resolve_landings then finds their landings.
"""

import argparse
import os
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import mesh_in  # noqa: E402
import surface_bake  # noqa: E402
import surface_build  # noqa: E402

SOURCE = Path(__file__).resolve().with_name("surface_falls.cpp")


def read(path):
    """The radius and the (start, end) world points of the falls the stage wrote to path."""
    lines = Path(path).read_text().splitlines()
    key, radius = lines[0].split()
    if key != "radius":
        raise ValueError(f"{path} is not a falls file")
    ends = []
    for line in lines[1:]:
        v = tuple(float(s) for s in line.split())
        ends.append((v[:3], v[3:]))
    return float(radius), ends


def attach(mesh, path):
    """Set mesh.falls to the falls the stage wrote to path, each start attached to the mesh."""
    radius, ends = read(path)
    index = mesh_in.Index(mesh.verts, mesh.tris)
    mesh.falls = [mesh_in.make_fall(mesh, index, mesh_in.FALL, start, end, radius) for start, end in ends]


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("surf_dir")
    parser.add_argument("raw_dir")
    parser.add_argument("out_dir")
    parser.add_argument("--maps", type=int, nargs="+", required=True)
    parser.add_argument("--lanes", type=int, default=os.cpu_count(), help="most tiles at once")
    parser.add_argument(
        "--floor-gb", type=float, default=6.0, help="MemAvailable kept free if every tile grows to its cap"
    )
    parser.add_argument("--cap-mb", type=int, default=2930, help="address-space cap per tile (ulimit -v)")
    args = parser.parse_args()
    binary = surface_build.binary(SOURCE)  # compiled once, before any lane starts
    jobs = []
    for map_id in args.maps:
        for path in sorted((Path(args.surf_dir) / str(map_id)).glob("*.surf")):
            row, col = (int(v) for v in path.stem.split("_"))
            out = Path(args.out_dir) / str(map_id) / f"{path.stem}.falls"
            if not out.exists():
                argv = [binary, args.surf_dir, args.raw_dir, str(map_id), str(row), str(col), out]
                jobs.append((f"{map_id}\t{path.stem}", argv, out))
    print(f"{len(jobs)} tiles to search", flush=True)
    Path(args.out_dir).mkdir(parents=True, exist_ok=True)
    floor, cap = int(args.floor_gb * surface_bake.GB), args.cap_mb * surface_bake.MB
    failed = surface_bake.run(jobs, args.lanes, floor, cap, Path(args.out_dir) / "falls.log")
    if failed:
        print(f"{len(failed)} tiles failed: {failed}; run again to retry them", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
