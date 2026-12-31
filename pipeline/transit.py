"""Finds the operators' files for the regions, and cuts from each the trips that call there.

The files come from Transitous (https://transitous.org), whose volunteers keep a list of open timetables all over the
world, look for new ones and mend them. https://transitous.org/sources/ has where each comes from and its license.
In Italy, netex.py adds what is only in the state's own catalog.

- `refresh` downloads what changed. A file that lost many of its trips is left out, and the last good one stays.
- `split` makes one GTFS file for each region that a file has stops in. Trips stay whole, so a journey can go beyond a
  map. Lines keep one point where the road bends by 3 m, because operators record far more than anyone can see.
  A file that ends soon, or did a few days ago, goes on with the trips of its last usual weeks. So do its trams, metros
  or funiculars when only they end.
- `choose` takes the files for a region. An operator's trips are often in its own file, in the region's and in the
  country's. A file whose departures are nearly all in the ones before it is left out.
"""
import collections
import concurrent.futures
import csv
import datetime
import io
import json
import os
import random
import re
import shutil
import threading
import time
import urllib.parse
import urllib.request
import zipfile
from zoneinfo import ZoneInfo

import netex

SOURCE = "https://api.transitous.org/gtfs/"
AHEAD = 400  # Days to keep. nigiri has room for 512
SOON = 28  # Days to look at, to tell whether a file is alive
FEWER = 0.6  # Of the trips on the same days in the last file. Less is a problem
BEND = 0.00003  # Degrees, about 3 m
PAST = 28  # Days before today where a file's usual weeks may be
ENDED = 14  # Days since a file's last day. Its operator is probably only late with the next one
REPEAT = 60  # Days that a file has to last. One that ends before gets its last weeks again until then
DOUBLE = 0.8  # Of a file's departures that are in others too
SAMPLE = 100  # Departures of each file and region that the finished timetable has to have
WEEKDAYS = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]
DAY = datetime.timedelta(days=1)


# Downloads

def get(url, tries=4):
    for i in range(tries):
        try:
            return urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "gtfs-download"}), timeout=120)
        except OSError as e:
            if i == tries - 1 or getattr(e, "code", 500) < 500:
                raise
            time.sleep(5 * 3 ** i)


def listed(countries):
    """The files that Transitous uses now for these countries, such as "it", and what tells one version from the next."""
    config = get(SOURCE + "data/config.yml").read().decode()
    used = set(re.findall(r"^      path: (\S+\.gtfs\.zip)$", config, re.M))
    page = get(SOURCE).read().decode("utf-8", "replace")
    out = {}
    for link, version in re.findall(r'<a href="([^"]+\.gtfs\.zip)">[^<]*</a>\s+(\S+ \S+\s+\d+)', page):
        name = urllib.parse.unquote(link)
        if name in used and name.split("_")[0].split("-")[0] in countries and "/" not in name:
            out[name[:-len(".gtfs.zip")]] = (SOURCE + link, " ".join(version.split()))
    if not out:
        raise RuntimeError("Transitous has no list of files, or it looks different now")
    return out


def refresh(folder, countries, today, say, anyway=()):
    """Brings the files in a folder up to date. Returns the good ones, by name, with their version."""
    os.makedirs(folder, exist_ok=True)
    good, there = {}, listed(countries)
    if "it" in countries:
        try:
            there.update(netex.listed(get, today))
        except Exception as e:
            say(f"Italy's catalog can't be read, so its last files stay. {type(e).__name__}: {e}", look=True)
            there.update({f[:-5]: (None, json.load(open(os.path.join(folder, f)))["seen"]) for f in os.listdir(folder) if f.startswith("it_nap-") and f.endswith(".json")})
    reading = threading.Lock()

    def one(item):
        name, (url, version) = item
        path, note = os.path.join(folder, name + ".zip"), os.path.join(folder, name + ".json")
        had = json.load(open(note)) if os.path.exists(note) else None
        if had and had["version"] and not os.path.exists(path):
            had = None
        if not had or had["seen"] != version:
            new, kept = path + ".new", had["version"] if had else None
            try:
                with get(url) as a, open(new, "wb") as b:
                    shutil.copyfileobj(a, b, 1 << 20)
            except OSError as e:
                say(f"{name}: the download failed{', so the last good file stays' if kept else ''}. {e}", look=bool(kept))
                return name, path, kept
            with reading:
                try:
                    if name.startswith("it_nap-"):
                        netex.to_gtfs(new, new + ".zip")
                        os.replace(new + ".zip", new)
                    n = busy(new, today)
                    before = busy(path, today) if kept else 0
                    if n < FEWER * before and name not in anyway:
                        say(f"{name}: the new file is left out, because it has {n:,} trips in the next {SOON} days, and the last one {before:,}", look=True)
                    else:
                        os.replace(new, path)
                        kept = version
                except Exception as e:
                    say(f"{name}: the new file can't be used{', so the last good one stays' if kept else ''}. {e}", look=bool(kept))
            for x in (new, new + ".zip"):
                if os.path.exists(x):
                    os.remove(x)
            had = {"seen": version, "version": kept}
            with open(note, "w") as f:
                json.dump(had, f)
        return name, path, had["version"]

    # Several downloads at once, because Italy's server takes its time for each. But some files take gigabytes to read
    with concurrent.futures.ThreadPoolExecutor(6) as pool:
        for name, path, version in pool.map(one, sorted(there.items())):
            if version:
                good[name] = (path, version)
    return good


# Reading GTFS

class Tables:
    def __init__(self, path):
        self.zip = zipfile.ZipFile(path)
        # Some have everything in a folder
        self.names = {os.path.basename(n): n for n in self.zip.namelist() if not n.startswith("__MACOSX")}

    def open(self, name):
        return io.TextIOWrapper(self.zip.open(self.names[name]), "utf-8-sig", errors="replace", newline="")

    def rows(self, name):
        """The header, and the rows as lists that are as long as it."""
        if name not in self.names:
            return [], iter(())
        rows = csv.reader(self.open(name), skipinitialspace=True)
        head = [h.strip() for h in next(rows, [])]
        size = len(head)
        return head, (r if len(r) == size else (r + [""] * size)[:size] for r in rows if r)

    def dicts(self, name):
        head, rows = self.rows(name)
        return (dict(zip(head, r)) for r in rows)

    def services(self, first):
        """The days of each service from `first` on, as a number with one bit for a day."""
        on, every = collections.defaultdict(int), [sum(1 << i for i in range(AHEAD) if (first + i * DAY).weekday() == d) for d in range(7)]
        at = lambda text: (datetime.date(int(text[:4]), int(text[4:6]), int(text[6:8])) - first).days
        for r in self.dicts("calendar.txt"):
            a, b = max(at(r["start_date"]), 0), min(at(r["end_date"]) + 1, AHEAD)
            if a < b:
                on[r["service_id"]] |= sum(every[i] for i, w in enumerate(WEEKDAYS) if r[w] == "1") & ((1 << b) - (1 << a))
        for r in self.dicts("calendar_dates.txt"):
            d = at(r["date"])
            if 0 <= d < AHEAD:
                on[r["service_id"]] = on[r["service_id"]] | 1 << d if r["exception_type"] == "1" else on[r["service_id"]] & ~(1 << d)
        return on


def busy(path, today):
    """How many trips a file has in the next days."""
    t = Tables(path)
    soon, on = (1 << SOON) - 1, t.services(today)
    head, rows = t.rows("trips.txt")
    at = head.index("service_id")
    count = collections.Counter(r[at] for r in rows)
    n = sum(ones(on.get(s, 0) & soon) * n for s, n in count.items())
    for name in ("stops.txt", "stop_times.txt", "routes.txt"):
        if name not in t.names:
            raise ValueError(f"it has no {name}")
    return n


def ones(bits):
    return bin(bits).count("1")


def seconds(text):
    h, m, s = text.split(":")
    return int(h) * 3600 + int(m) * 60 + int(s)


# One file for each region

def split(path, name, regions, out, today):
    """Writes out/<region>/<name>.zip and, beside it, what `choose` needs. Returns the regions that got one."""
    import numpy as np
    import shapely
    t = Tables(path)
    # A Tuesday that isn't between the years on December 31. School buses stop on such days
    test = (1 - today.weekday()) % 7 + 14

    # Where the stops are
    head, rows = t.rows("stops.txt")
    i, lat, lon, up, named = (head.index(x) if x in head else None for x in ("stop_id", "stop_lat", "stop_lon", "parent_station", "stop_name"))
    spots, parents, names = {}, {}, {}
    for r in rows:
        names[r[i]] = r[named] if named is not None else ""
        try:
            spots[r[i]] = (float(r[lat]), float(r[lon]))
        except ValueError:
            parents[r[i]] = r[up] if up is not None else ""
    spots.update({s: spots[p] for s, p in parents.items() if p in spots})
    ids = list(spots)
    if not ids:
        return []
    at = np.array([spots[s] for s in ids])
    home = {}
    for k, region in enumerate(regions):
        w, s, e, n = region["bbox"]
        near = np.where((at[:, 1] >= w) & (at[:, 1] <= e) & (at[:, 0] >= s) & (at[:, 0] <= n))[0]
        if len(near):
            shapely.prepare(region["border"])
            for j in near[shapely.contains_xy(region["border"], at[near, 1], at[near, 0])]:
                home.setdefault(ids[j], k)
    if not home:
        return []

    # Which trips call where
    kinds = {r["route_id"]: kind(int(r.get("route_type") or 3)) for r in t.dicts("routes.txt")}
    trip_head, rows = t.rows("trips.txt")
    b, c = (trip_head.index(x) for x in ("route_id", "service_id"))
    counts = collections.defaultdict(collections.Counter)
    for r in rows:
        counts[kinds.get(r[b])][r[c]] += 1
    on, ends, repeated, apart = prolong_kinds(t.services(today - PAST * DAY), counts, today)
    service = lambda r: f"{kinds[r[b]]}:{r[c]}" if kinds.get(r[b]) in apart else r[c]
    routes = {r["route_id"]: (r.get("agency_id", ""), r.get("route_short_name") or r.get("route_long_name") or "") for r in t.dicts("routes.txt")
              if not 1100 <= int(r.get("route_type") or 3) < 1200}  # Not planes
    trip_head, rows = t.rows("trips.txt")
    a, b, c = (trip_head.index(x) for x in ("trip_id", "route_id", "service_id"))
    trips = {r[a]: (r[b], service(r)) for r in rows if on.get(service(r)) and r[b] in routes}
    repeats = {r["trip_id"] for r in t.dicts("frequencies.txt")}
    time_head, rows = t.rows("stop_times.txt")
    a, b = time_head.index("trip_id"), time_head.index("stop_id")
    calls = collections.defaultdict(int)
    for r in rows:
        k = home.get(r[b])
        if k is not None and r[a] in trips:
            calls[r[a]] |= 1 << k
    used = 0
    for bits in calls.values():
        used |= bits
    used = [k for k in range(len(regions)) if used >> k & 1]
    if not used:
        return []

    work = {}
    for k in used:
        folder = os.path.join(out, regions[k]["id"], name + ".new")
        shutil.rmtree(folder, ignore_errors=True)
        os.makedirs(folder)
        work[k] = folder
    try:
        files = {k: open(os.path.join(f, "stop_times.txt"), "w", newline="", encoding="utf-8") for k, f in work.items()}
        writers = {k: csv.writer(f, lineterminator="\n") for k, f in files.items()}
        for w in writers.values():
            w.writerow(time_head)
        # And the departures on that Tuesday, with the next stop, and some of any day that the timetable has to have
        go, pick, order = (time_head.index(x) if x in time_head else None for x in ("departure_time", "pickup_type", "stop_sequence"))
        tests, samples, seen, dice, last = {k: [] for k in used}, {k: [] for k in used}, collections.Counter(), random.Random(7), None
        soon = (1 << 14) - 2
        for r in t.rows("stop_times.txt")[1]:
            bits = calls.get(r[a])
            if not bits:
                continue
            for k in used if ones(bits) > 1 else (bits.bit_length() - 1,):
                if bits >> k & 1:
                    writers[k].writerow(r)
            if last and last[a] == r[a] and last[go] and r[go] and r[b] in spots:
                k = home.get(last[b])
                if k is not None and (pick is None or last[pick] in ("", "0")) and int(last[order]) < int(r[order]) and r[a] not in repeats:
                    days = on[trips[r[a]][1]]
                    if days >> test & 1:
                        tests[k].append((*spots[last[b]], seconds(last[go]), *spots[r[b]], seconds(r[go])))
                    if days & soon:
                        seen[k] += 1
                        j = len(samples[k]) if len(samples[k]) < SAMPLE else dice.randrange(seen[k])
                        if j < SAMPLE:
                            samples[k][j:j + 1] = [(r[a], last[b], last[go])]
            last = r
        for f in files.values():
            f.close()

        # The other tables
        others = ["agency.txt", "routes.txt", "stops.txt", "levels.txt", "pathways.txt", "frequencies.txt", "transfers.txt", "feed_info.txt"]
        if not repeated and not apart:
            others += ["calendar.txt", "calendar_dates.txt"]
        shape = trip_head.index("shape_id") if "shape_id" in trip_head else None
        a, b, c = (trip_head.index(x) for x in ("trip_id", "route_id", "service_id"))
        shapes, services, lines = {}, {k: collections.Counter() for k in used}, {k: collections.Counter() for k in used}
        files = {k: open(os.path.join(f, "trips.txt"), "w", newline="", encoding="utf-8") for k, f in work.items()}
        writers = {k: csv.writer(f, lineterminator="\n") for k, f in files.items()}
        for w in writers.values():
            w.writerow(trip_head)
        for r in t.rows("trips.txt")[1]:
            r[c] = service(r)
            for k in used:
                if calls.get(r[a], 0) >> k & 1:
                    writers[k].writerow(r)
                    services[k][r[c]] += 1
                    lines[k][r[b]] += ones(on[r[c]] & ((1 << SOON) - 1))
                    if shape is not None and r[shape]:
                        shapes[r[shape]] = shapes.get(r[shape], 0) | 1 << k
        for f in files.values():
            f.close()
        write_shapes(t, shapes, work)
        agencies = {r.get("agency_id", ""): r for r in t.dicts("agency.txt")}
        zone = next((r["agency_timezone"] for r in agencies.values() if r.get("agency_timezone")), regions[used[0]]["timezone"])
        for k in used:
            if repeated or apart:
                with open(os.path.join(work[k], "calendar_dates.txt"), "w", encoding="utf-8", newline="") as y:
                    w = csv.writer(y, lineterminator="\n")
                    w.writerow(["service_id", "date", "exception_type"])
                    w.writerows((x, f"{today + i * DAY:%Y%m%d}", 1) for x in services[k] for i in range(on[x].bit_length()) if on[x] >> i & 1)
            for other in others:
                if other in t.names:
                    with t.zip.open(t.names[other]) as x, open(os.path.join(work[k], other), "wb") as y:
                        shutil.copyfileobj(x, y, 1 << 20)
            target = os.path.join(out, regions[k]["id"], name)
            with zipfile.ZipFile(target + ".zip.new", "w", zipfile.ZIP_DEFLATED, compresslevel=1) as z:
                for x in sorted(os.listdir(work[k])):
                    z.write(os.path.join(work[k], x), x)
            by = collections.Counter()
            for route, n in lines[k].items():
                by[agencies.get(routes[route][0], next(iter(agencies.values()), {})).get("agency_name", name).split("\t")[0].strip()] += n
            again = repeated or (today + REPEAT * DAY if any(x.partition(":")[0] in apart for x in services[k]) else None)
            info = {"feed": name, "agencies": [x for x, n in by.most_common() if n], "trips": sum(by.values()), "last": min([last_day(services[k], on, today), *(ends[x] for x in services[k])]).isoformat(),
                    "repeated": again.isoformat() if again else None, "ended": {x: f"{day}" for x, day in apart.items() if any(s.startswith(x + ":") for s in services[k])},
                    "expected": expected(samples[k], trips, routes, on, spots, names, zone, today)}
            np.save(target + ".npy.new", np.array(tests[k], dtype=np.float64).reshape(-1, 6), allow_pickle=False)
            os.replace(target + ".npy.new.npy", target + ".npy")
            os.replace(target + ".zip.new", target + ".zip")
            with open(target + ".json", "w") as f:
                json.dump(info, f, ensure_ascii=False)
    finally:
        for folder in work.values():
            shutil.rmtree(folder, ignore_errors=True)
    return [regions[k]["id"] for k in used]


def write_shapes(t, shapes, work):
    import numpy as np
    import shapely
    from array import array
    head, rows = t.rows("shapes.txt")
    if not head or not shapes:
        return
    a, lat, lon, order, along = (head.index(x) if x in head else None for x in ("shape_id", "shape_pt_lat", "shape_pt_lon", "shape_pt_sequence", "shape_dist_traveled"))
    points = {}
    for r in rows:
        if r[a] in shapes:
            points.setdefault(r[a], array("d")).extend((float(r[order]), float(r[lon]), float(r[lat]), float(r[along] or "nan") if along is not None else 0))
    files = {k: open(os.path.join(f, "shapes.txt"), "w", encoding="utf-8", newline="") for k, f in work.items()}
    writers = {k: csv.writer(f, lineterminator="\n") for k, f in files.items()}
    for w in writers.values():
        w.writerow(["shape_id", "shape_pt_lat", "shape_pt_lon", "shape_pt_sequence", "shape_dist_traveled"][:5 if along is not None else 4])
    for name, flat in points.items():
        p = np.array(flat).reshape(-1, 4)
        p = p[np.argsort(p[:, 0], kind="stable")]
        if len(p) > 2:
            p = shapely.get_coordinates(shapely.simplify(shapely.linestrings(p[:, 1:]), BEND, preserve_topology=False), include_z=True)
        else:
            p = p[:, 1:]
        lines = [[name, f"{y:.6f}", f"{x:.6f}", i] + ([("" if d != d else f"{d:.10g}")] if along is not None else []) for i, (x, y, d) in enumerate(p.tolist())]
        for k, w in writers.items():
            if shapes[name] >> k & 1:
                w.writerows(lines)
    for f in files.values():
        f.close()


def per_day(services, on):
    """How many trips there are on each day, with the number of trips of each service."""
    days = [0] * AHEAD
    for s, n in services.items():
        bits = on.get(s, 0)
        while bits:
            low = bits & -bits
            days[low.bit_length() - 1] += n
            bits ^= low
    return days


def last_day(services, on, first):
    """The last day with at least a third of the trips of a usual day. Many files have a few trips for years."""
    days = per_day(services, on)
    some = sorted(n for n in days[:PAST + SOON] if n) or sorted(n for n in days if n)
    return first + max((i for i, n in enumerate(days) if some and n >= some[len(some) // 2] / 3), default=-1) * DAY


def prolong(on, services, today):
    """The days of each service from today on, the file's last day, and the day until which its last weeks are repeated.

    `on` begins PAST days before today. The last is None for a file that goes on for long enough, or that ended too long ago.
    """
    first, end = today - PAST * DAY, PAST + REPEAT
    last = last_day(services, on, first)
    if not today - ENDED * DAY <= last < today + REPEAT * DAY:
        return {s: bits >> PAST for s, bits in on.items()}, last, None
    # For each day of the week the last one that isn't a holiday
    days, final, usual = per_day(services, on), (last - first).days, {}
    for d in range(7):
        same = [i for i in range(final, max(final - PAST, -1), -1) if i % 7 == d]
        usual[d] = next((i for i in same if days[i] >= 2 / 3 * max(days[j] for j in same)), None)
    out = {}
    for s, bits in on.items():
        bits &= (1 << final + 1) - 1
        out[s] = (bits | sum(1 << i for i in range(final + 1, end + 1) if usual[i % 7] is not None and bits >> usual[i % 7] & 1)) >> PAST
    return out, last, today + REPEAT * DAY


def kind(route_type):
    """The kinds that run all year. Without them in a file, a city seems to have no metro."""
    if route_type >= 100:  # The longer list of types
        return {4: "metro", 9: "tram", 14: "funicular"}.get(route_type // 100)
    return {0: "tram", 1: "metro", 7: "funicular"}.get(route_type)


def prolong_kinds(on, counts, today):
    """Like `prolong`, but also for the trams, metros or funiculars that end while the rest of their file goes on.

    `counts` has the trips of each service by kind. The last result has those kinds with their last day. Their services
    are named "metro:…", because an operator's buses can be on the same ones.
    """
    first, rest, apart = today - PAST * DAY, collections.Counter(), {}
    whole = last_day(sum(counts.values(), collections.Counter()), on, first)
    for k, services in counts.items():
        last = last_day(services, on, first)
        # A few trips on the night after the last day are normal. More after that is a timetable with fewer trips
        over = not any(per_day(services, on)[(last - first).days + 8:])
        if k and over and last < whole and today - ENDED * DAY <= last < today + REPEAT * DAY:
            apart[k] = last
        else:
            rest += services
    out, until, repeated = prolong(on, rest, today)
    ends = dict.fromkeys(rest, until)
    for k in apart:
        days, _, _ = prolong({s: on.get(s, 0) for s in counts[k]}, counts[k], today)
        out.update({f"{k}:{s}": bits for s, bits in days.items()})
        ends.update(dict.fromkeys((f"{k}:{s}" for s in counts[k]), apart[k]))
    return out, ends, repeated, apart


def expected(samples, trips, routes, on, spots, names, zone, today):
    """Departures as latitude, longitude, Unix time, line, stop and trip."""
    out, dice = [], random.Random(7)
    for trip, stop, at in samples:
        route, service = trips[trip]
        day = today + dice.choice([i for i in range(1, 14) if on[service] >> i & 1]) * DAY
        noon = datetime.datetime(day.year, day.month, day.day, 12, tzinfo=ZoneInfo(zone)).timestamp()
        out.append([*spots[stop], int(noon) - 43200 + seconds(at), routes[route][1], names[stop], trip])
    return out


# The files for one region

def match(a, b):
    """Which of the departures in `a` are in `b` too: a minute and 150 m apart at most, at this stop and at the next."""
    import numpy as np
    from scipy.spatial import cKDTree
    if not len(a) or not len(b):
        return np.zeros(len(a), bool)
    k = 111200 * np.cos(np.radians(a[:, 0].mean()))
    scale = np.array([111200, k, 2.5, 111200, k, 2.5])
    return np.isfinite(cKDTree(b * scale).query(a * scale, p=np.inf, distance_upper_bound=150)[0])


def choose(folder, say=print):
    """The files for a region, the one with the most departures first, as timetable.py wants them."""
    import numpy as np
    found = []
    for f in sorted(os.listdir(folder)) if os.path.isdir(folder) else []:
        if f.endswith(".json"):
            info = json.load(open(os.path.join(folder, f)))
            if (info["repeated"] or info["last"]) <= datetime.date.today().isoformat():
                say(f"{info['feed']} is left out: it ends on {info['last']}")
            elif info["trips"]:
                for kind, last in info["ended"].items():
                    say(f"{info['feed']}: the {kind} ends on {last}, before the rest. Its last weeks are repeated")
                found.append((info, np.load(os.path.join(folder, f[:-5] + ".npy"))))
    # Of the same file from Transitous and from Italy's catalog, the first has its mistakes mended
    found.sort(key=lambda x: (-len(x[1]), "_nap-" in x[0]["feed"], -x[0]["trips"], x[0]["feed"]))
    out, there, dice = [], [], np.random.default_rng(7)
    for info, test in found:
        some = test[dice.permutation(len(test))[:3000]]
        if len(some) >= 20 and there:
            share = match(some, np.concatenate(there)).mean()
            if share >= DOUBLE:
                say(f"{info['feed']} is left out: {share:.0%} of its departures are in other files")
                continue
        there.append(test)
        out.append((info, len(test)))
    # A night train can be in five files, and one of them may say that nobody can get on. So each departure counts once
    seen = set()
    for info, _ in out:
        once = lambda e: (round(e[0], 2), round(e[1], 2), e[2] % 86400)
        info["expected"] = [e for e in info["expected"] if once(e) not in seen and not seen.add(once(e))]
    total, before, taken = sum(n for _, n in out), 0, {}
    feeds = []
    for info, n in out:
        # The app looks a week back once a file has ended, and that for all of them. So only what makes up most trips counts
        minor = before > 0 and before >= 0.9 * total
        before += n
        who = info["agencies"] or [info["feed"]]
        name = ", ".join(who[:3]) if len(who) < 4 else f"{who[0]}, {who[1]} and {len(who) - 2} more"
        taken[name] = taken.get(name, 0) + 1
        feeds.append({"name": name if taken[name] == 1 else f"{name} ({taken[name]})", "path": os.path.join(folder, info["feed"] + ".zip"),
                      "last": info["last"], "repeated": info["repeated"], "isMinor": minor, "expected": info["expected"], "departures": n})
    return feeds
