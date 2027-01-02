"""The timetables and the release of the regions, with small made-up files. `make test-pipeline` runs them."""
import collections
import concurrent.futures
import contextlib
import datetime
import importlib.util
import io
import json
import sqlite3
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
import unittest.mock
import zipfile
from zoneinfo import ZoneInfo

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import build
import changes
import check
import netex
import publish
import release
import transit
import versions
from shapely.geometry import MultiPolygon, box

TODAY = datetime.date(2026, 12, 31)  # A Thursday
publish.LOCK = os.path.join(tempfile.gettempdir(), "wayfinder-tests.lock")  # A real release may hold the other one


def region(name, west, east, **more):
    border = MultiPolygon([box(west, 0, east, 1)])
    return {"id": name, "name": name.title(), "country": "Italy", "timezone": "Europe/Rome", "start": {"name": name.title(), "lat": 0.5, "lon": (west + east) / 2}, "extracts": ["europe/italy"], "border": border, "bbox": list(border.bounds), **more}


WEST, EAST = region("west", 0, 1), region("east", 1, 2)


def gtfs(path, lines, last="20271231", metros=(), metros_end=None, agency="Blue Bus", kind=3, number="", late=0):
    """`lines` has an ID, the longitudes of its stops and the hours that it leaves at. It takes 10 minutes to each stop.

    `metros` are metro lines. They and the buses at 5 run until `metros_end`. A train at 8 has a `number` such as "ICE 2{}",
    which is ICE 28 then, and leaves `late` minutes after the hour.
    """
    stops, times, trips, shapes = {}, [], [], []
    for name, places, hours in lines:
        for x in places:
            stops[f"s{x}"] = f"s{x},Stop {x},0.5,{x}"
        shapes += [f"{name},0.5,{places[0] + (places[-1] - places[0]) * i / 100},{i}" for i in range(101)]
        for h in hours:
            trips.append(f"{name},{'short' if name in metros or h == 5 else 'daily'},{name}-{h},{name},{number.format(h)}")
            times += [f"{name}-{h},{h:02}:{10 * i + late:02}:00,{h:02}:{10 * i + late:02}:00,s{x},{i}" for i, x in enumerate(places)]
    with zipfile.ZipFile(path, "w") as z:
        for name, head, rows in (("agency", "agency_id,agency_name,agency_url,agency_timezone", [f"a,{agency},http://x,Europe/Rome"]),
                                 ("routes", "route_id,agency_id,route_short_name,route_type", [f"{n},a,{n},{1 if n in metros else kind}" for n, *_ in lines]),
                                 ("calendar", "service_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_date,end_date", [f"daily,1,1,1,1,1,1,1,20260101,{last}", f"short,1,1,1,1,1,1,1,20260101,{metros_end or last}"]),
                                 ("stops", "stop_id,stop_name,stop_lat,stop_lon", stops.values()), ("trips", "route_id,service_id,trip_id,shape_id,trip_short_name", trips),
                                 ("stop_times", "trip_id,arrival_time,departure_time,stop_id,stop_sequence", times), ("shapes", "shape_id,shape_pt_lat,shape_pt_lon,shape_pt_sequence", shapes)):
            z.writestr(name + ".txt", "\n".join([head, *rows]) + "\n")
    return path


class Case(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.folder)

    def at(self, *names):
        return os.path.join(self.folder, *names)

    def read(self, *names):
        return [r for r in io.TextIOWrapper(zipfile.ZipFile(self.at(*names[:-1])).open(names[-1])).read().split("\n") if r]


class Transit(Case):
    def split(self, name, lines, **more):
        return transit.split(gtfs(self.at(name + ".zip"), lines, **more), name, [WEST, EAST], self.at("out"), TODAY)

    def test_a_sign_has_only_its_number(self):
        self.assertEqual([transit.line_of(x, "", "") for x in ("RNV 5", "TRAM1", "Linea 101", "Lin.9AB", "route2", "Linea SASSARI-SORSO", "ICE 25", "M1")],
                         ["5", "1", "101", "9AB", "2", "Linea SASSARI-SORSO", "ICE 25", "M1"])

    def test_operators_that_call_their_buses_trams(self):
        def types(agency, signs, kind, name="de_DELFI"):
            path = gtfs(self.at(name + ".zip"), [(sign, [0.1, 0.2], [8]) for sign in signs], agency=agency, kind=kind)
            return "".join(r["route_type"] for r in transit.Tables(path).dicts("routes.txt"))
        self.assertEqual([types("Bus Nürnberg", ["30", "N1"], 0), types("BOGESTRA Bus", ["345", "NE2"], 1)], ["33", "33"])
        self.assertEqual([types("U-Bahn Nürnberg", ["U2"], 0), types("BOGESTRA Straßenbahn", ["302", "E302"], 1), types("Berliner Verkehrsbetriebe", ["U1", "U55"], 1)], ["1", "00", "11"])
        self.assertEqual([types("Tram Nürnberg", ["4", "D"], 0), types("Bus Bahn GmbH", ["4"], 3), types("Metro Bus", ["1"], 1, "it_Rome")], ["00", "3", "1"])
        for lines, warnings in ((30, 1), (20, 0)):
            with contextlib.redirect_stdout(io.StringIO()) as out:
                self.split("blue", [(str(n), [0.1, 0.2], [8]) for n in range(lines)], kind=0)
            self.assertEqual(out.getvalue().count("german_types"), warnings)

    def test_keeps_whole_trips(self):
        self.assertEqual(self.split("bus", [("1", [0.1, 0.2, 1.5], [8, 9]), ("2", [1.6, 1.7], [10]), ("3", [5, 6], [11])]), ["west", "east"])
        self.assertEqual(len(self.read("out", "west", "bus.zip", "stop_times.txt")), 1 + 6)
        self.assertEqual([r.split(",")[2] for r in self.read("out", "east", "bus.zip", "trips.txt")[1:]], ["1-8", "1-9", "2-10"])
        # A straight line needs only its ends
        self.assertEqual(len(self.read("out", "west", "bus.zip", "shapes.txt")), 1 + 2)
        info = json.load(open(self.at("out", "west", "bus.json")))
        self.assertEqual((info["agencies"], info["trips"], len(info["expected"])), (["Blue Bus"], 2 * 28, 4))
        lat, lon, time, line, stop, *_ = info["expected"][0]
        self.assertEqual((lat, line, datetime.datetime.fromtimestamp(time, datetime.timezone.utc).hour in (7, 8)), (0.5, "1", True))

    def test_keeps_only_the_stops_of_its_trips(self):
        path = gtfs(self.at("bus.zip"), [("1", [0.1, 0.2], [8]), ("2", [0.9, 1.5], [9]), ("3", [1.6, 1.7], [10]), ("4", [5, 6], [11])])
        with zipfile.ZipFile(path) as z:
            files = {n: z.read(n).decode() for n in z.namelist()}
        station = lambda x: {"s0.2": "hall", "s1.6": "hall2"}.get(x.split(",")[0], "")
        head, *rows = files["stops.txt"].strip().split("\n")
        files["stops.txt"] = "\n".join([head + ",parent_station", *(f"{r},{station(r)}" for r in rows), "hall,Hall,0.5,0.2,", "door,Door,0.5,0.2,hall", "hall2,Hall,0.5,1.6,", "door2,Door,0.5,1.6,hall2"]) + "\n"
        files["transfers.txt"] = "from_stop_id,to_stop_id,transfer_type\ns0.1,s0.9,2\ns0.1,s1.6,2\ns1.6,s1.7,2\n,,4\n"
        files["pathways.txt"] = "pathway_id,from_stop_id,to_stop_id\na,door,s0.2\nb,door2,s1.6\n"
        with zipfile.ZipFile(path, "w") as z:
            for n, text in files.items():
                z.writestr(n, text)
        transit.split(path, "bus", [WEST, EAST], self.at("out"), TODAY)
        ids = lambda region, table: [r.split(",")[0] for r in self.read("out", region, "bus.zip", table)[1:]]
        # The trip over the border is in both maps with both of its stops
        self.assertEqual(sorted(ids("west", "stops.txt")), ["door", "hall", "s0.1", "s0.2", "s0.9", "s1.5"])
        self.assertEqual(sorted(ids("east", "stops.txt")), ["door2", "hall2", "s0.9", "s1.5", "s1.6", "s1.7"])
        self.assertEqual((self.read("out", "west", "bus.zip", "transfers.txt")[1:], self.read("out", "east", "bus.zip", "transfers.txt")[1:]), (["s0.1,s0.9,2", ",,4"], ["s1.6,s1.7,2", ",,4"]))
        self.assertEqual((ids("west", "pathways.txt"), ids("east", "pathways.txt")), (["a"], ["b"]))

    def test_leaves_out_stops_that_are_nowhere(self):
        path = gtfs(self.at("coach.zip"), [("1", [0.1, 0.2, 0.3, 0.4, 0.5], [8]), ("2", [0.1, 0.2], [9])])
        with zipfile.ZipFile(path) as z:
            files = {n: z.read(n).decode() for n in z.namelist()}

        def stops(minutes):
            # Line 1's last four stops are at one point, and the coach takes `minutes` from one to the next
            for x in (0.2, 0.3, 0.4, 0.5):
                files["stops.txt"] = files["stops.txt"].replace(f"Stop {x},0.5,{x}", f"Stop {x},0.5,0.4")
            rows = files["stop_times.txt"].split("\n")
            rows = [",".join([p[0], *[f"08:{int(p[4]) * minutes:02}:00"] * 2, *p[3:]]) if (p := r.split(","))[0] == "1-8" else r for r in rows]
            with zipfile.ZipFile(path, "w") as z:
                for n, text in {**files, "stop_times.txt": "\n".join(rows)}.items():
                    z.writestr(n, text)
            with contextlib.redirect_stdout(io.StringIO()):
                transit.split(path, "coach", [WEST, EAST], self.at("out"), TODAY)
            return [r.split(",")[3] for r in self.read("out", "west", "coach.zip", "stop_times.txt")[1:]]

        # A big station has several names too, but nobody rides for long between its platforms
        self.assertEqual(stops(1), ["s0.1", "s0.2", "s0.3", "s0.4", "s0.5", "s0.1", "s0.2"])
        self.assertEqual(stops(14), ["s0.1", "s0.2", "s0.3", "s0.4", "s0.5", "s0.1", "s0.2"])

        self.assertEqual(stops(15), ["s0.1", "s0.1"])

    def test_expects_nothing_of_a_file_after_its_last_day(self):
        day = lambda d: datetime.datetime.combine(TODAY + datetime.timedelta(days=d), datetime.time(8), datetime.timezone.utc).timestamp()
        end = (TODAY + datetime.timedelta(days=5)).isoformat()
        later = (datetime.date.today() + datetime.timedelta(days=90)).isoformat()
        with open(self.at("a.json"), "w") as f:
            json.dump({"feed": "a", "last": end, "repeated": later, "like": [[44, 9, day(5), 1], [44, 9, day(6), 1]]}, f)
        self.assertEqual(transit.like(self.at("")), [[44, 9, day(5), 1, "a"]])

    def test_leaves_out_names_that_are_no_names(self):
        self.assertEqual([transit.called(x) for x in ("NULL", "None", "8158_#1", "Linea Nonesuch", "12", None)], ["", "", "8158", "Linea Nonesuch", "12", ""])
        self.split("bus", [("None", [0.1, 0.2], [8])])
        self.assertEqual(self.read("out", "west", "bus.zip", "routes.txt")[1].split(",")[2:3], [""])

    def test_leaves_out_planes_and_private_cars(self):
        for kind, files in ((1100, []), (1551, []), (715, ["west"]), (1501, ["west"])):
            self.assertEqual(self.split("bus", [("1", [0.1, 0.2], [8])], kind=kind), files)
        # The app reads from the type that a bus has to be booked
        self.split("bus", [("1", [0.1, 0.2], [8])], kind=715)
        self.assertEqual(self.read("out", "west", "bus.zip", "routes.txt")[1].split(",")[-1], "715")

    def test_keeps_a_train_that_goes_on_behind_the_border(self):
        """Austria's file has Munich to Bologna as three trips, and the last one is all in Italy."""
        def trains(kind=2, block="7", go="09:30"):
            path = gtfs(self.at("rail.zip"), [("1", [0.1, 1.5], [8]), ("2", [1.5, 5, 6], [9]), ("3", [5, 6], [9])], kind=kind)
            with zipfile.ZipFile(path) as z:
                files = {n: z.read(n).decode() for n in z.namelist()}
            files["trips.txt"] = "\n".join(r + "," + ("block_id" if i == 0 else block if "1-8" in r or "2-9" in r else "") for i, r in enumerate(files["trips.txt"].strip().split("\n"))) + "\n"
            files["stop_times.txt"] = files["stop_times.txt"].replace("2-9,09:00:00,09:00:00", f"2-9,{go}:00,{go}:00").replace("1-8,08:10:00,08:10:00", "1-8,09:10:00,09:10:00")
            with zipfile.ZipFile(path, "w") as z:
                for n, text in files.items():
                    z.writestr(n, text)
            shutil.rmtree(self.at("out"), ignore_errors=True)
            transit.split(path, "rail", [WEST, EAST], self.at("out"), TODAY)
            return [r.split(",")[2] for r in self.read("out", "west", "rail.zip", "trips.txt")[1:]]
        self.assertEqual(trains(), ["1-8", "2-9"])
        # Not a bus that goes on as another line, another train, or one that leaves much later
        self.assertEqual((trains(kind=3), trains(block=""), trains(go="09:50")), (["1-8"], ["1-8"], ["1-8"]))

    def test_joins_a_train_that_goes_on_with_the_same_number(self):
        """Austria's file has RJ 87 from Munich to Kufstein, to the Brenner and to Verona. Its first trip has no block. Germany's
        has all three in one. Each of them needs to be one train, because no file may lose a part of it to the other."""
        Brenner = [("8701", "RJ 87", "munich", "13:32", "kufstein", "14:34", "daily"), ("8702", "RJ 87", "kufstein", "14:36", "brenner", "16:02", "daily"),
                   ("8703", "RJ 87", "brenner", "16:14", "verona", "19:01", "daily")]
        x = dict(munich=0.1, kufstein=0.5, brenner=1.5, verona=5)
        def blocks(rows, *given, sign=""):
            path = gtfs(self.at("rail.zip"), [("1", [0.1, 0.5, 1.5, 5], [8])], kind=2, last="20271231")
            with zipfile.ZipFile(path) as z:
                files = {n: z.read(n).decode() for n in z.namelist()}
            files["stops.txt"] = "stop_id,stop_name,stop_lat,stop_lon\n" + "".join(f"{n},{n},0.5,{at}\n" for n, at in x.items())
            files["calendar.txt"] += "weekend,0,0,0,0,0,1,1,20260101,20271231\nweekdays,1,1,1,1,1,0,0,20260101,20271231\n"
            files["trips.txt"] = "route_id,service_id,trip_id,trip_short_name,block_id,trip_headsign\n" + "".join(f"1,{r[6]},{r[0]},{r[1]},{b},{sign or r[4]}\n" for r, b in zip(rows, [*given, *[""] * len(rows)]))
            files["stop_times.txt"] = "trip_id,arrival_time,departure_time,stop_id,stop_sequence\n" + "".join(
                f"{t},{a}:00,{a}:00,{f},0\n{t},{b}:00,{b}:00,{to},1\n" for t, _, f, a, to, b, _ in rows)
            with zipfile.ZipFile(path, "w") as z:
                for n, text in files.items():
                    if n != "shapes.txt":
                        z.writestr(n, text)
            shutil.rmtree(self.at("out"), ignore_errors=True)
            transit.split(path, "rail", [WEST, EAST], self.at("out"), TODAY)
            return [r.split(",")[4] for r in self.read("out", "west", "rail.zip", "trips.txt")[1:]]
        change = lambda i, **new: [tuple(new.get(k, v) for k, v in zip(("id", "number", "start", "go", "end", "there", "days"), r)) if j == i else r for j, r in enumerate(Brenner)]
        # Austria's, Germany's, and a file without any blocks. The trip that is all in the east comes along
        self.assertEqual(blocks(Brenner, "", "1501", "1501"), ["1501"] * 3)
        self.assertEqual(blocks(Brenner, "7", "7", "7"), ["7"] * 3)
        self.assertEqual(blocks(Brenner), ["number RJ 87 of 8701"] * 3)
        # The sign in Munich says Verona, not Kufstein
        signs = lambda: [r.split(",")[5] for r in self.read("out", "west", "rail.zip", "trips.txt")[1:]]
        self.assertEqual(signs(), ["", "", "verona"])
        blocks(Brenner, sign="verona")
        self.assertEqual(signs(), ["verona"] * 3)
        # The same carriages go back as another train, and then each keeps its sign
        blocks([Brenner[0], ("8801", "RJ 88", "kufstein", "14:50", "munich", "15:52", "daily")], "7", "7")
        self.assertEqual(signs(), ["kufstein", "munich"])
        # Two blocks become one, but not when another train would be joined with them
        self.assertEqual(blocks(Brenner, "1499", "1501", "1501"), ["1499"] * 3)
        other = ("9001", "RJ 90", "kufstein", "18:00", "brenner", "19:30", "daily")
        self.assertEqual(blocks([*Brenner, other], "1499", "1501", "1501", "1501"), ["1499", "1501", "1501", "1501"])
        # Another number, another station, a long wait, and no day in common
        alone = ["", "1501", "1501"]
        self.assertEqual(blocks(change(0, number="RJ 85"), *alone), alone)
        self.assertEqual(blocks(change(0, end="brenner"), *alone), alone)
        self.assertEqual(blocks(change(0, there="14:10"), *alone), alone)
        rest = [(*r[:6], "weekdays") for r in Brenner[1:]]
        self.assertEqual(blocks([(*Brenner[0][:6], "weekend"), *rest], *alone), alone)
        self.assertEqual(blocks([Brenner[0], ("8702", "RJ 87", "kufstein", "14:36", "munich", "15:38", "daily")]), ["", ""])  # It goes back
        # Some days in common are enough, because nigiri joins them only then
        self.assertEqual(blocks([Brenner[0], *rest], *alone), ["1501"] * 3)
        # Two trains with that number: nobody knows which one goes on
        self.assertEqual(blocks([*Brenner, ("8704", "RJ 87", "munich", "13:40", "kufstein", "14:33", "daily")], *alone), [*alone, ""])
        # A train that two others start from, one a day of the week, goes on as either
        either = [Brenner[0], (*Brenner[1][:6], "weekdays"), ("8705", "RJ 87", "kufstein", "14:40", "brenner", "16:10", "weekend")]
        self.assertEqual(len(set(blocks(either))), 1)

    def test_says_which_kind_of_train_it_is(self):
        for kind, feed, line in ((101, "de_DELFI", "ICE 25"), (102, "de_DELFI", "IC 25"), (106, "de_DELFI", "25"), (101, "it_Italo", "25")):
            self.split(feed, [("25", [0.1, 0.2], [8])], kind=kind)
            self.assertEqual(self.read("out", "west", feed + ".zip", "routes.txt")[1].split(",")[2], line)

    def test_calls_romes_metro_as_its_signs_do(self):
        for line, kind, name in (("MEA", 1, "A"), ("MEB1", 1, "B1"), ("MEA", 3, "MEA"), ("M1", 1, "M1")):
            self.split("rome", [(line, [0.1, 0.2], [8])], kind=kind)
            self.assertEqual(self.read("out", "west", "rome.zip", "routes.txt")[1].split(",")[2], name)

    def test_calls_a_train_by_its_company(self):
        self.split("de_DELFI", [("DRF", [0.1, 0.2], [8])], kind=106)
        agency = self.read("out", "west", "de_DELFI.zip", "agency.txt")[1].split(",")[1]
        self.assertEqual(self.read("out", "west", "de_DELFI.zip", "routes.txt")[1].split(",")[2], agency)
        self.assertEqual(json.load(open(self.at("out", "west", "de_DELFI.json")))["networks"][0]["lines"], [agency])

    def test_leaves_out_what_has_ended(self):
        self.assertEqual(self.split("old", [("1", [0.1, 0.2], [8])], last="20261201"), [])

    def test_repeats_the_last_weeks_of_a_file_that_ends(self):
        self.split("late", [("1", [0.1, 0.2], [8])], last="20261230")
        info = json.load(open(self.at("out", "west", "late.json")))
        self.assertEqual((info["last"], info["repeated"], info["trips"]), ("2026-12-30", "2027-03-01", 28))
        days = self.read("out", "west", "late.zip", "calendar_dates.txt")[1:]
        self.assertEqual((days[0], days[-1], len(days)), ("daily,20261231,1", "daily,20270301,1", 61))
        self.assertNotIn("calendar.txt", zipfile.ZipFile(self.at("out", "west", "late.zip")).namelist())
        self.assertEqual(len(transit.choose(self.at("out", "west"), print)), 1)

    def test_repeats_usual_days_rather_than_holidays(self):
        first, last = TODAY - transit.PAST * transit.DAY, datetime.date(2027, 1, 5)
        bits = lambda test: sum(1 << i for i in range((last - first).days + 1) if test(first + i * transit.DAY))
        holiday = lambda d: d >= datetime.date(2026, 12, 24)
        on, until, repeated = transit.prolong({"week": bits(lambda d: d.weekday() < 5 and not holiday(d)), "rest": bits(lambda d: d.weekday() > 4 or holiday(d))}, {"week": 90, "rest": 10}, TODAY)
        runs = lambda s, *day: bool(on[s] >> (datetime.date(*day) - TODAY).days & 1)
        self.assertEqual(until, last)
        self.assertEqual([(runs("week", 2027, 1, d), runs("rest", 2027, 1, d)) for d in (4, 5, 6, 8, 9, 10, 11)],
                         [(False, True)] * 2 + [(True, False)] * 2 + [(False, True)] * 2 + [(True, False)])

    def test_repeats_a_metro_that_ends_before_the_buses(self):
        self.split("city", [("M", [0.1, 0.2], [8, 9]), ("1", [0.3, 0.4], [5, 8, 9, 10])], metros=["M"], metros_end="20270101")
        info = json.load(open(self.at("out", "west", "city.json")))
        self.assertEqual((info["last"], info["repeated"], info["ended"]), ("2027-01-01", "2027-03-01", {"metro": "2027-01-01"}))
        days = [r.split(",")[:2] for r in self.read("out", "west", "city.zip", "calendar_dates.txt")[1:]]
        last = {s: max(d for x, d in days if x == s) for s, _ in days}
        # The bus on the metro's service ends as its operator says
        self.assertEqual((last["metro:short"], last["short"], last["daily"] > "20271201"), ("20270301", "20270101", True))
        self.assertIn("M,metro:short,M-8,M,,0", self.read("out", "west", "city.zip", "trips.txt"))

    def test_a_small_operator_that_ends_early_says_nothing_about_the_map(self):
        for name, trips, kind, ends in (("few", 20, 3, None), ("many", 5, 3, "2027-03-01"), ("metro", 20, 1, "2027-03-01")):
            # Red has one trip a day until January 1, and Blue the rest for the whole year
            path = gtfs(self.at("city.zip"), [("1", [0.1, 0.2], [5]), *((f"{i + 2}", [0.3, 0.4], [8]) for i in range(trips))], metros_end="20270101")
            with zipfile.ZipFile(path) as z:
                files = {n: z.read(n).decode() for n in z.namelist()}
            files["agency.txt"] += "b,Red,http://y,Europe/Rome\n"
            files["routes.txt"] = files["routes.txt"].replace("1,a,1,3", f"1,b,1,{kind}")
            with zipfile.ZipFile(path, "w") as z:
                for n, text in files.items():
                    z.writestr(n, text)
            transit.split(path, "city", [WEST, EAST], self.at("out"), TODAY)
            info = json.load(open(self.at("out", "west", "city.json")))
            self.assertEqual((name, info["repeated"], info["last"] == "2027-01-01", len(info["ended"])), (name, ends, ends is not None, 1))

    def test_repeats_no_buses_that_only_replace_trains(self):
        first, end = TODAY - transit.PAST * transit.DAY, (datetime.date(2027, 1, 10) - TODAY).days + transit.PAST
        on = {"always": (1 << 300) - 1, "ends": (1 << end + 1) - 1, "new": (1 << end + 1) - (1 << end - 17)}
        counts = {"bus of City": {"ends": 90}, "train of City": {"always": 20}, "bus of Late": {"new": 90}, "bus of Other": {"always": 900},
                  "bus of Railway": {"ends": 30}, "train of Railway": {"always": 200}, "bus of SEV Tram": {"ends": 30},
                  "bus of Works": {"ends": 30}, "tram of Works": {"always": 10}, "bus of Name": {"ends": 30},
                  "bus of Jacobs Travel": {"ends": 30}, "bus of Jacobs-Travel": {"always": 30}}
        lines = {"bus of City": {"1", "2", "S1"}, "train of City": {"S1"}, "bus of Late": {"011", "024"}, "bus of Works": {"041", "042"}, "tram of Works": {"041", "042", "043"},
                 "bus of Name": {"SEV13", "RE5", "7"}}
        _, _, repeated, apart = transit.prolong_kinds(on, {k: collections.Counter(x) for k, x in counts.items()}, lines, TODAY)
        self.assertEqual((repeated, sorted(apart)), (None, ["bus of City", "bus of Late"]))

    def test_leaves_a_metro_alone_that_goes_on(self):
        self.split("city", [("M", [0.1, 0.2], [8, 9]), ("1", [0.3, 0.4], [8])], metros=["M"], metros_end="20270601")
        info = json.load(open(self.at("out", "west", "city.json")))
        self.assertEqual((info["repeated"], info["ended"]), (None, {}))

    def test_keeps_the_only_file_with_the_metro_on_sundays(self):
        hours = list(range(24))
        lines = [("M", [0.1, 0.2], hours), *((str(i), [0.3 + i / 10, 0.35 + i / 10], hours) for i in range(5))]
        self.split("few", lines, metros=["M"])
        # The larger file has all of it but the metro's weekends
        path = gtfs(self.at("most.zip"), [*lines, ("9", [0.95, 0.97], hours)], metros=["M"])
        with zipfile.ZipFile(path) as z:
            tables = {n: z.read(n) for n in z.namelist()}
        with zipfile.ZipFile(path, "w") as z:
            for n, x in tables.items():
                z.writestr(n, x.replace(b"short,1,1,1,1,1,1,1,", b"short,1,1,1,1,1,0,0,"))
        transit.split(path, "most", [WEST, EAST], self.at("out"), TODAY)
        self.assertEqual([os.path.basename(f["path"]) for f in transit.choose(self.at("out", "west"), print)], ["most.zip", "few.zip"])

    def test_keeps_the_only_file_that_calls_the_metro_so(self):
        hours = list(range(24))
        for name, more, metros in (("right", [], ["M"]), ("wrong", [("9", [0.95, 0.97], hours)], [])):
            transit.split(gtfs(self.at(name + ".zip"), [("M", [0.1, 0.2], hours), ("1", [0.3, 0.4], hours), ("2", [0.5, 0.6], hours), *more], metros=metros), name, [WEST, EAST], self.at("out"), TODAY)
        found = {os.path.basename(f["path"]): f["without"] for f in transit.choose(self.at("out", "west"), lambda text: None)}
        self.assertEqual((sorted(found), len(found["wrong.zip"]) > 0), (["right.zip", "wrong.zip"], True))

    def test_prefers_the_mended_file(self):
        for name in ("it_nap-rail", "it_rail"):
            self.split(name, [("1", [0.1, 0.2], range(24))])
        self.assertEqual([os.path.basename(f["path"]) for f in transit.choose(self.at("out", "west"), lambda text: None)], ["it_rail.zip"])

    def test_keeps_a_trip_once(self):
        path = gtfs(self.at("bus.zip"), [("1", [0.1, 0.2], [8, 9])])
        with zipfile.ZipFile(path) as z:
            tables = {n: z.read(n).decode() for n in z.namelist()}
        tables["calendar.txt"] += "sunday,0,0,0,0,0,0,1,20260101,20271231\nwinter,1,1,1,1,1,1,1,20260101,20270110\n"
        # 8 again on Sundays, and 9 again with days of its own once the first has ended
        tables["trips.txt"] = "route_id,service_id,trip_id,shape_id\n1,daily,1-8,1\n1,sunday,b,1\n1,winter,1-9,1\n1,daily,c,1\n"
        tables["stop_times.txt"] += "".join(r.replace("1-8", "b") + "\n" for r in tables["stop_times.txt"].split("\n") if r.startswith("1-8")) + "".join(r.replace("1-9", "c") + "\n" for r in tables["stop_times.txt"].split("\n") if r.startswith("1-9"))
        with zipfile.ZipFile(path, "w") as z:
            for n, x in tables.items():
                z.writestr(n, x)
        transit.split(path, "bus", [WEST, EAST], self.at("out"), TODAY)
        zipped = transit.Tables(self.at("out", "west", "bus.zip"))
        on = zipped.services(TODAY)
        days = {r["trip_id"]: on[r["service_id"]] for r in zipped.dicts("trips.txt")}
        self.assertEqual(sorted(days), ["1-8", "1-9", "c"])
        self.assertEqual((days["1-9"].bit_length(), days["1-9"] & days["c"], days["1-9"] | days["c"] == days["1-8"]), (11, 0, True))

    def test_expects_each_departure_once(self):
        self.split("one", [("1", [0.1, 0.2], [8, 9])])
        self.split("two", [("A", [0.1001, 0.2001], [9])])
        self.assertEqual([len(f["expected"]) for f in transit.choose(self.at("out", "west"), print)], [2, 0])

    def test_leaves_out_doubles(self):
        hours = list(range(24))
        self.split("all", [("1", [0.1, 0.2, 0.3], hours), ("2", [0.6, 0.7], hours)])
        self.split("city", [("One", [0.1001, 0.2001, 0.3001], hours)])  # 11 m beside, under another name
        self.split("other", [("1", [0.1, 0.2, 0.4], hours)])
        lines = []
        found = transit.choose(self.at("out", "west"), lines.append)
        names = [f["path"].rpartition("/")[2] for f in found]
        self.assertEqual([f["isMinor"] for f in found], [False, False])
        self.assertEqual(names, ["all.zip", "other.zip"])
        self.assertEqual(lines[0], "city is left out: 100% of its departures are in other files")

    def test_keeps_the_last_good_file(self):
        many, few = [("1", [0.1, 0.2], range(20))], [("1", [0.1, 0.2], range(5))]
        said, files = [], {"it_Bus": ("file://" + gtfs(self.at("web.zip"), many), "1")}
        self.addCleanup(setattr, transit, "listed", transit.listed)
        transit.listed = lambda countries: files
        self.addCleanup(setattr, netex, "listed", netex.listed)
        netex.listed = lambda get, today: {}
        go = lambda *anyway: transit.refresh(self.at("feeds"), {"it"}, TODAY, lambda text, look=False: said.append(text), anyway)["it_Bus"][1]
        self.assertEqual((go(), said), ("1", []))
        files["it_Bus"] = ("file://" + gtfs(self.at("web.zip"), few), "2")
        self.assertEqual((go(), len(said)), ("1", 1))
        self.assertEqual((go(), len(said)), ("1", 1))  # It isn't downloaded twice
        files["it_Bus"] = (files["it_Bus"][0], "3")
        self.assertEqual(go("it_Bus"), "3")

        with open(self.at("web.zip"), "w") as f:
            f.write("half a file")
        files["it_Bus"] = (files["it_Bus"][0], "4")
        self.assertEqual((go(), "can't be used" in said[-1]), ("3", True))
        gtfs(self.at("web.zip"), many)
        self.assertEqual(go(), "4")

        def gone(countries):
            raise OSError("no answer")
        transit.listed = gone
        self.assertEqual((go(), "Transitous can't be read" in said[-1]), ("4", True))
        with self.assertRaises(OSError):  # Germany would have no timetables at all
            transit.refresh(self.at("feeds"), {"it", "de"}, TODAY, lambda text, look=False: None)


class Versions(Case):
    """Two files that have the same network with other times."""

    def compare(self, mine, other, agency="Blue Bus", kind=3, **more):
        for name, lines, options in (("it_city", mine, {**more, "kind": kind}), ("it_nap-city", other, {"agency": agency, "kind": kind})):
            transit.split(gtfs(self.at(name + ".zip"), lines, **options), name, [WEST, EAST], self.at("out"), TODAY)
        return {os.path.basename(f["path"])[:-4]: f for f in transit.choose(self.at("out", "west"), lambda text: None)}

    def left(self, feed, of=lambda day: day.weekday()):
        first = datetime.date.fromisoformat(feed["day"])
        days = versions.without(feed["path"], self.at("left.zip"), feed["without"], first, transit.Tables(feed["path"]).services(first), feed["has"])
        return {trip: {of(first + i * transit.DAY) for i in range(28) if bits >> i & 1} for trip, bits in days.items()}

    LINES = [("1", [0.1, 0.12, 0.14], [8, 10, 12]), ("2", [0.2, 0.22, 0.24], [8, 10, 12]), ("3", [0.3, 0.32, 0.34], [8, 10, 12])]

    def test_shows_a_line_once(self):
        other = [(name + "_OP1", at, [9, 11, 13]) for name, at, _ in self.LINES]
        found = self.compare(self.LINES, [*other, ("9_OP1", [0.6, 0.65], [9])])
        self.assertEqual(found["it_city"]["without"], {})
        self.assertEqual(self.left(found["it_nap-city"]), {"9_OP1-9": set(range(7))})

    def test_keeps_the_days_that_only_one_file_has(self):
        path, other = self.at("it_city.zip"), [(name, at, [9, 11, 13]) for name, at, _ in self.LINES]
        self.compare(self.LINES, other)
        with zipfile.ZipFile(path) as z:
            tables = {n: z.read(n).replace(b"daily,1,1,1,1,1,1,1,", b"daily,1,1,1,1,1,0,0,") for n in z.namelist()}
        with zipfile.ZipFile(path, "w") as z:
            for n, x in tables.items():
                z.writestr(n, x)
        transit.split(path, "it_city", [WEST, EAST], self.at("out"), TODAY)
        found = {os.path.basename(f["path"])[:-4]: f for f in transit.choose(self.at("out", "west"), lambda text: None)}
        self.assertEqual(set(map(tuple, self.left(found["it_nap-city"]).values())), {(5, 6)})

    def test_fills_a_single_day_without_trips(self):
        path, other, day = self.at("it_city.zip"), [(name, at, [9, 11, 13]) for name, at, _ in self.LINES], TODAY + 8 * transit.DAY
        self.compare(self.LINES, other)
        with zipfile.ZipFile(path, "a") as z:
            z.writestr("calendar_dates.txt", f"service_id,date,exception_type\ndaily,{day:%Y%m%d},2\n")
        transit.split(path, "it_city", [WEST, EAST], self.at("out"), TODAY)
        found = {os.path.basename(f["path"])[:-4]: f for f in transit.choose(self.at("out", "west"), lambda text: None)}
        self.assertEqual(set(map(tuple, self.left(found["it_nap-city"], lambda day: day).values())), {(day,)})

    def test_prefers_a_metro_that_is_not_called_a_bus(self):
        found = self.compare(self.LINES, [(name + "_OP1", at, [9, 11, 13]) for name, at, _ in self.LINES], metros=["1"], metros_end="20261231")
        self.assertEqual([days for days in self.left(found["it_nap-city"]).values() if days], [])

    def test_keeps_another_operator_on_the_same_street(self):
        found = self.compare(self.LINES, [("X", [0.1, 0.12, 0.14], [9, 11, 13])], agency="Red Bus")
        self.assertEqual(found["it_nap-city"]["without"], {})

    def test_shows_a_trip_that_two_operators_name_once(self):
        others = [(f"5{i}", [0.5 + i / 50, 0.51 + i / 50], [9]) for i in range(8)]
        shown = lambda found: sorted(trip for name in found for trip, days in self.left(found[name]).items() if days and trip[0] == "1")
        # Red has one of Blue's trips, and one of its own
        found = self.compare(self.LINES, [*others, ("1", [0.1, 0.12, 0.14], [10, 11])], agency="Red Bus")
        self.assertEqual(shown(found), ["1-10", "1-11", "1-12", "1-8"])
        self.assertEqual(found["it_city"]["without"], {})
        # Its trips go on for longer, so they are the ones to keep
        found = self.compare(self.LINES, [*others, ("1", [0.1, 0.12, 0.14, 0.16, 0.18, 0.19], [8, 10])], agency="Red Bus")
        self.assertEqual((shown(found), sorted(self.left(found["it_city"]))), (["1-10", "1-12", "1-8"], ["1-12"] + [f"{i}-{h}" for i in (2, 3) for h in (10, 12, 8)]))
        # A timetable that ends before the week that whole networks are compared in
        found = self.compare([("1", [0.1, 0.12, 0.14], [5, 8]), *self.LINES[1:]], [*others, ("1", [0.1, 0.12, 0.14], [5])], agency="Red Bus", metros_end="20270105")
        self.assertEqual(min(self.left(found["it_nap-city"], lambda day: day)["1-5"]), datetime.date(2027, 1, 6))
        # The next town's line 1 goes elsewhere, and so does the bus in the other direction
        for at in ([0.7, 0.72], [0.1, 0.05]):
            found = self.compare(self.LINES, [*others, ("1", at, [8, 10])], agency="Red Bus")
            self.assertEqual(shown(found), ["1-10", "1-10", "1-12", "1-8", "1-8"])

    def test_keeps_another_operators_trains(self):
        # Italo's go the same way as Trenitalia's, about as often. The file of South Tyrol has the very same trains
        found = self.compare(self.LINES, [(name, at, [9, 11, 13]) for name, at, _ in self.LINES], agency="Red Train", kind=2)
        self.assertEqual(found["it_nap-city"]["without"], {})
        lines = [("1", [0.1, 0.12, 0.14, 0.16, 0.18], [8, 10, 12]), ("2", [0.2, 0.22], [8, 10, 12])]
        found = self.compare(lines, [(name, at, [8, 10, 13]) for name, at in (("1", lines[0][1]), ("X", lines[1][1]))], agency="Red Train", kind=2)
        self.assertEqual(sorted(self.left(found["it_nap-city"])), ["1-13", "X-10", "X-13", "X-8"])  # One stop alone is no proof

    def test_shows_a_train_once_that_has_another_line_in_each_file(self):
        def left(number, at=(0.3, 0.32), late=0, line="ICE"):
            others = [(f"5{i}", [0.5 + i / 50, 0.51 + i / 50], [9]) for i in range(8)]
            transit.split(gtfs(self.at("de.zip"), [*others, ("IC 91", [0.3, 0.32], [8, 10, 12])], agency="German Trains", kind=2, number="0000{}"), "de", [WEST, EAST], self.at("out"), TODAY)
            transit.split(gtfs(self.at("at.zip"), [(line, list(at), [8, 10])], agency="Austrian Trains", kind=2, number=number, late=late), "at", [WEST, EAST], self.at("out"), TODAY)
            found = {os.path.basename(f["path"])[:-4]: f for f in transit.choose(self.at("out", "west"), lambda text: None)}
            return sorted(t for f in found.values() for t, days in self.left(f).items() if days and t.startswith("IC"))
        german = ["IC 91-10", "IC 91-12", "IC 91-8"]
        self.assertEqual(left("ICE {}"), german)
        # One file's stop is at another end of the station, or its time is a minute off
        self.assertEqual(left("ICE {}", at=(0.304, 0.324)), german)
        self.assertEqual(left("ICE {}", late=1), german)
        # Two trains that leave together, or the next one a minute later, and a train without a number
        for number, late in (("ICE 7{}", 0), ("ICE 7{}", 1), ("ICE {}", 3), ("", 0)):
            self.assertEqual(left(number, late=late), [*german, "ICE-10", "ICE-8"])
        # The same on one line. Two railways can number one train differently, and then it leaves in the same minute
        self.assertEqual(left("ICE 7{}", line="IC 91"), german)
        self.assertEqual(left("ICE {}", late=1, line="IC 91"), german)
        self.assertEqual(left("ICE 7{}", late=1, line="IC 91"), sorted([*german, "IC 91-10", "IC 91-8"]))

    def test_shows_an_operators_buses_without_line_names_once(self):
        found = self.compare(self.LINES, [("Autobus", [0.1, 0.12, 0.14], [9, 11, 13])], agency="BLUE BUS")
        self.assertEqual(self.left(found["it_nap-city"]), {})


class Netex(Case):
    def test_becomes_gtfs(self):
        point = lambda i, more="": f'<StopPointInJourneyPattern id="p{i}" order="{i}"><ScheduledStopPointRef ref="s{i}"/><OnwardServiceLinkRef ref="l{i}"/>{more}</StopPointInJourneyPattern>'
        stop = lambda i: f'<ScheduledStopPoint id="s{i}"><Name>Stop {i}</Name><Location><Longitude>{0.1 * i:.1f}</Longitude><Latitude>45</Latitude></Location></ScheduledStopPoint>'
        time = lambda i, clock: f'<TimetabledPassingTime><StopPointInJourneyPatternRef ref="p{i}"/><DepartureTime>{clock}</DepartureTime></TimetabledPassingTime>'
        with open(self.at("a.xml"), "w") as f:
            f.write(f"""<a xmlns="http://www.netex.org.uk/netex" xmlns:gml="http://www.opengis.net/gml/3.2"><Operator id="o"><Name>Blue Bus</Name></Operator>
<UicOperatingPeriod id="u"><FromDate>2026-12-31T00:00:00</FromDate><ValidDayBits>1011</ValidDayBits></UicOperatingPeriod><DayTypeAssignment><OperatingPeriodRef ref="u"/><DayTypeRef ref="d"/></DayTypeAssignment>
<Line id="7"><Name>Long</Name><PublicCode>7</PublicCode><TransportMode>tram</TransportMode><OperatorRef ref="o"/></Line>{stop(1)}{stop(2)}
<ServiceLink id="l1"><gml:LineString><gml:posList>0.1 45 0.15 45.1 0.2 45</gml:posList></gml:LineString></ServiceLink>
<ServiceJourneyPattern id="j"><RouteView><LineRef ref="7"/></RouteView><pointsInSequence>{point(1)}{point(2, "<ForBoarding>false</ForBoarding>")}</pointsInSequence></ServiceJourneyPattern>
<ServiceJourney id="t"><dayTypes><DayTypeRef ref="d"/></dayTypes><ServiceJourneyPatternRef ref="j"/><passingTimes>{time(1, "23:55:00")}{time(2, "00:05:00")}</passingTimes></ServiceJourney>
<ServiceCalendar id="calendar:c"><dayTypes><DayType id="d"/></dayTypes></ServiceCalendar>
<ServiceJourney id="t2"><dayTypes><DayTypeRef ref="day:c"/></dayTypes><ServiceJourneyPatternRef ref="j"/><passingTimes>{time(1, "08:00:00")}{time(2, "08:10:00")}</passingTimes></ServiceJourney></a>""")
        netex.to_gtfs(self.at("a.xml"), self.at("a.zip"))
        table = lambda name: self.read("a.zip", name + ".txt")[1:]
        self.assertEqual(table("stop_times"), ["t,23:55:00,23:55:00,s1,0,0,0", "t,24:05:00,24:05:00,s2,1,1,0", "t2,08:00:00,08:00:00,s1,0,0,0", "t2,08:10:00,08:10:00,s2,1,1,0"])
        self.assertEqual(table("routes"), ["7,o,7,Long,0"])
        self.assertEqual(table("calendar_dates"), [f"{s},{day},1" for s in ("s0", "s1") for day in ("20261231", "20270102", "20270103")])
        self.assertEqual(table("shapes")[1], "j,45.1,0.15,1")
        self.assertEqual(transit.busy(self.at("a.zip"), TODAY), 6)

    def test_puts_stops_in_order(self):
        def written(clocks, order):
            rows = []
            netex.write_times(type("", (), {"writerows": rows.extend}), "t", [(str(i), "", c) for i, c in clocks], {str(i): (f"s{i}", True, True, order(i)) for i, _ in clocks}, {f"s{i}": ("", 45, i / 10) for i in range(20)})
            return [(r[3], r[1][:5]) for r in rows]
        # Italo lists its stops as 1, 10, 11, 2
        self.assertEqual(written([(1, "20:00:00"), (10, "04:00:00"), (11, "05:00:00"), (2, "21:00:00")], lambda i: i), [("s1", "20:00"), ("s2", "21:00"), ("s10", "28:00"), ("s11", "29:00")])
        # Another operator numbers them wrongly
        self.assertEqual(written([(1, "08:00:00"), (2, "09:00:00"), (3, "10:00:00")], lambda i: -i), [("s1", "08:00"), ("s2", "09:00"), ("s3", "10:00")])

        # A third has its stops anywhere, with the right times
        self.assertEqual(written([(1, "08:00:00"), (4, "11:00:00"), (2, "09:00:00"), (3, "10:00:00")], lambda i: 0), [("s1", "08:00"), ("s2", "09:00"), ("s3", "10:00"), ("s4", "11:00")])
        # And here only one time is wrong
        self.assertEqual(written([(1, "08:00:00"), (2, "09:00:00"), (3, "07:00:00"), (4, "11:00:00")], lambda i: i), [("s1", "08:00"), ("s2", "09:00"), ("s3", "09:00"), ("s4", "11:00")])

    def test_takes_the_part_of_a_line_between_two_stops(self):
        whole = [(45, 9 + i / 100) for i in range(11)]
        self.assertEqual(netex.between(whole, (45, 9.02), (45, 9.05)), whole[2:6])
        self.assertEqual(netex.between([p[::-1] for p in whole], (45, 9), (45, 9.1)), whole)
        self.assertEqual(netex.between(whole, (45, 9.05), (45, 9.02)), [(45, 9.05), (45, 9.02)])  # The line goes the other way


class Weeks(unittest.TestCase):
    def test_reads_a_week_as_a_week(self):
        week = lambda found: [f"{d:%m-%d}" for d in sorted(found)]
        self.assertEqual(week(netex.dates_of("2026-12-31", "2027-01-03", "1011", "")), ["12-31", "01-02", "01-03"])
        self.assertEqual(week(netex.dates_of("2026-12-29", "2027-04-03", "0000011", "Calendario dal 2027-01-07 al 2027-01-17")), ["01-09", "01-10", "01-16", "01-17"])
        self.assertEqual(week(netex.dates_of("2026-12-29", "2027-01-05", "1000000", "")), ["01-04"])


class Lines(Case):
    def compared(self, signs, old, new, on_map=True, light_rail=()):
        """What's found when a map with the metro 1, the tram M 2 and trams 30 to 39 gets a new timetable. `old` and `new` say which have times."""
        for folder in ("old", "new"):
            os.makedirs(self.at(folder))
            with open(self.at(folder, "manifest.json"), "w") as f:
                json.dump({"bbox": [10, 45, 11, 46], "timezone": "Europe/Rome", "timetables": [{"name": "A", "last": "2030-01-01"}]}, f)
            with contextlib.closing(sqlite3.connect(self.at(folder, "places.sqlite"))) as db:
                db.execute("CREATE TABLE place (id, name, kind, lat, lon, weight)")
            with contextlib.closing(sqlite3.connect(self.at(folder, "railways.sqlite"))) as db:
                db.execute("CREATE TABLE line (id, ref, mode)")
                db.executemany("INSERT INTO line VALUES (?, ?, ?)", [("a", "1", "subway"), ("b", "M 2", "tram"), ("c", "", "tram"), ("d", "7", "train")] + [(f"e{n}", str(n), "tram") for n in range(30, 40)] + [(f"u{n}", f"U{n}", "train") for n in light_rail] if on_map else [])
                db.commit()
        answers = lambda rails: {"searches": [], "trips": [], "departures": [{"bus": 1}] * 3, "expected": [], "served": [], "departed": 1, "signs": signs, "rails": rails}
        was, check.ask = check.ask, lambda tool, folder, questions: answers(new if folder.endswith("new") else old)
        try:
            return check.compare_app(self.at("new"), self.at("old"), "", TODAY)
        finally:
            check.ask = was

    def test_lines_without_times(self):
        problems, notes = self.compared(["L1", "M2"], [True] * 12, [True, False] + [True] * 10)
        self.assertEqual((problems, notes), ([], ["1 of 12 metro and tram lines have no times next week: M 2"]))

    def test_lines_that_lost_their_times(self):
        problems, _ = self.compared(["L1", "M2"], [True] * 12, [False] * 4 + [True] * 8)
        self.assertEqual(problems, ["public transport: 4 of 12 metro and tram lines have no times next week any more, such as 1, M 2, 30, 31"])

    def test_buses_that_a_file_calls_trams(self):
        problems, _ = self.compared(["L1", "M2"] + [str(n) for n in range(100, 120)], [True] * 12, [True] * 12)
        self.assertEqual(len(problems), 1)
        self.assertIn("100, 101, 102, 103, 104 and 15 more of the timetable's 22", problems[0])

    def test_light_rail_that_the_map_draws_as_trains(self):
        problems, _ = self.compared([f"U{n}" for n in range(1, 16)], [True] * 12, [True] * 12, light_rail=range(1, 16))
        self.assertEqual(problems, [])

    def test_buses_that_a_file_calls_trams_where_the_map_has_none(self):
        problems, _ = self.compared([str(n) for n in range(100, 120)], [], [], on_map=False)
        self.assertEqual(len(problems), 1)
        self.assertIn("20. They may be buses", problems[0])


class Unlike(unittest.TestCase):
    def test_finds_a_metro_that_is_missing_on_one_day(self):
        zone = ZoneInfo("Europe/Rome")
        like = [[40.8, 14.2, datetime.datetime(2027, 1, day, 8, i, tzinfo=zone).timestamp(), 2, "naples"] for day in (22, 23) for i in range(20)]
        found = check.unlike(like, [True] * 20 + [False] * 15 + [True] * 5, zone)
        self.assertEqual(len(found), 2)
        self.assertIn("20 departures of metros on a Saturday in all files, 15 have none like them", found[0])
        # A small operator without its Saturdays doesn't show among all of them
        many = [[*e[:4], "rome"] for e in like for _ in range(9)]
        found = check.unlike(like + many, [True] * 20 + [False] * 20 + [True] * len(many), zone)
        self.assertEqual(len(found), 1)
        self.assertIn("in naples, 20 have none", found[0])
        self.assertEqual(check.unlike(like, [True] * 38 + [False] * 2, zone), [])


class Drive(unittest.TestCase):
    @unittest.skipUnless(importlib.util.find_spec("valhalla"), "needs pyvalhalla")
    def test_opens_several_maps_at_the_same_time(self):
        maps = [os.path.join(check.ROOT, "TestMaps", x) for x in ("bologna", "gordes")] * 2
        trips = [check.pairs(check.towns(x), 5) for x in maps]
        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            found = list(pool.map(lambda x: check.drive(os.path.join(x[0], "routing.tar"), x[1]), zip(maps, trips)))
        self.assertTrue(all(sum(x is not None for x in one["auto"]) > 2 for one in found))


class Border(unittest.TestCase):
    def test_lines(self):
        border = MultiPolygon([box(0, 0, 1, 1).difference(box(0.4, 0.4, 0.5, 0.5))])
        self.assertEqual([len(p) for p in build.lines(border)], [2])
        self.assertEqual(build.lines(MultiPolygon([box(0, 0, 0.000001, 0.000001)])), [["?AA??@@??A"]])


class Borders(unittest.TestCase):
    def map(self, id, *points):
        return {"id": id, "name": id.title(), "crossings": {"points": [list(p) for p in points], "minutes": ""}}

    def test_finds_a_main_road_that_ends_at_the_border(self):
        west = self.map("west", ("east", 0, 0, 44.5, 11.0), ("east", 2, 0, 44.6, 11.0), ("east", 6, 0, 44.7, 11.0), ("north", 0, 0, 45.0, 10.5))
        # The same motorway, 50 m away. The third road is only a small one
        east = self.map("east", ("west", 0, 0, 44.50045, 11.0))
        found = check.borders(west, {"east": east})
        self.assertEqual(found, ["1 main road from West into East is only in West's map, such as the primary at 44.60000, 11.00000"])
        self.assertEqual(check.borders(east, {"west": west}), found)
        east["crossings"]["points"].append(["west", 1, 0, 44.6, 11.0])  # A trunk road in the other one is the same road
        self.assertEqual(check.borders(west, {"east": east}), [])

    def test_an_older_map_without_crossings_has_none(self):
        self.assertEqual(check.borders({"id": "west", "name": "West"}, {"east": self.map("east")}), [])


class Files(Case):
    def files(self, there, r=WEST):
        """The names of a region's files, when the operators have `there`."""
        for module, name, other in ((release.regions, "load", lambda: [WEST, EAST]), (transit, "refresh", lambda *a: dict(there))):
            self.addCleanup(setattr, module, name, getattr(module, name))
            setattr(module, name, other)
        run = release.Run(self.at("work"), to=self.at("web"), today=TODAY)
        with contextlib.redirect_stdout(io.StringIO()):
            return [os.path.basename(f["path"]) for f in run.timetables([r])[r["id"]]]

    def test_cuts_up_a_file_without_stops_in_any_region(self):
        self.assertEqual(self.files({"far": (gtfs(self.at("far.zip"), [("1", [5, 6], [8])]), "1")}), [])
        with open(self.at("work", "split", "split.json")) as f:
            self.assertEqual(json.load(f)["files"], {"far": "1"})

    def test_forgets_a_file_that_is_no_longer_listed(self):
        near = {name: (gtfs(self.at(name + ".zip"), [(name, [at, at + 0.1], [8])]), "1") for name, at in (("it_a", 0.1), ("it_b", 0.5))}
        self.assertEqual(self.files(near), ["it_a.zip", "it_b.zip"])
        del near["it_a"]
        self.assertEqual(self.files(near), ["it_b.zip"])

    def test_cuts_a_file_up_for_regions_that_an_earlier_run_left_out(self):
        """A run for one region doesn't leave a hole for the next one, which has more."""
        near = {"it_a": (gtfs(self.at("it_a.zip"), [("1", [0.1, 0.2, 1.5, 1.6], [8])]), "1")}
        self.assertEqual((self.files(near), self.files(near, EAST)), (["it_a.zip"], ["it_a.zip"]))

    def test_takes_the_files_of_every_country_with_maps(self):
        """Else a map at the border would lose its foreign trains when only its own country is released."""
        asked = []
        with unittest.mock.patch.object(release.regions, "load", lambda: [WEST, EAST]), unittest.mock.patch.object(transit, "refresh", lambda folder, codes, *a: asked.append(codes) or {}):
            run = release.Run(self.at("work"), to=self.at("web"), today=TODAY)
            run.listed = [{"info": {"country": c, "format": f}} for c, f in (("Austria", build.FORMAT), ("France", build.FORMAT - 1))]
            with contextlib.redirect_stdout(io.StringIO()):
                run.timetables([WEST])
        self.assertEqual(asked, [{"at", "it"}])

    def test_cuts_a_file_up_again_when_a_part_is_missing(self):
        near = {"it_a": (gtfs(self.at("it_a.zip"), [("1", [0.1, 0.2], [8])]), "1")}
        self.files(near)
        for end in (".json", ".npy", ".ways.npz"):
            os.remove(self.at("work", "split", "west", "it_a" + end))
            self.assertEqual(self.files(near), ["it_a.zip"], end)

    def test_tries_a_file_again_that_could_not_be_cut_up(self):
        with open(self.at("bad.zip"), "w") as f:
            f.write("not a zip")
        self.assertEqual(self.files({"it_a": (self.at("bad.zip"), "1")}), [])
        self.assertEqual(self.files({"it_a": (gtfs(self.at("it_a.zip"), [("1", [0.1, 0.2], [8])]), "1")}), ["it_a.zip"])

    def test_cuts_a_file_again_for_a_map_that_is_built_again(self):
        """A good map's part is deleted, to save room."""
        self.files({name: (gtfs(self.at(name + ".zip"), [(name, [at, at + 0.1], [8])]), "1") for name, at in (("it_a", 0.1), ("it_b", 0.5))})
        run = release.Run(self.at("work"), to=self.at("web"), today=TODAY)
        with contextlib.redirect_stdout(io.StringIO()):
            before = run.timetables([WEST])["west"]
            run.drop("split", "west", "it_a.zip")
            feeds = run.timetables([WEST])["west"]
            self.assertEqual((feeds, run.print_of(feeds)), (before, run.print_of(before)))
            self.assertFalse(os.path.exists(feeds[0]["path"]))
            run.cut_again(WEST, feeds)
        self.assertTrue(all(os.path.exists(f["path"]) for f in feeds))

    def test_makes_every_timetable_again_after_a_change_to_the_choice_of_trips(self):
        near = {"it_a": (gtfs(self.at("it_a.zip"), [("1", [0.1, 0.2], [8])]), "1")}
        self.files(near)
        run = release.Run(self.at("work"), to=self.at("web"), today=TODAY)
        feeds = [{"path": "it_a.zip", "version": "1"}]
        before, path = run.print_of(feeds), self.at("work", "split", "west", "it_a.zip")
        with open(path, "w") as f:
            f.write("old")
        self.files(near)
        with open(path, "rb") as f:
            self.assertEqual(f.read(), b"old")  # The same files and rules, so nothing is cut again
        self.addCleanup(setattr, transit, "RULES", transit.RULES)
        transit.RULES += 1
        self.files(near)
        self.assertTrue(zipfile.is_zipfile(path))
        self.assertNotEqual(run.print_of(feeds), before)

    def test_tells_where_another_source_is_needed(self):
        """At six stops the bus of a file from Transitous calls, and at two one from a second source."""
        at = [x / 10 for x in range(1, 10)]
        self.files({name: (gtfs(self.at(name + ".zip"), [(name, lons, [8])]), "1") for name, lons in (("it_a", at[:6]), ("it_nap-b", at[6:8]))})
        for stops, poor, alone in ((at[:7], {}, True), (at[:8], {}, False), (at + [0.01, 0.05], {"West": "West (27%)"}, False)):
            run = release.Run(self.at("work"), to=self.at("web"), today=TODAY)
            notes = run.sources(WEST, [(0.5, x, 150) for x in stops])
            self.assertEqual((len(notes), run.poor, run.alone), (1 + len(poor), poor, {"West": alone}), notes)

    def test_looks_at_each_day(self):
        self.assertIsNone(transit.worst([0.2] * 6 + [0.6]))  # Many buses don't run on a Sunday
        self.assertEqual(transit.worst([0.1, 0.1, 0.8, 0.1, 0.1, 0.3, 0.5]), (2, 0.8))


class Changes(Case):
    """Trips with a change that a file has as one."""

    def file(self, *trips):
        """Each has its number, its service and its calls: a stop, and when it comes and goes as minutes after 6:00."""
        clock = lambda m: f"{6 + m // 60:02}:{m % 60:02}:00"
        path = self.at("rail.zip")
        with zipfile.ZipFile(path, "w") as z:
            for name, head, rows in (("agency", "agency_id,agency_name,agency_url,agency_timezone", ["a,Rail,http://x,Europe/Rome"]), ("routes", "route_id,agency_id,route_short_name,route_type", ["r,a,R,2"]),
                                     ("calendar", "service_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_date,end_date", ["daily,1,1,1,1,1,1,1,20260101,20271231", "sunday,0,0,0,0,0,0,1,20260101,20271231"]),
                                     ("stops", "stop_id,stop_name,stop_lat,stop_lon", [f"{x},Stop {x},0.5,0.{i + 1}" for i, x in enumerate("ABCDEF")]),
                                     ("trips", "route_id,service_id,trip_id,trip_short_name,trip_headsign", [f"r,{s},t{i},{n},Stop {calls[-1][0]}" for i, (n, s, calls) in enumerate(trips)]),
                                     ("stop_times", "trip_id,arrival_time,departure_time,stop_id,stop_sequence", [f"t{i},{clock(a)},{clock(b)},{x},{j}" for i, (*_, calls) in enumerate(trips) for j, (x, a, b) in enumerate(calls)])):
                z.writestr(name + ".txt", "\n".join([head, *rows]) + "\n")
        return path

    def trains(self, *trips):
        """What is there on a Sunday: each train's number, headsign, stops and when it leaves the first."""
        t = transit.Tables(changes.apart(self.file(*trips), self.at("apart"), TODAY))
        on, calls = t.services(TODAY), collections.defaultdict(list)
        for r in t.dicts("stop_times.txt"):
            calls[r["trip_id"]].append(r)
        sunday = (6 - TODAY.weekday()) % 7
        return sorted((r["trip_short_name"], r["trip_headsign"], "".join(c["stop_id"] for c in calls[r["trip_id"]]), calls[r["trip_id"]][0]["departure_time"]) for r in t.dicts("trips.txt") if on[r["service_id"]] >> sunday & 1)

    def test_takes_a_trip_with_a_change_apart(self):
        one = ("1", "daily", [("A", 0, 0), ("B", 10, 12), ("C", 20, 22), ("D", 30, 30)])
        first = ("1/2", "daily", [("A", 0, 0), ("B", 10, 50), ("E", 60, 62), ("F", 70, 70)])
        self.assertEqual(self.trains(one, first), [("1", "Stop D", "ABCD", "06:00:00"), ("2", "Stop F", "BEF", "06:50:00")])
        # The second train has more stops in a trip of its own, and here the wait is missing
        two, wrong = ("2", "daily", [("C", 30, 30), ("B", 40, 50), ("E", 60, 62), ("F", 70, 70)]), ("1/2", "daily", [("A", 0, 0), ("B", 10, 10), ("E", 60, 62), ("F", 70, 70)])
        self.assertEqual(self.trains(one, two, wrong), [("1", "Stop D", "ABCD", "06:00:00"), ("2", "Stop F", "CBEF", "06:30:00")])

    def test_leaves_a_train_that_only_gets_another_number(self):
        self.assertEqual(self.trains(("1/2", "daily", [("A", 0, 0), ("B", 10, 20), ("C", 30, 30)]), ("3/4", "daily", [("A", 5, 5), ("B", 15, 25), ("C", 35, 35)])),
                         [("1/2", "Stop C", "ABC", "06:00:00"), ("3/4", "Stop C", "ABC", "06:05:00")])

    def test_keeps_a_train_on_the_days_when_it_goes_alone(self):
        trips = ("1", "sunday", [("A", 0, 0), ("B", 10, 12), ("C", 20, 20)]), ("1/2", "daily", [("A", 0, 0), ("B", 10, 50), ("E", 60, 60)])
        self.trains(*trips)
        t = transit.Tables(self.at("apart", "rail.zip"))
        on = t.services(TODAY)
        self.assertEqual(sorted((r["trip_short_name"], transit.ones(on[r["service_id"]] & 127)) for r in t.dicts("trips.txt")), [("1", 1), ("1", 6), ("2", 7)])


class Together(Case):
    PROGRAM = """
import subprocess, sys, time
sys.path.insert(0, {folder!r})
import together

def work(name):
    print(name, flush=True)
    time.sleep(60)

if __name__ == "__main__":
    if sys.argv[1:]:
        together.end_with_parent()
        subprocess.Popen([sys.executable, "-c", "import time; print('tool', flush=True); time.sleep(60)"])
        work("build")
    else:
        with together.workers(1) as pool:
            pool.submit(work, "worker")
            together.run([sys.executable, __file__, "build"])
"""

    def test_everything_ends_with_a_release_that_is_killed(self):
        """Its workers, its builds and their tools."""
        path = self.at("program.py")
        with open(path, "w") as f:
            f.write(self.PROGRAM.format(folder=os.path.dirname(release.__file__)))
        # All of them have the same output, which ends with the last one
        with subprocess.Popen([sys.executable, path], stdout=subprocess.PIPE, text=True) as program:
            self.assertEqual(sorted(program.stdout.readline().strip() for _ in range(3)), ["build", "tool", "worker"])
            program.kill()
            began = time.time()
            self.assertEqual(program.stdout.read(), "")
            self.assertLess(time.time() - began, 20)


class Release(Case):
    """Which regions are built, held back and published, without building a map."""

    def setUp(self):
        super().setUp()
        self.version, self.bad, self.built, self.date, self.more = "1", set(), [], "2026-12-30", ["trails.sqlite", "railways.sqlite"]
        self.crossings, self.behind = True, []
        self.cut = release.Run.cut
        for module, name, other in ((check, "check", lambda new, *a: ([p for p, file in check.FILES.items() if p != "articles" and not os.path.exists(os.path.join(new, file))] + ["it's bad"] * (os.path.basename(new) in self.bad), [])), (check, "packcheck", lambda: ""),
                                    (release.Run, "timetables", lambda run, chosen: {r["id"]: [{"path": "bus.zip", "version": self.version, "expected": []}] for r in chosen}), (check, "stops", lambda folder: []),
                                    (release.Run, "cut", lambda run, wanted: None), (release.pictures, "ranks", lambda **more: None), (publish, "lock", lambda **more: contextlib.nullcontext()), (release.together.subprocess, "run", self.build)):
            self.addCleanup(setattr, module, name, getattr(module, name))
            setattr(module, name, other)

    def build(self, args, **more):
        """Stands in for build.py."""
        name, out, only = args[2], args[args.index("--out") + 1], args[args.index("--only") + 1:] if "--only" in args else []
        folder, r = os.path.join(out, name), {"west": WEST, "east": EAST}[name]
        self.built.append(" ".join([name, *only]))
        if only == ["articles"]:
            return type("Done", (), {"returncode": 0})
        os.makedirs(os.path.join(folder, "timetable"), exist_ok=True)
        open(os.path.join(folder, "timetable", "tt.bin"), "w").write(self.version)
        for part in () if only else ("map.mbtiles", "places.sqlite", "routing.tar", *self.more):
            open(os.path.join(folder, part), "w").write(name + self.date)
        path = os.path.join(folder, "manifest.json")
        date = json.load(open(path))["date"] if only else self.date
        info = {"format": build.FORMAT, "id": name, "name": r["name"], "country": "Italy", "bbox": r["bbox"], "border": build.lines(r["border"]), "date": date, "timetables": [], "timetables_from": "2026-12-31", "start": r["start"],
                **({"crossings": {"points": self.behind.get(name, []) if isinstance(self.behind, dict) else self.behind, "minutes": ""}} if self.crossings else {}),
                "sizes": {part: build.size(os.path.join(folder, file)) for part, file in check.FILES.items() if os.path.exists(os.path.join(folder, file))}}
        json.dump(info, open(path, "w"))
        return type("Done", (), {"returncode": 0})

    def run_it(self, **more):
        self.built.clear()
        options = {k: more.pop(k) for k in ("maps", "only_timetables") if k in more}
        run = release.Run(self.at("work"), to=self.at("web"), today=TODAY, **more)
        with contextlib.redirect_stdout(io.StringIO()):
            run.all([WEST, EAST], **options)
            run.tidy()
        self.run = run
        return sorted(self.built)

    def web(self):
        return {m["info"]["id"]: m for m in check.list_of("file://" + self.at("web", "maps.json"))}

    def test_holds_back_a_map_that_lost_many_trips(self):
        lost = {"west": 1, "east": 5}
        def build(args, **more):
            path = args[args.index("--feeds") + 1]
            with open(path) as f:
                feeds = json.load(f)
            with open(path, "w") as f:
                json.dump([dict(f, name="Blue Bus", dropped=[lost[args[2]], 100]) for f in feeds], f)
            return self.build(args, **more)
        release.together.subprocess.run = build
        self.run_it()
        self.assertEqual(sorted(self.web()), ["west"])
        self.run_it(anyway=["east"])
        self.assertEqual((self.built, sorted(self.web())), (["east articles"], ["east", "west"]))

    def test_builds_only_what_changed(self):
        self.assertEqual(self.run_it(), ["east", "west"])
        first = self.web()
        self.assertEqual(sorted(first), ["east", "west"])
        self.assertEqual(self.run_it(), [])
        self.version = "2"
        self.assertEqual(self.run_it(), ["east timetable", "west timetable"])
        files = lambda m: {f["path"]: f["sha256"] for f in m["files"]}
        a, b = files(first["west"]), files(self.web()["west"])
        self.assertEqual({k for k in a if a[k] != b[k]}, {"manifest.json", "timetable"})
        self.assertEqual(self.web()["west"]["info"]["sizes"], first["west"]["info"]["sizes"])
        there = check.published("west", self.at("there"), self.at("cache"), "file://" + self.at("web", "maps.json"))
        self.assertEqual(open(os.path.join(there, "timetable", "tt.bin")).read(), "2")

    def test_builds_a_map_again_when_another_region_is_behind_its_border(self):
        self.behind = {"west": [["east", 0, 0, 0.5, 1.0], ["east", 12, 0, 0.5, 0.2]], "east": []}  # A road and a ferry
        self.run_it(anyway=["west", "east"])
        self.assertEqual(self.run_it(), [])
        self.behind["west"] = [["east", 0, 0, 0.5, 0.2]]
        self.run_it(maps=True, anyway=["west", "east"])
        self.behind["west"] = [["east", 0, 0, 0.5, 1.0]]
        self.assertEqual(self.run_it(dry=True), ["west"])
        # A map that waits to be published is built again too
        self.assertEqual(self.run_it(dry=True), ["west articles"])
        path = self.at("work", "maps", "west", "manifest.json")
        info = json.load(open(path))
        info["crossings"]["points"] = [["gone", 0, 0, 0.5, 1.0]]
        json.dump(info, open(path, "w"))
        self.assertEqual(self.run_it(dry=True), ["west"])

    def test_a_map_whose_region_is_gone_goes_off_the_list(self):
        for module, name, other in ((release.regions, "load", lambda: [WEST, EAST]), (release.Run, "network", lambda *a: None)):
            self.addCleanup(setattr, module, name, getattr(module, name))
            setattr(module, name, other)
        self.run_it()
        self.assertEqual(sorted(self.web()), ["east", "west"])
        # Not while the map of a region is missing
        for dry, others, left in ((False, [dict(WEST, id="north")], ["east", "west"]), (True, [], ["east", "west"]), (False, [], ["west"])):
            run = release.Run(self.at("work"), dry, to=self.at("web"), today=TODAY)
            with contextlib.redirect_stdout(io.StringIO()):
                run.listed = check.list_of(run.source)
                run.retire("Italy", [WEST, *others])
            self.assertEqual(sorted(self.web()), left)

    def test_gives_published_maps_only_new_articles(self):
        self.run_it()
        first, text = self.web(), "one"

        def build(args, **more):
            self.assertEqual(args[args.index("--only") + 1], "articles")
            folder = os.path.join(args[args.index("--out") + 1], args[2])
            self.assertEqual(sorted(os.listdir(folder)), sorted(["manifest.json", "places.sqlite"] + ["articles.sqlite"] * ("articles" in self.web()[args[2]]["info"]["sizes"])))
            open(os.path.join(folder, "articles.sqlite"), "w").write("two" if text == "two" and args[2] == "east" else "one")
            return type("Done", (), {"returncode": 0})

        def run(bad=()):
            check.check_articles = lambda new, old: (["it's bad"] * (os.path.basename(new) in bad), [])
            run = release.Run(self.at("work"), to=self.at("web"), today=TODAY)
            with contextlib.redirect_stdout(io.StringIO()):
                run.all_articles([WEST, EAST])
                run.tidy()
            return {k: v for k, v in run.counts.items() if v}

        self.addCleanup(setattr, check, "check_articles", check.check_articles)
        release.together.subprocess.run = build
        self.assertEqual(run(bad=["west"]), {"published": ["East"], "held back": ["West"]})
        self.assertEqual(run(), {"published": ["West"], "good": ["East"]})
        text = "two"
        self.assertEqual(run(), {"published": ["East"], "good": ["West"]})
        files = lambda m: {f["path"]: f["sha256"] for f in m["files"]}
        for name, m in self.web().items():
            a, b = files(first[name]), files(m)
            self.assertEqual({k for k in b if a.get(k) != b[k]}, {"manifest.json", "articles.sqlite"})
            self.assertEqual(m["info"], {**first[name]["info"], "sizes": {**first[name]["info"]["sizes"], "articles": 3}})

    def test_names_timetables_that_grew_much(self):
        for version, grew in (("1" * 10, False), ("2" * 11, False), ("3" * 20, True)):
            self.version = version
            self.run_it()
            with contextlib.redirect_stdout(io.StringIO()):
                self.run.end()
            self.assertEqual([x.startswith("The size of these timetables changed a lot: East (") and "West (" in x for x in self.run.lines if "changed a lot" in x], [True] * grew)
        self.assertEqual(len([x for x in self.run.lines if "the timetable has 0.0 MB, and 0.0 MB before" in x]), 2)

    def test_holds_back_only_the_bad_ones(self):
        self.bad = {"west"}
        self.assertEqual(self.run_it(), ["east", "west"])
        self.assertEqual((sorted(self.web()), self.run.counts["held back"], self.run.look), (["east"], ["West"], True))
        # It isn't built again to be published, and only gets newer articles
        self.assertEqual((self.run_it(anyway=["west"]), sorted(self.web())), (["west articles"], ["east", "west"]))

    def test_holds_back_the_second_of_two_neighbors_whose_roads_differ(self):
        self.behind = {"west": [["east", 0, 0, 0.5, 1.0]], "east": []}
        self.run_it()
        self.assertEqual((len(self.web()), len(self.run.counts["held back"])), (1, 1))
        # Also in the next run, which builds neither again
        self.assertEqual((self.run_it(), len(self.web()), len(self.run.counts["held back"])), (["east articles"], 1, 1))
        self.run_it(anyway=["west", "east"])
        self.assertEqual(sorted(self.web()), ["east", "west"])

    def test_builds_as_many_at_once_as_the_cores_and_the_memory_carry(self):
        GB = 10 ** 9
        self.assertEqual([release.at_once(cores, 32 * GB) for cores in (1, 2, 5, 10)], [1, 2, 5, 6])
        self.assertEqual([release.at_once(10, n * GB) for n in (4, 16)], [1, 3])
        given = []
        def build(args, **more):
            given.append(args[args.index("--cores") + 1])
            return self.build(args, **more)
        release.together.subprocess.run = build
        self.run_it(cores=10, memory=32 * GB)
        self.assertEqual((self.run.jobs, given), (6, ["9", "9"]))

    def test_a_map_waits_for_room_on_the_disk(self):
        """Each needs 4 GB, and 5 have to stay free."""
        self.addCleanup(setattr, release, "free", release.free)
        for left, most in ((12, 1), (14, 2)):
            release.free = lambda folder, left=left: left * 10 ** 9
            run, seen = release.Run(self.at(f"disk{left}"), today=TODAY), []
            def work(r):
                with run.space(r):
                    seen.append(len(run.taken))
                    time.sleep(0.2)
            with contextlib.redirect_stdout(io.StringIO()), concurrent.futures.ThreadPoolExecutor(2) as pool:
                list(pool.map(work, (WEST, EAST)))
            self.assertEqual((max(seen), run.taken, len(run.lines)), (most, set(), 2 - most))

    def test_builds_the_largest_first(self):
        def cut(run, wanted):
            for r in wanted:
                with open(run.at("cut", r["id"] + ".osm.pbf"), "w") as f:
                    f.write("x" * (2 if r["id"] == "east" else 1))
        self.addCleanup(setattr, release.Run, "cut", release.Run.cut)
        release.Run.cut = cut
        self.run_it()
        self.assertEqual(self.built, ["east", "west"])

    def test_says_when_a_map_with_a_timetable_has_no_files_any_more(self):
        self.run_it()
        release.Run.timetables = lambda run, chosen: {r["id"]: [] if r["id"] == "west" else [{"path": "bus.zip", "version": "1", "expected": []}] for r in chosen}
        self.run_it()
        self.assertTrue(self.run.look)
        self.assertIn("LOOK: These have a timetable online, and no file of an operator now: West", self.run.lines)

    def test_a_dry_run_publishes_nothing(self):
        self.assertEqual((self.run_it(dry=True), self.web()), (["east", "west"], {}))
        self.version = "2"  # Meanwhile an operator has a new file
        self.assertEqual((self.run_it(), sorted(self.web())), (["east articles timetable", "west articles timetable"], ["east", "west"]))

    def left(self):
        """The files in the working folder, without those that every run leaves."""
        found = (os.path.relpath(os.path.join(d, f), self.at("work")) for d, _, fs in os.walk(self.at("work")) for f in fs)
        return {f for f in found if f.split(os.sep)[0] not in ("logs", "state.json", "report.txt")}

    def work_files(self):
        """Stands in for what the steps of a run leave behind."""
        def put(*names):
            os.makedirs(os.path.dirname(self.at("work", *names)), exist_ok=True)
            open(self.at("work", *names), "w").close()
        def cut(run, wanted):
            put("split", "split.json")
            put("feeds", "bus.zip")
            for r in wanted:
                put("cut", r["id"] + ".osm.pbf")
        self.addCleanup(setattr, release.Run, "cut", release.Run.cut)
        release.Run.cut = cut
        def build(args, **more):
            put("build", args[2], "valhalla.log")
            return self.build(args, **more) if args[2] not in self.broken else type("Failed", (), {"returncode": 1})
        self.broken = set()
        release.together.subprocess.run = build

    def test_leaves_only_the_last_good_files(self):
        self.work_files()
        self.run_it()
        self.assertEqual(self.left(), {"feeds/bus.zip"})

    def test_leaves_maps_that_are_not_published(self):
        self.work_files()
        self.run_it(dry=True)
        left = self.left()
        self.assertEqual({f.split(os.sep)[0] for f in left}, {"feeds", "split", "maps"})
        self.assertLessEqual({"maps/west.json", "maps/west/map.mbtiles", "maps/east.json"}, left)
        self.assertEqual((self.run_it(), self.left()), (["east articles", "west articles"], {"feeds/bus.zip"}))

    def test_leaves_what_the_next_run_needs(self):
        self.work_files()
        self.broken = {"west"}
        self.run_it()
        self.assertEqual((sorted(self.web()), self.run.counts["failed"]), (["east"], ["West"]))
        self.assertEqual(self.left(), {"feeds/bus.zip", "split/split.json", "cut/west.osm.pbf", "maps/west.feeds.json"})
        self.assertTrue(os.path.exists(self.at("work", "logs", "west.valhalla.txt")))
        self.broken = set()
        self.assertEqual((self.run_it(), self.left()), (["west"], {"feeds/bus.zip"}))

    def test_never_deletes_what_it_downloaded(self):
        """With the real steps around osmium. The next run takes the same file, and only an old one is downloaded again."""
        def write(path, text):
            with open(path, "w") as f:
                f.write(text)
        def cut(source, wanted):
            with open(source) as f:
                used.append(f.read())
            for path in wanted:
                write(path, "cut")
        used, raw = [], self.at("data", "osm", "europe-italy.osm.pbf")
        write(self.at("italy.pbf"), "first")
        for thing, name, other in ((release, "EXTRACTS", "file://" + self.at("italy.pbf") + "?{}"), (release.data, "openstreetmap", lambda url, **more: release.data.fetch(url.split("?")[0], raw, release.data.OLD, **more)),
                                   (build, "cut", cut), (release.network, "main_roads", lambda source, out: write(out, "roads")), (release.Run, "cut", self.cut)):
            self.addCleanup(setattr, thing, name, getattr(thing, name))
            setattr(thing, name, other)
        self.run_it()
        write(self.at("italy.pbf"), "second")
        self.run_it(maps=True)
        self.assertEqual((set(used), sorted(self.web())), ({"first"}, ["east", "west"]))
        os.utime(raw, (0, 0))
        self.run_it(maps=True)
        with open(raw) as f:
            self.assertEqual((used[-1], f.read()), ("second", "second"))

    def test_deletes_a_good_maps_timetable_files(self):
        self.work_files()
        for r in ("west", "east"):
            os.makedirs(self.at("work", "split", r))
            for end in (".zip", ".npy"):
                open(self.at("work", "split", r, "bus" + end), "w").close()
        self.bad = {"west"}
        self.run_it(dry=True)
        self.assertEqual({f for f in self.left() if f.endswith((".zip", ".npy"))}, {"feeds/bus.zip", "split/west/bus.zip", "split/west/bus.npy", "split/east/bus.npy"})

    def test_keeps_the_working_files_when_asked(self):
        self.work_files()
        self.run_it(dry=True, keep=True)
        self.assertLessEqual({"split/split.json", "cut/west.osm.pbf", "cut/east.osm.pbf", "maps/west.json"}, self.left())

    def test_checks_a_new_timetable_against_the_maps_lines(self):
        self.run_it()
        old, seen = check.check, {}
        def look(new, *more):
            with open(os.path.join(new, "railways.sqlite")) as f:
                seen[os.path.basename(new)] = f.read(), list(json.load(open(os.path.join(new, "manifest.json")))["sizes"])
            return old(new, *more)
        check.check, self.version = look, "2"
        self.assertEqual(self.run_it(only_timetables=True), ["east timetable", "west timetable"])
        self.assertEqual(seen, {r: (r + self.date, ["places", "railways", "timetable"]) for r in ("west", "east")})
        open(self.at("railways.sqlite"), "w").close()
        self.assertEqual(check.signed(self.folder, "tram"), [])

    def test_old_maps_are_built_again(self):
        self.date = "2026-11-20"
        self.run_it()
        self.assertEqual(self.run_it(only_timetables=True), [])
        self.assertEqual(self.run_it(), ["east", "west"])
        self.date = "2026-12-30"
        self.run_it()
        self.assertEqual((self.run_it(), self.run_it(maps=True)), ([], ["east", "west"]))

    def test_maps_without_trails_or_lines_are_built_again(self):
        whole = self.more
        for file in whole:
            self.more = [f for f in whole if f != file]
            self.bad = {"west", "east"}  # A file is missing
            self.run_it(anyway=["west", "east"], maps=True)
            self.more, self.bad = whole, set()
            self.assertEqual((self.run_it(), self.run_it()), (["east", "west"], []), file)

    def test_maps_without_crossings_are_built_again(self):
        self.crossings = False
        self.run_it()
        self.crossings = True
        self.assertEqual((self.run_it(), self.run_it()), (["east", "west"], []))

    def test_maps_next_to_one_that_was_split_are_built_again(self):
        self.behind = [["the old name of the south", 0, 0, 0.5, 0.5]]
        self.run_it()
        self.behind = {"west": [["east", 0, 0, 0.5, 1.0]], "east": [["west", 0, 0, 0.5, 1.0]]}
        self.assertEqual((self.run_it(), self.run.counts["held back"], self.run_it()), (["east", "west"], [], []))  # The old ones don't count as neighbors

    def test_a_region_that_is_gone_is_no_neighbor(self):
        self.behind = {"west": [["east", 0, 0, 0.5, 1.0]], "east": [["west", 0, 0, 0.5, 1.0]]}
        self.run_it()
        path = self.at("web", "maps.json")
        listed = json.load(open(path))
        old = json.loads(json.dumps(listed["maps"][0]))
        old["info"].update(id="whole", name="Whole", crossings={"points": [["west", 0, 0, 0.9, 0.0], ["east", 0, 0, 0.9, 2.0]], "minutes": ""})
        listed["maps"].append(old)
        json.dump(listed, open(path, "w"))
        self.run_it(maps=True)
        self.assertEqual(self.run.counts["held back"], [])

    def test_makes_a_countrys_network_from_all_its_maps(self):
        made, wrong = [], []

        def make(country, osm, feeds, maps, out, old, work, cores, today):
            made.append("roads" if osm else "trains")
            shutil.rmtree(out, ignore_errors=True)
            os.makedirs(os.path.join(out, "timetable"))
            open(os.path.join(out, "timetable", "tt.bin"), "w").write(self.version)
            if osm:
                open(os.path.join(out, "routing.tar"), "w").write(open(osm[0]).read())
            else:
                shutil.copy(os.path.join(old, "routing.tar"), out)
            json.dump({"format": build.FORMAT, "id": country["id"], "name": country["name"], "country": country["country"], "date": self.date, "timetables": [], "regions": maps,
                       "sizes": {part: build.size(os.path.join(out, check.FILES[part])) for part in ("directions", "timetable")}}, open(os.path.join(out, "manifest.json"), "w"))

        def cut(run, wanted):
            for x in {x for r in wanted for x in r["extracts"]}:
                open(run.main(x), "w").write(self.date)

        for module, name, other in ((release.Run, "cut", cut), (release.regions, "load", lambda: [WEST, EAST]), (release.network, "make", make), (release.network, "problems", lambda new, old: list(wrong)),
                                    (release.Run, "timetables", lambda run, chosen: {n: [{"path": "bus.zip", "version": self.version, "expected": []}] for n in ("west", "east", "network-italy")})):
            self.addCleanup(setattr, module, name, getattr(module, name))
            setattr(module, name, other)
        there = lambda: check.list_of("file://" + self.at("web", "maps.json"), "networks")
        self.bad = {"west"}  # Without one of the maps, there is no network
        self.run_it()
        self.assertEqual((made, there()), ([], []))
        self.bad = set()
        # GitHub hands out the old list for a while
        now = {kind: check.list_of("file://" + self.at("web", "maps.json"), kind) for kind in ("maps", "networks")}
        with unittest.mock.patch.object(check, "list_of", lambda source, kind="maps": now[kind]):
            self.run_it()
        self.assertEqual((made, [m["info"]["id"] for m in there()], "regions" in there()[0]["info"], sorted(self.web())), (["roads"], ["network-italy"], False, ["east", "west"]))
        self.run_it()
        self.assertEqual(made, ["roads"])
        self.version = "2"
        self.run_it()
        self.assertEqual(made, ["roads", "trains"])
        self.date, wrong = "2026-12-31", ["it's bad"]
        before = there()
        self.run_it(maps=True)
        self.assertEqual((made, there() == before, self.run.counts["held back"]), (["roads", "trains", "roads"], True, ["Italy's network"]))
        self.run_it(anyway=["network-italy"])
        self.assertEqual((made, there() == before), (["roads", "trains", "roads"], False))

        # A country can have one without maps, and then the list says where its regions are
        shutil.rmtree(self.at("web"))
        shutil.rmtree(self.at("work"))
        made.clear()
        wrong = []
        self.bad = {"west", "east"}
        self.run_it()
        self.assertEqual((made, there()), ([], []))
        self.run_it(networks=True)
        self.assertEqual((made, self.built, [r["id"] for r in there()[0]["info"]["regions"]], self.run.counts["published"]), (["roads"], [], ["west", "east"], ["Italy's network"]))
        self.version = "3"
        self.run_it(networks=True)
        self.assertEqual(made, ["roads", "trains"])


if __name__ == "__main__":
    unittest.main()
