"""Where roads cross the border between two regions, with a small made-up file, and how long a car takes between such points."""
import base64
import os
import sqlite3
import sys
import tempfile
import unittest
from importlib.util import find_spec

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [os.path.dirname(HERE), HERE]
import crossings
from test_places import File

HAS_TOOLS = all(map(find_spec, ("numpy", "osmium", "shapely", "valhalla")))
if HAS_TOOLS:
    from shapely.geometry import box
    WEST, EAST = {"id": "west", "border": box(12.0, 41.0, 12.1, 41.1)}, {"id": "east", "border": box(12.1, 41.0, 12.2, 41.1)}
MOTORWAY, PRIMARY, PATH, FERRY = (crossings.ROADS.index(k) for k in ("motorway", "primary", "path", "ferry"))


@unittest.skipUnless(HAS_TOOLS, "needs the Python packages in pipeline/README.md")
class TestCrossings(unittest.TestCase):
    def find(self, file, area=None):
        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, "area.osm")
            file.write(path)
            return crossings.find(path, area or WEST, [WEST, EAST, {"id": "town", "bbox": [12.0, 41.0, 12.2, 41.1]}])

    def test_finds_where_roads_cross(self):
        f = File()
        f.way([(12.05, 41.01), (12.15, 41.01)], highway="motorway")
        f.way([(12.15, 41.02), (12.05, 41.02)], highway="motorway_link")
        f.way([(12.05, 41.03), (12.15, 41.03)], highway="primary")
        f.way([(12.05, 41.04), (12.15, 41.04)], highway="footway")
        f.way([(12.05, 41.05), (12.15, 41.05)], route="ferry")
        # These stay on one side, aren't open or aren't roads
        f.way([(12.05, 41.06), (12.09, 41.06)], highway="primary")
        f.way([(12.05, 41.07), (12.15, 41.07)], highway="service", access="private")
        f.way([(12.05, 41.08), (12.15, 41.08)], waterway="river")
        west = self.find(f)
        self.assertEqual(west, [("east", MOTORWAY, crossings.OUT, 41.01, 12.1), ("east", MOTORWAY, crossings.IN, 41.02, 12.1), ("east", PRIMARY, crossings.BOTH, 41.03, 12.1),
                                ("east", PATH, crossings.BOTH, 41.04, 12.1), ("east", FERRY, crossings.BOTH, 41.05, 12.1)])
        # The other map has the same points, seen from there
        other = {crossings.BOTH: crossings.BOTH, crossings.OUT: crossings.IN, crossings.IN: crossings.OUT}
        self.assertEqual(sorted(self.find(f, EAST)), sorted(("west", road, other[way], lat, lon) for _, road, way, lat, lon in west))
        self.assertEqual(self.find(f, {"id": "town", "bbox": [12.0, 41.0, 12.2, 41.1]}), [])

    def test_manifest_has_main_roads_once(self):
        at = lambda lat, road=PRIMARY, way=crossings.BOTH: ("east", road, way, lat, 12.1)
        points = [at(41.01), at(41.011), at(41.012, way=crossings.OUT), at(41.05), at(41.05, PATH)]
        self.assertEqual(crossings.main(points), [at(41.01), at(41.012, way=crossings.OUT), at(41.05)])

    def test_says_how_long_a_car_takes(self):
        tar = os.path.join(os.path.dirname(os.path.dirname(HERE)), "TestMaps/bologna/routing.tar")
        # Three places in Bologna, and one in the sea
        points = [("x", PRIMARY, way, lat, lon) for way, lat, lon in ((crossings.IN, 44.50, 11.33), (crossings.BOTH, 44.48, 11.36), (crossings.OUT, 44.52, 11.35), (crossings.BOTH, 44.5, 13.5))]
        m = crossings.minutes(tar, points)
        there = [[m[a * 4 + b] < 255 for b in range(4)] for a in range(4)]
        self.assertEqual(there, [[False, True, True, False], [False, True, True, False], [False] * 4, [False] * 4])
        self.assertTrue(2 < m[1] < 30)
        self.assertEqual(crossings.minutes(tar, []), b"")
        self.assertEqual(len(base64.b64decode(crossings.summary(points, tar)["minutes"])), 16)

    def test_saves_all_with_the_places(self):
        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, "places.sqlite")
            for _ in range(2):
                crossings.save([("east", PATH, crossings.BOTH, 41.04, 12.1)], path)
            db = sqlite3.connect(path)
            self.assertEqual(db.execute("SELECT * FROM crossing").fetchall(), [("east", PATH, 0, 41.04, 12.1)])
            db.close()


if __name__ == "__main__":
    unittest.main()
