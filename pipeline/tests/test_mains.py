"""Tests of pipeline/mains.py: which sights, stations and neighborhoods are on the map when someone zooms out."""
import contextlib
import json
import os
import sqlite3
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import mains
import pictures

ROME = 41.9, 12.49


def east(points, zoom, of=ROME):
    """A place that is that many points on the screen to the east."""
    return of[0], of[1] + points * 360 / (512 * 2 ** zoom)


class TestMains(unittest.TestCase):
    def choose(self, **places):
        """Each place has its views, its kind and its point."""
        return mains.choose({id: (kind, *at) for id, (_, kind, at) in places.items()}, {id: views for id, (views, *_) in places.items()})

    def test_the_best_known_come_first(self):
        found = self.choose(famous=(300_000, "attraction", ROME), church=(40_000, "attraction", east(25, 10)), castle=(4_000, "castle", (42.5, 12.0)), chapel=(500, "attraction", (42.5, 13.0)))
        self.assertEqual(found, {"famous": 10, "church": 11, "castle": 12})

    def test_well_known_sights_may_be_closer(self):
        self.assertEqual(self.choose(a=(3_000_000, "attraction", ROME), b=(2_000_000, "attraction", east(45, 10)), c=(31_000, "attraction", east(-45, 10)))["b"], 10)
        self.assertEqual(self.choose(a=(3_000_000, "attraction", ROME), c=(31_000, "attraction", east(-45, 10)))["c"], 11)

    def test_a_station_comes_before_the_church_at_its_entrance(self):
        found = self.choose(station=(110_000, "station", ROME), church=(150_000, "attraction", east(10, 10)), colosseum=(3_000_000, "ruins", east(-30, 10)))
        self.assertEqual(found, {"station": 10, "colosseum": 10, "church": 12})

    def test_a_city_has_its_main_station_first(self):
        found = self.choose(hauptbahnhof=(127_000, "station", (48.1407, 11.5569)), oktoberfest=(917_000, "attraction", (48.1315, 11.5498)))
        self.assertEqual(found, {"hauptbahnhof": 10, "oktoberfest": 11})

    def test_a_building_needs_more_readers(self):
        self.assertEqual(self.choose(reactor=(15_000, "building", ROME), institute=(8_000, "landmark", (42.5, 12.0)), park=(15_000, "park", (42.5, 13.0))), {"reactor": 11, "park": 10})

    def test_an_organization_is_no_sight(self):
        here = {"P625", "P131"}
        self.assertTrue(mains.is_main("attraction", here))
        self.assertTrue(mains.is_main("museum", here | {"P159", "P452"}))
        self.assertTrue(mains.is_main("building", here))
        self.assertFalse(mains.is_main("building", here | {"P159"}))
        self.assertFalse(mains.is_main("attraction", {"P159", "P131"}))
        self.assertFalse(mains.is_main("church", here | {"P1082"}))
        self.assertFalse(mains.is_main("landmark", here | {"P31=Q594128"}))

    def test_a_metro_station_is_no_main_station(self):
        self.assertFalse(mains.is_main("station", {"P31=Q928830"}))
        self.assertTrue(mains.is_main("station", {"P31=Q928830", "P31=Q55488"}))
        self.assertTrue(mains.is_main("station", set()))
        self.assertFalse(mains.is_main("station", set(), True))
        self.assertTrue(mains.is_main("station", {"P31=Q55488"}, True))

    def test_a_neighborhood_has_no_sign_that_needs_room(self):
        self.assertEqual(self.choose(sight=(300_000, "attraction", ROME), quarter=(20_000, "place:quarter", ROME), other=(16_000, "place:suburb", east(50, 11))), {"sight": 10, "quarter": 11, "other": 12})

    def test_neighbors_across_a_line_of_cells(self):
        line = 41.9, 12.5
        self.assertEqual(self.choose(a=(300_000, "attraction", east(1, 10, line)), b=(31_000, "attraction", east(-15, 10, line))), {"a": 10, "b": 12})

    def test_finds_them_in_the_places(self):
        rows = [("n1", "Roma Termini", "station", ROME), ("n2", "Termini", "station", (41.95, 12.6)), ("r3", "Trastevere", "place:neighbourhood", (41.88, 12.47)),
                ("w4", "Somebody's house", "attraction", (41.7, 12.2)), ("w5", "Terme di Caracalla", "ruins", (41.878, 12.492)), ("w6", "Ospedale", "hospital", (41.6, 12.2)),
                ("w7", "Castello", "castle", (41.5, 12.2)), ("r8", "Birreria", "attraction", (41.5, 12.9)), ("r9", "Piazza Navona", "place:square", (41.899, 12.473))]
        with tempfile.TemporaryDirectory() as folder:
            path, store = (os.path.join(folder, name) for name in ("places.sqlite", "store.sqlite"))
            with contextlib.closing(sqlite3.connect(path)) as db:
                db.executescript("CREATE TABLE place(id INTEGER PRIMARY KEY, osm TEXT, name TEXT, kind TEXT, lat REAL, lon REAL, tags TEXT); CREATE TABLE article(wikidata TEXT PRIMARY KEY, place INTEGER)")
                for i, (osm, name, kind, at) in enumerate(rows, 1):
                    db.execute("INSERT INTO place VALUES(?,?,?,?,?,?,?)", (i, osm, name, kind, *at, '{"access":"private"}' if name == "Castello" else ""))
                    db.execute("INSERT INTO article VALUES(?,?)", (f"Q{i}", i))
                db.commit()
            with pictures.store(store) as db:
                # An entry about a person
                db.execute("INSERT INTO entry(wikidata, day, claims) VALUES('Q4', '2027-01-01', ?)", ("P31=Q5",))
                db.commit()
            asked = set()

            def ask(params):
                asked.update(ids := params["ids"].split("|"))
                return {id: {"claims": {"P159": []} if id == "Q8" else {"P625": []}} for id in ids}
            found = mains.find(path, metro={"n2"}, views={f"Q{i}": 100_000 for i in range(1, 10)}, store=store, ask=ask)
            self.assertEqual(asked, {"Q1", "Q2", "Q3", "Q5", "Q8", "Q9"})
            self.assertEqual({m["osm"]: m["from"] for m in found}, {"n1": 10, "r3": 11, "w5": 10, "r9": 12})
            self.assertEqual({m["known"] for m in found}, {50})
            self.assertEqual(mains.lua(found), 'MAIN={["n1"]=true,["w5"]=true}\nMAIN_NAMES={["r3"]=true,["r9"]=true}\n')

            mains.write_layers(found, folder, drawn=["n1"])
            layers = {}
            for layer in ("poi", "place"):
                for zoom in mains.ZOOMS:
                    with open(os.path.join(folder, f"mains-{layer}-{zoom}.geojson")) as f:
                        layers[layer, zoom] = [feature["properties"] for feature in json.load(f)["features"]]
            self.assertEqual(sorted(p["osm"] for p in layers["poi", 10]), ["n1", "w5"])
            self.assertEqual([p.get("dot") for p in sorted(layers["poi", 10], key=lambda p: p["osm"])], ["1", None])
            self.assertEqual(layers["place", 11], [{"class": "neighbourhood", "rank": 6, "people": 0, "name": "Trastevere", "from": 11, "known": 50}])


if __name__ == "__main__":
    unittest.main()
