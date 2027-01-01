"""What trails.py makes of OpenStreetMap's routes, with small made-up ones. `make test-pipeline` runs them."""
import contextlib
import gzip
import io
import json
import os
import sqlite3
import sys
import tempfile
import unittest

import numpy as np
from shapely.geometry import box

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import trails

STEP = 0.001  # About 111 m to the north
AREA = {"bbox": [12.0, 41.0, 12.1, 41.1]}


def up(a, b, lon=12.05):
    """A line to the north or south, between two numbers of steps."""
    return [(lon, round(41 + STEP * i, 6)) for i in (range(a, b + 1) if a < b else range(a, b - 1, -1))]


def route(*members, **tags):
    return {"type": "route", "route": "hiking", **tags}, [(m[0], int(m[1:])) for m in members]


class Lines(unittest.TestCase):
    def test_ways_lead_on_whichever_way_they_are_drawn(self):
        self.assertEqual(trails.join([up(5, 0), up(5, 10), up(15, 10)]), [up(0, 15)])

    def test_ways_out_of_order(self):
        self.assertEqual(len(trails.join([up(0, 5), up(10, 15), up(5, 10)])), 1)

    def test_a_gap(self):
        self.assertEqual(len(trails.join([up(0, 5), up(7, 10)])), 2)
        # One of 20 m is a road that nobody added
        near = [(x, y + 0.00018) for x, y in up(5, 10)]
        self.assertEqual(len(trails.join([up(0, 5), near])), 1)

    def test_one_line_through_what_does_not_follow(self):
        # Another street for each direction, 40 m apart
        there, back = up(5, 15), [(12.05, 41.005), *up(6, 14, 12.0505)[1:], (12.05, 41.015)]
        parts = trails.join([up(0, 5), there, back[::-1], up(15, 20)])
        self.assertEqual(len(parts), 2)
        self.assertEqual(trails.whole(parts), up(0, 20))
        # A gap of 90 m, and one of 200 m
        near, far = [(x, y + 0.0008) for x, y in up(5, 10)], up(7, 10)
        self.assertEqual(trails.whole([up(0, 5), near]), up(0, 5) + near)
        self.assertIsNone(trails.whole([up(0, 5), far]))
        # A long branch is a part of the trail, and so are two rings
        self.assertIsNone(trails.whole([up(0, 10), [(12.05 + STEP * i, 41.005) for i in range(9)]]))
        ring = [(12.05, 41.0), (12.06, 41.0), (12.06, 41.01), (12.05, 41.0)]
        self.assertIsNone(trails.whole([ring, [(x, y + 0.02) for x, y in ring]]))

    def test_keeps_the_only_part_on_the_map(self):
        # Most of the trail, and a short part far from it
        ways = {1: (up(0, 50), {}), 2: (up(90, 93), {})}
        relations = {7: route("w1", "w2")}
        self.assertEqual(len(trails.Trails(relations, ways).line(7)[0]), 1)
        here = box(12.0, 41.085, 12.1, 41.1)
        self.assertEqual(len(trails.Trails(relations, ways, here).line(7)[0]), 2)

    def test_only_the_short_way_around_a_roundabout(self):
        ring = [(0, 0), (1e-4, 0), (2e-4, 1e-4), (1e-4, 2e-4), (0, 2e-4), (-1e-4, 1e-4), (0, 0)]
        got = trails.rounds([[(0, -1e-3), (0, 0)], ring, [(1e-4, 0), (1e-3, 0)]])
        self.assertEqual(got[1], [(0, 0), (1e-4, 0)])


class Heights(unittest.TestCase):
    def test_only_real_climbs_count(self):
        self.assertEqual(trails.climb([100.0, 102, 99, 101, 100, 102, 99])[1:], (0, 0))
        _, climbed, fell = trails.climb(np.concatenate([np.linspace(100, 400, 31), np.linspace(400, 250, 16)]))
        self.assertAlmostEqual(climbed, 300, delta=20)
        self.assertAlmostEqual(fell, 150, delta=20)

    def test_reads_a_file(self):
        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, "N41E012.hgt.gz")
            side = 11
            with gzip.open(path, "wb") as f:  # The first row is the north
                f.write(np.repeat(np.arange(side)[::-1, None] * 100, side, axis=1).astype(">i2").tobytes())
            h = trails.Heights(lambda lat, lon: path if (lat, lon) == (41, 12) else None)
            self.assertAlmostEqual(h.at(np.array([12.5]), np.array([41.25]))[0], 250, places=3)
            self.assertTrue(np.isnan(h.at(np.array([13.5]), np.array([41.25]))[0]))
            self.assertIsNone(h.along([[(13.5, 41.2), (13.5, 41.3)]]))


class Tags(unittest.TestCase):
    def test_marks(self):
        for symbol, words in (("red:red:white_stripe:509:black", "White stripe on red"), ("yellow:white:yellow_diamond", "Yellow diamond on white"),
                              ("blue:blue", "Blue"), ("", None), ("red:shell", None), ("red:white:red_lower", "Red lower half on white")):
            self.assertEqual(trails.marks({"osmc:symbol": symbol}), words)

    def test_ways(self):
        self.assertEqual(trails.way_class({"highway": "path", "sac_scale": "mountain_hiking"}), ("mountain", 2))
        self.assertEqual(trails.way_class({"highway": "via_ferrata"}), ("alpine", 6))
        self.assertEqual(trails.way_class({"highway": "footway", "bicycle": "designated"}), ("cycleway", 0))
        self.assertEqual(trails.way_class({"highway": "secondary"}), ("road", 0))


class Build(unittest.TestCase):
    def build(self, relations, ways):
        self.addCleanup(setattr, trails, "read", trails.read)
        trails.read = lambda osm: (relations, ways)
        with tempfile.TemporaryDirectory() as folder, contextlib.redirect_stdout(io.StringIO()):
            path = os.path.join(folder, "trails.sqlite")
            trails.build("a.osm.pbf", AREA, path, lambda lat, lon: None)
            db = sqlite3.connect(path)
            found = {id: json.loads(data) for id, data in db.execute("SELECT id, data FROM trail")}
            words = {text: [r[0] for r in db.execute("SELECT t.id FROM trail_fts f JOIN trail t ON t.n = f.rowid WHERE trail_fts MATCH ?", (text,))] for text in ("perche", "42")}
            db.close()
            return found, words

    def test_a_trail(self):
        found, words = self.build({1: route("w1", "w2", name="Sentier du Perché", ref="42", network="rwn", operator="Club", check_date="2026-05-01")},
                                  {1: (up(0, 5), {"highway": "path", "sac_scale": "mountain_hiking"}), 2: (up(5, 10), {"highway": "track", "surface": "gravel"})})
        t = found["r1"]
        self.assertEqual((t["name"], t["ref"], t["kind"], t["rank"], t["runBy"], t["checked"], t["hard"]), ("Sentier du Perché", "42", "hiking", 3, "Club", "2026-05-01", 2))
        self.assertEqual((len(t["line"]), t["ways"], t["surface"]), (1, {"mountain": 556, "track": 556}, {"unpaved": 556}))
        self.assertNotIn("heights", t)
        self.assertNotIn("isCut", t)
        self.assertEqual(words, {"perche": ["r1"], "42": ["r1"]})

    def test_stages(self):
        ways = {1: (up(0, 30), {}), 2: (up(30, 60), {}), 3: (up(60, 65), {}), 4: (up(65, 70), {})}
        found, _ = self.build({4: route("w3"), 5: route("w4"), 6: route("r4", "r5", name="From sign to sign"), 1: route("w1", **{"from": "A", "to": "B"}), 2: route("w2", name="Second day"), 3: route("r1", "r2", name="Long way")}, ways)
        self.assertEqual(found["r3"]["stages"], [{"id": "r1", "name": "A – B", "meters": 3336}, {"id": "r2", "name": "Second day", "meters": 3336}])
        self.assertNotIn("stages", found["r6"])
        self.assertEqual((len(found["r3"]["line"]), found["r1"]["name"]), (1, "A – B"))

    def test_what_is_left_out(self):
        ways = {1: (up(0, 5), {}), 2: (up(0, 2), {}), 3: (up(200, 205), {})}
        found, _ = self.build({1: route("w1", "w9", name="Goes on"), 2: route("w2", name="Too short"), 3: route("w3", name="Elsewhere"), 4: route("w9", name="Nothing here")}, ways)
        self.assertEqual((list(found), found["r1"]["isCut"]), (["r1"], True))

    def test_paths_between_signposts(self):
        ways = {1: (up(0, 5), {})}
        found, _ = self.build({1: route("w1"), 2: route("w1", ref="Col de la Croix - Le Moulin"), 3: route("w1", ref="GR 6"), 4: route("w1", name="Trail")}, ways)
        self.assertEqual({id: (t["name"], t.get("ref"), t["rank"]) for id, t in found.items()},
                         {"r1": ("", None, 5), "r2": ("Col de la Croix - Le Moulin", None, 5), "r3": ("", "GR 6", 4), "r4": ("Trail", None, 4)})

    def test_a_route_in_itself(self):
        found, _ = self.build({1: route("w1", "r1", name="Around")}, {1: (up(0, 5), {})})
        self.assertEqual(list(found), ["r1"])


if __name__ == "__main__":
    unittest.main()
