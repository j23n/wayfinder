"""The checks of new timetables and maps, with small made-up ones. `make test-pipeline` runs them. They need no tools."""
import contextlib
import datetime
import gzip
import io
import json
import os
import shutil
import sqlite3
import sys
import tarfile
import tempfile
import unittest
import unittest.mock
import zipfile

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import check
import feeds
import publish
import weekly

TODAY = datetime.date(2026, 12, 31)  # A Thursday
publish.LOCK = os.path.join(tempfile.gettempdir(), "wayfinder-tests.lock")  # A real release may hold the other one
DAY = datetime.timedelta(days=1)


def gtfs(path, lines, first=TODAY - 7 * DAY, last=TODAY + 90 * DAY, off=()):
    """`lines` has a name, a type, the trips per day and, when it isn't the file's, the last day."""
    text = lambda d: d.strftime("%Y%m%d")
    routes, trips, calendar = ["route_id,route_short_name,route_type"], ["route_id,service_id,trip_id"], ["service_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_date,end_date"]
    for name, kind, count, *end in lines:
        routes.append(f"{name},{name},{kind}")
        calendar.append(f"{name},1,1,1,1,1,1,1,{text(first)},{text(end[0] if end else last)}")
        trips += [f"{name},{name},{name}-{i}" for i in range(count)]
    days = ["service_id,date,exception_type"] + [f"{name},{text(d)},2" for name, *_ in lines for d in off]
    with zipfile.ZipFile(path, "w") as z:
        for name, rows in (("routes", routes), ("trips", trips), ("calendar", calendar), ("calendar_dates", days), ("stops", ["x" * 200]), ("stop_times", ["x" * 200])):
            z.writestr(name + ".txt", "\n".join(rows) + "\n")
    return path


NETEX = """<a xmlns="http://www.netex.org.uk/netex"><UicOperatingPeriod id="p"><FromDate>2026-12-31T00:00:00</FromDate><ToDate>2027-01-04T00:00:00</ToDate>
<ValidDayBits>11001</ValidDayBits></UicOperatingPeriod><DayTypeAssignment><OperatingPeriodRef ref="p"/><DayTypeRef ref="d"/></DayTypeAssignment>
<ServiceJourney id="1"><TransportMode>rail</TransportMode><dayTypes><DayTypeRef ref="d"/></dayTypes></ServiceJourney>
<ServiceJourney id="2"><TransportMode>rail</TransportMode><dayTypes><DayTypeRef ref="d"/></dayTypes></ServiceJourney></a>"""


class Case(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.folder)
        elsewhere = unittest.mock.patch.dict(os.environ, WAYFINDER_DATA=self.at("data"))
        elsewhere.start()
        self.addCleanup(elsewhere.stop)

    def at(self, *names):
        return os.path.join(self.folder, *names)


class Feeds(Case):
    usual = [("A", 1, 100), ("4", 3, 500)]

    def compare(self, new, old=None, **more):
        old = feeds.Feed(gtfs(self.at("old.zip"), old or self.usual))
        return feeds.compare(feeds.Feed(gtfs(self.at("new.zip"), new, **more)), old, TODAY)

    def test_same(self):
        self.assertEqual(self.compare(self.usual), ([], []))

    def test_metro_ends_early(self):
        problems, _ = self.compare([("A", 1, 100, TODAY + DAY), ("4", 3, 500)])
        self.assertIn("A runs only until 2027-01-01, and until 2027-03-31 in the last file", problems)

    def test_metro_ended_in_both(self):
        ends = [("A", 1, 100, TODAY), ("4", 3, 500)]
        problems, notes = self.compare(ends, ends)
        self.assertEqual(problems, [])
        self.assertEqual(notes, ["A runs only until 2026-12-31"])

    def test_line_gone(self):
        problems, _ = self.compare([("B", 1, 100), ("4", 3, 500)])
        self.assertEqual(problems, ["it lacks A"])

    def test_fewer_buses(self):
        problems, _ = self.compare([("A", 1, 100), ("4", 3, 300)])
        self.assertEqual(problems, ["bus: 8,400 trips in the next 28 days, and 14,000 in the last file"])

    def test_holidays_in_both(self):
        off = [TODAY + i * DAY for i in range(14)]
        old = feeds.Feed(gtfs(self.at("old.zip"), self.usual, off=off))
        self.assertEqual(feeds.compare(feeds.Feed(gtfs(self.at("new.zip"), self.usual, off=off)), old, TODAY), ([], []))

    def test_last_file_ended(self):
        old = feeds.Feed(gtfs(self.at("old.zip"), self.usual, last=TODAY - DAY))
        new = lambda n: feeds.Feed(gtfs(self.at("new.zip"), [("A", 1, 100), ("4", 3, n)]))
        self.assertEqual(feeds.compare(new(500), old, TODAY), ([], []))
        self.assertEqual(feeds.compare(new(200), old, TODAY)[0], ["bus: 200 trips on a usual weekday, and 500 in the last file"])

    def test_ended_and_not_started(self):
        self.assertEqual(self.compare(self.usual, last=TODAY - DAY)[0], ["it ended on 2026-12-30"])
        self.assertEqual(self.compare(self.usual, first=TODAY + 9 * DAY)[0], ["it only starts on 2027-01-09"])

    def test_empty(self):
        with self.assertRaises(ValueError):
            feeds.Feed(gtfs(self.at("new.zip"), []))

    def test_netex(self):
        with open(self.at("a.xml"), "w") as f:
            f.write(NETEX)
        feed = feeds.Feed(self.at("a.xml"))
        self.assertEqual([feed.trips("train", TODAY + i * DAY, 1) for i in range(5)], [2, 2, 0, 0, 2])


def tile(**layers):
    """A vector tile with layers of some bytes, as tilemaker writes them."""
    field = lambda n, data: bytes([n << 3 | 2, len(data) & 127 | 128, len(data) >> 7]) + data
    return gzip.compress(b"".join(field(3, b"\x78\x02" + field(1, name.encode()) + field(2, bytes(size))) for name, size in layers.items()))


def make_map(folder, cafes=100, squares=3, tiles=100, trails=20, timetable=b"one", day="2026-12-31", articles=100, lead="Una torre di Bologna.", trams=10, piers="landmark", count=20, roads=1000, lines=1000):
    os.makedirs(os.path.join(folder, "timetable"))
    db = sqlite3.connect(os.path.join(folder, "places.sqlite"))
    db.execute("CREATE TABLE place(id INTEGER PRIMARY KEY, osm TEXT, kind TEXT, name TEXT, lat, lon, weight)")
    db.executemany("INSERT INTO place(osm, kind, name, lat, lon, weight) VALUES ('', 'cafe', 'Bar', 0, 0, 1)", [()] * cafes)
    db.executemany("INSERT INTO place(osm, kind, name, lat, lon, weight) VALUES (?, ?, 'Zattere', 0, 0, 1)", [(f"n{i}", piers) for i in range(count)])
    db.commit()
    db.close()
    if trails:
        db = sqlite3.connect(os.path.join(folder, "trails.sqlite"))
        db.execute("CREATE TABLE trail(n INTEGER PRIMARY KEY, kind TEXT)")
        db.executemany("INSERT INTO trail(kind) VALUES ('hiking')", [()] * trails)
        db.commit()
        db.close()
    if trams:
        db = sqlite3.connect(os.path.join(folder, "railways.sqlite"))
        db.execute("CREATE TABLE line(id TEXT, mode TEXT)")
        db.executemany("INSERT INTO line(mode) VALUES ('tram')", [()] * trams)
        db.commit()
        db.close()
    db = sqlite3.connect(os.path.join(folder, "map.mbtiles"))
    db.execute("CREATE TABLE tiles(zoom_level, tile_data)")
    db.executemany("INSERT INTO tiles VALUES (14, ?)", [(tile(road=roads, contour=lines),)] * tiles)
    db.commit()
    db.close()
    if articles:
        db = sqlite3.connect(os.path.join(folder, "articles.sqlite"))
        db.execute("CREATE TABLE article(wikidata, lang, title, lead, body)")
        db.executemany("INSERT INTO article VALUES ('Q1', 'it', 'Torre', ?, ?)", [(lead if i < 5 else "Una torre di Bologna.", gzip.compress(b'[{"p": "Una torre di Bologna."}]')) for i in range(articles)])
        db.commit()
        db.close()
    with tarfile.open(os.path.join(folder, "routing.tar"), "w") as t:
        for i in range(squares):
            t.addfile(tarfile.TarInfo(f"2/000/{i}.gph"))
    with open(os.path.join(folder, "timetable", "tt.bin"), "wb") as f:
        f.write(timetable)
    with open(os.path.join(folder, "manifest.json"), "w") as f:
        json.dump({"format": 3, "id": "town", "name": "Town", "country": "Italy", "bbox": [0, 0, 1, 1], "timezone": "Europe/Rome", "sizes": {p: 1 for p in check.FILES if (trails or p != "trails") and (articles or p != "articles") and (trams or p != "railways")}, "timetables": [{"name": "Bus", "last": "2027-03-31"}], "timetables_from": day}, f)
    return folder


class Maps(Case):
    def setUp(self):
        super().setUp()
        # Valhalla and the app's code aren't here
        for module, name in ((check, "compare_roads"), (check, "compare_app"), (check, "packcheck")):
            self.addCleanup(setattr, module, name, getattr(module, name))
        check.compare_roads, check.compare_app, check.packcheck = lambda *a: [], lambda *a: ([], []), lambda: ""
        self.old = make_map(self.at("old", "town"))

    def problems(self, **changes):
        return check.check(make_map(self.at("new", "town"), **changes), self.old, today=TODAY)[0]

    def test_same(self):
        self.assertEqual(self.problems(), [])

    def test_places_gone(self):
        self.assertIn("20 places of the kind cafe, and 100 before", self.problems(cafes=20))

    def test_places_of_a_new_kind(self):
        """A kind that is new takes its places from others, and then they aren't lost. A known kind doesn't excuse that."""
        self.assertEqual(self.problems(piers="ferry_stop"), [])
        shutil.rmtree(self.at("new"))
        self.assertEqual(self.problems(piers="ferry_stop", count=8), ["8 places of the kind landmark, and 20 before"])
        shutil.rmtree(self.at("new"))
        self.assertEqual(self.problems(piers="cafe"), ["0 places of the kind landmark, and 20 before"])

    def test_square_gone(self):
        self.assertIn("1 of 3 squares of roads are gone, such as 2/000/2.gph", self.problems(squares=2))

    def test_tiles_gone(self):
        self.assertIn("50 drawn tiles at zoom 14, and 100 before", self.problems(tiles=50))

    def test_thinner_contour_lines_are_no_loss(self):
        self.assertEqual(self.problems(lines=130), [])
        shutil.rmtree(self.at("new"))
        self.assertEqual(self.problems(lines=10), ["0.0 MB of contour lines, and 0.1 MB before"])

    def test_contour_lines_hide_no_other_loss(self):
        self.assertEqual(self.problems(roads=900, lines=1100), ["0.1 MB in the drawn map besides the contour lines, and 0.1 MB before"])

    def test_articles_gone(self):
        self.assertIn("80 articles in it, and 100 before", self.problems(articles=80))
        shutil.rmtree(self.at("new"))
        self.assertEqual(self.problems(articles=0), ["the articles: missing"])

    def test_broken_articles(self):
        for lead, sign in (("Una torre di {{Bologna}}.", "code"), ("Una torre ( , ) di Bologna.", "empty brackets"), ("Una torre di Bologna.Sul lato.", "sentences stuck together"), ("Una torre è:", "an odd first line")):
            shutil.rmtree(self.at("new"), ignore_errors=True)
            self.assertEqual(self.problems(lead=lead), [f"5 of 100 articles in it have {sign}, such as Torre, Torre, Torre"])
        shutil.rmtree(self.at("new"))
        self.assertEqual(self.problems(lead="Torre de' Pignattari (1109), alta 97,20 m [L F COS]."), [])

    def test_the_first_articles(self):
        self.old = make_map(self.at("older", "town"), articles=0)
        self.assertEqual(self.problems(), [])

    def test_trails_gone(self):
        self.assertIn("8 trails of the kind hiking, and 20 before", self.problems(trails=8))
        shutil.rmtree(self.at("new"))
        self.assertEqual(self.problems(trails=0), ["the trails: missing"])

    def test_trams_gone(self):
        self.assertEqual(self.problems(trams=9), [])
        shutil.rmtree(self.at("new"))
        self.assertEqual(self.problems(trams=7), ["7 tram lines, and 10 before"])
        shutil.rmtree(self.at("new"))
        self.assertEqual(self.problems(trams=0), ["the metro, tram, train and boat lines: missing"])

    def test_the_first_trams(self):
        new, old = make_map(self.at("new", "town")), make_map(self.at("older", "town"), trams=0)
        self.assertEqual(check.check(new, old, tool="", today=TODAY)[0], [])

    def test_the_first_trails(self):
        new, old = make_map(self.at("new", "town")), make_map(self.at("older", "town"), trails=0)
        self.assertEqual(check.check(new, old, today=TODAY)[0], [])

    def test_older_timetable(self):
        self.assertEqual(len(self.problems(timetable=b"old", day="2026-12-01")), 1)
        shutil.rmtree(self.at("new"))
        self.assertEqual(self.problems(timetable=b"new", day="2027-01-04"), [])

    def test_part_missing(self):
        new = make_map(self.at("new", "town"))
        os.remove(os.path.join(new, "routing.tar"))
        self.assertEqual(check.check(new, self.old, today=TODAY)[0], ["the directions: missing"])

    def test_damaged(self):
        new = make_map(self.at("new", "town"))
        with open(os.path.join(new, "places.sqlite"), "wb") as f:
            f.write(b"no database" * 700)
        self.assertTrue(any("can't be read" in p for p in check.check(new, self.old, today=TODAY)[0]))

    def publish(self, *args):
        sys.argv = ["publish.py", "town", "--to", self.at("web"), *args]
        with contextlib.redirect_stdout(io.StringIO()):
            publish.main()

    def test_publish_refuses_a_worse_map(self):
        self.addCleanup(setattr, publish, "ROOT", publish.ROOT)
        publish.ROOT = self.folder
        source = "file://" + self.at("web", "maps.json")
        self.assertIsNone(check.published("town", self.at("there"), self.at("cache"), source))
        self.publish("--from", self.at("old"))
        there = check.published("town", self.at("there"), self.at("cache"), source)
        self.assertTrue(check.same(there, self.old))
        make_map(self.at("new", "town"), cafes=20)
        with self.assertRaises(SystemExit):
            self.publish("--from", self.at("new"))
        self.assertTrue(check.same(check.published("town", self.at("there"), self.at("cache"), source), self.old))
        self.publish("--from", self.at("new"), "--anyway")
        self.assertTrue(check.same(check.published("town", self.at("there"), self.at("cache"), source), self.at("new", "town")))


class Weekly(Case):
    """The run itself, without building a map."""

    def setUp(self):
        super().setUp()
        self.feed = {"name": "Bus", "url": "file://" + self.at("web.zip")}
        self.areas = [{"id": "town", "timetables": [self.feed]}]
        self.fine = True

    def run_it(self, anyway=()):
        run, built = weekly.Run(self.at("work"), False, anyway, today=TODAY), []
        run.area = lambda area: built.append(area["id"]) or self.fine
        with contextlib.redirect_stdout(io.StringIO()):
            run.all(self.areas)
            run.tidy()
        self.run = run
        return built

    def good(self):
        return feeds.Feed(self.at("work", "good", "Bus.zip")).usual("bus")

    def test_only_a_new_file_builds(self):
        gtfs(self.at("web.zip"), [("4", 3, 100)])
        self.assertEqual((self.run_it(), self.good(), self.run.look), (["town"], 100, False))
        self.assertEqual(self.run_it(), [])
        gtfs(self.at("web.zip"), [("4", 3, 110)])
        self.assertEqual((self.run_it(), self.good()), (["town"], 110))

    def test_keeps_the_last_good_file(self):
        gtfs(self.at("web.zip"), [("4", 3, 100)])
        self.run_it()
        for broken in (lambda: gtfs(self.at("web.zip"), [("4", 3, 10)]), lambda: open(self.at("web.zip"), "w").write("Sorry, try later"), lambda: os.remove(self.at("web.zip"))):
            broken()
            self.assertEqual((self.run_it(), self.good(), self.run.look), ([], 100, True))

    def test_anyway(self):
        gtfs(self.at("web.zip"), [("4", 3, 100)])
        self.run_it()
        gtfs(self.at("web.zip"), [("4", 3, 10)])
        self.assertEqual((self.run_it(["Bus"]), self.good()), (["town"], 10))

    def test_leaves_the_last_good_files_and_unpublished_maps(self):
        gtfs(self.at("web.zip"), [("4", 3, 100)])
        for name in ("published/town/places.sqlite", "files/1.gz", "chosen/Bus.zip", "build/town/nigiri.log", "maps/town/manifest.json"):
            os.makedirs(os.path.dirname(self.at("work", name)), exist_ok=True)
            open(self.at("work", name), "w").close()
        self.run_it()
        self.assertEqual({os.path.relpath(os.path.join(d, f), self.at("work")) for d, _, fs in os.walk(self.at("work")) for f in fs}, {"good/Bus.zip", "maps/town/manifest.json"})

    def test_a_bad_map_is_tried_again(self):
        gtfs(self.at("web.zip"), [("4", 3, 100)])
        self.run_it()
        gtfs(self.at("web.zip"), [("4", 3, 110)])
        self.fine = False
        self.assertEqual((self.run_it(), self.good()), (["town"], 100))
        self.fine = True
        self.assertEqual((self.run_it(), self.good()), (["town"], 110))


if __name__ == "__main__":
    unittest.main()
