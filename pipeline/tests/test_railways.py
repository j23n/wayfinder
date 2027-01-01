"""What railways.py makes of OpenStreetMap's routes, with small made-up ones. `make test-pipeline` runs them."""
import contextlib
import io
import json
import os
import sqlite3
import sys
import tempfile
import unittest
import zipfile

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import railways

STEP = 0.001  # About 111 m to the north
SIDE = 0.0001  # About 8 m to the east


def up(a, b, lon=12.05):
    """A track to the north or south, between two numbers of steps."""
    return [(lon, round(41 + STEP * i, 6)) for i in (range(a, b + 1) if a < b else range(a, b - 1, -1))]


def east(a, b, lat):
    return [(round(12.05 + STEP * i, 6), lat) for i in range(a, b + 1)]


class World:
    """Some tracks and stops, and the routes on them."""

    def __init__(self):
        self.relations, self.ways, self.stops, self.places, self.piers = {}, {}, {}, {}, {}

    def line(self, id, tracks, stops, **tags):
        members = []
        for name, point in stops:
            n = len(self.stops) + 1
            self.stops["n", n] = name, point
            members.append(("n", n, "stop"))
        for track in tracks:
            self.ways[len(self.ways) + 1] = track
            members.append(("w", len(self.ways), ""))
        self.relations[id] = {"type": "route", "route": "subway", "ref": "A", **tags}, members
        return self

    def map(self):
        return railways.Map((self.relations, self.ways, self.stops, self.places, {"roma"}, self.piers, set()))


def at(step, lon=12.05):
    return lon, 41 + STEP * step


class Lines(unittest.TestCase):
    def test_there_and_back_are_one_line(self):
        w = World().line(1, [up(0, 40)], [("South", at(0)), ("Middle", at(20)), ("North", at(40))], to="North", colour="#F68B1F")
        w.line(2, [up(40, 0, 12.05 + SIDE)], [("North", at(40, 12.05 + SIDE)), ("Middle", at(20)), ("South", at(0))], to="South")
        m = w.map()
        self.assertEqual([(l["id"], l["ref"], l["color"]) for l in m.lines], [("r1", "A", "F68B1F")])
        self.assertEqual(len(m.lines[0]["paths"]), 1)
        self.assertEqual([[m.stations[s]["name"] for s in way] for way in m.lines[0]["ways"]], [["South", "Middle", "North"]])
        self.assertEqual({about["slot"] for _, about in m.features()}, {0})

    def test_a_branch_starts_at_the_same_end(self):
        branch = up(0, 20) + east(1, 20, 41 + STEP * 20)
        w = World().line(1, [up(0, 60)], [("South", at(0)), ("Fork", at(20)), ("North", at(60))])
        w.line(2, [branch[::-1]], [("East", branch[-1]), ("Fork", at(20)), ("South", at(0))])
        line = w.map()
        self.assertEqual([[line.stations[s]["name"] for s in way] for way in line.lines[0]["ways"]], [["South", "Fork", "North"], ["South", "Fork", "East"]])
        self.assertEqual(len(line.lines[0]["paths"]), 2)

    def test_lines_on_one_track_lie_side_by_side(self):
        w = World().line(1, [up(0, 60)], [("South", at(0)), ("North", at(60))])
        # It goes the other way, and only as far as the middle
        w.line(2, [up(60, 30, 12.05 + SIDE) + east(1, 30, 41 + STEP * 30)], [("North", at(60)), ("East", (12.08, 41 + STEP * 30))], ref="B", colour="#3783C6")
        m = w.map()
        slots = {}
        for points, about in m.features():
            slots.setdefault(about["ref"], []).append((about["slot"], points))
        # Each is to the right of its own way, so they are on both sides of the track
        a, b = ({s for s, points in slots[ref] if max(p[1] for p in points) > 41 + STEP * 40} for ref in "AB")
        self.assertEqual(a, b)
        self.assertEqual({abs(s) for s in a}, {0.5})
        self.assertEqual(slots["A"][0][0], 0)
        self.assertTrue(len(slots["A"]) > 3, "it moves over in steps")
        marks = {about.get("name"): about for _, about in m.marks()}
        self.assertEqual((marks["North"]["low"], marks["North"]["high"], marks["North"]["lines"]), (-0.5, 0.5, 2))
        self.assertEqual({about["ref"] for _, about in m.badges()}, {"A", "B"})

    def test_regional_trains_are_one_quiet_line_below_the_others(self):
        w = World().line(1, [up(0, 40)], [("South", at(0)), ("North", at(40))], ref="S1", route="train")
        w.line(2, [up(0, 40, 12.05 + SIDE)], [("South", at(0)), ("North", at(40))], ref="S2", route="train")
        for n in range(3, 8):
            w.line(n, [up(0, 80, 12.05 - SIDE)], [("South", at(0)), ("Far", at(80))], ref=f"RB {n}", route="train", colour="#ff0000")
        m = w.map()
        slots = {(about["ref"], about["mode"], abs(about["slot"])) for _, about in m.features()}
        self.assertEqual(slots, {("S1", "train", 0.5), ("S2", "train", 0.5), *((f"RB {n}", "regional", 0) for n in range(3, 8))})
        south, far = (next(s for s in m.stations if s["name"] == name) for name in ("South", "Far"))
        self.assertEqual([(p["low"], p["high"]) for s in (south, far) for p in s["parts"]], [(-0.5, 0.5), (0, 0)])
        self.assertEqual(len(south["lines"]), 7)

    def test_who_is_regional(self):
        train = lambda **tags: [{"route": "train", **tags}]
        for tags in (train(ref="RB16", colour="#ff0000"), train(ref="RE 2"), train(ref="R4"), train(ref="REG"), train(ref="R4", service="regional"), train(ref="R16", colour="#00ff00")):
            self.assertTrue(railways.is_regional(tags), tags)
        for tags in (train(ref="FL3", colour="#88aca0", service="regional"), train(ref="LEX", service="commuter"), train(ref="S5"), train(ref="R1", colour="#ff0000", service="commuter"), [{"route": "light_rail", "ref": "RB"}]):
            self.assertFalse(railways.is_regional(tags), tags)

    def test_two_cities_have_a_line_1(self):
        w = World().line(1, [up(0, 30)], [("A", at(0)), ("B", at(30))], route="tram", ref="1").line(2, [up(0, 30, 12.3)], [("C", at(0, 12.3)), ("D", at(30, 12.3))], route="tram", ref="1")
        self.assertEqual([l["id"] for l in w.map().lines], ["r1", "r2"])

    def test_what_is_no_line(self):
        fine = {"route": "train", "ref": "FL1"}
        self.assertTrue(railways.is_line(fine))
        for more in ({"service": "long_distance"}, {"service": "long_distance;night"}, {"ref": "REG2377"}, {"ref": ""}, {"route": "bus"}, {"state": "proposed"},
                     {"name": "Frecciarossa Torino - Salerno"}, {"name": "InterCity Notte"}, {"ref": "IC 2"}, {"network": "Intercity"},
                     {"by_night": "only"}, {"description": "Runs to the MVG Museum only on open days of the museum"}):
            self.assertFalse(railways.is_line({**fine, **more}), more)
        for more in ({"name": "FL1 (Orte)"}, {"ref": "Icaro"}, {"name": "En Avant"}, {"network": "City"}):
            self.assertTrue(railways.is_line({**fine, **more}), more)
        # Nobody can take a line without stops
        self.assertEqual(World().line(1, [up(0, 30)], []).map().lines, [])

    def test_a_name_longer_than_the_sign(self):
        self.assertEqual([(railways.short(t), railways.full(t)) for t in ({"ref": "Roma Viterbo (Urbana)"}, {"ref": "A"})], [("Roma Viterbo", "Roma Viterbo (Urbana)"), ("A", None)])

    def test_colors(self):
        self.assertEqual([railways.color({"colour": c}, "") for c in ("#f68b1f", "green", "#abc", "white", "nice", "#FFFFFF")], ["F68B1F", "2E8B3D", "AABBCC", None, None, None])


class Boats(unittest.TestCase):
    """OpenStreetMap often has only a boat's way, and the piers on their own."""

    def world(self, **tags):
        w = World().line(1, [up(0, 20), up(20, 40)], [], route="ferry", ref="4.1", **tags)
        w.piers = {"n1": ('Zattere "B"', at(0.2)), "n2": ("Redentore", at(20)), "n3": ("It only passes this one", at(10)), "n4": ("Lido", at(40))}
        return w

    def test_stops_are_the_piers_where_its_ways_end(self):
        m = self.world().map()
        self.assertEqual([[m.stations[s]["name"] for s in way] for way in m.lines[0]["ways"]], [["Zattere", "Redentore", "Lido"]])
        self.assertEqual((m.lines[0]["mode"], m.boats, m.drawn()), ("ferry", {1, 2}, ["n1", "n2", "n4"]))

    def test_a_pier_without_a_role_is_a_stop(self):
        w = World().line(1, [up(0, 40)], [("Zattere", at(0)), ("Redentore", at(20)), ("Lido", at(40))], route="ferry", ref="6")
        members = w.relations[1][1]
        members[1] = (*members[1][:2], "")
        self.assertEqual([name for name, _ in railways.calls(1, w.relations, w.stops)], ["Zattere", "Redentore", "Lido"])
        w.relations[1][0]["route"] = "subway"
        self.assertEqual([name for name, _ in railways.calls(1, w.relations, w.stops)], ["Zattere", "Lido"])

    def test_a_pier_at_a_station_is_a_place_of_its_own(self):
        w = self.world().line(2, [up(0, 40)], [("Zattere", at(0)), ("Lido", at(40))], ref="M")
        w.places = {"n9": ("Lido", at(40))}
        m = w.map()
        self.assertEqual(sorted((s["name"], s["id"], s["mode"]) for s in m.stations if s["name"] == "Lido"), [("Lido", "n4", "ferry"), ("Lido", "n9", "subway")])
        self.assertEqual({about["slot"] for _, about in m.features()}, {0}, "a metro below the water isn't next to a boat")

    def test_colors(self):
        color = lambda boats, **tags: railways.Map((w := self.world(**tags)) and (w.relations, w.ways, w.stops, w.places, set(), w.piers, set()), boats).lines[0]["color"]
        self.assertEqual([color({"4.1": "E3001B"}, colour="red"), color({"4.1": "E3001B"}), color({"2": "E3001B"})], ["E3000F", "E3001B", railways.COLORS["ferry"]])
        with tempfile.TemporaryDirectory() as folder:
            paths = [os.path.join(folder, name) for name in ("a.zip", "b.zip")]
            for path, rows in zip(paths, ("1,4,E3001B\n2,4,FFFFFF\n3,4,00825B\n5,3,00825B", "3,1000,0054A4\n4,1200,0054A4\n6,4,")):
                with zipfile.ZipFile(path, "w") as z:
                    z.writestr("routes.txt", "route_short_name,route_type,route_color\n" + rows)
            self.assertEqual(railways.boats(paths + ["netex.xml.gz"]), {"1": "E3001B", "4": "0054A4"})

    def test_a_ferry_across_the_sea_is_no_line(self):
        self.assertFalse(railways.is_line({"route": "ferry", "name": "Pula - Venezia"}))


class Stations(unittest.TestCase):
    def test_one_station_of_two_lines(self):
        w = World().line(1, [up(0, 40)], [("South", at(0)), ("Termini", at(20))])
        w.line(2, [east(-30, 30, 41 + STEP * 22)], [("West", (12.02, 41.022)), ("Roma Termini (FS)", (12.05, 41.022))], ref="FL1", route="train")
        w.places = {"n7": ("Roma Termini", (12.051, 41.021)), "n8": ("Termini (MA)", (12.05, 41.0201)), "n9": ("Elsewhere", at(39))}
        m = w.map()
        termini = next(s for s in m.stations if s["name"] == "Termini")
        self.assertEqual((termini["lines"], termini["id"], sorted(termini["ids"]), len(termini["parts"])), (["r1", "r2"], "n8", ["n7", "n8"], 2))
        self.assertEqual(len(list(m.links())), 1)

    def test_a_main_station(self):
        w = World().line(1, [up(0, 40)], [("South", at(0)), ("Hauptbahnhof", at(20))])
        w.line(2, [east(-30, 30, 41 + STEP * 22)], [("West, Gleis 2", (12.02, 41.022)), ("Roma Hbf Gleis 27-36", (12.05, 41.022))], ref="RB 1", route="train")
        m = w.map()
        self.assertEqual(sorted((s["name"], len(s["lines"])) for s in m.stations), [("Roma Hbf", 2), ("South", 1), ("West", 1)])
        self.assertEqual([railways.PLATFORM.sub("", n) for n in ("Donauwörth Gleis 3", "Via Roma 12", "Gleisdreieck", "Milano Binario 2 Tronco")], ["Donauwörth", "Via Roma 12", "Gleisdreieck", "Milano"])

    def test_names(self):
        self.assertEqual({railways.core(n, {"roma"}) for n in ("Termini", "Roma Termini", "Termini (MA-MB-FS)", "Stazione Termini")}, {"termini"})
        self.assertEqual(railways.core("Roma", {"roma"}), "roma")


class Files(unittest.TestCase):
    def test_a_stop_with_a_place_for_each_direction(self):
        w = World().line(1, [up(0, 40)], [("South", at(0)), ("North", at(40))], ref="5", route="tram")
        w.places = {"n7": ("South", at(0, 12.0502)), "n8": ("South", at(0.6, 12.0498)), "n9": ("Elsewhere", at(20))}
        with tempfile.TemporaryDirectory() as folder, contextlib.redirect_stdout(io.StringIO()):
            path = os.path.join(folder, "railways.sqlite")
            railways.build(w.map(), {"bbox": [12, 40.9, 12.1, 41.2]}, path)
            db = sqlite3.connect(path)
            found = db.execute("SELECT p.id, s.name FROM place p JOIN station s USING(n) ORDER BY 1").fetchall()
            db.close()
        self.assertEqual(found, [("n7", "South"), ("n8", "South")])

    def test_what_is_written(self):
        w = World().line(1, [up(0, 40)], [("South", at(0)), ("North", at(40))], network="ATAC")
        w.line(2, [up(0, 40, 13)], [("Far", at(0, 13)), ("Away", at(40, 13))], ref="Z")
        with tempfile.TemporaryDirectory() as folder, contextlib.redirect_stdout(io.StringIO()):
            path, m = os.path.join(folder, "railways.sqlite"), w.map()
            railways.build(m, {"bbox": [12, 41, 12.1, 41.1]}, path)
            railways.write_layers(m, folder)
            db = sqlite3.connect(path)
            lines = [json.loads(d) for d, in db.execute("SELECT data FROM line")]
            stations = db.execute("SELECT name, lines FROM station ORDER BY n").fetchall()
            db.close()
            layer = json.load(open(os.path.join(folder, "railways.geojson")))
        self.assertEqual([(l["id"], l["ref"], l["mode"], l["network"], len(l["line"]), len(l["ways"][0])) for l in lines], [("r1", "A", "subway", "ATAC", 1, 2)])
        self.assertEqual(stations, [("South", '["r1"]'), ("North", '["r1"]')])
        self.assertEqual(lines[0]["ways"][0][1][1:], [41.04, 12.05])
        self.assertEqual(layer["features"][0]["properties"], {"id": "r1", "ref": "A", "mode": "subway", "color": "#2B55A3", "slot": 0.0})


if __name__ == "__main__":
    unittest.main()
