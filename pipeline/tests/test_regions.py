import contextlib
import io
import json
import os
import sys
import tempfile
import unittest
import unittest.mock

from shapely.geometry import MultiPolygon, box, mapping, shape
from shapely.ops import unary_union

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import regions


def feature(id, country, border, *borders):
    return {"type": "Feature", "properties": {"id": id, "name": id, "country": country, "timezone": "Europe/Rome", "borders": list(borders) or [id]}, "geometry": border and mapping(border)}


class Steady(unittest.TestCase):
    def test_fits_new_shapes_to_one_that_stays(self):
        # The border that stays bulges to the east by 0.02 in the south, and to the west in the north
        stays = unary_union([box(0, 0, 1.02, 0.5), box(0, 0.5, 0.98, 1)])
        new = [box(1, 0, 2, 0.7), box(1, 0.7, 2, 1)]
        a, b, c = regions.steady([stays, *new], {0}, box(0, 0, 2, 1))
        self.assertTrue(a.equals(stays))
        self.assertAlmostEqual(unary_union([a, b, c]).area, 2)
        self.assertAlmostEqual(a.area + b.area + c.area, 2)  # Nothing is in two of them
        self.assertEqual(c.bounds, (0.98, 0.5, 2, 1))  # It gets all of the gap, because it has the longer border with it

    def test_leaves_the_sea_alone(self):
        # The land goes a little further than the simpler shape at the coast in the east
        a, b = regions.steady([box(0, 0, 1, 1), box(1, 0, 1.9, 1)], {0}, box(0, 0, 2, 1))
        self.assertTrue(b.equals(box(1, 0, 1.9, 1)) or b.area < 1.0001)


class Whole(unittest.TestCase):
    def test_gives_a_sliver_to_the_shape_around_it(self):
        sliver = box(1.5, 0.5, 1.502, 0.502)
        west, east = MultiPolygon([box(0, 0, 1, 1), sliver]), box(1, 0, 2, 1).difference(sliver)
        a, b = regions.whole([west, east])
        self.assertTrue(a.equals(box(0, 0, 1, 1)) and b.equals(box(1, 0, 2, 1)))

    def test_leaves_an_island_and_what_stays(self):
        island = box(-0.5, 0, -0.498, 0.002)
        west = MultiPolygon([box(0, 0, 1, 1), island])
        self.assertTrue(regions.whole([west, box(1, 0, 2, 1)])[0].equals(west))
        sliver = box(1.5, 0.5, 1.502, 0.502)
        west = MultiPolygon([box(0, 0, 1, 1), sliver])
        self.assertTrue(regions.whole([west, box(1, 0, 2, 1).difference(sliver)], {0})[0].equals(west))


class Codes(unittest.TestCase):
    def test_knows_provinces_and_districts(self):
        for tags, code in (({"ISO3166-2": "IT-BZ", "ref:at:gkz": "7"}, "IT-BZ"), ({"ISO3166-1": "LI"}, "LI"), ({"ref:at:gkz": "707"}, "AT-707"),
                           ({"de:amtlicher_gemeindeschluessel": "09762000"}, "DE-09762000"), ({"swisstopo:BEZIRKSNUM": "1846"}, "CH-1846"), ({"name": "Lienz"}, None)):
            self.assertEqual(regions.code_of(tags), code)


class Main(unittest.TestCase):
    def run_it(self, features, comaps, *names, codes={}):
        with tempfile.TemporaryDirectory() as work:
            file = os.path.join(work, "regions.geojson")
            for name, b in comaps.items():
                with open(os.path.join(work, name + ".poly"), "w") as f:
                    f.write(name + "\n1\n" + "".join(f"  {x} {y}\n" for x, y in b.exterior.coords) + "END\nEND\n")
            with unittest.mock.patch.object(regions, "FILE", file), unittest.mock.patch.object(regions, "provinces", lambda path, wanted: {c: codes[c] for c in wanted}), \
                    unittest.mock.patch.object(sys, "argv", ["regions.py", work, "none", *names]), contextlib.redirect_stdout(io.StringIO()):
                regions.save(features)
                regions.main()
                with open(file) as f:
                    return {f["properties"]["id"]: f for f in json.load(f)["features"]}

    def setUp(self):
        self.comaps = {"west": box(10, 44, 11, 45), "south": box(11, 44, 12, 44.5), "north": box(11, 44.5, 12, 45)}
        # It was simplified in another way before
        self.west = box(10, 44, 11.001, 45)

    def test_keeps_the_neighbor_of_a_new_region(self):
        west = feature("west", "Italy", self.west)
        found = self.run_it([west, feature("south", "Italy", None), feature("north", "Austria", None)], self.comaps)
        self.assertEqual(found["west"], json.loads(json.dumps(west)))
        south, north = shape(found["south"]["geometry"]), shape(found["north"]["geometry"])
        self.assertAlmostEqual(south.intersection(self.west).area + north.intersection(self.west).area, 0)
        self.assertAlmostEqual(unary_union([self.west, south, north]).area, 2, places=3)

    def test_works_out_those_that_are_named(self):
        every = [feature("west", "Italy", self.west), feature("south", "Italy", box(11.001, 44, 12, 44.4)), feature("north", "Austria", box(11.001, 44.4, 12, 45))]
        found = self.run_it(every, self.comaps, "Austria")
        self.assertEqual([found[i] == json.loads(json.dumps(f)) for i, f in zip(("west", "south"), every)], [True, True])
        # The south keeps its border at 44.4, though CoMaps has it at 44.5
        self.assertAlmostEqual(shape(found["north"]["geometry"]).bounds[1], 44.4, places=3)
        found = self.run_it(every, self.comaps, "--all")
        self.assertAlmostEqual(shape(found["west"]["geometry"]).bounds[2], 11, places=3)

    def test_says_when_there_is_nothing_to_do_or_no_such_region(self):
        every = [feature("west", "Italy", self.west), feature("south", "Italy", box(11.001, 44, 12, 44.5))]
        for names in ((), ("Narnia",)):
            with self.assertRaises(SystemExit):
                self.run_it(every, self.comaps, *names)

    def test_takes_the_parts_of_a_region_as_new(self):
        # divide.py gives them the shape of the whole region
        whole = box(10, 44, 11, 45)
        every = [feature("a", "Italy", whole, "west"), feature("b", "Italy", whole, "west"), feature("south", "Italy", box(11, 44, 12, 45))]
        self.assertEqual(regions.chosen(every, []), {0, 1})

    def test_keeps_neighbors_that_are_parts(self):
        codes = {"A": box(10, 44, 11, 44.5), "B": box(10, 44.5, 11, 45)}
        every = [feature("a", "Italy", codes["A"], "west"), feature("b", "Italy", codes["B"], "west"), feature("south", "Austria", None), feature("north", "Austria", None)]
        for f, code in zip(every, "AB"):
            f["properties"]["provinces"] = [code]
        found = self.run_it(every, self.comaps)
        self.assertEqual([found[i] for i in "ab"], json.loads(json.dumps(every[:2])))
        self.assertAlmostEqual(shape(found["south"]["geometry"]).area, 0.5, places=3)

    def test_gives_a_region_a_province_that_comaps_has_elsewhere(self):
        south = feature("south", "Austria", None)
        south["properties"]["takes"] = ["S"]
        found = self.run_it([feature("west", "Italy", None), south, feature("north", "Austria", None)], self.comaps, codes={"S": box(10.8, 44, 12, 44.5)})
        self.assertEqual([round(shape(found[i]["geometry"]).area, 2) for i in ("west", "south", "north")], [0.9, 0.6, 0.5])


if __name__ == "__main__":
    unittest.main()
