"""Byte controls for pruning stacked pockets in adjacent cells (#1713, #1723)."""

import subprocess
import sys
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

from tools.baker import gen_nav
from tools.pack_nav import read_map


def decoded_tile(has_exit):
    def rectangle(i, left, bottom, right, top, z):
        return i, [(left, bottom, z), (right, bottom, z), (right, top, z), (left, top, z)], False, False

    # In each stack the pair of joined rectangles outranks the larger individual polygon underneath.
    polys = [
        rectangle(0, 8.5, 17, 14, 23, 16),  # starting ledge
        rectangle(1, 19, 19, 20.5, 21, 12),
        rectangle(2, 20.5, 19, 21, 21, 12),
        rectangle(3, 17, 17, 23.5, 23, 10),  # hidden ledge
        rectangle(4, 24.25, 17, 31.25, 23, 0),  # hidden ground in the next cell
        rectangle(5, 27, 19, 28, 21, 2),
        rectangle(6, 28, 19, 29, 21, 2),
    ]
    links = []
    for a, b, x in [(1, 2, 20.5), (5, 6, 28)]:
        links.extend([(a, b, (x, 19), (x, 21)), (b, a, (x, 21), (x, 19))])
    drops = [((14, 20, 16), (19.5, 20, 12)), ((14, 20, 16), (17, 20, 10)), ((14, 20, 16), (27.5, 20, 2))]
    if has_exit:
        drops.append(((23, 20, 10), (24.5, 20, 0)))
    return polys, links, [], drops


def bake(case, output):
    stops = [(11, 20, 16), (30, 20, 0)]
    # Use the normal lift-stop admission for the two small fixed places. Only the tile reader,
    # inventory and map-specific inputs are fixtures. All pruning rounds run in main().
    with (
        patch.multiple(gen_nav, MM=str(output.parent), MAPS="", read_roads=lambda m: {}, hops=lambda m: []),
        patch.object(gen_nav, "places", return_value=stops),
        patch.object(gen_nav, "lifts", return_value=[stops]),
        patch.object(gen_nav, "read_tile", return_value=decoded_tile(case == "exit")),
        patch.object(sys, "argv", ["gen_nav", "--map", "0", "--jobs", "1", str(output)]),
    ):
        (output.parent / "0000_31_31.mmtile").touch()
        gen_nav.main()


class StackedPocketTest(unittest.TestCase):
    def test_window_tracks_hidden_geometry_portals_and_hops(self):
        def poly(root, x):
            return {"pocket": root, "pts": [(x, 0), (x + 1, 0), (x, 1)], "c": (x, 0, 0)}

        polys = {1: poly(None, 0), 2: poly(2, 0), 3: poly(3, 500), 4: poly(4, 500)}
        # The distant root 3 has a one-way connection from another component. Root 4 has none.
        adj, portals = {1: {3}}, {(1, 3): ((0, 0), (0, 1))}
        with patch.multiple(gen_nav, X0=0, Y0=0):
            bounds = (0, 1, 0, 1)
            self.assertEqual(gen_nav.pruning_dependencies(polys, adj, portals, bounds, False), {2, 3})
            self.assertEqual(gen_nav.pruning_dependencies(polys, adj, portals, bounds, True), {2, 3, 4})

    def test_packed_heights_markers_and_drops_after_pruning(self):
        # The height and floor streams include the sealed markers and directed drops. The
        # ten-yard ledge survives exactly when it can drop onto the newly visible ground.
        for case, heights, floors in [
            ("exit", "fUS", "AAC/ABJBgMAA/AAEBgCAAAAAAAAAADABFJIAAJABFKIAAWACIJIAAJ"),
            ("sealed", "fP", "AAD/ABJBgKAAABgMAA/AAEBgCAAAAAAAAAABABFKIAAW"),
        ]:
            with self.subTest(case=case), TemporaryDirectory() as directory:
                output = Path(directory) / "Nav0.lua"
                subprocess.run(
                    [sys.executable, "-m", "tools.gen_nav_pruning_test", case, str(output)],
                    cwd=gen_nav.ROOT,
                    check=True,
                )
                _, fields, _, _ = read_map(output, 0)
                self.assertEqual(fields["height"], {1: heights})
                self.assertEqual(fields["floor"], {1: floors})


if __name__ == "__main__":
    bake(sys.argv[1], Path(sys.argv[2]))
