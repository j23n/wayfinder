"""What places.py takes from OpenStreetMap, with a small made-up file. It needs `pip install osmium`, which CI doesn't have."""
import contextlib
import io
import os
import sqlite3
import sys
import tempfile
import unittest
from importlib.util import find_spec

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
AREA = {"bbox": [12.0, 41.0, 12.1, 41.1], "country": "Italy"}


class File:
    """An OpenStreetMap file in XML."""
    def __init__(self):
        self.nodes, self.ways = [], []

    @staticmethod
    def tags(tags):
        return "".join(f'<tag k="{k}" v="{v}"/>' for k, v in tags.items())

    def node(self, lon, lat, **tags):
        self.nodes.append(f'<node id="{len(self.nodes) + 1}" version="1" lat="{lat}" lon="{lon}">{self.tags(tags)}</node>')
        return len(self.nodes)

    def way(self, points, **tags):
        ids = [self.node(*p) for p in points]
        if len(points) > 2:
            ids.append(ids[0])
        self.ways.append(f'<way id="{len(self.ways) + 1}" version="1">{"".join(f"<nd ref={chr(34)}{i}{chr(34)}/>" for i in ids)}{self.tags(tags)}</way>')

    def square(self, lon, lat, size, **tags):
        self.way([(lon, lat), (lon + size, lat), (lon + size, lat + size), (lon, lat + size)], **tags)

    def write(self, path):
        with open(path, "w") as f:
            f.write(f'<osm version="0.6">{"".join(self.nodes + self.ways)}</osm>')


@unittest.skipUnless(find_spec("osmium"), "osmium isn't here")
class Places(unittest.TestCase):
    def build(self, file):
        import places
        with tempfile.TemporaryDirectory() as folder, contextlib.redirect_stdout(io.StringIO()):
            file.write(os.path.join(folder, "a.osm"))
            places.build(os.path.join(folder, "a.osm"), AREA, os.path.join(folder, "places.sqlite"))
            db = sqlite3.connect(os.path.join(folder, "places.sqlite"))
            found = {name: more for name, *more in db.execute("SELECT name, kind, city, flags FROM place")}, db.execute("SELECT number FROM number ORDER BY number").fetchall()
            db.close()
        return found

    def test_finds_places_streets_and_addresses(self):
        import places
        f = File()
        f.square(12.0, 41.0, 0.05, boundary="administrative", admin_level="8", name="Westtown")
        f.node(12.09, 41.05, place="town", name="Easttown")
        f.square(12.02, 41.02, 0.01, leisure="park", name="Green Park")
        f.node(12.025, 41.025, amenity="cafe", name="Park Cafe")
        f.way([(12.08, 41.0), (12.08, 41.09)], highway="primary")  # Loud, and without a name
        f.node(12.0801, 41.05, amenity="cafe", name="Road Cafe")
        f.way([(12.06, 41.0), (12.06, 41.09)], waterway="river")
        f.node(12.0601, 41.05, amenity="cafe", name="River Cafe")
        f.way([(12.03, 41.04), (12.04, 41.04)], highway="residential", name="Via Uno")
        f.square(12.035, 41.0401, 0.0001, building="yes", **{"addr:street": "Via Uno", "addr:housenumber": "7"})
        f.square(12.01, 41.01, 0.0001, building="yes", name="Plain House")
        f.square(12.011, 41.011, 0.0005, building="cathedral", name="Duomo")
        f.square(12.012, 41.012, 0.0005, building="yes", tourism="museum", name="Museo")
        f.node(12.5, 41.05, amenity="cafe", name="Far Cafe")
        found, numbers = self.build(f)
        self.assertEqual(found, {
            "Green Park": ["park", "Westtown", places.IN_PARK | places.QUIET], "Park Cafe": ["cafe", "Westtown", places.IN_PARK | places.QUIET],
            "Road Cafe": ["cafe", "Easttown", 0], "River Cafe": ["cafe", "Easttown", places.NEAR_WATER | places.QUIET],
            "Duomo": ["church", "Westtown", places.QUIET], "Museo": ["museum", "Westtown", places.QUIET],
            "Easttown": ["place:town", "", 0], "Via Uno": ["street", "Westtown", 0]})
        self.assertEqual(numbers, [("7",)])

    def test_an_area_without_places(self):
        f = File()
        f.way([(12.03, 41.04), (12.04, 41.04)], highway="residential", name="Via Uno")
        self.assertEqual(self.build(f), ({"Via Uno": ["street", "", 0]}, []))


if __name__ == "__main__":
    unittest.main()
