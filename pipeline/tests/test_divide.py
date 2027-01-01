import json
import os
import sys
import unittest

import numpy as np
from shapely.geometry import box

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import divide
import regions


def grid(width, height):
    """The neighbors in a grid of squares."""
    at = lambda x, y: y * width + x
    return {(at(x, y), at(x + dx, y + dy)): 1.0 for x in range(width) for y in range(height) for dx, dy in ((1, 0), (0, 1)) if x + dx < width and y + dy < height}


class Divide(unittest.TestCase):
    def test_halves_have_the_same_weight_and_a_short_border(self):
        of = divide.split([1] * 24, grid(6, 4), 2)
        self.assertEqual(sum(of), 12)
        # Four squares high, so the border is four long
        self.assertEqual(sum(of[a] != of[b] for a, b in grid(6, 4)), 4)

    def test_a_city_can_be_as_much_as_the_country_around_it(self):
        weights = [1] * 24
        weights[0] = 20
        of = divide.split(weights, grid(6, 4), 2)
        self.assertLess(abs(sum(w for w, g in zip(weights, of) if g) - 22), 4)

    def test_an_island_goes_to_a_part(self):
        self.assertEqual(set(divide.split([5, 5, 1], {(0, 1): 1.0}, 2)), {0, 1})

    def test_makes_the_features_of_the_parts(self):
        # Bologna and Ferrara in the north, and Florence in the south
        pieces = [("IT-FE", box(11.3, 44.7, 12, 45)), ("IT-BO", box(11, 44.3, 12, 44.7)), ("IT-FI", box(11, 43.5, 12, 44)), ("IT-X", box(11, 44, 12, 44.3))]
        places = np.array([[44.8, 11.6]] * 50 + [[44.5, 11.3]] * 50 + [[43.77, 11.25]] * 100)
        feature = {"type": "Feature", "properties": {"id": "middle", "name": "The Middle", "country": "Italy", "borders": ["Middle"]}, "geometry": None}
        parts, shares = divide.divide(feature, pieces, places, 2)
        by = {tuple(sorted(f["properties"]["provinces"])): f["properties"] for f in parts}
        south = next(p for codes, p in by.items() if "IT-FI" in codes)
        north = next(p for codes, p in by.items() if "IT-BO" in codes)
        self.assertIn("IT-FE", north["provinces"])
        self.assertEqual((north["name"], north["id"], north["region"], north["borders"]), ("Bologna and Ferrara", "the-middle-bologna-and-ferrara", "The Middle", ["Middle"]))
        self.assertIn("Firenze", south["name"])
        self.assertAlmostEqual(sum(shares), 1)

    def test_every_region_has_an_id_of_its_own(self):
        with open(regions.FILE) as f:
            ids = [f["properties"]["id"] for f in json.load(f)["features"]]
        self.assertEqual(len(ids), len(set(ids)))


if __name__ == "__main__":
    unittest.main()
