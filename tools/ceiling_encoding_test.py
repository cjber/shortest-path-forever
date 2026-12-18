import unittest
from unittest.mock import patch

from tools.baker import gen_nav


class CeilingEncodingTest(unittest.TestCase):
    def test_absolute_heights_and_source_kinds(self):
        surfaces = {
            (0, 0): ((139.1, "terrain"),),
            (1, 0): ((126.0, "terrain"),),
            (3, 0): ((8.0, "structure"),),
            (3, 1): ((10.0, "structure"),),
            (3, 2): ((-1.0, "structure"),),
        }
        self.assertEqual(gen_nav.encode_ceilings(surfaces), "BkrEgCg+DgEhIBhKBf")
        self.assertEqual(gen_nav.encode_ceilings({}), "")


class FinalCeilingsTest(unittest.TestCase):
    def test_a_sealed_marker_below_a_floor_does_not_take_its_ceiling(self):
        # Cell 5 holds the street (base), a sealed marker at layer 1 and a floor at layer 2; the tile rasterized only
        # the street and the floor, so it names the floor as its first rasterized layer.
        cells = gen_nav.CELLS * gen_nav.CELLS
        marker, floor = cells, cells + 1
        with (
            patch.object(gen_nav, "GW", gen_nav.CELLS),
            patch.object(gen_nav, "GH", gen_nav.CELLS),
            patch.object(gen_nav, "RASTER_AT", {5: [floor]}),
            patch.object(gen_nav, "FLOOR_LAYER", {marker - cells: 1, floor - cells: 2}),
        ):
            got = gen_nav.final_ceilings({(5, 0): (101.5,), (5, 1): (107.25,)})
        self.assertEqual(got, {(5, 0): (101.5,), (5, 2): (107.25,)})
