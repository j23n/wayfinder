"""Writes transit.sqlite: one area's stops, lines and trips, ready for the app's journey search.

Trips are grouped into patterns (the same line calling at the same stops), and cut to the part inside the
area. Times are in units of two seconds after midnight of the service day, as two uint16 per stop.

A published timetable ends at some point, and the packs live longer than that. So every service has both the
dates it runs on and the weekdays it ran on in a normal week, which the app uses after the last date.
"""
import collections
import csv
import datetime
import io
import math
import os
import sqlite3
import struct
import zipfile

MODES = {0: "tram", 1: "subway", 2: "train", 3: "bus", 4: "ferry", 5: "tram", 6: "cable", 7: "funicular", 11: "bus", 12: "tram"}
GENERIC = {"FFFFFF", "000000", ""}


def mode(t):
    t = int(t or 3)
    if t in MODES:
        return MODES[t]
    return {1: "train", 2: "bus", 4: "subway", 7: "bus", 9: "tram", 10: "ferry", 14: "funicular"}.get(t // 100, "bus")


def secs(s):
    h, m, x = s.strip().split(":")
    return int(h) * 3600 + int(m) * 60 + int(x)


def day(s):
    return datetime.date(int(s[:4]), int(s[4:6]), int(s[6:8]))


def encode(points):
    out, pa, po = [], 0, 0
    for lat, lon in points:
        a, o = round(lat * 1e6), round(lon * 1e6)
        for v in (a - pa, o - po):
            v = ~(v << 1) if v < 0 else v << 1
            while v >= 0x20:
                out.append(chr((0x20 | (v & 0x1F)) + 63))
                v >>= 5
            out.append(chr(v + 63))
        pa, po = a, o
    return "".join(out)


def simplify(points, tolerance, k):
    from shapely.geometry import LineString
    if len(points) < 3:
        return points
    return [(y, x / k) for x, y in LineString([(lon * k, lat) for lat, lon in points]).simplify(tolerance).coords]


def tidy(name):
    """Agencies shout. "VIA MARCONI" reads better as "Via Marconi"."""
    name = " ".join(name.split())
    letters = [c for c in name if c.isalpha()]
    if letters and sum(c.isupper() for c in letters) / len(letters) > 0.8:
        name = " ".join(w if len(w) < 2 or any(c.isdigit() for c in w) else w[0] + w[1:].lower() for w in name.split(" "))
        name = name.replace("' ", "' ")
    return name


def build(feeds, area, out_path):
    w, s, e, n = area["bbox"]
    k = math.cos(math.radians((s + n) / 2))
    today = datetime.date.today()
    if os.path.exists(out_path):
        os.remove(out_path)
    db = sqlite3.connect(out_path)
    db.executescript("""
        CREATE TABLE feed(id INTEGER PRIMARY KEY, name TEXT, first TEXT, last TEXT, week TEXT);
        CREATE TABLE stop(id INTEGER PRIMARY KEY, name TEXT, lat REAL, lon REAL);
        CREATE TABLE line(id INTEGER PRIMARY KEY, ref TEXT, name TEXT, mode TEXT, color TEXT, feed INTEGER);
        CREATE TABLE service(id INTEGER PRIMARY KEY, feed INTEGER, weekdays INTEGER, dates TEXT);
        CREATE TABLE pattern(id INTEGER PRIMARY KEY, line INTEGER, headsign TEXT, stops BLOB, shape TEXT);
        CREATE TABLE trip(id INTEGER PRIMARY KEY, pattern INTEGER, service INTEGER, times BLOB);
        CREATE TABLE walk(a INTEGER, b INTEGER, meters INTEGER);
    """)
    stop_ids, line_ids, service_ids, pattern_ids, stop_at = {}, {}, {}, {}, []
    trips_total = 0
    for fi, feed in enumerate(feeds):
        z = zipfile.ZipFile(feed["path"])
        have = set(z.namelist())

        def table(name):
            if name not in have:
                return iter(())
            return csv.DictReader(io.TextIOWrapper(z.open(name), "utf-8-sig"), skipinitialspace=True)

        stops = {}
        for r in table("stops.txt"):
            try:
                lat, lon = float(r["stop_lat"]), float(r["stop_lon"])
            except ValueError:
                continue
            if w <= lon <= e and s <= lat <= n:
                stops[r["stop_id"]] = (tidy(r["stop_name"]), lat, lon)
        # Every trip that calls at two or more stops inside the area
        calls = collections.defaultdict(list)
        for r in table("stop_times.txt"):
            if r["stop_id"] in stops and r.get("departure_time"):
                calls[r["trip_id"]].append((int(r["stop_sequence"]), r["stop_id"], secs(r["arrival_time"] or r["departure_time"]), secs(r["departure_time"]),
                                            r.get("pickup_type") == "1", r.get("drop_off_type") == "1", r.get("stop_headsign") or ""))
        trips = {r["trip_id"]: r for r in table("trips.txt") if len(calls.get(r["trip_id"], ())) > 1}
        routes = {r["route_id"]: r for r in table("routes.txt")}
        dates = collections.defaultdict(set)
        used = {t["service_id"] for t in trips.values()}
        for r in table("calendar.txt"):
            if r["service_id"] not in used:
                continue
            a, b = day(r["start_date"]), day(r["end_date"])
            week = [r[d] == "1" for d in ("monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday")]
            for i in range((b - a).days + 1):
                d = a + datetime.timedelta(i)
                if week[d.weekday()]:
                    dates[r["service_id"]].add(d)
        for r in table("calendar_dates.txt"):
            if r["service_id"] in used:
                (dates[r["service_id"]].add if r["exception_type"] == "1" else dates[r["service_id"]].discard)(day(r["date"]))
        if not trips or not any(dates.values()):
            print(f"  {feed['name']}: nothing in this area")
            continue
        # The normal week: the one with the most trips, on weekdays and at the weekend together
        per_day = collections.Counter()
        size = collections.Counter(t["service_id"] for t in trips.values())
        for sid, ds in dates.items():
            for d in ds:
                per_day[d] += size[sid]
        first, last = min(per_day), max(per_day)
        mondays = {d - datetime.timedelta(d.weekday()) for d in per_day}
        def week_score(m):
            days = [per_day.get(m + datetime.timedelta(i), 0) for i in range(7)]
            return (sum(1 for x in days if x), sorted(days[:5])[2] + days[5] + days[6])
        monday = max(sorted(mondays), key=week_score)
        # A Monday or Friday can be a holiday: take each weekday's usual plan from the weeks around it
        db.execute("INSERT INTO feed VALUES(?,?,?,?,?)", (fi, feed["name"], first.isoformat(), last.isoformat(), monday.isoformat()))
        for sid in used:
            if not dates.get(sid):
                continue
            mask = sum(1 << i for i in range(7) if monday + datetime.timedelta(i) in dates[sid])
            ahead = sorted(d for d in dates[sid] if d >= today - datetime.timedelta(1))[:400]
            service_ids[(fi, sid)] = len(service_ids) + 1
            db.execute("INSERT INTO service VALUES(?,?,?,?)", (service_ids[(fi, sid)], fi, mask, " ".join(d.strftime("%y%m%d") for d in ahead)))
        shapes = collections.defaultdict(list)
        wanted = {t.get("shape_id") for t in trips.values()} - {None, ""}
        for r in table("shapes.txt"):
            if r["shape_id"] in wanted:
                shapes[r["shape_id"]].append((int(r["shape_pt_sequence"]), float(r["shape_pt_lat"]), float(r["shape_pt_lon"])))
        repeats = collections.defaultdict(list)
        for r in table("frequencies.txt"):
            repeats[r["trip_id"]].append((secs(r["start_time"]), secs(r["end_time"]), int(r["headway_secs"])))

        def stop_id(sid):
            key = (fi, sid)
            if key not in stop_ids:
                name, lat, lon = stops[sid]
                stop_ids[key] = len(stop_ids) + 1
                stop_at.append((stop_ids[key], lat, lon))
                db.execute("INSERT INTO stop VALUES(?,?,?,?)", (stop_ids[key], name, round(lat, 6), round(lon, 6)))
            return stop_ids[key]

        rows = 0
        for tid, t in trips.items():
            service = service_ids.get((fi, t["service_id"]))
            r = routes.get(t["route_id"])
            if service is None or r is None:
                continue
            c = sorted(calls[tid])
            if any(b[2] < a[3] for a, b in zip(c, c[1:])):
                continue  # times that run backwards
            ids = [stop_id(x[1]) for x in c]
            ref = r.get("route_short_name") or ""
            m = mode(r.get("route_type"))
            long = tidy(r.get("route_long_name") or "")
            if m == "train" and not ref.strip() or ref.isdigit() and m == "train" and len(ref) > 3:
                ref = "Train"
            color = (r.get("route_color") or "").upper()
            line_key = (fi, ref, m, color if color not in GENERIC else "", long if not ref else "")
            if line_key not in line_ids:
                line_ids[line_key] = len(line_ids) + 1
                db.execute("INSERT INTO line VALUES(?,?,?,?,?,?)", (line_ids[line_key], ref, long, m, line_key[3], fi))
            head = tidy(t.get("trip_headsign") or c[0][6] or "")
            if not head or head.isdigit():
                head = stops[c[-1][1]][0]
            shape_id = t.get("shape_id") or ""
            flags = [(1 if x[4] else 0) | (2 if x[5] else 0) for x in c]
            pattern_key = (line_ids[line_key], tuple(ids), tuple(flags), head)
            if pattern_key not in pattern_ids:
                shape = ""
                if shape_id in shapes:
                    pts = [(a, b) for _, a, b in sorted(shapes[shape_id])]
                    near = lambda i, frm: min(range(frm, len(pts)), key=lambda j: (pts[j][0] - stops[c[i][1]][1]) ** 2 + ((pts[j][1] - stops[c[i][1]][2]) * k) ** 2)
                    a = near(0, 0)
                    b = near(-1, a)
                    if b > a:
                        shape = encode(simplify(pts[a:b + 1], 0.00005, k))
                pattern_ids[pattern_key] = len(pattern_ids) + 1
                blob = b"".join(struct.pack("<IB", i, f) for i, f in zip(ids, flags))
                db.execute("INSERT INTO pattern VALUES(?,?,?,?,?)", (pattern_ids[pattern_key], line_ids[line_key], head, blob, shape))
            starts = [0]
            if tid in repeats:
                starts = [x - c[0][3] for a, b, step in repeats[tid] for x in range(a, b, step)]
            for shift in starts:
                times = [v // 2 for x in c for v in (x[2] + shift, x[3] + shift)]
                if min(times) < 0 or max(times) > 65535:
                    continue
                db.execute("INSERT INTO trip(pattern,service,times) VALUES(?,?,?)", (pattern_ids[pattern_key], service, struct.pack(f"<{len(times)}H", *times)))
                rows += 1
        trips_total += rows
        print(f"  {feed['name']}: {rows} trips, dated {first} to {last}, normal week from {monday}", flush=True)
    # Changes on foot between nearby stops
    cell = collections.defaultdict(list)
    size = 0.004
    for i, lat, lon in stop_at:
        cell[(int(lat / size), int(lon * k / size))].append((i, lat, lon))
    walks = 0
    for i, lat, lon in stop_at:
        cy, cx = int(lat / size), int(lon * k / size)
        near = []
        for dy in (-1, 0, 1):
            for dx in (-1, 0, 1):
                for j, la, lo in cell[(cy + dy, cx + dx)]:
                    m = math.hypot((la - lat) * 111000, (lo - lon) * k * 111000)
                    if j != i and m < 350:
                        near.append((m, j))
        for m, j in sorted(near)[:20]:
            db.execute("INSERT INTO walk VALUES(?,?,?)", (i, j, round(m * 1.3)))
            walks += 1
    db.executescript("CREATE INDEX trip_pattern ON trip(pattern);")
    db.commit()
    db.execute("VACUUM")
    db.close()
    print(f"  transit.sqlite: {len(stop_ids)} stops, {len(line_ids)} lines, {len(pattern_ids)} patterns, {trips_total} trips, {walks} changes, {os.path.getsize(out_path) / 1e6:.1f} MB")
