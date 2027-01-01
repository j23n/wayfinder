"""What places.py takes from OpenStreetMap and what trim.py leaves of a drawn map, with small made-up files."""
import contextlib
import gzip
import io
import json
import os
import shutil
import sqlite3
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import places
import trim

AREA = {"bbox": [12.0, 41.0, 12.1, 41.1], "country": "Italy"}


class File:
    """An OpenStreetMap file in XML."""
    def __init__(self):
        self.nodes, self.ways, self.relations = [], [], []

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

    def relation(self, ways, **tags):
        self.relations.append(f'<relation id="{len(self.relations) + 1}" version="1">{"".join(f"<member type={chr(34)}way{chr(34)} ref={chr(34)}{w}{chr(34)} role={chr(34)}{chr(34)}/>" for w in ways)}{self.tags(tags)}</relation>')

    def write(self, path):
        with open(path, "w") as f:
            f.write(f'<osm version="0.6">{"".join(self.nodes + self.ways + self.relations)}</osm>')


@unittest.skipUnless(shutil.which("cmake"), "cmake isn't here to build pipeline/native")
class Places(unittest.TestCase):
    def build(self, file):
        with tempfile.TemporaryDirectory() as folder, contextlib.redirect_stdout(io.StringIO()):
            file.write(os.path.join(folder, "a.osm"))
            places.build(os.path.join(folder, "a.osm"), AREA, os.path.join(folder, "places.sqlite"))
            db = sqlite3.connect(os.path.join(folder, "places.sqlite"))
            found = {name: more for name, *more in db.execute("SELECT name, kind, city, flags FROM place")}, db.execute("SELECT number FROM number ORDER BY number").fetchall()
            db.close()
        return found

    def test_finds_places_streets_and_addresses(self):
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

    def kinds(self, file):
        """The places with an article: their kind and Wikidata's ID."""
        with tempfile.TemporaryDirectory() as folder, contextlib.redirect_stdout(io.StringIO()):
            file.write(os.path.join(folder, "a.osm"))
            places.build(os.path.join(folder, "a.osm"), AREA, os.path.join(folder, "places.sqlite"))
            db = sqlite3.connect(os.path.join(folder, "places.sqlite"))
            found = sorted((name, kind, json.loads(tags).get("wikidata", "") if tags else "") for name, kind, tags in db.execute("SELECT name, kind, tags FROM place"))
            self.links = {a: kind for a, kind in db.execute("SELECT wikidata, kind FROM article JOIN place ON place = id")}
            db.close()
        return found

    def test_something_with_an_article_is_a_place(self):
        """The kinds of things that are worth a page all over the world."""
        things = {
            "Burj Khalifa": ("building", dict(building="skyscraper")), "Hawa Mahal": ("castle", dict(building="palace")),
            "Great Wall": ("ruins", dict(barrier="city_wall")), "Borobudur": ("church", dict(building="temple")),
            "Hoover Dam": ("dam", dict(waterway="dam")), "Yellowstone": ("national_park", dict(boundary="national_park", leisure="nature_reserve")),
            "Serengeti": ("reserve", dict(boundary="protected_area")), "Robben Island": ("island", dict(place="island")),
            "Halong Bay": ("coast", dict(natural="bay")), "Copper Canyon": ("landscape", dict(natural="valley")),
            "Perito Moreno": ("landscape", dict(natural="glacier")), "CN Tower": ("landmark", dict(man_made="communications_tower")),
            "Sensoji": ("ruins", dict(historic="wayside_place", building="yes"))}
        f = File()
        for i, (name, (_, tags)) in enumerate(things.items()):
            f.square(12.001 + 0.005 * i, 41.01, 0.001, name=name, wikidata=f"Q{i + 1}", **tags)
        for i, (name, tags) in enumerate({"Mount Fuji": dict(natural="volcano"), "Cape Point": dict(natural="cape"), "Cordouan": dict(man_made="lighthouse")}.items()):
            f.node(12.001 + 0.005 * i, 41.03, name=name, wikidata=f"Q{i + 21}", **tags)
        # None of these is a sight, or it has no article
        f.square(12.001, 41.05, 0.001, building="office", office="company", name="A Company", wikidata="Q31")
        f.square(12.01, 41.05, 0.001, building="yes", name="Plain House")
        f.square(12.02, 41.05, 0.001, building="yes", wikidata="Q33")
        f.square(12.03, 41.05, 0.001, building="no", name="Gone", wikidata="Q34")
        self.assertEqual(self.kinds(f), sorted([(n, k, f"Q{i + 1}") for i, (n, (k, _)) in enumerate(things.items())]
                                              + [("Cape Point", "coast", "Q22"), ("Cordouan", "lighthouse", "Q23"), ("Mount Fuji", "peak", "Q21")]))

    def test_an_airport_is_at_its_largest_terminal(self):
        airports = [{"osm": f"w{i}", "lat": 41.0, "lon": 12 + i / 20, "size": 4e6} for i in range(3)]
        terminals = [{"osm": f"w{10 + i}", "lat": lat, "lon": lon, "size": size} for i, (lat, lon, size) in enumerate([(41.01, 12.0, 3000), (41.01, 12.01, 9000), (41.001, 12.051, 500), (41.2, 12.1, 9000)])]
        places.at_terminals(airports, terminals, 84000, 110574)
        self.assertEqual([(a["lat"], a["lon"]) for a in airports], [(41.01, 12.01), (41.001, 12.051), (41.0, 12.1)], "the third has none")

    def test_a_terminal_without_a_name_moves_its_airport(self):
        file = File()
        file.square(12.02, 41.02, 0.02, aeroway="aerodrome", name="Aeroporto")
        file.square(12.021, 41.021, 0.001, aeroway="terminal", building="yes")
        with tempfile.TemporaryDirectory() as folder, contextlib.redirect_stdout(io.StringIO()):
            file.write(os.path.join(folder, "a.osm"))
            places.build(os.path.join(folder, "a.osm"), AREA, os.path.join(folder, "places.sqlite"))
            db = sqlite3.connect(os.path.join(folder, "places.sqlite"))
            found = db.execute("SELECT name, lat, lon FROM place WHERE kind = 'airport'").fetchall()
            db.close()
        self.assertEqual([(name, int(lat * 1000), int(lon * 1000)) for name, lat, lon in found], [("Aeroporto", 41021, 12021)])

    def test_an_airport_that_is_there_twice(self):
        file = File()
        file.square(12.02, 41.02, 0.02, aeroway="aerodrome", name="Aeroporto", iata="XYZ")
        file.node(12.0301, 41.0301, aeroway="aerodrome", name="Aeroporto")
        file.square(12.031, 41.021, 0.001, aeroway="terminal", name="Aeroporto")
        with tempfile.TemporaryDirectory() as folder, contextlib.redirect_stdout(io.StringIO()):
            file.write(os.path.join(folder, "a.osm"))
            places.build(os.path.join(folder, "a.osm"), AREA, os.path.join(folder, "places.sqlite"))
            with contextlib.closing(sqlite3.connect(os.path.join(folder, "places.sqlite"))) as db:
                found = db.execute("SELECT name, lat, lon FROM place WHERE kind = 'airport'").fetchall()
        self.assertEqual([(name, int(lat * 1000), int(lon * 1000)) for name, lat, lon in found], [("Aeroporto", 41021, 12031)])

    def test_a_ferry_stop_is_not_a_sight(self):
        f = File()
        # Venice's piers have entries in Wikidata
        f.node(12.05, 41.05, amenity="ferry_terminal", ferry="yes", name="Rialto B", public_transport="station", wikidata="Q1")
        f.node(12.06, 41.05, amenity="taxi", taxi_vehicle="motorboat")
        f.node(12.07, 41.05, amenity="taxi", name="Cab")
        self.assertEqual(self.kinds(f), [("", "water_taxi", ""), ("Cab", "taxi", ""), ("Rialto B", "ferry_stop", "Q1")])

    def test_a_line_is_one_place(self):
        """A river, a bridge and a famous street are many ways. The river's place is close to the largest town."""
        f = File()
        f.node(12.08, 41.08, place="city", name="Bigtown", wikidata="Q1")
        f.way([(12.01, 41.01), (12.03, 41.01)], waterway="river", name="Mekong")
        f.way([(12.07, 41.07), (12.08, 41.07)], waterway="river", name="Mekong", wikipedia="en:Mekong")
        f.relation([1, 2], type="waterway", name="Mekong", wikidata="Q2", wikipedia="en:Mekong")
        f.way([(12.04, 41.04), (12.05, 41.04)], highway="primary", bridge="yes", name="Howrah Bridge", wikidata="Q3")
        f.way([(12.02, 41.02), (12.03, 41.02)], highway="primary", name="Route 66", wikidata="Q4")
        f.way([(12.03, 41.02), (12.031, 41.02)], highway="primary", bridge="yes", name="Creek Bridge", wikidata="Q4")
        f.way([(12.05, 41.05), (12.06, 41.05)], railway="rail", bridge="yes", name="Tokaido Line", wikidata="Q5")
        self.assertEqual(self.kinds(f), [("Bigtown", "place:city", "Q1"), ("Creek Bridge", "street", ""), ("Howrah Bridge", "bridge", "Q3"), ("Howrah Bridge", "street", ""),
                                         ("Mekong", "river", "Q2"), ("Route 66", "street", "Q4")])

    def test_a_district_or_square_is_there_once(self):
        f = File()
        f.node(12.02, 41.02, place="suburb", name="Harlem")
        f.square(12.01, 41.01, 0.02, place="suburb", name="Harlem", wikidata="Q1")
        f.square(12.05, 41.05, 0.001, place="square", name="Times Square", wikidata="Q2")
        f.square(12.06, 41.05, 0.001, place="square", tourism="attraction", name="Red Square", wikidata="Q3")
        f.node(12.0501, 41.0501, highway="bus_stop", name="Times Square", wikidata="Q2")
        self.assertEqual(self.kinds(f), [("Harlem", "place:suburb", "Q1"), ("Red Square", "attraction", "Q3"), ("Times Square", "bus_stop", "Q2"), ("Times Square", "place:square", "Q2")])
        self.assertEqual(self.links, {"Q1": "place:suburb", "Q2": "place:square", "Q3": "attraction"})

    def test_a_small_basin_is_only_a_place_as_a_fountain(self):
        f = File()
        f.square(12.01, 41.01, 0.0001, natural="water", name="A Pond")
        f.square(12.02, 41.01, 0.0001, natural="water", amenity="fountain", name="Fountain of the Four Rivers")
        self.assertEqual([k[:2] for k in self.kinds(f)], [("Fountain of the Four Rivers", "fountain")])

    def test_a_file_that_cannot_be_read_stops_the_build(self):
        with self.assertRaises(places.subprocess.CalledProcessError), contextlib.redirect_stderr(io.StringIO()):
            places.read("/nowhere.osm.pbf", (0, 0, 1, 1, 1, 1), None)

    def test_an_area_without_places(self):
        f = File()
        f.way([(12.03, 41.04), (12.04, 41.04)], highway="residential", name="Via Uno")
        self.assertEqual(self.build(f), ({"Via Uno": ["street", "", 0]}, []))


# Just enough of the vector tiles' format

def number(n):
    out = b""
    while n > 127:
        out, n = out + bytes([n & 127 | 128]), n >> 7
    return out + bytes([n])


def field(key, value):
    return number(key << 3) + number(value) if isinstance(value, int) else number(key << 3 | 2) + number(len(value)) + value


def feature(kind, *parts):
    """Lines (2) or rings of an area (3), from points that go right and down from 0 to 4096."""
    out, x, y = b"", 0, 0
    for part in parts:
        for i, (a, b) in enumerate(part):
            if i < 2:
                out += number(9 if i == 0 else len(part) - 1 << 3 | 2)
            out += number((a - x) * 2 if a >= x else (x - a) * 2 - 1) + number((b - y) * 2 if b >= y else (y - b) * 2 - 1)
            x, y = a, b
        out += number(15) if kind == 3 else b""
    return field(2, bytes([0, 0])) + field(3, kind) + field(4, out)


def tile(*features):
    return field(3, field(15, 2) + field(1, b"road") + b"".join(field(2, f) for f in features) + field(3, b"class") + field(4, field(1, b"main")) + field(5, 4096))


@unittest.skipUnless(shutil.which("cmake"), "cmake isn't here to build pipeline/native")
class Trim(unittest.TestCase):
    def trim(self, tiles, *bbox, zoom=1):
        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, "map.mbtiles")
            db = sqlite3.connect(path)
            db.execute("CREATE TABLE tiles(zoom_level, tile_column, tile_row, tile_data)")
            db.executemany("INSERT INTO tiles VALUES(?, ?, ?, ?)", [(zoom, *at, gzip.compress(data)) for at, data in tiles.items()])
            db.commit()
            trim.trim(path, bbox)
            found = {(x, y): gzip.decompress(data) for x, y, data in db.execute("SELECT tile_column, tile_row, tile_data FROM tiles")}
            db.close()
        return found

    def test_cuts_tiles_at_the_border(self):
        """The area is the west half of the northeast tile, and nothing of the northwest one."""
        square = lambda x, y, size: [(x, y), (x + size, y), (x + size, y + size), (x, y + size)]
        whole = feature(3, square(100, 1000, 500))
        found = self.trim({(1, 1): tile(whole, feature(3, square(1548, 1000, 1000)), feature(3, square(3000, 1000, 500))), (0, 1): tile(whole)}, 0, 0, 90, 85.0511)
        self.assertEqual(found, {(1, 1): tile(whole, feature(3, [(2048, 2000), (1548, 2000), (1548, 1000), (2048, 1000)]))})

    def test_a_cut_street_keeps_its_direction(self):
        """Or the arrows of one-way streets would point the wrong way."""
        west, east = [(3000, 500), (1000, 500)], [(1000, 700), (1500, 900), (3000, 900)]
        back = [(1000, 1200), (3000, 1200), (3000, 1300), (1000, 1300)]
        found = self.trim({(1, 1): tile(feature(2, west), feature(2, east), feature(2, back))}, 0, 0, 90, 85.0511)
        self.assertEqual(found, {(1, 1): tile(feature(2, [(2048, 500), (1000, 500)]), feature(2, [(1000, 700), (1500, 900), (2048, 900)]),
                                              feature(2, [(2048, 1300), (1000, 1300)], [(1000, 1200), (2048, 1200)]))})

    def test_a_tile_inside_stays_as_it_is(self):
        data = tile(feature(3, [(0, 0), (4096, 4096), (4096, 0), (0, 4096)]))  # Crosses itself
        self.assertEqual(self.trim({(1, 2): data}, -170, -80, 170, 85, zoom=2), {(1, 2): data})


if __name__ == "__main__":
    unittest.main()
